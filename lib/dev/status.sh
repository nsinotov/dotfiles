# shellcheck shell=bash
# Sourced by tools/dev — dev status: collect what every source knows, side by side, and hand
# it to the rules in lib/dev/status.jq. It writes only its own cache, and, as dev worktree ls
# does, the time and the ids in what dev has noted of a session. A source that fails is noted,
# so that the list never looks complete when it is not. Titles are read by jq only, never by
# the shell

STATUS_TASKS="${XDG_STATE_HOME:-$HOME/.local/state}/agent-forge/tasks"

# status_source <name> [<error>] — a line for the sources
status_source() { jq -cn --arg name "$1" --arg error "${2:-}" '{name: $name, ok: ($error == ""), error: (if $error == "" then null else $error end)}'; }

# ----
# status_start <command> — run it beside the others. What may take long runs so, also when it is
# alone: a signal interrupts a wait, but not a command in the foreground. Not with job control
# (set -m), which would give each a group of its own: bash sets that in the parent and in the
# child at once, and macOS then tells one of them now and then that it may not. So a Ctrl-C at
# the terminal reaches what it runs too, not only dev. What it says on stderr comes at the end
# (dev_cmd_status), and not after a signal, as bash tells there of each command that one has ended
status_start() {
  (DEV_ERROR="" && "$@") < /dev/null 2>> "$STATUS_DIR/said" &
}

# status_stop <exit code> — after Ctrl-C and the like: end what still runs, clean up and leave. What
# was to be cleaned up when the signal came, by a refresh or by dev_end, may have been cut short, so
# all of it is done here, when nothing can cut it short. It waits two seconds at most. All are
# stopped before any is ended, as else one could start another that is not seen. What
# dev_limit has started is in another group, and ended by it, also when a signal to the whole
# group has ended the parents of dev_limit, so that it is not found here
status_stop() {
  local pids="" found tries=0
  trap '' INT TERM HUP TSTP
  exec 2> /dev/null # as in status_start; and dev_end may come for the second time
  found="$(jobs -rp)" # not through a pipe, in which bash 5 knows of no jobs
  found="${found//$'\n'/ }"
  while [ -n "$found" ]; do
    pids="$pids $found"
    kill -STOP $found 2> /dev/null
    found="$(ps -A -o pid=,ppid=,pgid= | awk -v known="$pids" '
      BEGIN { n = split(known, one, " "); for (i = 1; i <= n; i++) ours[one[i]] = 1 }
      { parent[$1] = $2; group[$1] = $3 }
      END { for (pid in parent) if (!(pid in ours) && (parent[pid] in ours) && group[pid] == group[parent[pid]]) print pid }' | xargs)"
  done
  if [ -n "$pids" ]; then
    kill -TERM $pids 2> /dev/null
    kill -CONT $pids 2> /dev/null
    while [ "$tries" -lt 20 ] && kill -0 $pids 2> /dev/null; do
      sleep 0.1
      tries=$((tries + 1))
    done
  fi
  status_release
  trap - EXIT
  dev_end
  exit "$1"
}

# ----
# status_account <folder> <name> — ask an account, - for the default of Claude, in the
# background. STATUS_DIR/accounts has a line for each: folder, name, and the folder it is
# linked to when that is asked already. The names of folders are compared whole
status_account() {
  local dir name same
  while IFS=$'\t' read -r dir name same; do
    [ "$dir" != "$1" ] || return 0
    [ "${1/#-/$HOME/.claude}" -ef "${dir/#-/$HOME/.claude}" ] || continue
    printf '%s\t%s\t%s\n' "$1" "$name" "${same:-$dir}" >> "$STATUS_DIR/accounts"
    return 0
  done < "$STATUS_DIR/accounts"
  printf '%s\t%s\t\n' "$1" "$2" >> "$STATUS_DIR/accounts"
  STATUS_COUNT=$((STATUS_COUNT + 1))
  status_start status_sessions "$STATUS_DIR/a$STATUS_COUNT" "$1" "$2"
}

