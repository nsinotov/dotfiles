# shellcheck shell=bash
# Sourced by tools/dev — the tmux sessions of worktrees

# dev_tmux_on — whether there is a tmux to use, and the repository wants sessions
dev_tmux_on() { [ -n "$S_TMUX" ] && command -v tmux > /dev/null 2>&1; }

# dev_session_name <branch> — <project or folder>-<branch>; tmux writes . and : as _
dev_session_name() {
  local name="$S_PREFIX-${1//\//-}"
  printf '%s\n' "${name//[.:]/_}"
}

# dev_sessions — each session as <id>:<name>:<folder it was opened in>; tmux
# allows no colon in a name, and prints a tab as another character
dev_sessions() {
  command -v tmux > /dev/null 2>&1 || return 0
  tmux list-sessions -F '#{session_id}:#{session_name}:#{session_path}' 2> /dev/null
}

# ----
# dev_sessions_in <worktree> — the sessions opened in the worktree, whatever
# their names, as <id>:<name>. The folder tells whose a session is: another
# repository may have one of the same name
dev_sessions_in() {
  local line id name dir
  dev_sessions | while IFS= read -r line; do
    id="${line%%:*}"
    line="${line#*:}"
    name="${line%%:*}"
    dir="$(dev_real "${line#*:}")"
    case "$dir/" in "$1/"*) printf '%s:%s\n' "$id" "$name" ;; esac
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

# dev_session_of <worktree> <name> — its session: the one of that name, else the
# first one opened there; nothing when there is none
dev_session_of() {
  dev_sessions_in "$1" | N="$2" awk '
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

# dev_tmux_clean <args> — tmux for calls that may start its server, whose
# environment every later session inherits: what dev_environment and
# dev_quiet_ssh set for this process stays out
dev_tmux_clean() {
  (
    unset GIT_TERMINAL_PROMPT GH_PROMPT_DISABLED GIT_SSH_COMMAND
    [ -z "${DEV_SSH_BEFORE:-}" ] || export GIT_SSH_COMMAND="$DEV_SSH_BEFORE"
    tmux "$@"
  )
}

# ----
# dev_session_make <name> <worktree> — a session laid out by S_TMUX, a list of
# name:panes[:layout]. Windows go by their id: their numbers depend on base-index
dev_session_make() {
  local spec win name panes layout first="" pane
  for spec in $S_TMUX; do
    IFS=: read -r name panes layout <<< "$spec"
    if [ -z "$first" ]; then
      win="$(dev_tmux_clean new-session -d -P -F '#{window_id}' -s "$1" -n "$name" -c "$2")" || return 1
      first="$win"
      pane="$(tmux display-message -p -t "$win" '#{pane_id}')"
    else
      win="$(tmux new-window -d -P -F '#{window_id}' -t "=$1:" -n "$name" -c "$2")" || return 1
    fi
    for ((; ${panes:-1} > 1; panes--)); do tmux split-window -t "$win" -c "$2" >&2; done
    [ -z "$layout" ] || tmux select-layout -t "$win" "$layout" >&2
  done
  tmux select-window -t "$first"
  tmux select-pane -t "$pane"
  dev_session_saved
}
