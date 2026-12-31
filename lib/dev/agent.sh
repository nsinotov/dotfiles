# shellcheck shell=bash
# Sourced by tools/dev — start the agent of a task or review with its prompt

# ----
# dev_shell pane|here — the shell a command of the agent runs in: that of tmux
# windows, or that of the user. launchd and cron may set SHELL to another one
dev_shell() {
  local shell="${SHELL:-}"
  if [ "$1" = pane ] && dev_tmux_on || [ -z "$shell" ]; then
    shell="$(dev_tmux_clean start-server \; show-options -gv default-shell 2> /dev/null)"
    shell="${shell:-${SHELL:-/bin/sh}}"
  fi
  printf '%s\n' "$shell"
}

# ----
# dev_agent_set pane|here|background — set DEV_AGENT_CMD to the agent: that of --agent, else of
# the settings. One given by hand becomes part of a command line, so only a plain
# name passes, and it must exist there: a Claude account is a function of the
# interactive shell, which no other shell knows
dev_agent_set() {
  local shell start=-ic
  DEV_AGENT_CMD="$S_AGENT"
  [ -n "$T_AGENT" ] || return 0
  case "$T_AGENT" in
    -* | *[!A-Za-z0-9_-]*) dev_usage "Not the name of an agent: $T_AGENT" "It has only letters, digits, _ and -" ;;
  esac
  DEV_AGENT_CMD="$T_AGENT"
  shell="$(dev_shell "$1")"
  case "${shell##*/}" in sh | bash | zsh | dash | ksh) ;; *) return 0 ;; esac # others have other words for it
  [ "$1" = here ] || start=-lic # tmux starts login shells, and bash reads other files then
  "$shell" "$start" 'command -v "$1"' _ "$T_AGENT" < /dev/null > /dev/null 2>&1 ||
    dev_die 3 "No command $T_AGENT in $shell" "Claude accounts: CLAUDE_ACCOUNT_<N>_NAME in config.sh" "Nothing was created"
}

# ----
# dev_put <placeholder> <value> — replace each placeholder in PROMPT by the value,
# literally: ${x//p/v} would turn & in the value into p on bash 5.2
dev_put() {
  local rest="$PROMPT" out=""
  while :; do
    case "$rest" in *"$1"*) ;; *) break ;; esac
    out="$out${rest%%"$1"*}$2"
    rest="${rest#*"$1"}"
  done
  PROMPT="$out$rest"
}