# status_sessions <out> <folder> <name> — the sessions of an account in <out>.sessions, and
# the same in the cache of dev_bg_list for dev_bg_look. Any failure is noted there too, so that
# the account is not asked again for each of its sessions
status_sessions() {
  local list code file alive error=""
  file="$DEV_BG_CACHE/$(printf '%s' "$2" | cksum | tr ' ' -)" # as dev_bg_list names it
  mktemp() { command mktemp "$STATUS_DIR/tmp-XXXXXX"; } # of dev_bg_list, which may be cut off
  if [ "$2" != - ] && [ ! -d "$2" ]; then
    error="its folder is not there, so its sessions are not known"
  else
    list="$(DEV_LIMIT="${DEV_LIMIT:-3}" dev_bg_list "$2" 2> /dev/null)"
    code=$?
    case "$code" in
      0) ;;
      4) error="this Claude Code has no list of its sessions, or it is switched off" ;;
      *) error="it does not answer, so its sessions are not known" ;;
    esac
  fi
  if [ -z "$error" ]; then
    # A process may have ended without Claude's list knowing it. This one is asked for too:
    # without it in the answer ps tells nothing
    alive="$(ps -o pid= -p "$$$(jq -j '.[] | objects | .pid | numbers | ",\(.)"' <<< "$list")" 2> /dev/null | xargs)"
    jq -c --arg alive "$alive" --arg me "$$" '($alive | split(" ")) as $alive
      | map(objects | "\(.pid)" as $pid | if .pid != null and ($alive | index([$me])) and ($alive | index([$pid]) | not) then .pid = null | .status = null else . end)' \
      <<< "$list" > "$file.new" && mv "$file.new" "$file" &&
      jq -c --arg account "$3" 'def text: if type == "string" then . else null end; def number: if type == "number" then . else null end;
        .[] | {id: (.id | text), sessionId: (.sessionId | text), cwd: (.cwd | text), kind: (.kind | text), name: (.name | text),
          state: (.state | text), status: (.status | text), pid: (.pid | number), startedAt: (.startedAt | number), account: $account}' "$file" > "$1.sessions" ||
      error="its list of sessions cannot be read"
  fi
  [ -z "$error" ] || : > "$file.silent"
  status_source "Claude ($3)" "$error" > "$1.source"
}

# ----
# status_repo <out> <main checkout> — a repository and its worktrees in <out>.repo, and in
# <out>.records the files where dev has noted a session of one: file, worktree, account folder
status_repo() {
  local branch lock path prs worktrees="" list
  DEV_MAIN="$2"
  DEV_COMMON="$(cd "$DEV_MAIN" 2> /dev/null && cd "$(git rev-parse --git-common-dir 2> /dev/null || echo /nowhere)" 2> /dev/null && pwd -P)" &&
    list="$(dev_records 2> /dev/null)" || {
    status_source "the repository $2" "git cannot read it" > "$1.source"
    return
  }
  status_project || status_source "the repository $2" "it is in the folder of several projects of config.sh, so it is shown without one" > "$1.source"
  while IFS=$'\t' read -r branch lock path; do
    [ -n "$path" ] || continue
    [ "$branch" != - ] || branch=""
    prs=""
    case "$branch" in review-*[!0-9]* | review-) ;; review-*) prs="$(dev_review_prs "$path" "$branch" | xargs)" ;; esac
    worktrees="$worktrees$branch"$'\t'"$path"$'\t'"$prs"$'\n'
    ! dev_bg_find "$branch" "$path" || printf '%s\t%s\t%s\n' "$BG_FILE" "$path" "$BG_DIR" >> "$1.records"
  done <<< "$list"
  jq -cn --arg path "$DEV_MAIN" --arg project "$S_NAME" --arg slugs "$({ dev_slugs "$DEV_MAIN" origin; dev_slugs "$DEV_MAIN"; } | awk '!seen[$0]++')" --arg worktrees "$worktrees" '
    def lines: split("\n") | map(select(. != ""));
    {path: $path, project: (if $project == "" then null else $project end), slugs: ($slugs | lines), records: [],
     worktrees: ($worktrees | lines | map(split("\t") | {branch: .[0], path: .[1], prs: (.[2] | split(" ") | map(select(. != "") | tonumber))}))}' > "$1.repo"
}

