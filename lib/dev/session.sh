# shellcheck shell=bash
# Sourced by tools/dev — the tmux sessions of worktrees

# What the window agent of a new session starts; see dev_agent_ready
DEV_PANE=() DEV_PANE_USED=true

# dev_tmux_on — whether there is a tmux to use, and the repository wants sessions
dev_tmux_on() { [ -n "$S_TMUX" ] && command -v tmux > /dev/null 2>&1; }

# dev_session_name <branch> — <project or folder>-<branch>. tmux writes . and : as _;
# so are those here that it would expand (#) or escape
dev_session_name() {
  local name="$S_PREFIX-${1//\//-}"
  printf '%s\n' "${name//[.:#\$\"\\]/_}"
}

# dev_sessions — each session as <id>:<name>:<folder it was opened in>; tmux
# allows no colon in a name, and prints a tab as another character and $ as \$
dev_sessions() {
  command -v tmux > /dev/null 2>&1 || return 0
  tmux list-sessions -F '#{session_id}:#{session_name}:#{session_path}' 2> /dev/null | sed 's/\\\$/$/g'
}

# ----
# dev_panes <worktree> — every pane of tmux, a line each: in or out of the worktree by
# the folder it is in now, its session's id, its own id, its session's name; colons between
dev_panes() {
  local line dir where
  command -v tmux > /dev/null 2>&1 || return 0
  tmux list-panes -a -F '#{session_id}:#{pane_id}:#{session_name}:#{pane_current_path}' 2> /dev/null | sed 's/\\\$/$/g' |
    while IFS= read -r line; do
      dir="${line#*:*:*:}" where=out
      line="${line%":$dir"}"
      dir="${dir% (deleted)}" # Linux adds it when the folder is gone
      [ -z "$dir" ] || case "$(dev_real "$dir")/" in "$1/"*) where=in ;; esac
      printf '%s:%s\n' "$where" "$line"
    done
}

# ----
# dev_sessions_in <worktree> <name> — the sessions that are the worktree's own, as
# <id>:<name>: opened in it, and either of that name or with every pane in it. A
# general session that was only opened there, with windows for other work, is not.
# grep reads to the end: with -q it stops at the first hit, and pipefail then makes
# a hit look like none
dev_sessions_in() {
  local line id name dir
  dev_sessions | while IFS= read -r line; do
    id="${line%%:*}"
    line="${line#*:}"
    name="${line%%:*}"
    dir="$(dev_real "${line#*:}")"
    case "$dir/" in "$1/"*) ;; *) continue ;; esac
    if [ "$name" != "$2" ] && dev_panes "$1" | grep -F "out:$id:" > /dev/null; then continue; fi
    printf '%s:%s\n' "$id" "$name"
  done
}

# dev_panes_of_others <worktree> <its own sessions> — the panes of other sessions that
# are in the worktree now, as <pane id>:<session>
dev_panes_of_others() {
  local line id
  dev_panes "$1" | while IFS= read -r line; do
    case "$line" in in:*) line="${line#in:}" ;; *) continue ;; esac
    id="${line%%:*}"
    case $'\n'"$2" in *$'\n'"$id:"*) ;; *) printf '%s\n' "${line#*:}" ;; esac
  done
}

# dev_session_own <sessions as dev_sessions_in prints them> — whether this command
# runs in one of them. tmux finds it by $TMUX_PANE, so it is the one this runs in,
# not the one somebody looks at
dev_session_own() {
  local cur
  [ -n "${TMUX:-}" ] && [ -n "$1" ] || return 1
  cur="$(tmux display-message -p '#{session_id}' 2> /dev/null)"
  case $'\n'"$1" in *$'\n'"$cur:"*) ;; *) return 1 ;; esac
}

# dev_session_has <sessions as dev_sessions_in prints them> <pid> — whether the process
# runs on the terminal of a pane of one of them, so that it ends with that
dev_session_has() {
  local line tty
  tty="$(ps -o tty= -p "$2" 2> /dev/null | tr -d ' ')"
  case "$1:$tty" in :* | *: | *:'?'*) return 1 ;; esac
  while IFS= read -r line; do
    ! tmux list-panes -s -t "${line%%:*}:" -F '#{pane_tty}' 2> /dev/null | grep -xF "/dev/$tty" > /dev/null || return 0
  done <<< "$1"
  return 1
}

