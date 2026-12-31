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
#   working   its process runs and is busy, or may go on by itself
#   waiting   for an answer or a permission. Claude ends the process of a question after
#             about an hour and at a restart; the question is still there when it is opened
#   done      it has finished what it was asked for
#   paused    by dev pause
#   stopped   by somebody else
#   ended     its process has crashed, or a restart of the machine ended it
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

# dev_bg_save — write BG_* to BG_FILE, in one step
dev_bg_save() {
  local new="${BG_FILE%/*}/new-${BG_FILE##*/}"
  mkdir -p "${BG_FILE%/*}" && printf '%s\n' "$BG_NAME" "$BG_JOB" "$BG_ID" "$BG_DIR" "$BG_PAUSED" "$BG_PATH" \
    "$BG_NUMBERS" "$BG_AGENT" "$BG_TITLE" > "$new" && mv "$new" "$BG_FILE" ||
    dev_die 1 "Cannot write $BG_FILE"
}

# ----
# dev_bg_clean — in a subshell: the environment without what belongs to dev, to a tmux
# pane, or to a Claude that has called dev, which would take the new session for a part
# of its own. The cloud provider chosen for Claude stays
dev_bg_clean() {
  local name
  dev_clean_env
  unset TMUX TMUX_PANE CLAUDE_CONFIG_DIR
  [ -n "${CLAUDECODE:-}" ] || return 0
  for name in $(compgen -e); do
    case "$name" in CLAUDE_CODE_USE_*) ;; CLAUDE* | AI_AGENT) unset "$name" ;; esac
  done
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

# ----
# dev_bg_list <account folder> — its sessions as JSON; status 1 when Claude does not
# answer or has no such list. With DEV_BG_CACHE each folder is asked once
dev_bg_list() {
  local file="" out
  if [ -n "${DEV_BG_CACHE:-}" ]; then
    file="$DEV_BG_CACHE/$(printf '%s' "$1" | cksum | tr ' ' -)"
    [ ! -e "$file" ] || { [ -s "$file" ] && cat "$file"; return; }
    : > "$file"
  fi
  out="$(dev_claude "$1" 20 agents --json --all)" && jq -e 'type == "array"' > /dev/null 2>&1 <<< "$out" || return 1
  [ -z "$file" ] || printf '%s\n' "$out" > "$file"
  printf '%s\n' "$out"
}

# ----
# dev_bg_look — ask Claude what the session of the record does: BG_STATE, BG_RAW (the
# state in Claude's words) and BG_PID, empty without a process. Status 1 when Claude
# did not answer. A conversation that was opened by hand in a terminal is in the list
# without a job, and counts as its process
dev_bg_look() {
  local list line job id pid status
  BG_STATE=unknown BG_RAW="" BG_PID=""
  list="$(dev_bg_list "$BG_DIR")" || return 1
  line="$(jq -r --arg job "$BG_JOB" --arg id "$BG_ID" --arg name "$BG_NAME" '
    map(select(if $job == "" then .name == $name else .id == $job or .sessionId == $id end))
    | (map(select(.id != null)) | first) as $own | (map(select(.pid != null)) | first) as $live
    | if length == 0 then empty else [$own.id, ($own // $live).sessionId, $live.pid, $live.status, ($own.state // "working")] end
    | map(tostring) | join(" ")' <<< "$list")" || return 1
  if [ -z "$line" ]; then
    BG_STATE=gone
    [ -n "$BG_JOB" ] || BG_STATE=unstarted
    return 0
  fi
  read -r job id pid status BG_RAW <<< "$line"
  [ -n "$BG_JOB" ] || [ "$job" = null ] || BG_JOB="$job"
  [ "$id" = null ] || BG_ID="$id" # /clear gives the session another conversation
  [ "$pid" = null ] || BG_PID="$pid"
  case "$BG_PID:$BG_RAW:$status" in
    :blocked:*) BG_STATE=waiting ;;
    :stopped:*) BG_STATE=stopped ;;
    :done:* | ?*:done:idle | ?*:done:null) BG_STATE=done ;;
    :*) BG_STATE=ended ;;
    *:blocked:* | *:waiting) BG_STATE=waiting ;;
    *) BG_STATE=working ;;
  esac
  [ "$BG_PAUSED" != paused ] || [ -n "$BG_PID" ] || [ "$BG_STATE" = done ] || BG_STATE=paused
}