# status_project — S_NAME, the project of DEV_MAIN. Status 1, with none, when several claim its
# folder: dev_settings ends the shell then
status_project() {
  S_NAME="$(DEV_ERROR="" && dev_settings 2> /dev/null && printf '%s' "$S_NAME")"
}

# status_records <out> — what the noted sessions of a repository do, added to <out>.repo. The
# accounts have been asked before
status_records() {
  local file path dir account line records=""
  while IFS=$'\t' read -r file path dir; do
    dev_bg_read "$file" || continue
    # The answer of the account it is linked to
    line="$(awk -F '\t' -v dir="$dir" '$1 == dir { print $2 "\t" ($3 == "" ? $1 : $3); exit }' "$STATUS_DIR/accounts")"
    account="${line%%$'\t'*}" BG_DIR="${line#*$'\t'}"
    BG_DIR="${BG_DIR:-$dir}"
    dev_bg_look 2> /dev/null || :
    records="$records$path"$'\t'"$BG_JOB"$'\t'"$BG_ID"$'\t'"$BG_STATE"$'\t'"$account"$'\n'
  done < "$1.records"
  jq -c --arg records "$records" '.records = ($records | split("\n") | map(select(. != "") | split("\t") | {path: .[0], id: .[1], conversation: .[2], state: .[3], account: .[4]}))' \
    "$1.repo" > "$1.new" && mv "$1.new" "$1.repo"
}

# ----
# status_files — the files whose names come in, a line each, as <name>:tab:<content in one line>.
# In one process, as there may be hundreds; one that is empty or cannot be read has no content
status_files() {
  LC_ALL=C awk '{ name = $0; all = ""; while ((getline line < name) > 0) all = all line " "; close(name); print name "\t" all }'
}

