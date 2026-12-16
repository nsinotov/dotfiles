# shellcheck shell=bash
# ===========================================
# lib/omarchy.sh — include lines, LazyVim extras, git settings and the keyboard
# layout of the module omarchy
# (install.sh, check.sh, uninstall.sh)
# ===========================================
# Omarchy's own configs stay regular files. Each gets one line that loads a
# file of this repo, under a comment that marks the line as ours:
#   # dotfiles: added by install.sh (next line)
# Needs lib/dotfiles.sh.

INCLUDE_MARK="dotfiles: added by install.sh (next line)"

# omarchy_includes [<repo>] — the include table, one "file|comment prefix|line|module"
# per line; a row with a module needs that module next to omarchy. Every line
# is silent when its target is missing, and has the target's absolute path as
# its first quoted string (include_is_ours relies on it).
# The exact wording of a row is an on-disk format: it is how an installed line
# is recognised. When the wording of a line or the name of its target changes,
# or a row goes away, include_is_ours and uninstall.sh must still know the old
# form, or the installed line is orphaned: never replaced and never removed.
omarchy_includes() {
  local repo="${1:-$DOTFILES_DIR}"
  printf '%s|%s|%s|%s\n' \
    "$HOME/.bashrc" "#" \
    "if [ -f \"$repo/omarchy/bashrc.sh\" ]; then source \"$repo/omarchy/bashrc.sh\"; fi" "" \
    "$HOME/.config/tmux/tmux.conf" "#" \
    "source-file -q \"$repo/omarchy/tmux.conf\"" "" \
    "$HOME/.config/ghostty/config" "#" \
    "config-file = ?\"$repo/terminal/ghostty/keyboard-ua-ru\"" keyboard-ua-ru \
    "$HOME/.config/hypr/bindings.lua" "--" \
    "if io.open(\"$repo/omarchy/hypr-bindings.lua\") then dofile(\"$repo/omarchy/hypr-bindings.lua\") end" keyboard-ua-ru
}

# include_wanted <module> — true when a row of the table with this module is in use
include_wanted() {
  module_enabled omarchy && { [ -z "$1" ] || module_enabled "$1"; }
}

