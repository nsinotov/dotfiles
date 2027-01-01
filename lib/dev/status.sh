# shellcheck shell=bash
# Sourced by tools/dev — dev status: collect what every source knows, side by side, and hand
# it to the rules in lib/dev/status.jq. It changes nothing but its own cache. A source that
# fails is noted, so that the list never looks complete when it is not. Titles are read by
# jq only, never by the shell

STATUS_TASKS="${XDG_STATE_HOME:-$HOME/.local/state}/agent-forge/tasks"

# status_source <name> [<error>] — a line for the sources
status_source() { jq -cn --arg name "$1" --arg error "${2:-}" '{name: $name, ok: ($error == ""), error: (if $error == "" then null else $error end)}'; }

# ----
# status_accounts — the folders of Claude to ask, as <folder>:tab:<name>; - is its default.
# One that is linked to another is asked once
status_accounts() {
  local i=1 name dir seen="$HOME/.claude"
  printf -- '-\tdefault\n'
  while name="$(claude_account "$i" NAME)" && [ -n "$name" ]; do
    dir="$(claude_config_dir "$i")"
    i=$((i + 1))
    [ -d "$dir" ] && [ ! "$dir" -ef "$HOME/.claude" ] || continue
    case "$seen" in *$'\n'"$dir"*) continue ;; esac
    seen="$seen"$'\n'"$dir"
    printf '%s\t%s\n' "$dir" "$name"
  done
}

# status_sessions <out> <folder> <name> — the sessions of an account in <out>.sessions. The
# answer is kept in DEV_BG_CACHE for dev_bg_look
status_sessions() {
  local list code
  list="$(DEV_LIMIT="${DEV_LIMIT:-3}" dev_bg_list "$2" 2> /dev/null)"
  code=$?
  case "$code" in
    0)
      jq -c --arg account "$3" '.[] | {id, sessionId, cwd, kind, name, state, status, pid, startedAt, account: $account}' <<< "$list" > "$1.sessions"
      status_source "Claude ($3)"
      ;;
    4) status_source "Claude ($3)" "this Claude Code has no list of its sessions, or it is switched off" ;;
    *) status_source "Claude ($3)" "it does not answer, so its sessions are not known" ;;
  esac > "$1.source"
}

# ----
# status_repo <out> <main checkout> — a repository, its worktrees, and what dev has noted of
# their sessions
status_repo() {
  local branch lock path prs records="" worktrees="" list account
  DEV_MAIN="$2"
  DEV_COMMON="$(cd "$DEV_MAIN" 2> /dev/null && cd "$(git rev-parse --git-common-dir 2> /dev/null || echo /nowhere)" 2> /dev/null && pwd -P)" &&
    list="$(dev_records 2> /dev/null)" || {
    status_source "the repository $2" "git cannot read it" > "$1.source"
    return
  }
  # dev_settings ends the shell when two projects claim the folder
  S_NAME="$(DEV_ERROR="" && dev_settings 2> /dev/null && printf '%s' "$S_NAME")" ||
    status_source "the repository $2" "it is in the folder of several projects of config.sh, so it is shown without one" > "$1.source"
  while IFS=$'\t' read -r branch lock path; do
    [ -n "$path" ] || continue
    [ "$branch" != - ] || branch=""
    prs=""
    case "$branch" in review-*[!0-9]* | review-) ;; review-*) prs="$(dev_review_prs "$path" "$branch" | xargs)" ;; esac
    worktrees="$worktrees$branch"$'\t'"$path"$'\t'"$prs"$'\n'
    dev_bg_find "$branch" "$path" || continue
    dev_bg_look 2> /dev/null || :
    records="$records$path"$'\t'"$BG_JOB"$'\t'"$BG_ID"$'\t'"$BG_STATE"$'\t'"$(awk -F '\t' -v dir="$BG_DIR" '$1 == dir { print $2; exit }' "$STATUS_DIR/accounts")"$'\n'
  done <<< "$list"
  jq -cn --arg path "$DEV_MAIN" --arg project "$S_NAME" --arg slugs "$({ dev_slugs "$DEV_MAIN" origin; dev_slugs "$DEV_MAIN"; } | awk '!seen[$0]++')" \
    --arg worktrees "$worktrees" --arg records "$records" '
    def lines: split("\n") | map(select(. != ""));
    {path: $path, project: (if $project == "" then null else $project end), slugs: ($slugs | lines),
     worktrees: ($worktrees | lines | map(split("\t") | {branch: .[0], path: .[1], prs: (.[2] | split(" ") | map(select(. != "") | tonumber))})),
     records: ($records | lines | map(split("\t") | {path: .[0], id: .[1], conversation: .[2], state: .[3], account: .[4]}))}' > "$1.repo"
}

