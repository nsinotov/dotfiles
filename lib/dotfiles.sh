# shellcheck shell=bash
# ===========================================
# lib/dotfiles.sh — shared by install.sh, check.sh and uninstall.sh (bash)
# ===========================================
# Settings live in two untracked files:
#   config.sh  — identity, modules, projects, Claude accounts, paths (no secrets)
#   .secrets   — tokens only (chmod 600), referenced by name from config.sh

DOTFILES_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles"
CONFIG_FILE="$DOTFILES_CONFIG_HOME/config.sh"
SECRETS_FILE="$DOTFILES_CONFIG_HOME/.secrets"

# Every tool is a module; nothing is set up unless listed in DOTFILES_MODULES:
#   zsh git cli tmux nvim mermaid starship sesh ghostty aerospace hyprmac vpn media claude keyboard-ua-ru omarchy

# load_config — source config.sh, then .secrets (both optional; later wins)
load_config() {
  local f
  for f in "$CONFIG_FILE" "$SECRETS_FILE"; do
    # shellcheck disable=SC1090
    [ -f "$f" ] && source "$f"
  done
  DOTFILES_MODULES="${DOTFILES_MODULES:-}"
  DOTFILES_LOCAL_DIRS="${DOTFILES_LOCAL_DIRS:-$DOTFILES_CONFIG_HOME/local}"
  return 0
}

# module_enabled <name> — true when the module is listed in DOTFILES_MODULES
module_enabled() {
  [[ " $DOTFILES_MODULES " == *" $1 "* ]]
}

# Module omarchy: my additions on top of Omarchy's own configs. Omarchy already
# sets up the tools of OMARCHY_COVERS, so nothing has to ask for those modules;
# the modules of OMARCHY_CONFLICTS would replace its configs.
OMARCHY_COVERS="zsh git tmux nvim"
OMARCHY_CONFLICTS="zsh git tmux nvim starship sesh ghostty aerospace hyprmac"

# is_omarchy — true on Omarchy. Not read from /etc/os-release, which keeps the
# name of Arch Linux ARM on Apple Silicon. Tests set OMARCHY_VERSION_FILE.
is_omarchy() {
  [ -e "${OMARCHY_VERSION_FILE:-/usr/share/omarchy/version}" ]
}

# module_covered <name> — true when the module is enabled, or when the module
# omarchy stands in for it (only on Omarchy; elsewhere that module is skipped)
module_covered() {
  module_enabled "$1" && return 0
  module_enabled omarchy && is_omarchy && [[ " $OMARCHY_COVERS " == *" $1 "* ]]
}

# missing_requirements — one "required|needed-by|reason" line per module that
# the enabled modules or the configured features need but that isn't enabled
missing_requirements() {
  local i dir f has_projects=false has_tmux_windows=false has_git_emails=false has_local_sh=false
  for i in $(seq 1 99); do
    local name_var="PROJECT_${i}_NAME" tmux_var="PROJECT_${i}_TMUX_WINDOWS" email_var="PROJECT_${i}_GIT_EMAIL"
    [ -z "${!name_var:-}" ] && break
    has_projects=true
    [ -n "${!tmux_var:-}" ] && has_tmux_windows=true
    [ -n "${!email_var:-}" ] && has_git_emails=true
  done
  for dir in $DOTFILES_LOCAL_DIRS; do
    for f in "$dir"/*.sh; do
      [ -f "$f" ] && [ "${f##*/}" != install.sh ] && has_local_sh=true
    done
  done

  if ! module_covered zsh; then
    module_enabled claude && echo "zsh|claude|Claude account functions are loaded by .zshrc"
    [ "$has_projects" = true ] && echo "zsh|projects|PROJECT_<N>_* commands are loaded by .zshrc"
    [ "$has_local_sh" = true ] && echo "zsh|local extensions|local *.sh files are sourced by .zshrc"
  fi
  if ! module_covered tmux; then
    module_enabled sesh && echo "tmux|sesh|the sesh picker is a tmux binding (prefix+t)"
    [ "$has_tmux_windows" = true ] && echo "tmux|projects|PROJECT_<N>_TMUX_WINDOWS creates tmux sessions"
  fi
  if ! module_covered nvim; then
    module_enabled mermaid && echo "nvim|mermaid|diagrams are rendered inside Neovim"
  fi
  if ! module_covered git && [ "$has_git_emails" = true ]; then
    echo "git|projects|PROJECT_<N>_GIT_EMAIL is applied through the generated ~/.gitconfig"
  fi
  return 0
}

