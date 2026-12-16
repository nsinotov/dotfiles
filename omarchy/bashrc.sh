# shellcheck shell=bash
# ===========================================
# Bash on Omarchy (module: omarchy)
# ===========================================
# The last line of ~/.bashrc sources this file, after Omarchy's own rc. It gives
# bash the settings, PATH and commands that shell/.zshrc gives zsh. The prompt,
# history, completion, zoxide and EDITOR are Omarchy's.
# Omarchy's aliases are active here, and bash expands aliases inside a function
# while it reads it. My command files are therefore read with aliases off: its
# `cd` is a zoxide jump, which can end in another directory than the one named.

# ------------------------------------
# Dotfiles location
# ------------------------------------

DOTFILES_DIR="$(builtin cd "${BASH_SOURCE[0]%/*}/.." && pwd)"
export DOTFILES_DIR
DOTFILES_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles"

# ------------------------------------
# Config and secrets (loaded first)
# ------------------------------------

# Loaded as shell variables only, so tokens don't leak into every child process.
# Names listed in DOTFILES_EXPORT (space-separated) are exported explicitly.
for _f in "$DOTFILES_CONFIG_HOME/config.sh" "$DOTFILES_CONFIG_HOME/.secrets"; do
  # shellcheck disable=SC1090
  [ -f "$_f" ] && source "$_f"
done
for _var in ${DOTFILES_EXPORT:-}; do
  # shellcheck disable=SC2163  # the variable it names
  export "$_var"
done
unset _f _var

# Local extensions dirs: *.sh files are sourced, bin/ is added to PATH
DOTFILES_LOCAL_DIRS="${DOTFILES_LOCAL_DIRS:-$DOTFILES_CONFIG_HOME/local}"

# Omarchy brings tmux, so the commands of that module work; they ask for it here
DOTFILES_MODULES="${DOTFILES_MODULES:-} tmux"

# ------------------------------------
# PATH
# ------------------------------------

# _path_prepend <dir> — put an existing dir first, also when it is on PATH already
_path_prepend() {
  [ -d "$1" ] || return 0
  local rest=":$PATH:"
  rest="${rest//":$1:"/:}"
  rest="${rest#:}"
  PATH="$1:${rest%:}"
}
# _path_prepend_all <suffix> <dirs...> — the first listed dir wins
_path_prepend_all() {
  local suffix="$1" i
  shift
  for ((i = $#; i > 0; i--)); do _path_prepend "${!i}$suffix"; done
}
# shellcheck disable=SC2086  # word lists
_path_prepend_all "" ${DOTFILES_PATH:-}
# shellcheck disable=SC2086
_path_prepend_all /bin $DOTFILES_LOCAL_DIRS
_path_prepend "$HOME/bin"
_path_prepend "$HOME/.local/bin"
unset -f _path_prepend _path_prepend_all

# ------------------------------------
# Commands — static, generated (projects, Claude accounts), local extensions
# ------------------------------------

_aliases=off
shopt -q expand_aliases && _aliases=on
shopt -u expand_aliases
# A glob without a match stays as it is, hence the -f tests
for _f in "$DOTFILES_DIR/shell/aliases/"*.sh "$HOME/.aliases.d/"*.sh; do
  # shellcheck disable=SC1090
  [ -f "$_f" ] && source "$_f"
done
[ "$_aliases" = on ] && shopt -s expand_aliases
unset _aliases
# Local files may use aliases
for _dir in $DOTFILES_LOCAL_DIRS; do
  for _f in "$_dir/"*.sh; do
    # install.sh is the hook that install.sh runs, not shell code to load
    [ "${_f##*/}" = install.sh ] && continue
    # shellcheck disable=SC1090
    [ -f "$_f" ] && source "$_f"
  done
done
unset _dir _f

# ~/.bashrc ends here: another status would mark the first prompt as failed
return 0