# status_tasks — the files of the tasks, a line each, with "exists": whether the worktree
# is still there with its task, and "questions": the number of those without an answer, which
# only the file of the task itself tells. One that is being replaced is there before and after
status_tasks() {
  local file own exists questions
  for file in "$STATUS_TASKS"/*.json; do
    [ -f "$file" ] || continue
    exists=false questions=null
    own="$(jq -r '.worktree // empty' "$file" 2> /dev/null)/.task/task.json"
    if [ -f "$own" ]; then
      exists=true
      questions="$(jq '[.questions[]? | select(.answered == null)] | length' "$own" 2> /dev/null)"
    fi
    [ -s "$file" ] && jq -ce --argjson exists "$exists" --argjson questions "${questions:-null}" 'select(.version == 1 and (.worktree | type) == "string" and (.repo | type) == "string" and (.phase | type) == "string") | .exists = $exists | .questions = $questions' "$file" 2> /dev/null ||
      status_source "the task ${file##*/}" "its file is damaged or of another version" >> "$STATUS_DIR/tasks.source"
  done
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
  dev_settings
  SCOPE_VALUE="$S_NAME"
  [ -z "$S_NAME" ] || SCOPE=project
}

# ----
# dev status [--all] [--cached]
dev_cmd_status() {
  local dir name n=0 wanted input error="" format=text tty=false color=false width=0 github
  dev_options "all cached" "" "$@"
  [ ${#ARGS[@]} -eq 0 ] || dev_usage "status takes no arguments"
  command -v jq > /dev/null 2>&1 || dev_die 1 "dev status needs jq"
  status_scope
  # dev_end removes it
  DEV_BG_CACHE="$(mktemp -d)" || dev_die 1 "Cannot write to the temporary folder"
  DEV_BG_KEEP=true STATUS_DIR="$DEV_BG_CACHE/status"
  mkdir "$STATUS_DIR"

  # The accounts first, as what dev noted of a session is compared with their lists
  if command -v claude > /dev/null 2>&1; then
    status_accounts > "$STATUS_DIR/accounts"
    while IFS=$'\t' read -r dir name; do
      n=$((n + 1))
      status_sessions "$STATUS_DIR/a$n" "$dir" "$name" &
    done < "$STATUS_DIR/accounts"
  else
    : > "$STATUS_DIR/accounts"
    status_source "Claude" "claude is not on the PATH, so no session is known" > "$STATUS_DIR/a.source"
  fi
  status_tasks > "$STATUS_DIR/tasks"
  wait

  while IFS= read -r dir; do
    n=$((n + 1))
    status_repo "$STATUS_DIR/$(printf 'r%04d' "$n")" "$dir" &
  done <<< "$({
    dev_known
    [ "$SCOPE" != repository ] || printf '%s\n' "$SCOPE_VALUE"
    # A repository outside config.sh may have a task
    jq -r 'select(.exists) | .repo' "$STATUS_DIR/tasks" | while IFS= read -r dir; do [ ! -d "$dir" ] || dev_real "$dir"; done
  } | awk 'NF && !seen[$0]++')"
  wait

  input="$(jq -n --arg kind "$SCOPE" --arg value "$SCOPE_VALUE" --slurpfile tasks "$STATUS_DIR/tasks" \
    --slurpfile sources <(cat "$STATUS_DIR"/*.source 2> /dev/null) --slurpfile sessions <(cat "$STATUS_DIR"/*.sessions 2> /dev/null) \
    --slurpfile repos <(cat "$STATUS_DIR"/r*.repo 2> /dev/null) '
    {now: (now | floor | todateiso8601), scope: {kind: $kind, project: (if $kind == "project" then $value else null end), path: (if $kind == "repository" then $value else null end)},
     sources: $sources, sessions: $sessions, repos: $repos, tasks: $tasks}')" || dev_die 1 "What was collected cannot be read"

  wanted="$(status_wanted "$input")" || dev_die 1 "The tasks cannot be read"
  if [ "$OPT_cached" != true ] && status_stale "$wanted"; then
    dev_say "Asking GitHub"
    error="$(status_refresh "$wanted")" || error="${error:-GitHub could not be asked}"
  fi
  # A copy, as another dev may replace it; a damaged one is none
  github="$STATUS_DIR/github"
  jq -c --argjson version "$STATUS_CACHE_VERSION" 'select(.version == $version)' "$STATUS_CACHE" > "$github" 2> /dev/null || : > "$github"
  [ -s "$github" ] || echo null > "$github"

  [ "$OPT_json" != true ] || format=json
  if [ -t 1 ]; then
    tty=true
    [ -n "${NO_COLOR:-}" ] || [ "${TERM:-dumb}" = dumb ] || color=true
    width="$(stty size < /dev/tty 2> /dev/null | cut -d ' ' -f 2)"
    case "$width" in '' | 0 | *[!0-9]*) width=0 ;; esac
  fi
  [ "$format" = text ] || tty=false
  jq --slurpfile github "$github" --arg error "$error" '
    $github[0] as $gh | .github = $gh
    | .sources += [{name: "GitHub", at: $gh.at} + ($error | if . == "" then ($gh.error // (if $gh == null then "it was never asked" else null end)) else . end | {ok: (. == null), error: .})]' <<< "$input" |
    jq -r --arg format "$format" --argjson tty "$tty" --argjson color "$color" --argjson width "$width" -f "$DEV_ROOT/lib/dev/status.jq" ||
    dev_die 1 "The list could not be made"
}
