#!/usr/bin/env bash
# ===========================================
# omarchy.sh — checks of the module omarchy (Linux and macOS)
# ===========================================
# Runs install.sh in a temporary home that holds Omarchy's stock files
# (test/fixtures/omarchy). A version file stands in for Omarchy itself, and
# stubs that only log stand in for its command and for everything that could
# change the machine. Needs git and jq.

set -euo pipefail

# Start from an empty environment: an exported setting of the real shell, such
# as XDG_CONFIG_HOME or DOTFILES_LOCAL_DIRS, must not reach the scripts
if [ -z "${OMARCHY_TEST_CLEAN:-}" ]; then
  exec env -i OMARCHY_TEST_CLEAN=1 PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" "$BASH" "$0"
fi

REPO="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$REPO/test/fixtures/omarchy"
TMP="$(mktemp -d)"
LOG="$TMP/output.log"
trap 'rm -rf "$TMP"' EXIT

step() { printf '\n\033[1;34m== %s ==\033[0m\n' "$1"; }
pass() { printf '\033[1;32m✓ %s\033[0m\n' "$1"; }
# The output of the last script run explains most failures
die() {
  [ -f "$LOG" ] && cat "$LOG" >&2
  printf '\033[1;31m✗ %s\033[0m\n' "$1" >&2
  exit 1
}

# ------------------------------------
# Stand-ins and helpers
# ------------------------------------

mkdir "$TMP/bin"
# Stubs record the call in $CALLS: omarchy its arguments, the others also their name
printf '#!/bin/sh\necho "$*" >> "$CALLS"\n' > "$TMP/bin/omarchy"
for tool in brew apt-get sudo chsh curl xcode-select; do
  printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$tool" > "$TMP/bin/$tool"