# dev_bg_ask — dev_bg_look for those who cannot go on without the answer
dev_bg_ask() {
  dev_bg_look || dev_die 1 "Claude does not say what the session of this worktree does" "session: $BG_NAME" "worktree: $BG_PATH" \
    "Ask it yourself: $(dev_bg_by_hand agents)" "Nothing was started or stopped"
}

# dev_bg_own — whether this command runs in the session of the record
dev_bg_own() {
  local here="${CLAUDE_JOB_DIR:-}"
  [ -n "$BG_JOB" ] && [ "${here##*/}" = "$BG_JOB" ]
}

# ----
# dev_bg_refuse <agent command> — refuse an agent that cannot run in the background, as
# far as its words tell; BG_NAMED says whether they name the account. The background service of Claude gives every session the
# variables of the shell that first started it, so those of an account would be missing
dev_bg_refuse() {
  local words word i name
  BG_NAMED=false
  case "$1" in
    claude | claude" "* | claude-*) ;;
    *) dev_die 4 "Only Claude Code has background sessions, and this agent is another one: $1" "Start it in tmux: --tmux" "Nothing was started" ;;
  esac
  read -ra words <<< "$1"
  for word in "${words[@]}"; do
    # install.sh makes the function claude for the default account
    if [ "$word" = claude ] && module_enabled claude; then word="claude-${CLAUDE_DEFAULT_ACCOUNT:-${CLAUDE_ACCOUNT_1_NAME:-}}"; fi
    i=1
    while name="$(claude_account "$i" NAME)" && [ -n "$name" ]; do
      if [ "$word" = "claude-$name" ]; then
        dev_bg_account "$i"
        BG_NAMED=true
      fi
      i=$((i + 1))
    done
  done
}

# dev_bg_account <n> — refuse the account when it has variables or a command of its own
dev_bg_account() {
  [ -n "$(claude_account "$1" ENV)$(claude_account "$1" SECRET_ENV)$(claude_account "$1" PRE_CMD)" ] || return 0
  dev_die 4 "The account $(claude_account "$1" NAME) cannot run in the background: it has ENV, SECRET_ENV or PRE_CMD (CLAUDE_ACCOUNT_$1_* in config.sh)" \
    "Claude's background service would not give them to the session, which might then run under another login or model" \
    "Start it in tmux: --tmux" "Nothing was started"
}

# ----
# dev_bg_agent <folder> <agent command> <arguments> — run it in the user's interactive
# shell, which alone knows a Claude account, with the stand-in of lib/dev/shim/ in front
# of claude. The caller says by DEV_SHIM_* what that does
dev_bg_agent() {
  local dir="$1" agent="$2" shell
  shift 2
  shell="$(dev_shell here)"
  (
    cd "$dir" || exit 1
    dev_bg_clean
    export DEV_SHIM="$DEV_ROOT/lib/dev/shim"
    # PATH after the files of the shell, which may put folders of their own in front
    # shellcheck disable=SC2016  # for that shell
    exec "$shell" -lic 'PATH="$DEV_SHIM:$PATH"; '"$agent"' "$@"' dev-agent "$@" < /dev/null
  )
}

