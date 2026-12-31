# shellcheck shell=bash
# Sourced by tools/dev — background sessions of Claude Code, the only place that
# starts, lists, wakes, ends or opens them
#
# What dev knows of a session is in .git/dev/agent-<branch>, a line each: its name, its
# id in Claude's list, the id of its conversation, the account folder (- for Claude's
# default), paused or -, the worktree, the numbers of its issue and PRs, the command it
# was started with, and its title for notifications (tools/claude-bell.sh reads the
# second and the last line). It has no id while a start is under way or was cut off;
# the name, which no other session has, finds it then.
#
# What a session does is never noted: `claude agents --json --all` is asked each time.
# Claude's own files are not read. BG_STATE is one of
#   starting  just started or woken: Claude lists it before its process is there
#   working   its process runs and is busy, or may go on by itself
#   waiting   for an answer or a permission. Claude ends the process of a question after
#             about an hour and at a restart; the question is still there when it is opened
#   done      it has finished what it was asked for
#   paused    by dev pause
#   stopped   by somebody else
#   failed    its last turn ended with an error, such as a limit of the account; its
#             process is idle and does not try again
#   ended     its process has crashed, or a restart of the machine ended it; also one
#             that has shown no process for ten seconds (dev_bg_young)
#   gone      no longer in Claude's list; its conversation may still exist
#   unstarted a start was cut off before Claude got it
#   unknown   Claude did not answer

DEV_BG=false BG_FILE=""

# What a session is told that goes on. One that was ended while it asked has lost its
# question, and must not take this for the answer. Claude deletes old conversations after
# weeks, and then wakes a session of its list with an empty one, without a word about it
BG_WORD="Go on where you stopped. If you were waiting for an answer or a permission from me, ask again: this message does not give it. If there is nothing before this message, our conversation was lost: tell me so, change nothing and wait for me."

# ----
# dev_bg_read <file> — the record, in BG_*
dev_bg_read() {
  BG_FILE="" BG_NAME="" BG_JOB="" BG_ID="" BG_DIR="" BG_PAUSED="" BG_PATH="" BG_NUMBERS="" BG_AGENT="" BG_TITLE=""
  [ -f "$1" ] || return 1
  {
    IFS= read -r BG_NAME; IFS= read -r BG_JOB; IFS= read -r BG_ID; IFS= read -r BG_DIR; IFS= read -r BG_PAUSED
    IFS= read -r BG_PATH; IFS= read -r BG_NUMBERS; IFS= read -r BG_AGENT; IFS= read -r BG_TITLE
  } < "$1"
  [ -n "$BG_TITLE" ] || return 1
  BG_FILE="$1"
}

# dev_bg_find <branch> <worktree> — the record of a worktree. By its path first: in the
# middle of a rebase it has no branch, and the agent may have renamed it
dev_bg_find() {
  local file
  for file in "$DEV_COMMON"/dev/agent-*; do
    dev_bg_read "$file" && [ "$BG_PATH" = "$2" ] && return 0
  done
  # By its branch when it was moved; else the record is that of another worktree
  if [ -n "$1" ] && dev_bg_read "$(dev_state agent "$1")" && [ ! -e "$BG_PATH" ]; then
    BG_PATH="$2"
    return 0
  fi
  BG_FILE="" BG_NAME="" BG_JOB=""
  return 1
}

# dev_bg_branch — the branch of the record, which its title ends with. The name of the file
# has a % for a slash, as for a % of the branch
dev_bg_branch() { printf '%s\n' "${BG_TITLE##*: }"; }

# dev_bg_save — write BG_* to BG_FILE, in one step. A record that is there keeps its time,
# which tells when the session was last seen with a process, or started or woken: only
# dev_bg_look, dev_bg_start and dev_bg_wake renew it
dev_bg_save() {
  local new="${BG_FILE%/*}/new-${BG_FILE##*/}"
  mkdir -p "${BG_FILE%/*}" && printf '%s\n' "$BG_NAME" "$BG_JOB" "$BG_ID" "$BG_DIR" "$BG_PAUSED" "$BG_PATH" \
    "$BG_NUMBERS" "$BG_AGENT" "$BG_TITLE" > "$new" &&
    { [ ! -e "$BG_FILE" ] || touch -r "$BG_FILE" "$new"; } && mv "$new" "$BG_FILE" ||
    dev_die 1 "Cannot write $BG_FILE"
}