# dev_add <template> <label> <value> — add a value the template has no place for to
# PROMPT: after a slash command as one more argument, else on a line "<label>: <value>"
dev_add() {
  [ -n "$3" ] || return 0
  case "$1" in
    /*) PROMPT="$PROMPT $3" ;;
    *) PROMPT="$PROMPT"$'\n'"$2: $3" ;;
  esac
}

# ----
# dev_prompt task|review|words <url or words> — set PROMPT. In the template {url}
# stands for the issue or PR, the PRs to review and then their issue, or the task
# in words, and {lang} for the language. A CLAUDE_TASK_PROMPT that is a slash
# command serves all three (an orchestrator tells them apart); any other replaces
# only the task's, so that the other two keep the defaults that tell the agent to
# run nothing and to change no file
dev_prompt() {
  local lang='Talk to me in the language whose code is "{lang}", in English when it is empty.' template dev=dev
  # Before install.sh has made its link, dev is known only by its path
  command -v dev > /dev/null 2>&1 || dev="$(dev_quote "$DEV_ROOT/tools/dev")"
  case "$1" in
    task) template="Read the GitHub issue {url} and the code it concerns. Ask me about anything unclear, then write a plan and wait for my approval before you change anything. $lang" ;;
    review) template="Review the GitHub pull request {url} (several are one set; an issue among them says what they are for). Its code is here only to be read: install, build and run nothing. Tell me what it does, how it works and what is risky, and post nothing on GitHub without my approval. $lang" ;;
    words) template="This is a task in my words: {url}. Write a short GitHub issue for it, in my terms and adding nothing, show me its title and body, and wait for my yes. Then create it with gh issue create and start it: $dev task <number> -C $(dev_quote "$DEV_MAIN"). Add --lang with the code of the language we talk in (not for English), and --agent with the name in the line \"Claude account:\", if there is one. Change no file here. Talk to me in the language of my words." ;;
  esac
  case "$1:${CLAUDE_TASK_PROMPT:-}" in
    *: | review:[!/]* | words:[!/]*) ;;
    *) template="$CLAUDE_TASK_PROMPT" ;;
  esac
  PROMPT="$template"
  case "$template" in
    *'{lang}'*) dev_put '{lang}' "$T_LANG" ;;
    *) dev_add "$template" "Chat language" "$T_LANG" ;;
  esac
  dev_put '{url}' "$2"
  [ "$1" != words ] || dev_add "$template" "Claude account" "$T_AGENT"
}

# ----
# dev_pane_look <pane> — idle: one shell that sleeps, as at its prompt, and nothing else
# on the terminal; prompt: the same, with something behind it (a job, a suspended
# program); awake: a shell that works itself, as in a loop of its own commands; busy:
# anything else. The name of the command alone does not tell: a script, or
# sh -c <command>, is named sh too
dev_pane_look() {
  local tty stat cmd args front=0 behind=0 awake=false
  tty="$(tmux display-message -p -t "$1" '#{pane_tty}' 2> /dev/null)"
  [ -n "$tty" ] || { echo busy; return; }
  while read -r stat cmd args; do
    case "$stat" in
      '' | *Z*) continue ;;
      *+*) front=$((front + 1)) ;;
      *)
        behind=$((behind + 1))
        continue
        ;;
    esac
    cmd="${cmd##*/}"
    case "${cmd#-}" in
      sh | bash | zsh | dash | ksh | fish) ;;
      *) echo busy; return ;;
    esac
    # Anything but options is a script or a command
    case " $args" in *" "[!-]*) echo busy; return ;; esac
    case "$stat" in [SI]*) ;; *) awake=true ;; esac # macOS has I for a long sleep
  done <<< "$(ps -t "${tty#/dev/}" -o stat= -o args= 2> /dev/null)"
  [ "$awake" = false ] || { echo awake; return; }
  case "$front:$behind" in 1:0) echo idle ;; 1:*) echo prompt ;; *) echo busy ;; esac
}

# dev_pane_state <pane> — idle or prompt when two looks in a row say so, else busy
dev_pane_state() {
  local one tries
  for tries in 1 2 3; do
    one="$(dev_pane_look "$1")"
    [ "$one" != busy ] || break
    sleep 0.2
    [ "$one" = awake ] || [ "$(dev_pane_look "$1")" != "$one" ] || break
    one=busy
  done
  printf '%s\n' "$one"
}

# dev_pane_runs <pane> — the name of the program that runs there; nothing at a prompt
dev_pane_runs() { [ "$(dev_pane_state "$1")" != busy ] || tmux display-message -p -t "$1" '#{pane_current_command}'; }

# ----
# dev_agent_ready <command> — before the session of a task or review is opened: set
# DEV_PANE, the command of a pane that starts the agent with PROMPT and is a shell at
# its prompt once the agent has ended. Nothing is ever typed into a shell, where text
# may be left at the prompt. The agent goes through the user's interactive shell, which
# alone knows a Claude account; the prompt through a file, as one argument. The folder
# T_PROMPT tells how far it is: without "prompt" the agent got it, and it goes when
# the agent has ended. The agent's shell may have taken the terminal for itself and
# not given it back; perl does that, as a shell that waits for it may never stop
dev_agent_ready() {
  local shell file
  DEV_PANE=() DEV_PANE_USED=false
  dev_tmux_on || return 0
  T_PROMPT="$(mktemp -d)" && printf '%s' "$PROMPT" > "$T_PROMPT/prompt" ||
    dev_die 1 "Cannot write the prompt to a file" "Nothing was created"
  shell="$(dev_shell pane)"
  file="$(dev_quote "$T_PROMPT/prompt")"
  # shellcheck disable=SC2016  # for the sh of the pane
  DEV_PANE=(/bin/sh -c 'trap : INT; cd "$2"; "$1" -lic "$3"; rm -rf "$4"
    perl -MPOSIX -e "\$SIG{TTOU} = q(IGNORE); tcsetpgrp(0, getpgrp)"; exec "$1" -l' dev-agent
    "$shell" "$DEV_WT" "$1 \"\$(cat $file; rm -f $file)\"" "$T_PROMPT")
}