done
chmod +x "$TMP"/bin/*
# Linked after the chmod, which would follow the links to the real tools
for tool in jq git tmux nvim; do
  tool_path="$(command -v "$tool")" && ln -s "$tool_path" "$TMP/bin/$tool"
done
echo "4.6.1" > "$TMP/version"

# new_home — switch to a fresh home with the stock files, on a fake Omarchy
new_home() {
  PATH="$TMP/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  HOME="$(mktemp -d "$TMP/home.XXXXXX")"
  CALLS="$HOME.calls"
  OMARCHY_VERSION_FILE="$TMP/version"
  export HOME CALLS PATH OMARCHY_VERSION_FILE
  : > "$CALLS"
  cp -R "$FIXTURES/.bashrc" "$FIXTURES/.config" "$HOME/"
}

# config <modules> — write config.sh; its project and Claude account reach every
# rule of missing_requirements
config() {
  mkdir -p "$HOME/.config/dotfiles"
  cat > "$HOME/.config/dotfiles/config.sh" <<CONFIG
GIT_USER_NAME="CI Tester"
GIT_USER_EMAIL="ci@example.com"
DOTFILES_MODULES="$1"
PROJECT_1_NAME=acme
PROJECT_1_DIR="$HOME/acme"
PROJECT_1_GIT_EMAIL="acme@example.com"
PROJECT_1_TMUX_WINDOWS="bash:1 code:1"
CLAUDE_ACCOUNT_1_NAME=work
CONFIG
}

# run_install — run install.sh; every prompt gets "no"
run_install() { "$BASH" "$REPO/install.sh" < /dev/null; }

# snapshot — checksum of every file in the home, without install.sh's own backups
snapshot() {
  (cd "$HOME" && find . -path ./.config/dotfiles/backups -prune -o -type f -exec cksum {} + | sort -k 3)
}

# mode_and_inode <file> — changes when the file was replaced instead of written to
mode_and_inode() { ls -li "$1" | awk '{ print $1, $2 }'; }

# failing <tool> <shell code> — put a stub that runs the code before the real
# tool in front of PATH; new_home removes it again
failing() {
  mkdir -p "$HOME.stubs"
  printf '#!/bin/sh\n%s\nPATH="${PATH#*:}"\nexec %s "$@"\n' "$2" "$1" > "$HOME.stubs/$1"
  chmod +x "$HOME.stubs/$1"
  case "$PATH" in "$HOME.stubs:"*) ;; *) PATH="$HOME.stubs:$PATH" ;; esac
}

# ------------------------------------
# Checks
# ------------------------------------

step "Module rules"
new_home
config "omarchy cli claude mermaid"
run_install > "$LOG" 2>&1 || die "install failed"
if grep -q "needs module" "$LOG"; then die "omarchy must cover zsh, tmux, nvim and git"; fi
if grep -Eq '^(brew|xcode-select)' "$CALLS"; then die "Omarchy must take the Linux paths"; fi
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
if grep -q "REQUIRES" "$LOG"; then die "check.sh asks for a covered module"; fi
pass "omarchy covers zsh, tmux, nvim and git"

echo 'GIT_USER_EMAIL="your@email.com"' >> "$HOME/.config/dotfiles/config.sh"
if run_install > "$LOG" 2>&1; then die "the placeholder git identity was accepted"; fi
grep -q "Git identity not set" "$LOG" || die "the error does not name the git identity"
pass "omarchy needs the git identity"

for module in zsh git tmux nvim starship sesh ghostty aerospace hyprmac; do
  config "omarchy $module"
  if run_install > "$LOG" 2>&1; then die "omarchy + $module must be an error"; fi
  grep -q "omarchy.*conflicts.*$module" "$LOG" || die "the error does not name omarchy and $module"
done
pass "omarchy with a module it replaces is an error"

step "Omarchy without the module"
config "cli"
run_install > "$LOG" 2>&1 || die "install failed without the module"
grep -q "needs module 'zsh'" "$LOG" || die "zsh is covered although the module omarchy is off"
echo 'GIT_USER_EMAIL="your@email.com"' >> "$HOME/.config/dotfiles/config.sh"
run_install > "$LOG" 2>&1 || die "the git identity is required although git and omarchy are off"
pass "nothing is covered while the module is off"

step "Outside Omarchy"
config "omarchy cli"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "must not fail elsewhere"
grep -q "omarchy.*skipped" "$LOG" || die "no message outside Omarchy"
grep -q "needs module 'zsh'" "$LOG" || die "omarchy covers zsh outside Omarchy"
if [ "$(uname -s)" = Darwin ]; then
  grep -q '^xcode-select' "$CALLS" || die "a normal macOS run must take the macOS paths"
fi
OMARCHY_VERSION_FILE=/nonexistent "$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "REQUIRES: projects needs module 'zsh'" "$LOG" || die "check.sh covers zsh outside Omarchy"
config "omarchy"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "must not fail as the only module"
# No conflict either: the module is dropped before that check
config "omarchy tmux"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "omarchy + tmux must not fail elsewhere"
grep -q "omarchy.*skipped" "$LOG" || die "no message outside Omarchy with tmux"
pass "the module is skipped with a message"

mark="dotfiles: added by install.sh (next line)"
included=".bashrc .config/tmux/tmux.conf .config/ghostty/config .config/hypr/bindings.lua"
bash_line='if [ -f "'$REPO'/omarchy/bashrc.sh" ]; then source "'$REPO'/omarchy/bashrc.sh"; fi'
tmux_line='source-file -q "'$REPO'/omarchy/tmux.conf"'

step "Include lines"
new_home
config "omarchy cli keyboard-ua-ru"
printf 'last line without newline' >> "$HOME/.config/tmux/tmux.conf"
chmod 600 "$HOME/.bashrc"
for f in $included; do mode_and_inode "$HOME/$f"; done > "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
for f in $included; do
  [ "$(grep -c "$mark" "$HOME/$f")" = 1 ] || die "$f: no include"
  [ ! -L "$HOME/$f" ] || die "$f became a link"
  cmp "$FIXTURES/$f" "$(find "$HOME/.config/dotfiles/backups" -path "*/omarchy/$f")" 2> /dev/null ||
    [ "$f" = .config/tmux/tmux.conf ] || die "$f was not backed up"