# dev_bg_ids — note the ids of a session that has got new ones. Only these two lines: ls
# holds no lock, and another dev may have written the others since. The time of the
# record stays, as it tells when the session was seen alive
dev_bg_ids() {
  local new
  new="$(mktemp "${BG_FILE%/*}/new-XXXXXX")" || return 0
  if JOB="$BG_JOB" ID="$BG_ID" awk 'NR == 2 { $0 = ENVIRON["JOB"] } NR == 3 { $0 = ENVIRON["ID"] } 1' "$BG_FILE" > "$new" 2> /dev/null; then
    touch -r "$BG_FILE" "$new" && mv "$new" "$BG_FILE"
  else
    rm -f "$new"
  fi
}

# ----
# dev_bg_clean — in a subshell: the environment without what belongs to dev, to a tmux
# pane, or to the account of a Claude that has called dev
dev_bg_clean() {
  dev_clean_env
  unset TMUX TMUX_PANE CLAUDE_CONFIG_DIR
}

# ----
# dev_claude <account folder> <seconds> <arguments> — claude itself, never the user's
# wrapper: next to options of a wrapper Claude would copy a session instead of waking
# it. It gets the time also at a terminal, as nobody sees what it waits for
dev_claude() {
  local dir="$1" seconds="$2"
  shift 2
  (
    dev_bg_clean
    [ "$dir" = - ] || export CLAUDE_CONFIG_DIR="$dir"
    DEV_TTY=false
    dev_limit "$seconds" claude "$@" < /dev/null
  )
}

# dev_bg_by_hand <words> — the same as a command line for messages
dev_bg_by_hand() {
  local dir=""
  [ "$BG_DIR" = - ] || dir="CLAUDE_CONFIG_DIR=$(dev_quote "$BG_DIR") "
  printf '%scommand claude %s' "$dir" "$*"
}

# dev_bg_mute — why nothing is known of a session
dev_bg_mute() { if command -v claude > /dev/null 2>&1; then echo "Claude does not answer"; else echo "claude is not on the PATH"; fi; }

# ----
# dev_bg_list <account folder> — its sessions as JSON. Status 4: it has none, as its Claude
# Code knows no background sessions or they are switched off. Any other status, 124 when it
# did not answer in time, means that nothing is known, never that there are none. A folder in
# DEV_BG_CACHE notes that one did not answer, so that nobody waits for it again; with
# DEV_BG_KEEP the answers are kept too
dev_bg_list() {
  local file="" out code err
  if [ -n "${DEV_BG_CACHE:-}" ]; then
    file="$DEV_BG_CACHE/$(printf '%s' "$1" | cksum | tr ' ' -)"
    [ ! -e "$file.silent" ] || return 124
    if [ "${DEV_BG_KEEP:-}" = true ] && [ -e "$file" ]; then cat "$file" && return; fi
  fi
  err="$(mktemp)" || return 1
  out="$(dev_claude "$1" 20 agents --json --all 2> "$err")"
  code=$?
  case "$code" in
    0) [ -n "$out" ] && jq -e 'type == "array"' > /dev/null 2>&1 <<< "$out" || code=1 ;; # jq 1.6 takes no input for a yes
    124) [ -z "$file" ] || : > "$file.silent" ;;
    *) if grep -E 'is disabled by|unknown (option|command)' "$err" > /dev/null; then code=4; else code=1; fi ;;
  esac
  case "$code" in 0 | 4) ;; *) cat "$err" >&2 ;; esac
  rm -f "$err"
  [ "$code" = 0 ] || return "$code"
  [ -z "$file" ] || printf '%s\n' "$out" > "$file"
  printf '%s\n' "$out"
}

# ----
# dev_bg_look — ask Claude what the session of the record does: BG_STATE, BG_RAW (the
# state in Claude's words) and BG_PID, empty without a process. Status 1 when Claude
# did not answer. A conversation that was opened by hand in a terminal is in the list
# without a job, and counts as its process. The ids may be new: /clear gives the session
# another conversation, and one that was removed from the list may be there under another id
dev_bg_look() {
  local list line job id pid status before="$BG_JOB $BG_ID"
  BG_STATE=unknown BG_RAW="" BG_PID=""
  list="$(dev_bg_list "$BG_DIR")" || return 1
  line="$(jq -r --arg job "$BG_JOB" --arg id "$BG_ID" --arg name "$BG_NAME" '
    map(select(if $job == "" then .name == $name else .id == $job or .sessionId == $id end))
    | (map(select(.id == $job)) + map(select(.id != null)) | first) as $own | (map(select(.pid != null)) | first) as $live
    | (if $live != null and $live.id == null then "working" else $own.state // "working" end) as $state
    | if length == 0 then empty else [$own.id, ($own // $live).sessionId, $live.pid, $live.status, $state] end
    | map(tostring) | join(" ")' <<< "$list")" || return 1
  if [ -z "$line" ]; then
    BG_STATE=gone
    [ -n "$BG_JOB" ] || BG_STATE=unstarted
    return 0
  fi
  read -r job id pid status BG_RAW <<< "$line"
  [ "$job" = null ] || BG_JOB="$job"
  [ "$id" = null ] || BG_ID="$id"
  [ "$pid" = null ] || BG_PID="$pid"
  [ "$BG_JOB $BG_ID" = "$before" ] || dev_bg_ids
  [ -z "$BG_PID" ] || touch -c "$BG_FILE" # for dev_bg_stopped_by
  case "$BG_PID:$BG_RAW:$status" in
    :blocked:*) BG_STATE=waiting ;;
    :stopped:*) BG_STATE=stopped ;;
    :done:* | ?*:done:idle | ?*:done:null) BG_STATE=done ;;
    :working:*) if dev_bg_young "$list"; then BG_STATE=starting; else BG_STATE=ended; fi ;;
    :*) BG_STATE=ended ;;
    *:blocked:* | *:waiting) BG_STATE=waiting ;;
    *:failed:idle | *:failed:null) BG_STATE=failed ;;
    *) BG_STATE=working ;;
  esac
  # One that works although it was paused has been woken by hand, and has no process yet
  case "$BG_PAUSED:$BG_PID:$BG_RAW" in
    paused::done | paused::working) ;;
    paused::*) BG_STATE=paused ;;
  esac
}

# dev_bg_young <list> — whether a session that works without a process may still get one: for
# ten seconds after this dev has first seen it so, as Claude takes one or two for that. All
# sessions of the list are noted at once, also for the other subshells of a call with several
# names (DEV_BG_CACHE), so that many that have ended are waited for once. dev worktree ls does
# not look twice (DEV_BG_KEEP): there the ten seconds count from the time of the record, when
# dev has last started or woken the session or seen it alive
BG_YOUNG="{}"
dev_bg_young() {
  local out file="${DEV_BG_CACHE:+$DEV_BG_CACHE/young}"
  if [ "${DEV_BG_KEEP:-}" = true ]; then
    perl -e 'exit(time - (stat $ARGV[0])[9] >= 10)' "$BG_FILE"
    return
  fi
  [ -z "$file" ] || [ ! -e "$file" ] || BG_YOUNG="$(cat "$file")"
  out="$(jq -c --argjson old "$BG_YOUNG" --argjson now "$SECONDS" --arg job "$BG_JOB" '
    reduce (.[] | select(.id != null)) as $one ($old;
      if $one.pid == null and ($one.state // "working") == "working" then .[$one.id] //= $now else del(.[$one.id]) end)
    | ., $now - .[$job] < 10' <<< "$1")"
  BG_YOUNG="${out%$'\n'*}"
  [ -z "$file" ] || printf '%s\n' "$BG_YOUNG" > "$file"
  [ "${out##*$'\n'}" = true ]
}

# dev_bg_starting — whether a start of the session, or the call that wakes it, is still under
# way. A dev that was killed may have left one: the session is not in the list yet, or is
# there as it was before. A start has its name; a call that wakes it (dev_bg_wake) has none,
# but the id of its conversation
dev_bg_starting() {
  local words="$BG_NAME"
  [ -z "$BG_JOB" ] || words="--resume $BG_ID --bg "
  ps -A -ww -o args= | WORDS="$words" awk 'index($0, ENVIRON["WORDS"]) { hit = 1 } END { exit !hit }'
}

# dev_bg_young_all — note the sessions without a process of the other accounts of this call
# now, not when their turn comes: so all of them have the same ten seconds
dev_bg_young_all() {
  local dir list
  [ -n "${DEV_BG_CACHE:-}" ] && [ "${#ARGS[@]}" != 1 ] || return 0
  while IFS= read -r dir; do
    [ -n "$dir" ] && [ "$dir" != "$BG_DIR" ] && list="$(dev_bg_list "$dir" 2> /dev/null)" || continue
    dev_bg_young "$list"
  done <<< "$({ cat "$DEV_BG_CACHE/accounts"; awk 'FNR == 4' "$DEV_COMMON"/dev/agent-*; } 2> /dev/null | sort -u)"
}

# dev_bg_settle [<seconds>] — dev_bg_look, which waits for a start that is still under way: two
# minutes, after which dev_bg_agent has ended it, or the seconds given. It waits a moment also
# when no process of a start is seen, and for the process of a session that Claude has listed
# (dev_bg_young): starting is the answer only when the seconds given were too few. Status 1
# when Claude did not answer, 2 when the time was over and the start or the call that wakes
# the session was not
dev_bg_settle() {
  local tries=0 noted=false starting
  while :; do
    starting=true
    dev_bg_starting || starting=false
    dev_bg_look || return 1
    case "$BG_STATE" in
      starting)
        [ "$tries" -lt "${1:-130}" ] || return 0
        [ "$noted" = true ] || { noted=true && dev_bg_young_all; }
        [ "$tries" != 3 ] || dev_say "Claude lists this session, but shows no process of it yet; waiting ten seconds at most"
        ;;
      *)
        if [ "$starting" = false ] || [ -n "$BG_PID" ]; then
          [ "$BG_STATE" = unstarted ] && [ "$tries" -lt 3 ] || return 0
        fi
        [ "$tries" -lt "${1:-130}" ] || return 2
        [ "$tries" != 3 ] || dev_say "A start of this session was cut off and is still under way; waiting for it"
        ;;
    esac
    tries=$((tries + 1))
    sleep 1
  done
}

# dev_bg_ask — dev_bg_settle for those who cannot go on without the answer
dev_bg_ask() {
  dev_bg_settle
  case $? in
    0) ;;
    2) dev_die 4 "The session of this worktree is still being started" "session: $BG_NAME" "worktree: $BG_PATH" "Nothing was started or stopped" ;;
    *) dev_die 1 "$(dev_bg_mute), so it is not known what the session of this worktree does" "session: $BG_NAME" "worktree: $BG_PATH" \
      "Ask it yourself: $(dev_bg_by_hand agents)" "Nothing was started or stopped" ;;
  esac
}

# dev_bg_own — whether this command runs in the session of the record
dev_bg_own() {
  local here="${CLAUDE_JOB_DIR:-}"
  [ -n "$BG_JOB" ] && [ "${here##*/}" = "$BG_JOB" ]
}

