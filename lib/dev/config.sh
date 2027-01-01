# shellcheck shell=bash
# Sourced by tools/dev — config.sh, the environment, and the settings of a repository

# shellcheck source=lib/dotfiles.sh
source "$DEV_ROOT/lib/dotfiles.sh"

# ----
# dev_readable <file> — stop when a file of settings cannot be read to its end: bash
# would go on with what stands above the fault, so without the hooks below it, which
# save the task files. Of .secrets only the number of the line is said
dev_readable() {
  local error
  if [ -L "$1" ] && [ ! -e "$1" ]; then dev_die 1 "The settings are a link to a file that is not there" "$1 -> $(readlink "$1")"; fi
  [ -e "$1" ] || return 0
  [ -r "$1" ] || dev_die 1 "The settings cannot be read" "$1"
  error="$("$BASH" -n "$1" 2>&1)" && return 0
  case "$1" in *.secrets) error="$1: $(printf '%s\n' "$error" | grep -o 'line [0-9]*' | head -n 1)" ;; esac
  dev_die 1 "The settings have an error, so nothing was done" "$error"
}

# ----
# dev_load [secrets] — read config.sh; with "secrets" also .secrets, for commands
# that run something of the project. What they print goes to stderr. They are
# the user's shell code, so the strict mode comes after them
dev_load() {
  dev_readable "$CONFIG_FILE"
  if [ "${1:-}" = secrets ]; then
    dev_readable "$SECRETS_FILE"
    load_config >&2
  else
    SECRETS_FILE=/dev/null load_config >&2
  fi
  set -uo pipefail
}

# dev_path_add <dir> — behind what PATH has, only when it is not there: a program that
# the caller's PATH names stays the one that is used
dev_path_add() {
  [ -d "$1" ] || return 0
  case ":$PATH:" in *":$1:"*) ;; *) PATH="$PATH:$1" ;; esac
}

# ----
# dev_environment — what an interactive shell would have set up, for calls from
# launchd, systemd or cron too; and nothing that waits for an answer when
# nobody is there to give one
dev_environment() {
  local word
  # A git hook that calls dev passes on the repository it runs in
  # shellcheck disable=SC2046  # a word list
  unset $(git rev-parse --local-env-vars 2> /dev/null)
  # In the order an interactive shell has them
  dev_path_add "$HOME/.local/bin"
  dev_path_add "$HOME/bin"
  for word in $DOTFILES_LOCAL_DIRS; do dev_path_add "$word/bin"; done
  for word in ${DOTFILES_PATH:-}; do dev_path_add "$word"; done
  dev_path_add /opt/homebrew/bin
  dev_path_add /usr/local/bin
  export PATH
  # shellcheck disable=SC2163  # the variable it names
  for word in ${DOTFILES_EXPORT:-}; do export "$word"; done
  DEV_TTY=false
  if [ -t 0 ] && [ -t 2 ]; then
    DEV_TTY=true
  else
    exec < /dev/null
    # GIT_ASKPASS set and empty: git starts no askpass program, whoever names one
    export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1 GIT_ASKPASS="" SSH_ASKPASS_REQUIRE=never GCM_INTERACTIVE=never
  fi
}

# dev_quiet_ssh — without a terminal ssh must not ask for a passphrase or a host
# key, nor wait for a server that says nothing; called when the repository is known, whose config may name its own ssh
dev_quiet_ssh() {
  [ "$DEV_TTY" = false ] && [ -z "${DEV_SSH_SET:-}" ] || return 0
  DEV_SSH_SET=true
  DEV_SSH_BEFORE="${GIT_SSH_COMMAND:-}"
  export GIT_SSH_COMMAND
  GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-$(git -C "$DEV_MAIN" config core.sshCommand || echo ssh)} -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=20 -o ServerAliveCountMax=3"
}

# ----
# dev_block <n> <key> — PROJECT_<n>_<key>, empty when it is not set
dev_block() {
  local var="PROJECT_$1_$2"
  printf '%s\n' "${!var:-}"
}
# dev_blocks — the numbers of the project blocks; the first without a name ends them
dev_blocks() {
  local i=1
  while [ -n "$(dev_block "$i" NAME)" ]; do
    echo "$i"
    i=$((i + 1))
  done
}