# ----
# dev_bg_ready <agent command> [<worktree>] — before anything is made: refuse what
# cannot run, and set BG_DIR to the account folder. The agent is asked for its version,
# and the stand-in notes under which folder it would have started claude
dev_bg_ready() {
  local note i dir list others
  dev_bg_refuse "$1"
  i="$(dev_shell here)"
  case "${i##*/}" in sh | bash | zsh | dash | ksh) ;; *) dev_die 4 "Background sessions cannot be started through the shell $i" "Start it in tmux: --tmux" "Nothing was started" ;; esac
  for i in jq claude; do
    command -v "$i" > /dev/null 2>&1 || dev_die 1 "Background sessions need $i on the PATH" "Nothing was started"
  done
  note="$(mktemp)" || dev_die 1 "Cannot write to the temporary folder"
  DEV_SHIM_NOTE="$note" dev_bg_agent "$DEV_MAIN" "$1" --version > /dev/null 2>&1
  BG_DIR="$(cat "$note")"
  rm -f "$note"
  [ -n "$BG_DIR" ] || dev_die 4 "It cannot be told under which account this agent runs: $1" \
    "It has to call claude by its name, as claude-<account> does" "Start it in tmux: --tmux" "Nothing was started"
  # A wrapper chooses the account itself, so its words did not tell
  i=1
  while [ "$BG_NAMED" = false ] && [ -n "$(claude_account "$i" NAME)" ]; do
    dir="$(claude_config_dir "$i")"
    ! [ "$dir" = "$BG_DIR" ] && ! [ "$dir" -ef "$BG_DIR" ] || dev_bg_account "$i"
    i=$((i + 1))
  done
  list="$(dev_bg_list "$BG_DIR")" || dev_die 4 "This Claude Code has no background sessions, or they are switched off" \
    "account: $BG_DIR" "Look yourself: $(dev_bg_by_hand agents --json)" "Start it in tmux: --tmux" "Nothing was started"
  [ -n "${2:-}" ] || return 0
  others="$(jq -r --arg dir "$2" --arg name "$BG_NAME" --arg job "$BG_JOB" '.[]
    | select((.cwd == $dir or ((.cwd // "") | startswith($dir + "/"))) and (.name // "") != $name and (.id // "-") != $job)
    | select(.pid != null or .state == "blocked" or .state == "working")
    | "\(.id // "in a terminal, process \(.pid)") \(.name // "")"' <<< "$list")"
  [ -z "$others" ] || dev_die 4 "Claude has a session in this worktree already, which dev has not started: ${others//$'\n'/, }" "worktree: $2" \
    "Go on there, or end it first: $(dev_bg_by_hand agents)" "Nothing was started"
}

# ----
# dev_bg_up — after a start: 0 when the session runs, 1 when it has ended, 2 when half a
# minute did not tell. Its process shows a second later. Claude starts one that fails
# again, and calls it failed after about ten seconds: a process counts when it stays.
# BG_LOST tells that its conversation is not there; only its screen says so, and only
# until Claude gives up
dev_bg_up() {
  local tries pid="" seen=0
  BG_LOST=false
  for ((tries = 0; tries < 60; tries++)); do
    if dev_bg_look; then
      case "$BG_RAW" in
        failed | stopped) [ "$tries" -lt 5 ] || return 1 ;; # at first it may be the state from before
        blocked | done) return 0 ;;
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
  out="$(printf '%s\n' "$out" | tr -d '\r' | sed $'s/\033][^\007]*\007//g')"
  if [ "$code" != 0 ]; then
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
  [ -z "$BG_JOB" ] || dev_bg_save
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
# dev_bg_wait — wait until the process that the last look saw has ended; status 1 after
# 20 seconds. Told to go on while it still ends, Claude makes a copy of the session
dev_bg_wait() {
  local tries process=""
  [ -z "$BG_PID" ] || process="$(dev_process "$BG_PID")"
  for ((tries = 0; tries < 40; tries++)); do
    if dev_bg_look && [ -z "$BG_PID" ] && { [ -z "$process" ] || [ "$(dev_process "${process%%.*}")" != "$process" ]; }; then return 0; fi
    sleep 0.5
  done
  return 1
}

# ----
# dev_bg_wake <word> — go on with a session that is in the list without a process. Only
# without options does Claude wake it with those it was started with, so no wrapper is
# called; but it goes through the user's shell, whose PATH and gateway the session gets
# again. A copy, which Claude would make of one that runs, is known by its id and removed
dev_bg_wake() {
  local out job
  dev_bg_wait || dev_die 1 "The session of this worktree still runs or ends, so it was not started again" "session: $BG_NAME"
  out="$(DEV_SHIM_DIR="$BG_DIR" dev_bg_agent "$BG_PATH" "command claude" --resume "$BG_ID" --bg "$1" 2>&1)" ||
    dev_die 1 "Claude could not go on with the session" "session: $BG_NAME" "$out"
  job="$(dev_bg_printed "$out")"
  if [ -n "$job" ] && [ "$job" != "$BG_JOB" ]; then
    dev_claude "$BG_DIR" 20 rm "$job" >&2
    dev_die 1 "Claude made a copy of the session instead of going on with it; the copy was removed" "session: $BG_NAME" "$out" "Run the same command again"
  fi
  dev_bg_up
}

# ----
# dev_bg_go_on [<more words>] — make the session of the record one that can be opened,
# after dev_bg_ask: one that runs, waits or is done is left alone, any other is told to go
# on. DEV_AGENT gets running or continued. Status 1 when there is nothing to go on
# with, as the conversation is gone too; then the session is out of the list
dev_bg_go_on() {
  local word="$BG_WORD${1:+ $1}" tries code out was
  # Claude may be starting it at this moment
  for tries in 1 2 3; do
    [ "$BG_RAW" = working ] && [ -z "$BG_PID" ] || break
    sleep 1
    dev_bg_ask
  done
  DEV_AGENT=running was="$BG_STATE"
  case "$BG_STATE:$BG_RAW" in
    working:* | waiting:* | done:*) code=0 ;;
    paused:blocked) code=0 ;; # its question is still there, and no word may answer it
    paused:* | stopped:* | ended:*)
      DEV_AGENT=continued
      dev_bg_wake "$word"
      code=$?
      ;;
    gone:*)
      [ -n "$BG_ID" ] || return 1
      # Its options went with the entry in the list, so it needs those of the agent again
      DEV_AGENT=continued
      out="$(DEV_SHIM_DIR="$BG_DIR" dev_bg_agent "$BG_PATH" "$BG_AGENT" --resume "$BG_ID" --bg --name "$BG_NAME" "$word" 2>&1)" ||
        dev_die 1 "Claude could not go on with the session" "session: $BG_NAME" "$out"
      dev_bg_up
      code=$?
      ;;
    *) return 1 ;; # unstarted
  esac
  if [ "$code" = 1 ]; then
    # In the list again without a conversation, it would wake with an empty one
    [ "$was" != gone ] || dev_claude "$BG_DIR" 20 rm "$BG_JOB" >&2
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
# setting: a second one never starts next to it
dev_bg_choose() {
  local want="$S_SESSION" pane
  [ "$OPT_background" != true ] || want=background
  [ "$OPT_tmux" != true ] || want=tmux
  DEV_BG=false
  if dev_bg_find "$1" "$DEV_WT"; then
    if [ "$DEV_KNOWN" = true ]; then
      DEV_BG=true
      [ "$OPT_tmux" != true ] || dev_say "This $2 has a background session already, so --tmux does nothing"
      return 0
    fi
    dev_bg_leftover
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

# dev_bg_leftover — the record is of a worktree that went another way than by dev: its
# session goes from the list, unless something still runs in it
dev_bg_leftover() {
  dev_bg_ask
  [ -z "$BG_PID" ] || dev_die 4 "The background session $BG_NAME is left of a removed worktree and still runs" \
    "End it first: $(dev_bg_by_hand "stop $BG_JOB")" "Nothing was created"
  [ "$BG_STATE" = gone ] || [ "$BG_STATE" = unstarted ] || dev_claude "$BG_DIR" 20 rm "$BG_JOB" >&2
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
  if [ "$DEV_KNOWN" = true ]; then dev_bg_ready "$agent" "$DEV_WT"; else dev_bg_ready "$agent"; fi
  BG_FILE="$(dev_state agent "$branch")" BG_JOB="" BG_ID="" BG_PAUSED=- BG_PATH="$DEV_WT" BG_NUMBERS="$*"
  BG_AGENT="${agent//$'\n'/ }" BG_TITLE="${S_NAME:-${DEV_MAIN##*/}}: $branch"
}

# ----
# dev_bg_open <label> <what> <url> — start the agent with PROMPT, or go on with its
# session, and say what happened. DEV_BG_NEW tells whether it has just got its prompt
dev_bg_open() {
  local label="$1" what="$2" url="$3" said="$1 opened again" old=""
  DEV_BG_NEW=false
  if [ -e "$BG_FILE" ]; then
    dev_bg_ask
    if ! dev_bg_go_on "${T_UNTOLD:+New in this review: $T_UNTOLD}"; then
      old="$BG_ID" DEV_BG_NEW=true
      [ -z "$old" ] || dev_say "The conversation of this worktree is gone ($old), so a new one starts"
      dev_bg_ready "$BG_AGENT" "$DEV_WT"
      BG_JOB="" BG_ID="" BG_PAUSED=-
    fi
  else
    DEV_BG_NEW=true
  fi
  if [ "$DEV_BG_NEW" = true ]; then
    dev_bg_start --bg --name "$BG_NAME" "$PROMPT"
    said="$label started in the background"
    [ "$DEV_CREATED" = true ] || said="$label opened again, agent started in the background"
  elif [ "$DEV_AGENT" = continued ]; then
    said="$label opened again, its session goes on"
  fi
  dev_say "$said" "$what: $url" "session: $BG_NAME, ${BG_STATE}" "To open it: dev open$DEV_AT $(dev_quote "${BG_FILE##*/agent-}")"
  case "$DEV_AGENT" in
    running) [ -z "$T_UNTOLD" ] || dev_say "The agent there was not told of: $T_UNTOLD" "Tell it when you open it" ;;
    ended) dev_say "The agent has ended already" "See: $(dev_bg_by_hand "logs $BG_JOB")" ;;
    pending) dev_say "The session has not come up within half a minute" "See: $(dev_bg_by_hand agents)" ;;
  esac
}