# include_is_ours <line> — true for a line of the table, also when it was
# written for an earlier path of this repo
include_is_ours() {
  local line target path repo
  while IFS='|' read -r _ _ line _; do
    target="${line#*\"}"
    target="${target%%\"*}"
    path="${1#*\"}"
    path="${path%%\"*}"
    repo="${path%"${target#"$DOTFILES_DIR"}"}"
    [[ "$repo" == /* ]] || continue
    # The whole line must be what install.sh writes in that repo
    [[ "$(omarchy_includes "$repo")" == *"|$1|"* ]] && return 0
  done <<< "$(omarchy_includes)"
  return 1
}

# include_present <file> — true when the file holds a marker
include_present() {
  [ -f "$1" ] && grep -qxF -e "# $INCLUDE_MARK" -e "-- $INCLUDE_MARK" "$1"
}

# include_filter [<prefix> <line>] — copy stdin to stdout without the markers
# and our lines under them; any other line under a marker is the user's and is
# kept. With <line>, the include goes where the first marker was, else to the end.
include_filter() {
  # Split lines by bytes: in a UTF-8 locale bash 5 takes the newline after an
  # incomplete character into the line
  local LC_ALL=C
  local prefix="${1:-}" line="${2:-}" text eol=$'\n' last=$'\n' after_mark=false
  while IFS= read -r text || { eol=""; [ -n "$text" ]; }; do
    if [ "$after_mark" = true ]; then
      after_mark=false
      include_is_ours "$text" && continue
    fi
    if [ "$text" = "# $INCLUDE_MARK" ] || [ "$text" = "-- $INCLUDE_MARK" ]; then
      after_mark=true
      [ -n "$line" ] || continue
      printf '%s\n%s\n' "$text" "$line" || return 1
      line=""
      last=$'\n'
    else
      printf '%s%s' "$text" "$eol" || return 1
      last="$eol"
    fi
  done
  [ -n "$line" ] || return 0
  # Don't join the include to a last line without a newline
  [ -n "$last" ] || echo || return 1
  printf '%s %s\n%s\n' "$prefix" "$INCLUDE_MARK" "$line"
}

# stock_rewrite <file> <filter> [<argument>...] — replace the text of a stock
# file with what the filter, a command from stdin to stdout, makes of it.
# Written with "cat >", which keeps its mode, inode and a link to it. The new
# text and a copy of the old one are complete before the file is touched, so a
# failed write is undone, and Ctrl+C cannot stop it half-way.
stock_rewrite() {
  local file="$1" tmp status=1
  shift
  tmp="$(mktemp -d)" || return 1
  if cp "$file" "$tmp/old" && "$@" < "$tmp/old" > "$tmp/new"; then
    (
      trap '' HUP INT TERM
      cat "$tmp/new" > "$file" && exit 0
      cat "$tmp/old" > "$file"
      exit 1
    ) && status=0
    if [ "$status" != 0 ] && ! cmp -s "$tmp/old" "$file"; then
      echo "  $file is damaged, its original is $tmp/old" >&2
      return 1
    fi
  fi
  rm -rf "$tmp"
  return "$status"
}

# include_state <file> <line> — prints ok, stale (a marker with another line or
# a second marker), lost (no marker) or nofile
include_state() {
  if [ ! -f "$1" ]; then
    echo nofile
  elif ! include_present "$1"; then
    echo lost
  elif include_filter "" "$2" < "$1" 2> /dev/null | cmp -s - "$1"; then
    echo ok
  else
    echo stale
  fi
}

# include_add <file> <prefix> <line> — add the include, or repair a stale one
include_add() { stock_rewrite "$1" include_filter "$2" "$3"; }

# include_remove <file> — drop the markers and our lines under them
include_remove() { stock_rewrite "$1" include_filter; }

# ------------------------------------
# Links from an earlier place of the repo
# ------------------------------------

# moved_link <link> — true when one of the module's own links, or its
# .bak.<timestamp>, dangles because this repo was moved
moved_link() {
  local place="${1%.bak.*}" path
  place="${place#"$HOME/.config/"}"
  case "$place" in
    nvim/lua/plugins/dotfiles.lua) path=omarchy/nvim.lua ;;
    nvim/mermaid.json) path=editor/nvim/mermaid.json ;;
    tmux/keyboard-ua-ru.conf) path=omarchy/keyboard-ua-ru.tmux.conf ;;
    xkb/types/dotfiles | xkb/symbols/ua_ru | xkb/rules/evdev) path="omarchy/$place" ;;
    *) return 1 ;;
  esac
  [ -L "$1" ] && [ ! -e "$1" ] && [[ "$(readlink "$1")" == */"$path" ]]
}

# ------------------------------------
# LazyVim extras
# ------------------------------------
# LazyVim keeps the list of its extras in lazyvim.json and writes that file
# itself (:LazyExtras). Mine are merged into the list. The ones that were not
# there before are recorded, and only those are ever taken out again.

NVIM_EXTRAS_FILE="$HOME/.config/nvim/lazyvim.json"
NVIM_EXTRAS_RECORD="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/nvim-extras.json"

# nvim_extras_wanted — my extras as a JSON list: those of editor/nvim/lazyvim.json
# and NVIM_EXTRAS
nvim_extras_wanted() {
  # shellcheck disable=SC2086  # a word list
  jq -c '.extras + ($ARGS.positional | map("lazyvim.plugins.extras." + .)) | unique' \
    "$DOTFILES_DIR/editor/nvim/lazyvim.json" --args ${NVIM_EXTRAS:-}
}

# nvim_extras_tracked <lazyvim.json> — true for the file of this repo, reached
# through a link to it or to its directory; it must never be changed here
nvim_extras_tracked() { [ "$1" -ef "$DOTFILES_DIR/editor/nvim/lazyvim.json" ]; }

# nvim_extras_valid <lazyvim.json> — true when LazyVim's list can be read
nvim_extras_valid() {
  jq -es 'length == 1 and (.[0] | type == "object" and (.extras // [] | type == "array"))' "$1" > /dev/null 2>&1
}

# nvim_extras_state <lazyvim.json> — prints ok, lost (one of mine is missing),
# nofile, nojq or invalid
nvim_extras_state() {
  if [ ! -f "$1" ]; then
    echo nofile
  elif ! command -v jq > /dev/null 2>&1; then
    echo nojq
  elif ! nvim_extras_valid "$1"; then
    echo invalid
  elif jq -e --argjson wanted "$(nvim_extras_wanted)" '$wanted - (.extras // []) == []' "$1" > /dev/null; then
    echo ok
  else
    echo lost
  fi
}

# nvim_extras_filter <recorded> <added> — lazyvim.json from stdin to stdout with
# the one list in place of the other, sorted and without a final newline, as
# LazyVim writes it
nvim_extras_filter() {
  local json
  json="$(jq --argjson recorded "$1" --argjson added "$2" \
    '.extras = ((.extras // []) - $recorded + $added | sort)')" && printf '%s' "$json"
}

# nvim_extras_record <record> <list>
nvim_extras_record() {
  mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

# nvim_extras_set <lazyvim.json> <record> <wanted> — make <wanted> the list of
# my extras. Recorded first: an extra in the file that is not in the record
# would never be removed.
nvim_extras_set() {
  local file="$1" record="$2" recorded added
  if nvim_extras_tracked "$file" || ! nvim_extras_valid "$file"; then return 1; fi
  recorded="$(jq -ce arrays "$record" 2> /dev/null)" || recorded='[]'
  # What is in the list without being recorded is the user's or Omarchy's
  added="$(jq -c --argjson recorded "$recorded" --argjson wanted "$3" \
    '$wanted - ((.extras // []) - $recorded)' "$file")" || return 1
  if [ "$added" = "$recorded" ] && jq -e --argjson added "$added" '$added - (.extras // []) == []' "$file" > /dev/null; then
    return 0
  fi
  nvim_extras_record "$record" "$added" || return 1
  stock_rewrite "$file" nvim_extras_filter "$recorded" "$added" && return 0
  nvim_extras_record "$record" "$recorded"
  return 1
}

# nvim_extras_merge <lazyvim.json> [<record>] — add my extras, and drop those of
# an earlier run that are no longer wanted
nvim_extras_merge() {
  local wanted
  wanted="$(nvim_extras_wanted)" && nvim_extras_set "$1" "${2:-$NVIM_EXTRAS_RECORD}" "$wanted"
}

# nvim_extras_remove — take the recorded extras out of Omarchy's lazyvim.json
nvim_extras_remove() {
  [ -f "$NVIM_EXTRAS_RECORD" ] || return 0
  if [ -f "$NVIM_EXTRAS_FILE" ]; then
    nvim_extras_set "$NVIM_EXTRAS_FILE" "$NVIM_EXTRAS_RECORD" '[]' || return 1
  fi
  rm -f "$NVIM_EXTRAS_RECORD"
}

# ------------------------------------
# Git settings of other tools
# ------------------------------------
# Settings that other tools wrote into the generated ~/.gitconfig ("git config
# --global", "gh auth setup-git") are moved to ~/.gitconfig.local before it is
# overwritten or removed. Values and the middle part of a name (a URL) may hold
# tokens: never print them. Needs info from the script that sources this file.

GITCONFIG_DST="$HOME/.gitconfig"

# is_own_git_setting <key> <value> — true for what install.sh writes or wrote
# shellcheck disable=SC2088  # git stores "~" and expands it itself
is_own_git_setting() {
  local value
  case "$1" in
    user.name | user.email) return 0 ;; # config.sh is their source
    include.path | includeif.*.path)
      # The local include in any form: moved into that file, it would include itself
      case "$2" in "~/.gitconfig.local" | "$HOME/.gitconfig.local" | .gitconfig.local) return 0 ;; esac
      # A project, also a former one: its file is generated, or gone
      [[ "$1" == includeif.gitdir:* && "$2" == "~/.gitconfig-"* ]] || return 1
      value="$HOME/${2#"~/"}"
      [ ! -e "$value" ] || grep -q "^# Generated by dotfiles" "$value"
      ;;
    *)
      # The settings of the module git, when the home had it before
      grep -qx "# Git Configuration" "$GITCONFIG_DST" &&
        value="$(git config --file "$DOTFILES_DIR/git/.gitconfig" --get "$1")" && [ "$value" = "$2" ]
      ;;
  esac
}