# ----
# dev_bg_plain <n> — whether the account has no variables and no command of its own. The
# background service of Claude gives every session the variables of the shell that first
# started it, so those of an account would be missing
dev_bg_plain() { [ -z "$(claude_account "$1" ENV)$(claude_account "$1" SECRET_ENV)$(claude_account "$1" PRE_CMD)" ]; }

# ----
# dev_bg_agent <folder> <agent command> <arguments> — run it in the user's interactive
# shell, which alone knows a Claude account, with the stand-in of lib/dev/shim/ in front
# of claude. The caller says by DEV_SHIM_* what that does. Always as without a terminal:
# such a shell takes the terminal and may not give it back, and nothing else here could
# use it then. Status 124 when it has not ended after two minutes
dev_bg_agent() {
  local dir="$1" agent="$2" shell
  shift 2
  shell="$(dev_shell here)"
  (
    cd "$dir" || exit 1
    dev_bg_clean
    export DEV_SHIM="$DEV_ROOT/lib/dev/shim"
    DEV_TTY=false
    # PATH after the files of the shell, which may put folders of their own in front
    # shellcheck disable=SC2016  # for that shell
    dev_limit 120 "$shell" -lic 'PATH="$DEV_SHIM:$PATH"; '"$agent"' "$@"' dev-agent "$@" < /dev/null
  )
}

# ----
# dev_bg_others <folder> [<account folder> [<tmux sessions>]] — look for sessions that work or
# wait in the folder and are not that of the record, under the given account and all known
# ones. BG_OTHERS gets those it finds, a line each: id or process, name, the command that
# ends it. BG_SILENT gets the command that asks an account of which this is not known: only
# with both empty there is none. BG_OFF tells that the given account has no background
# sessions at all. One in a terminal of the given tmux sessions, as dev_sessions_in prints
# them, is left out
dev_bg_others() {
  local BG_DIR="${2:--}" i=0 list found code id pid name
  BG_OTHERS="" BG_SILENT="" BG_OFF=false
  while :; do
    found="" list="$(dev_bg_list "$BG_DIR")"
    code=$?
    if [ "$code" = 0 ]; then
      found="$(jq -r --arg dir "$1" --arg name "$BG_NAME" --arg job "$BG_JOB" '.[]
        | select((.cwd == $dir or ((.cwd // "") | startswith($dir + "/"))) and ($name == "" or .name != $name) and (.id // "-") != $job)
        | select(.pid != null or .state == "blocked" or .state == "working")
        | "\(.id // "-") \(.pid // "-") \(.name // "")"' <<< "$list")" || code=1
    fi
    case "$code" in
      0) ;;
      4) [ "$i" != 0 ] || BG_OFF=true ;;
      *) BG_SILENT="$BG_SILENT${BG_SILENT:+$'\n'}$(dev_bg_by_hand agents)" ;;
    esac
    while read -r id pid name; do
      case "$id" in
        '') continue ;;
        -) ! dev_session_has "${3:-}" "$pid" || continue && found="in a terminal, process $pid" ;;
        *) found="$id $name, to end it: $(dev_bg_by_hand "rm $id")" ;;
      esac
      BG_OTHERS="$BG_OTHERS${BG_OTHERS:+$'\n'}$found"
    done <<< "$found"
    while :; do
      if [ "$i" = 0 ]; then
        BG_DIR=-
      else
        [ -n "$(claude_account "$i" NAME)" ] || return 0
        BG_DIR="$(claude_config_dir "$i")"
      fi
      i=$((i + 1))
      # One may be linked to Claude's default folder, which was asked already
      [ "$BG_DIR" = "${2:--}" ] || { [ "$BG_DIR" != - ] && { [ ! -d "$BG_DIR" ] || [ "$BG_DIR" -ef "$HOME/.claude" ]; }; } || break
    done
  done
}