# HyprMac reads one JSON file and saves its Settings window back into it. The
# config is therefore generated read-only into the state dir and linked from
# there: HyprMac treats such a file as managed and never rewrites it.
HYPRMAC_CONFIG_LINK="$HOME/Library/Application Support/HyprMac/config.json"
HYPRMAC_CONFIG_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/hyprmac.json"

# hyprmac_config — HyprMac's config.json on stdout: tools/hyprmac.jq evaluated
# by jq, with hyprmac.local.json (per-machine additions) merged over it
hyprmac_config() {
  local local_file="$DOTFILES_CONFIG_HOME/hyprmac.local.json"
  [ -f "$local_file" ] || local_file=/dev/null
  jq -n --slurpfile local "$local_file" -f "$DOTFILES_DIR/tools/hyprmac.jq"
}

# mermaid_renders — true when mmdc can render a diagram. It draws through puppeteer,
# so this fails when its headless Chrome build is missing. On Omarchy it draws with
# the installed Chrome; omarchy/nvim.lua sets the same variable for Neovim.
mermaid_renders() {
  local tmp chrome status=1
  if is_omarchy && [ -z "${PUPPETEER_EXECUTABLE_PATH:-}" ] && chrome="$(command -v google-chrome-stable)"; then
    local -x PUPPETEER_EXECUTABLE_PATH="$chrome"
  fi
  tmp="$(mktemp -d)" || return 1
  printf 'graph TD\n  A --> B\n' > "$tmp/test.mmd"
  mmdc -q -i "$tmp/test.mmd" -o "$tmp/test.svg" > /dev/null 2>&1 && status=0
  rm -rf "$tmp"
  return "$status"
}

# mermaid_puppeteer_cli — path to the puppeteer CLI bundled with mermaid-cli (empty
# if not found); it installs the exact chrome-headless-shell build mmdc expects
mermaid_puppeteer_cli() {
  local bin link cli
  bin="$(command -v mmdc 2> /dev/null)" || return 0
  # Resolve the symlink chain without readlink -f (missing on older macOS)
  while [ -L "$bin" ]; do
    link="$(readlink "$bin")"
    case "$link" in
      /*) bin="$link" ;;
      *) bin="$(dirname "$bin")/$link" ;;
    esac
  done
  cli="$(dirname "$bin")/../node_modules/puppeteer/lib/puppeteer/node/cli.js"
  [ -f "$cli" ] && printf '%s' "$cli"
  return 0
}

# claude_account <N> <FIELD> — value of CLAUDE_ACCOUNT_<N>_<FIELD> (empty if unset)
claude_account() {
  local var="CLAUDE_ACCOUNT_${1}_${2}"
  printf '%s' "${!var:-}"
}

# claude_config_dir <N> — account config dir, defaulting to ~/.claude-<name>
claude_config_dir() {
  local dir
  dir="$(claude_account "$1" CONFIG_DIR)"
  printf '%s' "${dir:-$HOME/.claude-$(claude_account "$1" NAME)}"
}

# claude_bell <installed|present|add|remove> <settings.json> — the attention
# bell: tools/claude-bell.sh as a Stop and a Notification hook of a Claude
# account. "installed" and "present" test whether every / any of the two events
# has the hook; "add" and "remove" print the changed settings. Entries are
# recognised by the script path, so the user's own hooks are never touched;
# "remove" also drops the groups, events and hooks key it leaves empty.
claude_bell() {
  jq -e --arg op "$1" --arg cmd "$DOTFILES_DIR/tools/claude-bell.sh" '
    def ours: type == "object" and .command == $cmd;
    def has_bell: any(.[]? | objects | .hooks[]?; ours);
    ["Stop", "Notification"] as $events
    | if $op == "installed" then . as $s | $events | all(. as $e | $s.hooks[$e] | has_bell)
      elif $op == "present" then [.hooks[]?] | any(has_bell)
      elif $op == "add" then
        reduce $events[] as $e (.;
          if .hooks[$e] | has_bell then .
          else .hooks[$e] = (.hooks[$e] // []) + [{hooks: [{type: "command", command: $cmd}]}]
          end)
      elif (.hooks | type) != "object" then .
      else
        .hooks |= with_entries(.value |= (
          if type != "array" then .
          else
            map(if type == "object" and (.hooks | type) == "array"
                then .hooks |= map(select(ours | not)) else . end)
            | map(select((type == "object" and .hooks == []) | not))
          end))
        | .hooks |= with_entries(select(.value != []))
        | if .hooks == {} then del(.hooks) else . end
      end
  ' "$2"
}