# ----
# dev_bg_screen — show the session on this terminal; it goes on when it is left. The
# locks go first, as the user may stay long
dev_bg_screen() {
  [ "$DEV_TTY" = true ] && [ -t 1 ] || return 0
  dev_unlock
  (
    cd "$BG_PATH" || exit 1
    dev_bg_clean
    [ "$BG_DIR" = - ] || export CLAUDE_CONFIG_DIR="$BG_DIR"
    exec claude attach "$BG_JOB"
  )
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
  local want="$1" list branch lock path hits="" count=0 numbers
  case "$want" in
    /*)
      dev_repo
      want="$(dev_real "$want")"
      dev_record path "$want" || dev_die 3 "The repository has no worktree there" "$want" "repository: $DEV_MAIN"
      dev_bg_target_take path "$want"
      return
      ;;
  esac
  dev_number "$want"
  dev_repo "$NUM_REPO"
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  while IFS=$'\t' read -r branch lock path; do
    [ -n "$path" ] && [ "$branch" != - ] || continue
    numbers=" "
    if [ -n "$NUM" ]; then
      ! dev_bg_find "$branch" "$path" || numbers=" $BG_NUMBERS "
      case "$branch" in
        issue-*) numbers="$numbers${branch#issue-} " ;;
        review-*) numbers="$numbers${branch#review-} $(dev_mark "$path" Prs) $(dev_mark "$path" Issue) " ;;
      esac
    fi
    case "$branch:$numbers" in
      "$want":*) hits="$branch" count=1 && break ;;
      *:*" ${NUM:-none} "*) hits="$hits${hits:+, }$branch" count=$((count + 1)) ;;
      *) [ "${branch//\//-}" != "$want" ] || { hits="$hits${hits:+, }$branch" count=$((count + 1)); } ;;
    esac
  done <<< "$list"
  [ "$count" -le 1 ] || dev_die 3 "$want fits several worktrees: $hits" "Give the branch"
  [ "$count" = 1 ] || dev_die 3 "There is no worktree of $want" "repository: $DEV_MAIN" "See: dev worktree ls$DEV_AT"
  dev_bg_target_take branch "$hits"
}

# dev_bg_target_take branch|path <value> — lock it and read its record. Without a branch,
# in the middle of a rebase, the record knows the one its session was started for
dev_bg_target_take() {
  dev_record "$1" "$2"
  if dev_bg_find "${REC_BRANCH#-}" "$REC_PATH"; then REC_BRANCH="${BG_FILE##*/agent-}"; fi
  REC_BRANCH="${REC_BRANCH//%//}"
  dev_lock "$REC_BRANCH"
  dev_record path "$REC_PATH" && [ -d "$REC_PATH" ] || dev_die 4 "The worktree of $2 is missing" "$REC_PATH"
  if dev_bg_find "${REC_BRANCH#-}" "$REC_PATH"; then REC_BRANCH="${BG_FILE##*/agent-}"; fi
  REC_BRANCH="${REC_BRANCH//%//}"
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