# ----
# dev_bg_ready <agent command> <worktree> — before anything is made: refuse what cannot
# run, and set BG_DIR to the account folder. The agent is asked for its version, and the
# stand-in notes under which folder it would have started claude. An account that cannot
# run in the background is replaced by a function that notes only that, as its own may
# do anything first
dev_bg_ready() {
  local note code i name dir stubs="" refused=""
  case "$1" in
    claude | claude" "* | claude-*) ;;
    *) dev_die 4 "Only Claude Code has background sessions, and this agent is another one: $1" "Start it in tmux: --tmux" "Nothing was started" ;;
  esac
  i="$(dev_shell here)"
  case "${i##*/}" in sh | bash | zsh | dash | ksh) ;; *) dev_die 4 "Background sessions cannot be started through the shell $i" "Start it in tmux: --tmux" "Nothing was started" ;; esac
  for name in jq perl claude; do
    command -v "$name" > /dev/null 2>&1 || dev_die 1 "Background sessions need $name on the PATH" "Nothing was started"
  done
  case "${i##*/}" in
    bash | zsh) # no other shell has functions with a dash in the name
      i=1
      while name="$(claude_account "$i" NAME)" && [ -n "$name" ]; do
        dev_bg_plain "$i" || stubs="${stubs}claude-$name() { echo account $i > \"\$DEV_SHIM_NOTE\"; }; "
        i=$((i + 1))
      done
      ;;
  esac
  note="$(mktemp)" || dev_die 1 "Cannot write to the temporary folder"
  DEV_SHIM_NOTE="$note" dev_bg_agent "$DEV_MAIN" "$stubs$1" --version > /dev/null 2>&1
  code=$?
  BG_DIR="$(cat "$note")"
  rm -f "$note"
  case "$BG_DIR" in
    '')
      [ "$code" != 124 ] || dev_die 1 "The shell or this agent did not answer in time, so its account is not known: $1" "Try it yourself: $1 --version" "Nothing was started"
      dev_die 4 "It cannot be told under which account this agent runs: $1" \
        "It has to call claude by its name, as claude-<account> does" "Start it in tmux: --tmux" "Nothing was started"
      ;;
    'account '*) refused="${BG_DIR#account }" ;;
    *)
      # The agent may set the folder of such an account itself; another may have the same one
      i=1
      while [ -n "$(claude_account "$i" NAME)" ]; do
        dir="$(claude_config_dir "$i")"
        if [ "$dir" = "$BG_DIR" ] || [ "$dir" -ef "$BG_DIR" ]; then
          refused=""
          ! dev_bg_plain "$i" || break
          refused="$i"
        fi
        i=$((i + 1))
      done
      ;;
  esac
  [ -z "$refused" ] ||
    dev_die 4 "The account $(claude_account "$refused" NAME) cannot run in the background: it has ENV, SECRET_ENV or PRE_CMD (CLAUDE_ACCOUNT_${refused}_* in config.sh)" \
      "Claude's background service would not give them to the session, which might then run under another login or model" \
      "Start it in tmux: --tmux" "Nothing was started"
  # Also where no worktree is yet: one may be left of an earlier worktree there
  dev_bg_others "$2" "$BG_DIR"
  [ "$BG_OFF" = false ] || dev_die 4 "This Claude Code has no background sessions, or they are switched off" \
    "account: $BG_DIR" "Look yourself: $(dev_bg_by_hand agents --json)" "Start it in tmux: --tmux" "Nothing was started"
  [ -z "$BG_OTHERS" ] || dev_die 4 "Claude has a session in this worktree already, which dev has not started: $BG_OTHERS" "worktree: $2" \
    "Go on there, or end it first" "Nothing was started"
  [ -z "$BG_SILENT" ] || dev_die 1 "Claude does not answer, so it is not known whether it has a session in this worktree already" "worktree: $2" \
    "Ask it yourself: $BG_SILENT" "Without one, it can start in tmux: --tmux" "Nothing was started"
}

# ----
# dev_bg_up — after a start: 0 when the session runs, 1 when it has ended, 2 when half a
# minute (or DEV_LIMIT) did not tell. Its process shows a second later. Claude starts one
# that fails again, and calls it failed after about ten seconds: a process counts when it
# stays. BG_LOST tells that its conversation is not there; only its screen says so, and
# only until Claude gives up
dev_bg_up() {
  local tries=0 pid="" seen=0 end=$((SECONDS + ${DEV_LIMIT:-30}))
  BG_LOST=false
  while [ "$SECONDS" -lt "$end" ]; do
    if dev_bg_look; then
      case "$BG_PID:$BG_RAW" in
        :failed | :stopped) [ "$tries" -lt 5 ] || return 1 ;; # at first it may be the state from before
        *:blocked | *:done) return 0 ;;
      esac
      if [ -n "$BG_PID" ] && [ "$BG_PID" = "$pid" ]; then seen=$((seen + 1)); else seen=0; fi
      [ "$seen" -lt 2 ] || return 0
      pid="$BG_PID"
      if [ -z "$pid" ] && [ "$tries" -ge 3 ] &&
        dev_claude "$BG_DIR" 20 logs "$BG_JOB" 2> /dev/null | grep 'No conversation found' > /dev/null; then
        BG_LOST=true
        return 1
      fi
    fi
    tries=$((tries + 1))
    sleep 0.5
  done
  return 2
}

# dev_bg_printed <output> — the id of the session that `claude --bg` says it has started
dev_bg_printed() { sed -n 's/^.*backgrounded[^0-9a-f]*\([0-9a-f]\{8,\}\).*/\1/p' <<< "$1" | head -n 1; }

# ----
# dev_bg_start <arguments> — start the agent in the background under BG_DIR; what
# follows its own options is given. The record is written before, so that a call that is
# cut off leaves the name by which the next one finds the session. Sets DEV_AGENT
dev_bg_start() {
  local out code
  dev_bg_save
  out="$(DEV_SHIM_DIR="$BG_DIR" dev_bg_agent "$BG_PATH" "$BG_AGENT" "$@" 2>&1)"
  code=$?
  out="$(printf '%s\n' "$out" | tr -d '\r' | sed -e $'s/\033][^\007]*\007//g' -e '/: no job control in this shell$/d' -e '/: cannot set terminal process group /d')"
  # Without an answer in time Claude may have it all the same: then it is looked for below
  if [ "$code" != 0 ] && [ "$code" != 124 ]; then
    dev_bg_look
    if [ "$BG_STATE" = unstarted ]; then
      rm -f "$BG_FILE"
      case "$out" in
        *[Nn]"ot trusted"*) dev_die 4 "Claude does not trust this folder yet, so it starts nothing there in the background" "account: $BG_DIR" \
          "Start it once in the main repository, say yes, and leave it: cd $(dev_quote "$DEV_MAIN") && $(dev_bg_by_hand)" \
          "Then run this command again. The worktree stays: $BG_PATH" ;;
      esac
      dev_die 1 "The agent could not start in the background: $BG_AGENT" "$out" "The worktree stays: $BG_PATH"
    fi
  fi
  # Noted at once: the first turn may end, with its notification, before the session is seen
  BG_JOB="$(dev_bg_printed "$out")"
  [ -z "$BG_JOB" ] || { dev_bg_save && touch -c "$BG_FILE"; }
  dev_bg_up
  case $? in
    0) DEV_AGENT=started ;;
    1) DEV_AGENT=ended ;;
    *) DEV_AGENT=pending ;;
  esac
  [ -n "$BG_JOB" ] || dev_die 1 "Claude did not list the session it was told to start" "name: $BG_NAME" "$out" \
    "Look yourself: $(dev_bg_by_hand agents)" "The same command again looks for it first"
  dev_bg_save
}

# ----
# dev_bg_stop <what stays as it is> — end the process of the session, and wait until it is
# gone: told to go on before, Claude makes a copy of the session. One that has just been
# woken shows no process yet, so only that one is left out which certainly has none: Claude
# would drop a question that waits without a process
dev_bg_stop() {
  local process="" end=$((SECONDS + 20))
  case "$BG_PID:$BG_RAW" in :blocked | :stopped | :done | :) return 0 ;; esac
  [ -z "$BG_PID" ] || process="$(dev_process "$BG_PID")"
  if dev_claude "$BG_DIR" 30 stop "$BG_JOB" >&2; then
    while [ "$SECONDS" -lt "$end" ]; do
      if dev_bg_look && [ -z "$BG_PID" ] && [ "$BG_RAW" != working ] &&
        { [ -z "$process" ] || [ "$(dev_process "${process%%.*}")" != "$process" ]; }; then return 0; fi
      sleep 0.5
    done
  fi
  dev_die 1 "Claude did not stop the session" "session: $BG_NAME" "By hand: $(dev_bg_by_hand "stop $BG_JOB")" "$1"
}