done
for f in $included; do mode_and_inode "$HOME/$f"; done > "$TMP/b"
cmp "$TMP/a" "$TMP/b" || die "a stock file was replaced or has another mode"
[ "$(tail -n 2 "$HOME/.bashrc")" = "# $mark
$bash_line" ] || die ".bashrc: wrong include"
[ "$(tail -n 2 "$HOME/.config/tmux/tmux.conf")" = "# $mark
$tmux_line" ] || die "tmux.conf: wrong include"
[ "$(tail -n 2 "$HOME/.config/ghostty/config")" = "# $mark
config-file = ?\"$REPO/terminal/ghostty/keyboard-ua-ru\"" ] || die "ghostty: wrong include"
[ "$(tail -n 2 "$HOME/.config/hypr/bindings.lua")" = "-- $mark
if io.open(\"$REPO/omarchy/hypr-bindings.lua\") then dofile(\"$REPO/omarchy/hypr-bindings.lua\") end" ] ||
  die "bindings.lua: wrong include"
grep -qx 'last line without newline' "$HOME/.config/tmux/tmux.conf" || die "the last line was joined"
# .bashrc ends with the include: a failure there would mark every new prompt
tail -n 1 "$HOME/.bashrc" | sed "s|$REPO|/gone|g" > "$TMP/bashrc"
"$BASH" --noprofile --norc -c '. "$1"' _ "$TMP/bashrc" > "$LOG" 2>&1 || die ".bashrc fails when its target is missing"
[ ! -s "$LOG" ] || die ".bashrc is not silent when its target is missing"
pass "one marked line at the end of each stock file"

snapshot > "$TMP/a"
run_install > "$LOG" 2>&1 || die "the second install failed"
snapshot > "$TMP/b"
cmp "$TMP/a" "$TMP/b" || die "the second run changed a file"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
[ "$(grep -c "OK: .*include line" "$LOG")" = 4 ] || die "check.sh does not report four healthy includes"
if grep -Eq "LOST|STALE" "$LOG"; then die "check.sh finds a problem in a healthy install"; fi
pass "a second run changes nothing"

step "Lost, stale and missing"
cp "$FIXTURES/.config/tmux/tmux.conf" "$HOME/.config/tmux/tmux.conf" # omarchy refresh tmux
sed -i.x "s|$REPO|/old/place|g" "$HOME/.bashrc"
printf 'alias mine=true' >> "$HOME/.bashrc" # my own last line, without a newline
rm "$HOME/.config/ghostty/config"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "LOST.*tmux.conf" "$LOG" || die "check.sh misses the lost line"
grep -q "STALE.*bashrc" "$LOG" || die "check.sh misses the stale line"
grep -q "MISSING.*ghostty/config" "$LOG" || die "check.sh misses the missing file"
run_install > "$LOG" 2>&1 || die "install failed"
grep -q "ghostty/config.*not found" "$LOG" || die "install.sh does not report the missing file"
[ ! -e "$HOME/.config/ghostty/config" ] || die "a missing stock file was created"
grep -qxF "$tmux_line" "$HOME/.config/tmux/tmux.conf" || die "the lost line was not restored"
if grep -q /old/place "$HOME/.bashrc"; then die "stale line kept"; fi
{ cat "$FIXTURES/.bashrc"; printf '# %s\n%s\nalias mine=true' "$mark" "$bash_line"; } > "$TMP/a"
cmp "$TMP/a" "$HOME/.bashrc" || die "the stale line was not replaced in its place"
pass "reported by check.sh, repaired by install.sh"

step "A module that is turned off loses its line"
new_home
config "omarchy cli keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
config "omarchy cli"
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$FIXTURES/.config/hypr/bindings.lua" "$HOME/.config/hypr/bindings.lua" || die "bindings.lua keeps the keyboard line"
cmp "$FIXTURES/.config/ghostty/config" "$HOME/.config/ghostty/config" || die "ghostty keeps the keyboard line"
grep -q "$mark" "$HOME/.bashrc" || die ".bashrc lost its line with the keyboard module"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
if grep -Eq "LOST|bindings.lua" "$LOG"; then die "check.sh asks for the line of a disabled module"; fi
config "cli"
run_install > "$LOG" 2>&1 || die "install failed"
for f in $included; do cmp "$FIXTURES/$f" "$HOME/$f" || die "$f keeps a line after omarchy was removed"; done
grep -q "bashrc.*module omarchy disabled" "$LOG" || die "the removal is not reported"
run_install > "$LOG" 2>&1 || die "install failed"
if grep -Eq "bashrc|tmux.conf" "$LOG"; then die "a home without includes is mentioned"; fi
pass "keyboard-ua-ru and omarchy, each on the next run"

step "uninstall.sh restores the stock files"
new_home
config "omarchy cli keyboard-ua-ru"
printf 'last line without newline' >> "$HOME/.config/tmux/tmux.conf"
run_install > "$LOG" 2>&1 || die "install failed"
config "cli" # whatever the modules are now
sed -i.x "s|$REPO|/old/place|g" "$HOME/.config/ghostty/config"
snapshot > "$TMP/a"
"$BASH" "$REPO/uninstall.sh" --dry-run > "$LOG" 2>&1 || die "uninstall --dry-run failed"
[ "$(grep -c "would remove the include line" "$LOG")" = 4 ] || die "uninstall --dry-run does not name the includes"
snapshot > "$TMP/b"
cmp "$TMP/a" "$TMP/b" || die "uninstall --dry-run changed a file"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
for f in .bashrc .config/ghostty/config .config/hypr/bindings.lua; do
  cmp "$FIXTURES/$f" "$HOME/$f" || die "uninstall left traces in $f"
done
{ cat "$FIXTURES/.config/tmux/tmux.conf"; echo 'last line without newline'; } > "$TMP/a"
cmp "$TMP/a" "$HOME/.config/tmux/tmux.conf" || die "only the added newline may stay in tmux.conf"
pass "byte for byte"

step "Only my own line is removed with the marker"
new_home
config "omarchy cli"
# A foreign line under the marker, one that is not UTF-8, a marker twice, and
# one at the very end; nothing else of the file may go
printf '%s\n' "# $mark" 'export KEEP=1' "# $mark" "# $mark" "$bash_line" > "$HOME/.bashrc"
printf 'echo "caf\351"\r\n  # %s\n# %s' "$mark" "$mark" >> "$HOME/.bashrc"
run_install > "$LOG" 2>&1 || die "install failed"
printf '%s\n' "# $mark" "$bash_line" 'export KEEP=1' > "$TMP/a"
printf 'echo "caf\351"\r\n  # %s\n' "$mark" >> "$TMP/a"
cmp "$TMP/a" "$HOME/.bashrc" || die "the repair lost a line or left a second marker"
# My line edited by hand is the user's line from then on
printf '%s\n' "# $mark" "$tmux_line # edited" > "$HOME/.config/tmux/tmux.conf"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ "$(cat "$HOME/.config/tmux/tmux.conf")" = "$tmux_line # edited" ] || die "uninstall removed a foreign line"
pass "foreign lines stay"

step "Lines that are not UTF-8, in a UTF-8 locale"
# bash 5 reads an incomplete character together with the newline after it
utf8="$(locale -a | grep -iE '^(C|en_US)\.utf-?8$')" || die "no UTF-8 locale to test with"
utf8="${utf8%%$'\n'*}"
new_home
config "omarchy cli"
printf '# caf\351\n' > "$HOME/.bashrc"
printf '# caf\351\n# %s\n%s\n' "$mark" "$tmux_line" > "$HOME/.config/tmux/tmux.conf"
cp "$HOME/.config/tmux/tmux.conf" "$TMP/b"
LC_ALL="$utf8" run_install > "$LOG" 2>&1 || die "install failed"
printf '# caf\351\n# %s\n%s\n' "$mark" "$bash_line" > "$TMP/a"
cmp "$TMP/a" "$HOME/.bashrc" || die "the include is wrong after a last line that is not UTF-8"
cmp "$TMP/b" "$HOME/.config/tmux/tmux.conf" || die "the marker is missed under a line that is not UTF-8"
LC_ALL="$utf8" "$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
printf '# caf\351\n' > "$TMP/a"
for f in .bashrc .config/tmux/tmux.conf; do
  cmp "$TMP/a" "$HOME/$f" || die "uninstall left traces in $f next to a line that is not UTF-8"
done
pass "split and restored like any other line"

step "A symlinked stock file stays a symlink"
new_home
config "omarchy cli"
mkdir "$HOME/own"
mv "$HOME/.bashrc" "$HOME/own/bashrc"
ln -s own/bashrc "$HOME/.bashrc"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(readlink "$HOME/.bashrc")" = own/bashrc ] || die "install.sh replaced the link"
grep -qxF "$bash_line" "$HOME/own/bashrc" || die "the target of the link has no include"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ "$(readlink "$HOME/.bashrc")" = own/bashrc ] || die "uninstall.sh replaced the link"
cmp "$FIXTURES/.bashrc" "$HOME/own/bashrc" || die "uninstall left traces in the target"
pass "the target is changed, the link is kept"

step "A failed write keeps the stock file"
new_home
config "omarchy cli"
failing mktemp 'exit 1'
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$FIXTURES/.bashrc" "$HOME/.bashrc" || die ".bashrc changed without a temp file"
grep -q "bashrc.*could not be written" "$LOG" || die "a failed write is not reported"
new_home
config "omarchy cli"
failing cp 'case "$2" in */old) exit 1 ;; esac' # e.g. an unreadable file
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$FIXTURES/.bashrc" "$HOME/.bashrc" || die ".bashrc changed although it could not be read"
new_home
config "omarchy cli"
# The first write into each file stops half-way, like on a full disk
failing cat 'case "$1" in */new) head -c 10 "$1"; exit 1 ;; esac'
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$FIXTURES/.bashrc" "$HOME/.bashrc" || die ".bashrc is half-written"
grep -q "bashrc.*could not be written" "$LOG" || die "a half write is not reported"
# The original cannot be put back either: it must survive somewhere
new_home
config "omarchy cli"
failing cat 'case "$1" in */new | */old) head -c 10 "$1"; exit 1 ;; esac'
run_install > "$LOG" 2>&1 || die "install failed"
kept="$(sed -n 's/.*bashrc is damaged, its original is //p' "$LOG")"
cmp "$FIXTURES/.bashrc" "$kept" || die "the original of .bashrc is lost"
sed -n 's/.*its original is \(.*\)\/old$/\1/p' "$LOG" | while IFS= read -r f; do rm -rf "$f"; done
new_home
config "omarchy cli"
failing cat 'case "$1" in */new) kill -INT $$; kill -TERM $$; kill -HUP $$ ;; esac' # Ctrl+C during the write
run_install > "$LOG" 2>&1 || die "install failed"
grep -qxF "$bash_line" "$HOME/.bashrc" || die "a signal stopped the write"
pass "the file is complete or unchanged"

step "Dry run and other systems"
new_home
config "omarchy cli keyboard-ua-ru"
rm "$HOME/.config/hypr/bindings.lua"
snapshot > "$TMP/a"
"$BASH" "$REPO/install.sh" --dry-run > "$LOG" 2>&1 < /dev/null || die "the dry run failed"
for f in .bashrc .config/tmux/tmux.conf .config/ghostty/config; do
  grep -q "$mark" "$REPO/build/$f" || die "build/$f has no include"
done
grep -q "hypr/bindings.lua.*not found" "$LOG" || die "the dry run does not report the missing file"
snapshot > "$TMP/b"
cmp "$TMP/a" "$TMP/b" || die "the dry run changed a file in the home"
[ ! -e "$REPO/build/.config/hypr/bindings.lua" ] || die "the dry run made up a stock file"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "install failed"
for f in .bashrc .config/tmux/tmux.conf .config/ghostty/config; do
  if grep -q "$f" "$LOG"; then die "$f is mentioned outside Omarchy"; fi
  cmp "$FIXTURES/$f" "$HOME/$f" || die "$f changed in a dry run or outside Omarchy"
done
run_install > "$LOG" 2>&1 || die "install failed"
cp "$HOME/.bashrc" "$TMP/a"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "install failed"
cmp "$TMP/a" "$HOME/.bashrc" || die "an existing include was changed outside Omarchy"
config "cli"
"$BASH" "$REPO/install.sh" --dry-run > "$LOG" 2>&1 < /dev/null || die "the dry run failed"
cmp "$TMP/a" "$HOME/.bashrc" || die "the dry run removed the include of a disabled module"
pass "only build/ changes in a dry run, nothing outside Omarchy"

printf '\n\033[1;32mAll Omarchy checks passed.\033[0m\n'