# dev_session_of <worktree> <name> — its session: the one of that name, else the
# first of its own; nothing when there is none
dev_session_of() {
  dev_sessions_in "$1" "$2" | N="$2" awk '
    { name = substr($0, index($0, ":") + 1); if (first == "") first = name; if (name == ENVIRON["N"]) hit = name }
    END { if (hit != "" || first != "") print (hit != "" ? hit : first) }'
}

# dev_session_elsewhere <name> <worktree> — the folder of a session of that name
# that was opened outside the worktree; nothing when there is none
dev_session_elsewhere() {
  local line dir
  line="$(dev_sessions | N="$1" awk -F : '$2 == ENVIRON["N"]')"
  [ -n "$line" ] || return 0
  dir="${line#*:*:}"
  case "$(dev_real "$dir")/" in "$2/"*) ;; *) printf '%s\n' "$dir" ;; esac
}

# dev_session_saved — a tmux-resurrect snapshot after a session came or went, so
# that prefix+R restores what there is; nothing without the plugin
dev_session_saved() {
  local save="$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh"
  [ ! -x "$save" ] || "$save" quiet > /dev/null 2>&1 || true
}

# dev_clean_env — before a call that may start a server, tmux or the background service
# of Claude, whose environment every later session inherits: what dev_environment and
# dev_quiet_ssh set for this process goes, and what a Claude that has called dev sets for
# its commands, by which a later one would be taken for a part of that. Its account folder
# and cloud provider stay. Only in a subshell
dev_clean_env() {
  local name
  unset GIT_TERMINAL_PROMPT GH_PROMPT_DISABLED GIT_SSH_COMMAND
  [ "$DEV_TTY" = true ] || unset GIT_ASKPASS SSH_ASKPASS_REQUIRE GCM_INTERACTIVE
  [ -z "${DEV_SSH_BEFORE:-}" ] || export GIT_SSH_COMMAND="$DEV_SSH_BEFORE"
  [ -n "${CLAUDECODE:-}" ] || return 0
  for name in $(compgen -e); do
    case "$name" in CLAUDE_CONFIG_DIR | CLAUDE_CODE_USE_*) ;; CLAUDE* | AI_AGENT) unset "$name" ;; esac
  done
}

# dev_tmux_clean <args> — tmux for calls that may start its server. It starts in $HOME: where the folder of
# the server is a removed worktree, tmux 3.8 opens every later pane in that one
dev_tmux_clean() {
  (
    cd "$HOME" || exit 1
    dev_clean_env
    tmux "$@"
  )
}

# dev_tmux_in <worktree> <command> <args> — tmux that opens something in the worktree.
# In -c a # is written twice, or tmux would expand what follows it, and run a #( )
dev_tmux_in() {
  local dir="$1" command="$2"
  shift 2
  dev_tmux_clean "$command" -c "${dir//\#/##}" "$@"
}

# ----
# dev_session_make <name> <worktree> — a session laid out by S_TMUX, a list of
# name:panes[:layout]. Windows go by their id: their numbers depend on base-index.
# The window agent starts with DEV_PANE, the agent of a task or review, when there is one
dev_session_make() {
  local spec win name panes layout first="" pane="" start
  for spec in $S_TMUX; do
    IFS=: read -r name panes layout <<< "$spec"
    start=()
    if [ "$name" = agent ] && [ "$DEV_PANE_USED" = false ]; then
      start=(${DEV_PANE[@]+"${DEV_PANE[@]}"})
      DEV_PANE_USED=true
    fi
    if [ -z "$first" ]; then
      win="$(dev_tmux_in "$2" new-session -d -P -F '#{window_id}' -s "$1" -n "$name" ${start[@]+"${start[@]}"})" || return 1
      first="$win"
      pane="$(tmux display-message -p -t "$win" '#{pane_id}')"
    else
      win="$(dev_tmux_in "$2" new-window -d -P -F '#{window_id}' -t "=$1:" -n "$name" ${start[@]+"${start[@]}"})" || return 1
    fi
    for ((; ${panes:-1} > 1; panes--)); do dev_tmux_in "$2" split-window -t "$win" >&2; done
    if [ ${#start[@]} -gt 0 ]; then tmux select-pane -t "$(tmux list-panes -t "$win" -F '#{pane_id}' | head -n 1)"; fi
    [ -z "$layout" ] || tmux select-layout -t "$win" "$layout" >&2
  done
  tmux select-window -t "$first"
  tmux select-pane -t "$pane"
  dev_session_saved
}