# ----
# dev_bg_wake <word> — go on with a session that has no process; the status is that of
# dev_bg_up. One of the list is woken without options, as only then Claude takes those it
# was started with, so no wrapper is called; but it goes through the user's shell, whose
# PATH and gateway the session gets again. The options of one that is gone from the list
# went with its entry, so it gets those of the agent. Claude makes a copy of one whose
# process has not ended yet, as right after somebody has stopped it in Claude's list: a
# copy has another id, or another conversation, and is removed
dev_bg_wake() {
  local out code job old="$BG_JOB" id="$BG_ID" gone=false
  set -- "$1" "command claude"
  if [ "$BG_STATE" = gone ]; then gone=true && set -- "$1" "$BG_AGENT" --name "$BG_NAME"; fi
  out="$(DEV_SHIM_DIR="$BG_DIR" dev_bg_agent "$BG_PATH" "$2" --resume "$BG_ID" --bg "${@:3}" "$1" 2>&1)"
  code=$?
  case "$code" in
    0) ;;
    124) dev_say "Claude has not answered in time; looking whether the session goes on" ;;
    *) dev_die 1 "Claude could not go on with the session" "session: $BG_NAME" "$out" ;;
  esac
  job="$(dev_bg_printed "$out")"
  # It goes on from now, though its process is still to come; a copy says nothing of it
  if [ -n "$job" ] && { [ "$gone" = true ] || [ "$job" = "$old" ]; }; then touch -c "$BG_FILE"; fi
  if [ "$gone" = true ]; then
    BG_JOB="$job"
    dev_bg_up
    code=$?
    [ "$code" != 1 ] && [ "$BG_ID" != "$id" ] || return "$code"
    job="$BG_JOB"
  elif [ -z "$job" ] || [ "$job" = "$old" ]; then
    dev_bg_up
    return
  fi
  BG_JOB="$old" BG_ID="$id"
  dev_bg_save
  dev_claude "$BG_DIR" 20 rm "$job" >&2 ||
    dev_die 1 "Claude made a copy of the session instead of going on with it, and did not remove it again" "session: $BG_NAME" "$out" \
      "Remove the copy first: $(dev_bg_by_hand "rm $job")"
  dev_die 1 "Claude made a copy of the session instead of going on with it; the copy was removed" "session: $BG_NAME" "$out" "Run the same command again"
}

# ----
# dev_bg_go_on [<more words>] — make the session of the record one that can be opened,
# after dev_bg_ask: one that runs, waits or is done is left alone, any other is told to go
# on. DEV_AGENT gets running or continued. Status 1 when there is nothing to go on
# with, as the conversation is gone too; then the session is out of the list
dev_bg_go_on() {
  local code was job="$BG_JOB" id="$BG_ID"
  DEV_AGENT=running was="$BG_STATE"
  case "$BG_STATE:$BG_RAW" in
    working:* | waiting:* | done:*) code=0 ;;
    paused:blocked) code=0 BG_STATE=waiting ;; # its question is still there, and no word may answer it
    unstarted:*) return 1 ;;
    *)
      [ -n "$BG_ID" ] || return 1
      DEV_AGENT=continued
      dev_bg_stop "Nothing was started"
      dev_bg_wake "$BG_WORD${1:+ $1}"
      code=$?
      ;;
  esac
  if [ "$code" = 1 ]; then
    # In the list again without a conversation, it would wake with an empty one
    if [ "$was" = gone ]; then
      dev_claude "$BG_DIR" 20 rm "$BG_JOB" >&2
      BG_JOB="$job" BG_ID="$id"
      dev_bg_save
    fi
    [ "$BG_LOST" = false ] || return 1
    dev_die 1 "The session has ended again at once" "session: $BG_NAME" "See: $(dev_bg_by_hand agents)"
  fi
  [ "$code" = 0 ] || DEV_AGENT=pending
  BG_PAUSED=-
  dev_bg_save
}

# ----
# dev_bg_choose <branch> <kind> — after dev_locate: whether the agent of this task or
# review is one in the background, in DEV_BG. A session that is there decides before the
# setting, and goes on: a second one never starts next to it. When nothing is left of it,
# the setting decides as for a new one
dev_bg_choose() {
  local want="$S_SESSION" pane
  [ "$OPT_background" != true ] || want=background
  [ "$OPT_tmux" != true ] || want=tmux
  DEV_BG=false
  if dev_bg_find "$1" "$DEV_WT"; then
    if [ "$DEV_KNOWN" = false ]; then
      dev_bg_leftover
    else
      dev_bg_ask
      if dev_bg_go_on "${T_UNTOLD:+New in this review: $T_UNTOLD}"; then
        DEV_BG=true
        [ "$OPT_tmux" != true ] || dev_say "This $2 has a background session already, so --tmux does nothing"
        return 0
      fi
      [ -z "$BG_ID" ] || dev_say "The conversation of this worktree is gone ($BG_ID), so a new one starts"
      rm -f "$BG_FILE"
      BG_FILE=""
    fi
  fi
  [ "$want" = background ] || return 0
  if [ -n "$DEV_SESSION" ]; then
    pane="$(dev_agent_pane)"
    if [ -n "$pane" ] && [ "$(dev_pane_state "${pane##*:}")" = busy ]; then
      dev_say "The agent of this $2 runs in tmux already, so it stays there"
      return 0
    fi
  fi
  DEV_BG=true DEV_SESSION=""
}

# dev_bg_leftover — the record is of a worktree that went another way than by dev, or
# while Claude did not answer: its session goes from the list, unless something still runs in it
dev_bg_leftover() {
  dev_bg_ask
  [ -z "$BG_PID" ] || dev_die 4 "The background session $BG_NAME is left of a removed worktree and still runs" \
    "End it first: $(dev_bg_by_hand "stop $BG_JOB")" "Nothing was created"
  case "$BG_STATE" in
    gone | unstarted) ;;
    *)
      dev_say "Removing the background session $BG_NAME ($BG_STATE), which is left of a removed worktree"
      dev_claude "$BG_DIR" 20 rm "$BG_JOB" >&2 || dev_die 1 "Claude did not remove it" "By hand: $(dev_bg_by_hand "rm $BG_JOB")" "Nothing was created"
      ;;
  esac
  rm -f "$BG_FILE"
  BG_FILE=""
}