# ----
# dev_settings — the settings of the repository DEV_MAIN, in S_*. Three cases:
#   its own block (PROJECT_<N>_WT_REPO is this repository): all of the block
#   the folder of a block (PROJECT_<N>_DIR, the deepest one wins): name, agent,
#     windows and folder of worktrees of that block, but nothing that is made
#     for its WT_REPO, such as the install
#   neither: the defaults, and no name, so WT_AFTER_NEW and WT_BEFORE_DONE don't run
# S_COMMANDS is the number of the block whose APP, TEST and so on are this
# repository's: its own, or one without a WT_REPO whose DIR is the repository itself.
# S_NAME reaches these hooks as WT_PROJECT, and they may store files by it. When two
# blocks have the same WT_REPO, the first one decides everything, and that is said. Two
# with the same DIR, which may be two employers, are an error, never a guess.
dev_settings() {
  local i found="" names="" up
  S_NAME="" S_PREFIX="${DEV_MAIN##*/}" S_SOURCE=defaults S_REPO="$DEV_MAIN" S_BASE="" S_AGENT=claude
  S_SESSION="${AGENT_SESSION:-tmux}"
  S_WTDIR="${WT_DIR:-}" S_TMUX="${TMUX_SESSION_WINDOWS:-bash:4:tiled agent:1 code:1}"
  S_ENV_FILES="" S_INSTALL="" S_PRETEST="" S_STOP="" S_COMMANDS=""
  for i in $(dev_blocks); do
    if [ "$(dev_block "$i" WT_REPO)" -ef "$DEV_MAIN" ]; then
      found="${found:-$i}"
      names="$names $(dev_block "$i" NAME)"
    fi
  done
  case "$names" in
    *" "*" "*) dev_say "Several projects of config.sh have this repository:$names" "The first one decides: $(dev_block "$found" NAME)" ;;
  esac
  if [ -n "$found" ]; then
    S_NAME="$(dev_block "$found" NAME)"
    S_PREFIX="$S_NAME"
    S_COMMANDS="$found"
    S_SOURCE="project $S_NAME"
    S_REPO="$(dev_block "$found" WT_REPO)"
    S_BASE="$(dev_block "$found" WT_BRANCH)"
    S_BASE="${S_BASE:-main}"
    S_ENV_FILES="$(dev_block "$found" WT_ENV_FILES)"
    S_INSTALL="$(dev_block "$found" WT_INSTALL)"
    S_PRETEST="$(dev_block "$found" PRETEST)"
    S_STOP="$(dev_block "$found" WT_STOP)"
    S_TMUX="$(dev_block "$found" TMUX_WINDOWS)" # empty: no session, as the block says
  else
    names="" up="$DEV_MAIN"
    while [ -z "$found" ]; do
      for i in $(dev_blocks); do
        [ -n "$(dev_block "$i" DIR)" ] && [ "$(dev_block "$i" DIR)" -ef "$up" ] || continue
        found="$i"
        names="$names $(dev_block "$i" NAME)"
      done
      case "$up" in / | . | '') break ;; esac # the last two: no folder is known, or a relative one
      up="$(dirname "$up")"
    done
    case "$names" in
      *" "*" "*)
        dev_die 3 "This repository is in the folder of several projects:$names" "$DEV_MAIN" \
          "Give it a block of its own in config.sh, with PROJECT_<N>_WT_REPO"
        ;;
    esac
    [ -n "$found" ] || return 0
    S_NAME="$(dev_block "$found" NAME)"
    S_SOURCE="folder of $S_NAME"
    if [ -z "$(dev_block "$found" WT_REPO)" ] && [ "$(dev_block "$found" DIR)" -ef "$DEV_MAIN" ]; then S_COMMANDS="$found"; fi
    up="$(dev_block "$found" TMUX_WINDOWS)"
    S_TMUX="${up:-$S_TMUX}"
  fi
  i="$(dev_block "$found" AGENT)"
  S_AGENT="${i:-claude}"
  i="$(dev_block "$found" AGENT_SESSION)"
  S_SESSION="${i:-$S_SESSION}"
  i="$(dev_block "$found" WT_DIR)"
  S_WTDIR="${i:-$S_WTDIR}"
}