# dev_bg_pause — end the process of the session and remember that the user did. A question
# without a process is only marked: Claude would drop it
dev_bg_pause() {
  ! dev_bg_own || dev_die 4 "This command runs in that session" "session: $BG_NAME" "Pause it from another terminal"
  case "$BG_STATE" in
    paused) dev_bg_result paused "it was paused already" && return 0 ;;
    done) dev_bg_result "done" "it has finished; there is nothing to pause" && return 0 ;;
    unstarted) dev_die 4 "$REC_BRANCH has no session yet: its start was cut off" "The same dev task or dev review again starts it" ;;
  esac
  dev_run_left "$REC_PATH" keep
  if [ -n "$BG_PID" ]; then
    dev_claude "$BG_DIR" 30 stop "$BG_JOB" >&2 && dev_bg_wait ||
      dev_die 1 "Claude did not stop the session" "session: $BG_NAME" "By hand: $(dev_bg_by_hand "stop $BG_JOB")"
  fi
  BG_PAUSED=paused BG_STATE=paused
  dev_bg_save
  dev_bg_result paused
}

# dev_bg_resume — tell it to go on; with --all only one that something else than the
# user has ended
dev_bg_resume() {
  if [ "$OPT_all" = true ]; then
    case "$BG_STATE" in
      paused) dev_bg_result paused "it was paused by dev pause: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
      stopped) dev_bg_result stopped "it was stopped in Claude's own list: dev resume$DEV_AT $REC_BRANCH" && return 0 ;;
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
        ! dev_bg_find "$branch" "$path" || printf '%s\t%s\n' "$DEV_MAIN" "$branch"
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
# dev_bg_rm check|end — the session of a worktree that dev worktree rm removes, by
# RM_BRANCH and RM_PATH. "check" refuses one that works or waits, and one of which that
# cannot be found out, unless forced. "end" ends its process and takes it out of
# Claude's list. The conversation stays with Claude; the record goes with the worktree
dev_bg_rm() {
  dev_bg_find "$RM_BRANCH" "$RM_PATH" || return 0
  ! dev_bg_own || dev_die 4 "This command runs in the background session of the worktree" "$RM_PATH" "Run it from another terminal"
  if ! dev_bg_look; then
    [ "$OPT_force" = true ] || dev_die 4 "Claude does not say whether the background session of this worktree still works" "session: $BG_NAME" "$RM_PATH" "Nothing was removed"
    dev_say "Claude does not answer, so the background session $BG_NAME stays in its list" "To remove it later: $(dev_bg_by_hand "rm $BG_JOB")"
    return 0
  fi
  if [ "$OPT_force" != true ] && dev_bg_busy; then
    dev_die 4 "Its background session $DEV_WHY" "$RM_PATH" "Nothing was removed"
  fi
  case "$BG_STATE" in gone | unstarted) return 0 ;; esac
  if [ "$1" = check ]; then
    [ "$OPT_dry_run" != true ] || dev_say "Would remove the background session $BG_NAME ($BG_STATE)"
    return 0
  fi
  dev_say "Removing the background session $BG_NAME ($BG_STATE)"
  if [ -n "$BG_PID" ]; then
    dev_claude "$BG_DIR" 30 stop "$BG_JOB" >&2 && dev_bg_wait || dev_die 1 "Claude did not stop the background session" "session: $BG_NAME" "The worktree stays"
  fi
  dev_claude "$BG_DIR" 30 rm "$BG_JOB" >&2 || dev_die 1 "Claude did not remove the background session" "session: $BG_NAME" "The worktree stays"
}

# dev_bg_busy — whether the session, after a look, forbids a removal; why, in DEV_WHY
dev_bg_busy() {
  case "$BG_STATE" in
    working) DEV_WHY="works" ;;
    waiting) DEV_WHY="waits for you" ;;
    unknown) DEV_WHY="is not known: Claude does not answer" ;;
    *) return 1 ;;
  esac
  [ "$BG_STATE" = unknown ] || DEV_WHY="$DEV_WHY; to look: dev open$DEV_AT $(dev_quote "${RM_BRANCH:-$BG_NAME}"), to put it aside: dev pause$DEV_AT $(dev_quote "${RM_BRANCH:-$BG_NAME}")"
}