# status_tasks — the files of the tasks, a line each, in STATUS_DIR/tasks, with "exists":
# whether the worktree is still there with its task, and "questions": of an open task the
# number of those without an answer, which only the file of the task itself tells. A file that
# is being replaced is there before and after. One that is not as /cactus:task writes it is a
# source that failed. Three calls of jq for any number of files
status_tasks() {
  local open path
  : > "$STATUS_DIR/tasks"
  set -- "$STATUS_TASKS"/*.json
  [ -e "$1" ] || return 0
  printf '%s\n' "$@" | status_files | jq -R -c '
    def maybe($kind): . == null or type == $kind;
    def time: . == null or (type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") and (try (fromdateiso8601 | true) catch false));
    # Never by a position: index counts bytes in some versions of jq, and a slice characters
    split("\t") as [$file] | (try (split("\t")[1:] | join("\t") | fromjson) catch null) as $task
    | if ($task | type) == "object" and ($task | .version == 1 and all(.worktree, .repo, .phase; type == "string")
        and all(.branch, .title, .pr, .waiting; maybe("string")) and (.issue | maybe("number")) and (.open | type) == "boolean" and all(.started, .updated; time))
      then $task else {bad: $file} end' > "$STATUS_DIR/files"
  jq -c 'select(.bad) | {name: "the task \(.bad | split("/") | last)", ok: false, error: "its file is damaged or of another version"}' "$STATUS_DIR/files" > "$STATUS_DIR/tasks.source"
  # The worktrees that are there; with the file of the task when it is open
  jq -r 'select(.bad | not) | select(.worktree | test("[\\n\\t]") | not) | "\(.open)\t\(.worktree)"' "$STATUS_DIR/files" | while IFS=$'\t' read -r open path; do
    [ ! -f "$path/.task/task.json" ] || printf '%s\n' "$path/.task/task.json" >> "$STATUS_DIR/$open"
  done
  touch "$STATUS_DIR/true" "$STATUS_DIR/false"
  { status_files < "$STATUS_DIR/true"; cat "$STATUS_DIR/false"; } | jq -R -n -c --slurpfile tasks "$STATUS_DIR/files" '
    ([inputs | split("\t") | {key: .[0], value: (try (.[1:] | join("\t") | fromjson | [.questions[]? | select(.answered == null)] | length) catch null)}] | from_entries) as $own
    | $tasks[] | select(.bad | not) | "\(.worktree)/.task/task.json" as $file | .exists = ($own | has($file)) | .questions = $own[$file]' > "$STATUS_DIR/tasks"
}

# ----
# status_scope — SCOPE and SCOPE_VALUE: the repository of the folder, else the deepest
# project that it is in, else everything
status_scope() {
  SCOPE=all SCOPE_VALUE=""
  [ "$OPT_all" != true ] || return 0
  if SCOPE_VALUE="$(dev_main_of .)" && [ -n "$SCOPE_VALUE" ]; then
    SCOPE=repository SCOPE_VALUE="$(dev_real "$SCOPE_VALUE")"
    return
  fi
  DEV_MAIN="$(pwd -P)"
  status_project || status_source "the folder $DEV_MAIN" "it belongs to several projects of config.sh, so everything is shown" > "$STATUS_DIR/scope.source"
  SCOPE_VALUE="$S_NAME"
  [ -z "$S_NAME" ] || SCOPE=project
}

# status_collect — everything but GitHub, as the input of the rules in STATUS_DIR/input
status_collect() {
  local i=1 dir name out
  status_tasks
  # The accounts first, as they take the longest
  : > "$STATUS_DIR/accounts"
  if command -v claude > /dev/null 2>&1; then
    status_account - default
    while name="$(claude_account "$i" NAME)" && [ -n "$name" ]; do
      dir="$(claude_config_dir "$i")"
      i=$((i + 1))
      [ ! -d "$dir" ] || status_account "$dir" "$name"
    done
  else
    status_source "Claude" "claude is not on the PATH, so no session is known" > "$STATUS_DIR/a.source"
  fi
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue # no repository is known
    STATUS_COUNT=$((STATUS_COUNT + 1))
    status_start status_repo "$STATUS_DIR/$(printf 'r%04d' "$STATUS_COUNT")" "$dir"
  done <<< "$({
    dev_known
    [ "$SCOPE" != repository ] || printf '%s\n' "$SCOPE_VALUE"
    # A repository outside config.sh may have a task
    jq -r 'select(.exists) | .repo' "$STATUS_DIR/tasks" | awk '!seen[$0]++' | while IFS= read -r dir; do [ ! -d "$dir" ] || dev_real "$dir"; done
  } | awk 'NF && !seen[$0]++')"
  wait

  # dev may have started a session under an account that config.sh does not name
  if [ -s "$STATUS_DIR/accounts" ]; then
    while IFS= read -r dir; do
      name="$dir"
      case "$dir" in "$HOME"/*) name="$(printf '~%s' "${dir#"$HOME"}")" ;; esac
      [ -z "$dir" ] || status_account "$dir" "$name"
    done <<< "$(cat "$STATUS_DIR"/r*.records 2> /dev/null | cut -f 3 | sort -u)"
    wait
  fi
  for out in "$STATUS_DIR"/r*.records; do
    [ ! -e "$out" ] || status_start status_records "${out%.records}"
  done
  wait

  jq -n --arg kind "$SCOPE" --arg value "$SCOPE_VALUE" --slurpfile tasks "$STATUS_DIR/tasks" \
    --slurpfile sources <(cat "$STATUS_DIR"/*.source 2> /dev/null) --slurpfile sessions <(cat "$STATUS_DIR"/*.sessions 2> /dev/null) \
    --slurpfile repos <(cat "$STATUS_DIR"/r*.repo 2> /dev/null) '
    {now: (now | floor | todateiso8601), scope: {kind: $kind, project: (if $kind == "project" then $value else null end), path: (if $kind == "repository" then $value else null end)},
     sources: $sources, sessions: $sessions, repos: $repos, tasks: $tasks}' > "$STATUS_DIR/input"
}

# ----
# status_ask — refresh the cache of GitHub when it has to be. STATUS_ERROR is the reason why it
# could not be asked; what it did not answer is in the cache
status_ask() {
  local wanted
  STATUS_ERROR=""
  wanted="$(status_wanted "$(cat "$STATUS_DIR/input")")" || dev_die 1 "The tasks cannot be read"
  status_stale "$wanted" || return 0
  dev_say "Asking GitHub"
  rm -f "$STATUS_DIR/reason"
  status_start status_refresh "$wanted"
  wait "$!" || STATUS_ERROR="$(cat "$STATUS_DIR/reason" 2> /dev/null || echo "it could not be asked")"
}

# status_list <format> <tty> <color> <width> — the list by the rules, in STATUS_DIR/list
status_list() {
  # A copy, as another dev may replace it; one that is damaged or of another version is none
  jq -c --argjson version "$STATUS_CACHE_VERSION" "$STATUS_SOUND"' select(sound($version))' "$STATUS_CACHE" > "$STATUS_DIR/github" 2> /dev/null || : > "$STATUS_DIR/github"
  [ -z "$STATUS_BROKEN" ] && [ -s "$STATUS_DIR/github" ] || echo null > "$STATUS_DIR/github"
  # One without a time holds only the reason why there was no answer yet
  jq --slurpfile github "$STATUS_DIR/github" --arg error "${STATUS_BROKEN:-$STATUS_ERROR}" --arg pause "$STATUS_PAUSE" '
    $github[0] as $gh | .github = (if $gh.at then $gh else null end)
    | .sources += [{name: "GitHub", at: $gh.at} + ((if $error != "" then $error elif $gh == null then "it was never asked"
        elif $gh.missing then "\($gh.error); it is asked again after \($pause) seconds" else $gh.error end) | {ok: (. == null), error: .})]' "$STATUS_DIR/input" |
    jq -r --arg format "$1" --argjson tty "$2" --argjson color "$3" --argjson width "$4" -f "$DEV_ROOT/lib/dev/status.jq" > "$STATUS_DIR/list"
}

# ----
# dev status [--all] [--cached]
dev_cmd_status() {
  local format=text tty=false color=false width=0
  dev_options "all cached" "" "$@"
  [ ${#ARGS[@]} -eq 0 ] || dev_usage "status takes no arguments"
  command -v jq > /dev/null 2>&1 || dev_die 1 "dev status needs jq"
  trap 'status_stop 129' HUP
  trap 'status_stop 130' INT
  trap 'status_stop 143' TERM
  # dev_end removes it with everything in it, so its name is known before it is there
  DEV_BG_CACHE="${TMPDIR:-/tmp}/dev-status-$$-$RANDOM$RANDOM"
  if ! mkdir -m 700 "$DEV_BG_CACHE" 2> /dev/null; then
    DEV_BG_CACHE="" # it may be there, and of somebody else
    dev_die 1 "Cannot write to the temporary folder"
  fi
  DEV_BG_KEEP=true STATUS_DIR="$DEV_BG_CACHE/status" STATUS_COUNT=0 STATUS_ERROR="" STATUS_BROKEN=""
  mkdir "$STATUS_DIR"
  status_scope
  status_collect || dev_die 1 "What was collected cannot be read"
  [ "$OPT_cached" = true ] || status_ask

  [ "$OPT_json" != true ] || format=json
  if [ -t 1 ]; then
    tty=true
    [ -n "${NO_COLOR:-}" ] || [ "${TERM:-dumb}" = dumb ] || color=true
    width="$(stty size < /dev/tty 2> /dev/null | cut -d ' ' -f 2)"
    case "$width" in '' | 0 | *[!0-9]*) width=0 ;; esac
  fi
  [ "$format" = text ] || tty=false
  if ! status_list "$format" "$tty" "$color" "$width" 2> /dev/null; then
    # The cache has its form, but something in it is not what dev has written: ask anew, or go
    # without it
    if [ "$OPT_cached" = true ] || ! rm -f "$STATUS_CACHE" 2> /dev/null; then STATUS_BROKEN="what was read last is damaged"; else status_ask; fi
    status_list "$format" "$tty" "$color" "$width" || dev_die 1 "The list could not be made"
  fi
  [ ! -s "$STATUS_DIR/said" ] || cat "$STATUS_DIR/said" >&2
  cat "$STATUS_DIR/list"
}