# ----
# dev_bg_prepare <branch> <agent command> <number>... — before the worktree is made: the
# record of a session that starts, and whether it can. One that is there needs nothing
dev_bg_prepare() {
  local branch="$1" agent="$2" name
  shift 2
  if [ -n "$BG_FILE" ]; then
    [ -z "$T_AGENT" ] || case "$BG_AGENT " in
      "$T_AGENT "*) ;;
      *) dev_say "The session there was started with $BG_AGENT and goes on under that account; --agent $T_AGENT does nothing" ;;
    esac
    return 0
  fi
  if dev_bg_read "$(dev_state agent "$branch")"; then
    dev_die 4 "The background session of $branch belongs to another worktree" "$BG_PATH" "Nothing was started"
  fi
  name="$(mktemp -u XXXXXX)" && BG_NAME="$(dev_session_name "$branch")-$name"
  dev_bg_ready "$agent" "$DEV_WT"
  BG_FILE="$(dev_state agent "$branch")" BG_JOB="" BG_ID="" BG_PAUSED=- BG_PATH="$DEV_WT" BG_NUMBERS="$*"
  BG_AGENT="${agent//$'\n'/ }" BG_TITLE="${S_NAME:-${DEV_MAIN##*/}}: $branch"
}

# ----
# dev_bg_open <label> <what> <url> — start the agent with PROMPT, unless its session goes
# on, and say what happened. DEV_BG_NEW tells whether it has just got its prompt
dev_bg_open() {
  local label="$1" what="$2" url="$3" said="$1 opened again"
  DEV_BG_NEW=false
  if [ ! -e "$BG_FILE" ]; then
    DEV_BG_NEW=true
    dev_bg_start --bg --name "$BG_NAME" "$PROMPT"
    said="$label started in the background"
    [ "$DEV_CREATED" = true ] || said="$label opened again, agent started in the background"
  elif [ "$DEV_AGENT" = continued ]; then
    said="$label opened again, its session goes on"
  fi
  dev_say "$said" "$what: $url" "session: $BG_NAME, ${BG_STATE}" "To open it: dev open$DEV_AT $(dev_quote "$(dev_bg_branch)")"
  case "$DEV_AGENT" in
    running) [ -z "$T_UNTOLD" ] || dev_say "The agent there was not told of: $T_UNTOLD" "Tell it when you open it" ;;
    ended) dev_say "The agent has ended already" "See: $(dev_bg_by_hand "logs $BG_JOB")" ;;
    pending) dev_say "The session has not come up within half a minute" "See: $(dev_bg_by_hand agents)" ;;
  esac
}

# ----
# dev_bg_screen — show the session on this terminal; it goes on when it is left. The
# locks go first, as the user may stay long. Never from the worktree: the left arrow turns
# the conversation into Claude's list, which starts in the same folder and there runs what
# the project's settings name, in a review those of the PR. The main checkout is trusted, or
# no session would have started; in the home folder Claude would ask for trust each time
dev_bg_screen() {
  local code
  [ "$DEV_TTY" = true ] && [ -t 1 ] || return 0
  dev_unlock
  (
    cd "$DEV_MAIN" || exit 1
    dev_bg_clean
    [ "$BG_DIR" = - ] || export CLAUDE_CONFIG_DIR="$BG_DIR"
    exec claude attach "$BG_JOB"
  )
  code=$?
  dev_bg_look # notes the conversation, as /clear may have been used there
  return $code
}

# dev_bg_json — the session for a result, null without one
dev_bg_json() {
  [ -n "$BG_FILE" ] || { echo null; return; }
  jq -cn --arg id "$BG_JOB" --arg name "$BG_NAME" --arg state "$BG_STATE" --arg folder "$BG_DIR" '
    def value: if . == "" or . == "-" then null else . end;
    {id: ($id | value), name: $name, state: $state, config_dir: ($folder | value)}'
}

