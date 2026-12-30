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
# dev_agent_set pane|here — set DEV_AGENT_CMD to the agent: that of --agent, else of
# the settings. One given by hand is typed into a shell later, so only a plain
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
  [ "$1" != pane ] || start=-lic # tmux starts login shells, and bash reads other files then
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
  # An old name works before install.sh has made the link of dev
  command -v dev > /dev/null 2>&1 || dev="$(dev_quote "$DEV_ROOT/tools/dev")"
  case "$1" in
    task) template="Read the GitHub issue {url} and the code it concerns. Ask me about anything unclear, then write a plan and wait for my approval before you change anything. $lang" ;;
    review) template="Review the GitHub pull request {url} (several are one set; an issue among them says what they are for). Its code is here only to be read: install, build and run nothing. Tell me what it does, how it works and what is risky, and post nothing on GitHub without my approval. $lang" ;;
    words) template="This is a task in my words: {url}. Write a short GitHub issue for it, in my terms and adding nothing, show me its title and body, and wait for my yes. Then create it with gh issue create and start it: $dev task <number> -R $(dev_quote "$(dev_repo_word)"). Add --lang with the code of the language we talk in (not for English), and --agent with the name in the line \"Claude account:\", if there is one. Change no file here. Talk to me in the language of my words." ;;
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
# dev_at_prompt <pane> — whether the pane shows the prompt of a shell: the
# foreground of its terminal is one shell and nothing else. The name of the
# command alone does not tell: a script, or sh -c <command>, is named sh too
dev_at_prompt() {
  local tty stat cmd args count=0
  tty="$(tmux display-message -p -t "$1" '#{pane_tty}')"
  [ -n "$tty" ] || return 1
  while read -r stat cmd args; do
    case "$stat" in
      *+*) ;; # in the foreground
      *) continue ;;
    esac
    count=$((count + 1))
    cmd="${cmd##*/}"
    case "${cmd#-}" in
      sh | bash | zsh | dash | ksh | fish) ;;
      *) return 1 ;;
    esac
    # Anything but options is a script or a command
    case " $args" in *" "[!-]*) return 1 ;; esac
  done <<< "$(ps -t "${tty#/dev/}" -o stat= -o args=)"
  [ "$count" -eq 1 ]
}

# ----
# dev_agent_type <command> — type the command with PROMPT into the window agent of
# DEV_SESSION, added when it has none. Sets DEV_AGENT: started; ended, when the
# window is back at its prompt; pending, when its shell has not taken the command;
# running, when something runs there already, which gets no keys. Stays until
# that is known, under the lock of the branch: a second call would else find the
# prompt still there and type again
dev_agent_type() {
  local pane file quoted tries=0 runs=0 check=true
  pane="$(tmux list-panes -t "=$DEV_SESSION:=agent" -F '#{pane_id}' 2> /dev/null | head -n 1)"
  if [ -z "$pane" ]; then
    pane="$(tmux new-window -d -P -F '#{pane_id}' -t "=$DEV_SESSION:" -n agent -c "$DEV_WT")"
    dev_session_saved
    check=false
  fi
  [ -n "$pane" ] || dev_die 1 "tmux made no window for the agent" "session: $DEV_SESSION" "worktree: $DEV_WT"
  DEV_AGENT=running
  # In a window made just now a shell is still starting, so it needs no look
  if [ "$check" = true ] && [ "$DEV_SESSION_NEW" = false ]; then dev_at_prompt "$pane" || return 0; fi
  # The prompt goes through a file, so the typed command holds only its path
  file="$(mktemp)" && printf '%s' "$PROMPT" > "$file" || dev_die 1 "Cannot write the prompt to a file" "worktree: $DEV_WT"
  quoted="$(dev_quote "$file")"
  # Keys typed before the shell has drawn its prompt may get lost; ten seconds at most
  while [ "$tries" -lt 50 ] && ! tmux capture-pane -p -t "$pane" | grep -q '[^[:space:]]'; do
    sleep 0.2
    tries=$((tries + 1))
  done
  tmux send-keys -t "$pane" -l "$1 \"\$(cat $quoted; rm -f $quoted)\""
  tmux send-keys -t "$pane" Enter
  # In a window with several panes the last one made has the cursor
  tmux select-pane -t "$pane"
  DEV_AGENT=pending
  for ((tries = 0; tries < 100; tries++)); do
    [ -e "$file" ] || break
    sleep 0.1
  done
  [ ! -e "$file" ] || return 0
  # One that is still there half a second later has started
  DEV_AGENT=ended
  for ((tries = 0; tries < 15 && runs < 5; tries++)); do
    if dev_at_prompt "$pane"; then runs=0; else runs=$((runs + 1)); fi
    sleep 0.1
  done
  [ "$runs" -lt 5 ] || DEV_AGENT=started
}

# dev_go — show the window agent of DEV_SESSION: switch to it inside tmux, else
# attach to it. Only for somebody at a terminal: the shell of an agent has the TMUX
# of its user, whose screen must not move
dev_go() {
  [ "$DEV_TTY" = true ] && [ -t 1 ] || return 0
  tmux select-window -t "=$DEV_SESSION:=agent" || return 0
  if [ -n "${TMUX:-}" ]; then tmux switch-client -t "=$DEV_SESSION"; else tmux attach -t "=$DEV_SESSION"; fi
}