# move_git_setting <key> <dir> — append the foreign values of the key in
# <dir>/all to ~/.gitconfig.local, unless its last values are the same already
move_git_setting() {
  local key="$1" dir="$2" entry value values=()
  while IFS= read -r -d '' entry; do
    [ "${entry%%$'\n'*}" = "$key" ] || continue
    value=true # a key without "=" means true
    [[ "$entry" == *$'\n'* ]] && value="${entry#*$'\n'}"
    is_own_git_setting "$key" "$value" || values+=("$value")
  done < "$dir/all"
  [ ${#values[@]} -gt 0 ] || return 0
  # Both lists start with a separator, so only whole values compare equal. Git
  # exits with 1 when the key or the file is missing
  { printf '\0' && { git config --file "$HOME/.gitconfig.local" -z --get-all "$key" || [ $? = 1 ]; }; } \
    > "$dir/old" || return 1
  printf '\0%s' "${values[@]}" > "$dir/new" && printf '\0' >> "$dir/new" || return 1
  tail -c "$(wc -c < "$dir/new" | tr -d ' ')" "$dir/old" | cmp -s - "$dir/new" && return 0
  for value in "${values[@]}"; do
    git config --file "$HOME/.gitconfig.local" --add "$key" "$value" || return 1
  done
  [[ "$key" == *.*.* ]] && key="${key%%.*}.….${key##*.}"
  info "$key" "moved to ~/.gitconfig.local"
}

# move_git_settings — move every foreign setting; fails when one is not saved
move_git_settings() {
  # Split by bytes: in a UTF-8 locale bash 5 takes the NUL after an incomplete
  # character into the value
  local LC_ALL=C
  local dir entry key seen=$'\n' status=0
  dir="$(mktemp -d)" || return 1
  git config --file "$GITCONFIG_DST" --list -z > "$dir/all" || status=1
  while [ "$status" = 0 ] && IFS= read -r -d '' entry; do
    key="${entry%%$'\n'*}"
    [[ "$seen" == *$'\n'"$key"$'\n'* ]] && continue
    seen="$seen$key"$'\n'
    move_git_setting "$key" "$dir" || status=1
  done < "$dir/all"
  rm -rf "$dir"
  return "$status"
}

# git_local_loaded — true when git reads a setting from ~/.gitconfig.local
git_local_loaded() {
  # Outside any repo; names only, and they are not printed
  [[ "$(git -C / config --includes --show-origin --name-only --list 2> /dev/null)" == *"file:$HOME/.gitconfig.local"$'\t'* ]]
}

# ------------------------------------
# Keyboard layout (with the module keyboard-ua-ru)
# ------------------------------------
# The UA-RU layout is three links in ~/.config/xkb, where libxkbcommon looks
# first. It is chosen in the file that Omarchy's own menu writes. The choice is
# made once: what was there before is saved, and from then on the file is the
# user's. The saved file is empty when there was none, which means the same, and
# has ".tmp" in its name while the choice is being made or undone, so that an
# interrupted run is not taken for a choice of the user.
# A layout that is chosen but not linked has no keymap, so the choice comes after
# the links and goes before them.

# With rules/evdev and no types/dotfiles no layout at all has a keymap, not even
# us, so the rules are linked last and removed first
# shellcheck disable=SC2034  # used by the scripts that source this file
XKB_FILES="types/dotfiles symbols/ua_ru rules/evdev"
XKB_FILES_REMOVAL="rules/evdev symbols/ua_ru types/dotfiles"
KEYBOARD_CHOICE_FILE="$HOME/.config/omarchy/keyboard-layouts"
KEYBOARD_CHOICE_BEFORE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/keyboard-layouts.before"

# keyboard_compiles — true when xkbcli can build the layout, also before it is
# linked. rules/evdev is used for every layout: were it broken, none would work.
keyboard_compiles() {
  xkbcli compile-keymap --include "$DOTFILES_DIR/omarchy/xkb" --include-defaults --layout us,ua_ru \
    < /dev/null > /dev/null 2>&1
}

# xkb_linked <file> — true when this one of XKB_FILES is linked by install.sh
xkb_linked() { [ "$(readlink "$HOME/.config/xkb/$1")" = "$DOTFILES_DIR/omarchy/xkb/$1" ]; }

# xkb_ours <file> — the same, also when it was linked before this repo was moved
xkb_ours() { xkb_linked "$1" || moved_link "$HOME/.config/xkb/$1"; }

# keyboard_installed — true when install.sh chose the layout or linked any part of it
keyboard_installed() {
  local file
  if [ -f "$KEYBOARD_CHOICE_BEFORE" ] || [ -f "$KEYBOARD_CHOICE_BEFORE.tmp" ]; then return 0; fi
  for file in $XKB_FILES_REMOVAL; do
    if xkb_ours "$file"; then return 0; fi
  done
  return 1
}

# keyboard_choice — the file as Omarchy's menu writes it for these two layouts
keyboard_choice() { printf 'XKBLAYOUT=us,ua_ru\nXKBVARIANT=,\n'; }

# keyboard_choice_is_ours <file>
keyboard_choice_is_ours() { keyboard_choice | cmp -s - "$1"; }

# keyboard_choice_has_ua_ru <file> — true when ua_ru is in the list, in any place
keyboard_choice_has_ua_ru() {
  grep -Eqs '^[[:space:]]*XKBLAYOUT[[:space:]]*=(.*[^A-Za-z0-9_])?ua_ru([^A-Za-z0-9_]|$)' "$1"
}

# keyboard_choice_make <file> <before> — save the file and choose the layout
keyboard_choice_make() {
  local file="$1" before="$2" earlier="$1"
  mkdir -p "$(dirname "$file")" "$(dirname "$before")" || return 1
  if keyboard_choice_has_ua_ru "$file"; then
    # An earlier run was interrupted after its choice, or the state dir was lost.
    # The list stays as it is. Without a saved file it is nothing to go back to,
    # because the layout goes with the links.
    [ -f "$before.tmp" ] || : > "$before.tmp" || return 1
  else
    [ -f "$file" ] || earlier=/dev/null
    cat "$earlier" > "$before.tmp" || return 1
    if ! { [ -f "$file" ] || : > "$file"; } || ! stock_rewrite "$file" keyboard_choice; then
      [ -s "$file" ] || [ -L "$file" ] || rm -f "$file"
      rm -f "$before.tmp"
      return 1
    fi
  fi
  mv -f "$before.tmp" "$before"
}

# keyboard_choice_restore — put the earlier file back, unless the user has chosen
# something else since
keyboard_choice_restore() {
  local saved="$KEYBOARD_CHOICE_BEFORE.tmp"
  if [ -f "$KEYBOARD_CHOICE_BEFORE" ]; then mv -f "$KEYBOARD_CHOICE_BEFORE" "$saved" || return 1; fi
  if keyboard_choice_is_ours "$KEYBOARD_CHOICE_FILE"; then
    if [ -s "$saved" ]; then
      stock_rewrite "$KEYBOARD_CHOICE_FILE" cat "$saved"
    elif [ -L "$KEYBOARD_CHOICE_FILE" ]; then
      stock_rewrite "$KEYBOARD_CHOICE_FILE" true # empty, so that the link stays
    else
      rm -f "$KEYBOARD_CHOICE_FILE"
    fi || {
      [ ! -f "$saved" ] || mv -f "$saved" "$KEYBOARD_CHOICE_BEFORE"
      return 1
    }
  fi
  rm -f "$saved"
}

# hypr_reload — let a running Hyprland read the layout choice again
hypr_reload() {
  if [ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || ! command -v hyprctl > /dev/null; then return 0; fi
  hyprctl reload > /dev/null 2>&1
}