# ----
# dev_bg_target <word> — the worktree that dev open, pause and resume are asked for, in
# REC_* and BG_*: by its branch, or by a number or address, which may be that of an issue,
# of a PR under review or of an own PR; or by its path. Two are never a guess
dev_bg_target() {
  local want list branch lock path hits="" at="" count=0 numbers known
  want="$(dev_path_given "$1")"
  case "$want" in
    /*)
      dev_repo
      dev_record path "$want" || dev_die 3 "The repository has no worktree there" "$want" "repository: $DEV_MAIN"
      dev_bg_target_take "$want"
      return
      ;;
  esac
  dev_number "$want"
  dev_repo "$NUM_REPO"
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  while IFS=$'\t' read -r branch lock path; do
    [ -n "$path" ] || continue
    # In the middle of a rebase only the record knows the branch
    known="" numbers=" "
    if dev_bg_find "${branch#-}" "$path"; then known="$(dev_bg_branch)" numbers=" $BG_NUMBERS "; fi
    [ "$branch" != - ] || branch="${known:--}"
    case "$branch" in
      issue-*) numbers="$numbers${branch#issue-} " ;;
      review-*) numbers="$numbers${branch#review-} $(dev_mark "$path" Prs) $(dev_mark "$path" Issue) " ;;
    esac
    case "$branch:$numbers" in
      "$want":*) hits="$branch" at="$path" count=1 && break ;;
      *:*" ${NUM:-none} "*) ;;
      *) [ "${branch//\//-}" = "$want" ] || [ "$known" = "$want" ] || continue ;;
    esac
    hits="$hits${hits:+, }$branch" at="$path" count=$((count + 1))
  done <<< "$list"
  BG_FILE="" # that of the last one looked at
  if [ "$count" = 0 ] && [ -n "$NUM" ]; then
    # Of an own PR whose task runs in tmux, or was started by its issue, only GitHub knows the branch
    branch="$(dev_gh pr view "$NUM" --json headRefName,isCrossRepository --jq 'select(.isCrossRepository != true) | .headRefName' 2> /dev/null)"
    if [ -n "$branch" ] && dev_record branch "$branch"; then at="$REC_PATH" count=1; fi
  fi
  [ "$count" -le 1 ] || dev_die 3 "$want fits several worktrees: $hits" "Give the branch"
  [ "$count" = 1 ] || dev_die 3 "There is no worktree of $want" "repository: $DEV_MAIN" "See: dev worktree ls$DEV_AT"
  dev_bg_target_take "$at"
}

# dev_bg_target_take <path> — lock its branch and read its record. Without a branch, in
# the middle of a rebase, the record knows the one its session was started for
dev_bg_target_take() {
  local branch
  dev_record path "$1"
  ! dev_bg_find "${REC_BRANCH#-}" "$1" || REC_BRANCH="$(dev_bg_branch)"
  branch="$REC_BRANCH"
  dev_lock "$branch"
  dev_record path "$1" && [ -d "$1" ] || dev_die 4 "The worktree of $branch is missing" "$1"
  ! dev_bg_find "${REC_BRANCH#-}" "$1" || REC_BRANCH="$(dev_bg_branch)"
}

# ----
# dev open <number|address|branch> — show the conversation of a task or review
dev_cmd_open() {
  dev_options "" "" "$@"
  [ ${#ARGS[@]} -eq 1 ] || dev_usage "Give the number, the address or the branch of one task or review"
  dev_bg_target "${ARGS[0]}"
  DEV_WT="$REC_PATH" DEV_SESSION="" BG_STATE=""
  if [ -z "$BG_FILE" ]; then
    DEV_SESSION="$(dev_session_of "$DEV_WT" "$(dev_session_name "$REC_BRANCH")")"
    [ -n "$DEV_SESSION" ] || dev_die 3 "$REC_BRANCH has no session" "worktree: $DEV_WT" "dev task or dev review starts its agent"
  fi
  [ "$DEV_TTY" = true ] && [ -t 1 ] || dev_die 4 "dev open shows a conversation, so it needs a terminal" \
    "In one: dev open$DEV_AT $(dev_quote "$REC_BRANCH")" "To let a paused one go on without opening it: dev resume$DEV_AT $(dev_quote "$REC_BRANCH")"
  DEV_AGENT=running
  if [ -n "$BG_FILE" ]; then
    dev_bg_ask
    dev_bg_go_on || dev_die 3 "The conversation of $REC_BRANCH is gone" "session: $BG_NAME" "dev task or dev review starts a new one"
  fi
  if [ "$OPT_json" = true ]; then
    jq -n --arg repo "$DEV_MAIN" --arg branch "$REC_BRANCH" --arg path "$DEV_WT" --arg session "$DEV_SESSION" --arg agent "$DEV_AGENT" --argjson background "$(dev_bg_json)" '
      {repo: $repo, branch: $branch, path: $path, session: (if $session == "" then null else $session end), agent: $agent, background: $background}'
  else
    printf '%s\n' "$DEV_WT"
  fi
  if [ -n "$BG_FILE" ]; then
    dev_bg_screen
  else
    DEV_WINDOW="$(dev_agent_pane)"
    DEV_WINDOW="${DEV_WINDOW%%:*}"
    DEV_WINDOW="${DEV_WINDOW:-"=$DEV_SESSION:"}"
    dev_go
  fi
}

# ----
# dev_bg_result <status> [<reason>] — the line of one session of dev pause or resume
dev_bg_result() {
  if [ "$OPT_json" = true ]; then
    jq -cn --arg name "$DEV_RM_ARG" --arg status "$1" --arg reason "${2:-}" --arg repo "${DEV_MAIN:-}" --arg branch "${REC_BRANCH:-}" \
      --arg path "${REC_PATH:-}" --argjson background "$(dev_bg_json)" '
      def value: if . == "" then null else . end;
      {name: $name, status: $status, reason: ($reason | value), repo: ($repo | value), branch: ($branch | value), path: ($path | value), background: $background}'
  else
    printf '%s\t%s\t%s\n' "$1" "$DEV_RM_ARG" "${2:-${REC_PATH:-}}"
  fi
}

# ----
# dev_bg_one pause|resume <word> — one session. Runs in a subshell, as it exits
dev_bg_one() {
  DEV_RESULT=dev_bg_result DEV_RM_ARG="$2" REC_BRANCH="" REC_PATH="" BG_FILE="" BG_STATE=""
  dev_bg_target "$2"
  [ -n "$BG_FILE" ] || dev_die 4 "$REC_BRANCH has no background session" "dev $1 is only for those"
  dev_bg_ask
  "dev_bg_$1"
}

# dev_bg_pause — end the process of the session and remember that the user did
dev_bg_pause() {
  ! dev_bg_own || dev_die 4 "This command runs in that session" "session: $BG_NAME" "Pause it from another terminal"
  case "$BG_STATE" in
    paused) dev_bg_result paused "it was paused already" && return 0 ;;
    done) dev_bg_result "done" "it has finished; there is nothing to pause" && return 0 ;;
    unstarted) dev_die 4 "$REC_BRANCH has no session yet: its start was cut off" "The same dev task or dev review again starts it" ;;
  esac
  dev_run_left "$REC_PATH" keep
  dev_bg_stop "It is not paused"
  BG_PAUSED=paused BG_STATE=paused
  dev_bg_save
  dev_bg_result paused
}

# ----
# dev_boot — when the machine was started, in seconds since 1970; nothing when that is not known
dev_boot() {
  if [ -r /proc/stat ]; then
    sed -n 's/^btime \([0-9]*\)$/\1/p' /proc/stat
  else
    sysctl -n kern.boottime 2> /dev/null | sed -n 's/^{ sec = \([0-9]*\),.*/\1/p'
  fi
}

# dev_bg_stopped_by — why the list calls the session stopped: hand, or restart when the
# machine was started after the session was last seen alive, which is the time of its
# record. Claude calls one that a restart has ended stopped when the machine was off for
# two days, so one stopped by hand before looks the same. unknown without the time
dev_bg_stopped_by() {
  local boot
  boot="$(dev_boot)"
  [ -n "$boot" ] || { echo unknown; return; }
  perl -e 'print +(stat $ARGV[0])[9] < $ARGV[1] ? "restart\n" : "hand\n"' "$BG_FILE" "$boot"
}

# dev_bg_resume — tell it to go on; with --all only one that something else than the
# user has ended
dev_bg_resume() {
  if [ "$OPT_all" = true ]; then
    case "$BG_STATE" in
      paused) dev_bg_result paused "it was paused by dev pause: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
      stopped)
        case "$(dev_bg_stopped_by)" in
          restart) ;;
          hand) dev_bg_result stopped "it was stopped in Claude's own list: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
          *) dev_bg_result stopped "it was stopped in Claude's own list, or by a restart of the machine: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
        esac
        ;;
      gone) dev_bg_result gone "it was removed from Claude's own list: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
      unstarted) dev_bg_result unstarted "its start was cut off: run its dev task or dev review again" && return 0 ;;
    esac
  fi
  dev_bg_go_on || dev_die 3 "The conversation of $REC_BRANCH is gone" "session: $BG_NAME" "dev task or dev review starts a new one"
  dev_bg_ask
  case "$DEV_AGENT:$BG_STATE" in
    continued:*) dev_bg_result resumed ;;
    pending:*) dev_bg_result pending "it has not come up within half a minute: $(dev_bg_by_hand agents)" ;;
    *:waiting) dev_bg_result waiting "it waits for you: dev open$DEV_AT $REC_BRANCH" ;;
    *:done) dev_bg_result "done" "it has finished: dev open$DEV_AT $REC_BRANCH" ;;
    *) dev_bg_result running "it runs already" ;;
  esac
}

# ----
# dev_bg_all — the branches with a background session, in this repository and in those
# config.sh leads to, as <main checkout>:tab:<branch>
dev_bg_all() {
  local dir branch lock path
  { dev_main_of . || :; dev_known; } | awk '!seen[$0]++' | while IFS= read -r dir; do
    (
      cd "$dir" && DEV_ERROR="" && dev_repo || exit 0
      dev_records | while IFS=$'\t' read -r branch lock path; do
        [ "$branch" != - ] || branch="$path"
        dev_bg_find "$branch" "$path" || continue
        printf '%s\n' "$BG_DIR" >> "$DEV_BG_CACHE/accounts" # for dev_bg_young_all
        printf '%s\t%s\n' "$DEV_MAIN" "$branch"
      done
    )
  done
}