# dev_agent_pane — the first pane of the window agent of DEV_SESSION, as <window>:<pane>
dev_agent_pane() {
  tmux list-panes -s -t "=$DEV_SESSION:" -F '#{window_name}:#{window_id}:#{pane_id}' 2> /dev/null | sed -n 's/^agent://p' | head -n 1
}

# ----
# dev_agent_start — start DEV_PANE in the window agent of DEV_SESSION, unless the new
# session did that. An idle shell there makes room for it, with whatever stands at its
# prompt; one with something behind it is kept, as the window agent-old. Sets
# DEV_AGENT: started; ended, when the agent has ended at once; pending, when the shell
# has not come to it in ten seconds; running, when something runs there already, which
# is left alone. Stays until that is known, under the lock of the branch
dev_agent_start() {
  local line pane="" state="" tries
  line="$(dev_agent_pane)"
  DEV_WINDOW="${line%%:*}" pane="${line##*:}"
  DEV_AGENT=running
  if [ "$DEV_PANE_USED" = false ]; then
    if [ -n "$pane" ]; then
      # A shell that is still starting runs other programs for a moment
      for tries in 1 2 3; do
        state="$(dev_pane_state "$pane")"
        [ "$state" = busy ] || break
        sleep 0.3
      done
    fi
    case "$state" in
      busy) return 0 ;;
      idle) tmux respawn-pane -k -t "$pane" "${DEV_PANE[@]}" || dev_die 1 "tmux could not start the agent" "session: $DEV_SESSION" ;;
      *)
        [ -z "$pane" ] || tmux rename-window -t "$DEV_WINDOW" agent-old
        line="$(dev_tmux_in "$DEV_WT" new-window -d -P -F '#{window_id}:#{pane_id}' -t "=$DEV_SESSION:" -n agent "${DEV_PANE[@]}")"
        [ -n "$line" ] || dev_die 1 "tmux made no window for the agent" "session: $DEV_SESSION" "worktree: $DEV_WT"
        DEV_WINDOW="${line%%:*}" pane="${line##*:}"
        dev_session_saved
        ;;
    esac
    # In a window with several panes the last one made has the cursor
    tmux select-pane -t "$pane"
  fi
  DEV_AGENT=pending
  for ((tries = 0; tries < 100; tries++)); do
    [ -e "$T_PROMPT/prompt" ] || break
    sleep 0.1
  done
  if [ -e "$T_PROMPT/prompt" ]; then
    T_PROMPT="" # it may still be read
    return 0
  fi
  # One that is still there half a second later has started
  DEV_AGENT=started
  for tries in 1 2 3 4 5; do
    [ -d "$T_PROMPT" ] || DEV_AGENT=ended
    sleep 0.1
  done
}

# dev_go — show the window agent of DEV_SESSION: switch to it inside tmux, else
# attach to it. Only for somebody at a terminal: the shell of an agent has the TMUX
# of its user, whose screen must not move. The locks go first: attached, tmux stays
# as long as the user does
dev_go() {
  [ "$DEV_TTY" = true ] && [ -t 1 ] || return 0
  dev_unlock
  tmux select-window -t "$DEV_WINDOW" || return 0
  if [ -n "${TMUX:-}" ]; then tmux switch-client -t "=$DEV_SESSION"; else tmux attach -t "=$DEV_SESSION"; fi
}
