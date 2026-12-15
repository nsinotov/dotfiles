# shellcheck shell=bash
# ===========================================
# lib/omarchy.sh — include lines and LazyVim extras of the module omarchy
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