# dev pause|resume <number|address|branch>... | --all — each on its own: one that is
# refused does not stop the others. The exit code is the gravest
dev_cmd_pause() { dev_bg_each pause "$@"; }
dev_cmd_resume() { dev_bg_each resume "$@"; }
dev_bg_each() {
  local command="$1" out code
  shift
  dev_options all "" "$@"
  DEV_BG_CACHE="$(mktemp -d)"
  if [ "$OPT_all" = true ]; then
    [ ${#ARGS[@]} -eq 0 ] || dev_usage "--all takes no names"
  else
    [ ${#ARGS[@]} -gt 0 ] || dev_usage "Give the number, the address or the branch of a task or review, or --all"
  fi
  if [ "$OPT_json" = true ]; then
    out="$(dev_bg_run "$command")"
    code=$?
    printf '%s\n' "$out" | jq -s .
    return $code
  fi
  dev_bg_run "$command"
}
dev_bg_run() {
  local list="" dir word code worst=0
  if [ "$OPT_all" = true ]; then
    list="$(dev_bg_all)"
    [ -n "$list" ] || dev_say "There are no background sessions"
  else
    for word in "${ARGS[@]}"; do list="$list${list:+$'\n'}."$'\t'"$word"; done
  fi
  [ -n "$list" ] || return 0
  while IFS=$'\t' read -r dir word <&3; do
    (
      if [ "$dir" != . ]; then cd "$dir" && DEV_ELSEWHERE=true || exit 1; fi
      dev_bg_one "$1" "$word"
    )
    code=$?
    case "$code:$worst" in
      0:* | 3:4 | [34]:1) ;;
      *) worst=$code ;;
    esac
  done 3<<< "$list"
  return "$worst"
}

# ----
# dev_bg_rm check|end — the sessions of a worktree that dev worktree rm removes, by RM_BRANCH
# and RM_PATH. "check" refuses, unless forced, when one starts, works or waits, and when that
# is not known. "end" ends its own and takes it out of Claude's list; the conversation stays
# with Claude, and the record goes with the worktree. Those that dev has not started are asked
# for only where background sessions are the setting: nobody else waits for Claude at a
# removal. A machine without claude has none of those. The agent of its own tmux session is no
# such one: that is named and closed
dev_bg_rm() {
  if dev_bg_find "$RM_BRANCH" "$RM_PATH"; then dev_bg_rm_own "$1"; fi
  [ "$1:$S_SESSION" = check:background ] || return 0
  if ! command -v claude > /dev/null 2>&1; then
    dev_say "claude is not on the PATH, so it is taken to have no session in this worktree that dev has not started"
    return 0
  fi
  dev_bg_others "$RM_PATH" - "$RM_SESSIONS"
  if [ "$OPT_force" != true ]; then
    [ -z "$BG_OTHERS" ] ||
      dev_die 4 "Claude has a session in this worktree, which dev has not started: $BG_OTHERS" "$RM_PATH" "Nothing was removed. End it first"
    [ -z "$BG_SILENT" ] || dev_die 4 "Claude does not answer, so it is not known whether it has a session in this worktree" "$RM_PATH" \
      "Ask it yourself: $BG_SILENT" "Nothing was removed"
  fi
  [ -z "$BG_OTHERS" ] || dev_say "A session that dev has not started stays in Claude's list: $BG_OTHERS"
  [ -z "$BG_SILENT" ] || dev_say "Claude does not answer, so it is not known whether another session of it is in this worktree" "Ask it yourself: $BG_SILENT"
}

# dev_bg_rm_own check|end — the session of the record
dev_bg_rm_own() {
  local code=0 coming=false
  ! dev_bg_own || dev_die 4 "This command runs in the background session of the worktree" "$RM_PATH" "Run it from another terminal"
  # A start or a wake that was cut off may still bring it, into a folder that is gone then.
  # Forced, it is not waited for, and the session and its record stay
  if [ "$1" = check ]; then
    dev_bg_settle ${OPT_force:+3} || code=$?
  else
    ! dev_bg_starting || coming=true # before the look, which then knows what came of it
    dev_bg_look || code=1
    case "$coming:$BG_PID:$BG_RAW" in true::working) ;; true::*) [ "$code" != 0 ] || code=2 ;; esac
  fi
  case "$code:$OPT_force:$1" in
    0:*) ;;
    2:true:end)
      dev_say "The background session $BG_NAME is still being started, and will be in Claude's list" "The same command again removes it then"
      return 0
      ;;
    *:true:end) dev_say "$(dev_bg_mute), so the background session $BG_NAME stays in its list" "The same command again removes it, once Claude answers" && return 0 ;;
    *:true:*) return 0 ;;
    2:*) dev_die 4 "Its background session is still being started" "session: $BG_NAME" "$RM_PATH" "Nothing was removed" ;;
    *) dev_die 4 "$(dev_bg_mute), so it is not known whether the background session of this worktree still works" "session: $BG_NAME" "$RM_PATH" "Nothing was removed" ;;
  esac
  if [ "$OPT_force" != true ] && dev_bg_busy; then
    dev_die 4 "Its background session $DEV_WHY" "$RM_PATH" "Nothing was removed"
  fi
  case "$BG_STATE" in gone | unstarted) return 0 ;; esac
  if [ "$1" = check ]; then
    [ "$OPT_dry_run" != true ] || dev_say "Would remove the background session $BG_NAME ($BG_STATE)"
    return 0
  fi
  dev_say "Removing the background session $BG_NAME ($BG_STATE)"
  dev_bg_stop "The worktree stays"
  dev_claude "$BG_DIR" 30 rm "$BG_JOB" >&2 || dev_die 1 "Claude did not remove the background session" "session: $BG_NAME" "The worktree stays"
}

# dev_bg_forget <branch> <worktree> — drop the record with its worktree. It stays when
# the session is in Claude's list or may still come there: the next task or removal of the
# branch finds it by that
dev_bg_forget() {
  dev_bg_find "$1" "$2" && ! dev_bg_starting && dev_bg_look || return 0
  case "$BG_STATE" in gone | unstarted) rm -f "$BG_FILE" ;; esac
}

# dev_bg_busy — whether the session, after a look, forbids a removal; why, in DEV_WHY
dev_bg_busy() {
  local name
  name="$(dev_quote "${RM_BRANCH:-$RM_PATH}")"
  case "$BG_STATE" in
    working) DEV_WHY="works" ;;
    starting) DEV_WHY="is just starting" ;;
    waiting) DEV_WHY="waits for you" ;;
    unknown) DEV_WHY="is not known: $(dev_bg_mute)" && return 0 ;;
    *) return 1 ;;
  esac
  if [ -d "$RM_PATH" ]; then
    DEV_WHY="$DEV_WHY; to look: dev open$DEV_AT $name, to put it aside: dev pause$DEV_AT $name"
  else
    DEV_WHY="$DEV_WHY, and its folder is gone; to end it: $(dev_bg_by_hand "stop $BG_JOB")"
  fi
}
