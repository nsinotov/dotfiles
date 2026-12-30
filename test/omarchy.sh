#!/usr/bin/env bash
# ===========================================
# omarchy.sh — checks of the module omarchy (Linux and macOS)
# ===========================================
# Runs install.sh in a temporary home that holds Omarchy's stock files
# (test/fixtures/omarchy). A version file stands in for Omarchy itself, and
# stubs that only log stand in for its command and for everything that could
# change the machine. Needs git, jq and tmux; without nvim or xkbcli its checks are
# skipped.

# shellcheck disable=SC2088  # "~" in messages is display text, not a path

set -euo pipefail

# Start from an empty environment: an exported setting of the real shell, such
# as XDG_CONFIG_HOME or DOTFILES_LOCAL_DIRS, must not reach the scripts
if [ -z "${OMARCHY_TEST_CLEAN:-}" ]; then
  exec env -i OMARCHY_TEST_CLEAN=1 PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" "$BASH" "$0"
fi

REPO="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$REPO/test/fixtures/omarchy"
TMP="$(cd "$(mktemp -d)" && pwd -P)" # git compares real paths; macOS's temp dir is behind a link
LOG="$TMP/output.log"
# A tmux server of its own: the default socket lives in the temp dir
mkdir "$TMP/t"
export TMUX_TMPDIR="$TMP/t" SHELL=/bin/sh
cleanup() {
  local pid
  # Only children of this script that still run, so never a reused PID
  for pid in $(jobs -rp); do kill "$pid" 2> /dev/null || true; done
  # By its path, so this can never be the user's server
  tmux -S "$TMP/t/tmux-$(id -u)/default" kill-server 2> /dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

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
for tool in brew apt-get sudo chsh curl xcode-select hyprctl; do
  printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$tool" > "$TMP/bin/$tool"
done
chmod +x "$TMP"/bin/*
# Linked after the chmod, which would follow the links to the real tools
for tool in jq git tmux nvim; do
  tool_path="$(command -v "$tool")" && ln -s "$tool_path" "$TMP/bin/$tool"
done
echo "4.6.1" > "$TMP/version"
export XKB_CONFIG_EXTRA_PATH="$FIXTURES/etc-xkb" # stands in for /etc/xkb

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

# in_bash <code> — run the code in an interactive bash, which reads ~/.bashrc
in_bash() { OMARCHY_PATH="$TMP/omarchy" "$BASH" -i -c "$1" < /dev/null; }

# eventually <command> — wait until it succeeds, five seconds at most
eventually() {
  for _ in $(seq 25); do
    "$@" && return 0
    sleep 0.2
  done
  return 1
}

# A stand-in for gh, on PATH only where a test puts $TMP/gh there. It answers
# `api .../issues/<n>`, `api .../issues/<n>/comments`, `api .../pulls/<n>/reviews`
# (reviews-<n>.json), `api .../pulls/<n>/comments` (pull-comments-<n>.json), `api user` (user.json),
# `api graphql ... -F n=<n>` (the PRs linked to issue <n>, linked-<n>.json),
# `pr view <n>` (pr-view-<n>.json) and `pr list --head <branch>` (from
# pr-<branch>.json, or pr-<state>-<branch>.json with --state open or all) from
# the JSON files in $GH_DATA through the --jq filter it gets, and logs each call
# with its directory. A file $GH_DATA/fail makes every call fail with its text,
# $GH_DATA/fail-pr only the calls `pr`.
mkdir "$TMP/gh"
cat > "$TMP/gh/gh" <<'GH'
#!/bin/sh
echo "$PWD: gh $*" >> "$GH_DATA/calls"
if [ -e "$GH_DATA/fail" ]; then cat "$GH_DATA/fail" >&2; exit 1; fi
if [ "$1" = pr ] && [ -e "$GH_DATA/fail-pr" ]; then cat "$GH_DATA/fail-pr" >&2; exit 1; fi
file="" filter="." head="" state=""
case "$1 $2" in
  "api "*/pulls/*/comments | "api "*/reviews)
    file="${2%/*}"
    case "$2" in */reviews) file="$GH_DATA/reviews-${file##*/}.json" ;; *) file="$GH_DATA/pull-comments-${file##*/}.json" ;; esac
    [ -e "$file" ] || file="$GH_DATA/none.json"
    ;;
  "api "*/comments)
    file="${2%/comments}"
    file="$GH_DATA/comments-${file##*/}.json"
    [ -e "$file" ] || file="$GH_DATA/none.json"
    ;;
  "api user") file="$GH_DATA/user.json" ;;
  "api graphql")
    for arg; do case "$arg" in n=*) file="$GH_DATA/linked-${arg#n=}.json" ;; esac; done
    [ -e "$file" ] || file="$GH_DATA/linked-none.json"
    ;;
  "api "*) file="$GH_DATA/issue-${2##*/}.json" ;;
  "pr view") file="$GH_DATA/pr-view-$3.json" ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter="$2"; shift ;;
    --head) head="$2"; shift ;;
    --state) state="$2"; shift ;;
  esac
  shift
done
if [ -n "$head" ]; then
  file="$GH_DATA/pr-$head.json"
  [ "$state" != open ] && [ "$state" != all ] || file="$GH_DATA/pr-$state-$head.json"
  [ -e "$file" ] || file="$GH_DATA/none.json"
fi
[ -e "$file" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
exec jq -r "$filter" "$file"
GH
chmod +x "$TMP/gh/gh"
export GH_DATA="$TMP/gh-data"
mkdir "$GH_DATA"
echo '[]' > "$GH_DATA/none.json"
echo '{"login": "ci-user"}' > "$GH_DATA/user.json"
# linked <n> <pr>... — the open PRs GitHub links to issue <n>, each "<number>
# <login> <association> <state> [<owner/repo>]", of acme/core unless given
linked() {
  local n="$1" line
  shift
  for line; do printf '%s\n' "$line"; done | jq -R -s --arg n "$n" '{data: {repository: {issue: {
    closedByPullRequestsReferences: {nodes: [split("\n")[] | select(. != "") | split(" ") |
      {number: (.[0] | tonumber), author: {login: .[1]}, authorAssociation: .[2], state: .[3],
       url: "https://github.com/\(.[4] // "acme/core")/pull/\(.[0])"}]},
    timelineItems: {filteredCount: 0, nodes: []}}}}}' > "$GH_DATA/linked-$n.json"
}
linked none
# mentioned <n> <older> <pr>... — the PRs that mention issue <n>, in the order of
# the references and as linked takes them, after its linked PRs; an issue
# mentions it too, and <older> more references are not in the answer
mentioned() {
  local n="$1" older="$2" line
  shift 2
  [ -e "$GH_DATA/linked-$n.json" ] || linked "$n"
  for line; do printf '%s\n' "$line"; done | jq -R -s --argjson older "$older" --slurpfile all "$GH_DATA/linked-$n.json" '
    [{source: {}}, (split("\n")[] | select(. != "") | split(" ") |
      {source: {number: (.[0] | tonumber), author: {login: .[1]}, authorAssociation: .[2], state: .[3],
       url: "https://github.com/\(.[4] // "acme/core")/pull/\(.[0])"}})] as $nodes
    | $all[0] | .data.repository.issue.timelineItems = {filteredCount: (($nodes | length) + $older), nodes: $nodes}' \
    > "$TMP/mentioned.json"
  mv "$TMP/mentioned.json" "$GH_DATA/linked-$n.json"
}

# What my files meet in Omarchy's rc: an alias bash expands while it reads a
# function (cd as in Omarchy, with zoxide), an editor and a late ~/.local/bin
mkdir -p "$TMP/omarchy/default/bash"
cat > "$TMP/omarchy/default/bash/rc" <<'RC'
alias ls='eza -lh'
alias cd=zd
zd() {
  echo "zd $*" >> "$CALLS"
  if [ $# = 0 ]; then builtin cd ~; elif [ -d "$1" ]; then builtin cd "$1"; else z "$@"; fi
}
export EDITOR=stock-editor
PATH="$PATH:$HOME/.local/bin"
RC

# Shell code for tests of the port commands: whatever they find, no signal
# leaves for a process that is not in $killable
bounded_kill='
kill() {
  local arg
  for arg in "$@"; do
    case " -0 -9 $killable " in
      *" $arg "*) ;;
      *) echo "refused kill $*" >> "$CALLS"; return 1 ;;
    esac
  done
  builtin kill "$@"
}
'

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
if grep -Eq "LOST|hypr/bindings.lua" "$LOG"; then die "check.sh asks for the line of a disabled module"; fi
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

step "Commands load in bash"
new_home
config "omarchy cli claude media"
mkdir -p "$HOME/.local/bin" "$HOME/bin" "$HOME/path-a" "$HOME/path-b" "$HOME/.config/dotfiles/local/bin"
cat >> "$HOME/.config/dotfiles/config.sh" <<'CONFIG'
PROJECT_1_WT_REPO="$HOME/acme/core"
PROJECT_1_WT_INSTALL="touch installed"
PROJECT_1_WT_STOP='echo "stop $WT_PROJECT $WT_BRANCH $WT_PATH $WT_REPO $PWD" >> ~/wt-hooks.log && test ! -e ~/wt-stop-fails'
PROJECT_1_TMUX_WINDOWS="bash:2:tiled code:1"
PROJECT_1_APP="echo \"it's the app\""
PROJECT_1_AGENT=ci-agent
CLAUDE_TASK_PROMPT='Plan {url} {lang}: "say" $(touch ~/prompt-ran) `touch ~/prompt-ran` it'\''s {url}
on two lines'
WT_AFTER_NEW='echo "after $WT_PROJECT $WT_BRANCH $WT_PATH $WT_REPO $PWD" >> ~/wt-hooks.log && test ! -e ~/after-new-fails'
WT_BEFORE_DONE='echo "before $WT_PROJECT $WT_BRANCH $WT_PATH $WT_REPO $PWD" >> ~/wt-hooks.log && test ! -e ~/before-done-fails'
PROJECT_2_NAME=shop
PROJECT_2_APP="show-args app"
PROJECT_2_APP_PORT=3001
PROJECT_2_API="show-args api"
PROJECT_2_API_PORT=3002
PROJECT_2_TEST="show-args test"
PROJECT_2_PRETEST="test ! -e ~/pretest-fails"
PROJECT_3_NAME=site
PROJECT_3_APP="show-args site"
PROJECT_3_APP_PORT=3003
CLAUDE_ACCOUNT_1_SECRET_ENV="CI_ACCOUNT_TOKEN=CI_CLAUDE_TOKEN"
CI_PUBLIC_ONE=one
CI_PUBLIC_TWO=two
DOTFILES_EXPORT="CI_PUBLIC_ONE CI_PUBLIC_TWO"
DOTFILES_PATH="$HOME/path-a $HOME/missing $HOME/path-b"
CONFIG
echo 'CI_CLAUDE_TOKEN=claude-secret-value' > "$HOME/.config/dotfiles/.secrets"
printf '#!/bin/sh\nprintf "<%%s>" "$@"\n' > "$HOME/path-a/show-args"
# The agent of acme-task records where it runs, how many arguments it got and the first
cat > "$HOME/path-a/ci-agent" <<'AGENT'
#!/bin/sh
printf '%s\n%s\n%s' "$PWD" "$#" "$1" > "$HOME/agent.new"
mv "$HOME/agent.new" "$HOME/agent"
AGENT
# A Claude account: ci-agent that also records its own name and all its arguments
printf '#!/bin/sh\necho claude-ci > "$HOME/account"\nprintf "%%s\\n" "$@" > "$HOME/account-args"\nexec ci-agent "$@"\n' > "$HOME/path-a/claude-ci"
chmod +x "$HOME/path-a/show-args" "$HOME/path-a/ci-agent" "$HOME/path-a/claude-ci"
echo 'ci-local() { cd ~; }' > "$HOME/.config/dotfiles/local/ci.sh"
echo 'touch "$HOME/hook-sourced"' > "$HOME/.config/dotfiles/local/install.sh"
printf '#!/bin/sh\necho "claude ${CLAUDE_CONFIG_DIR##*/} $CI_ACCOUNT_TOKEN $*"\n' > "$HOME/.config/dotfiles/local/bin/claude"
chmod +x "$HOME/.config/dotfiles/local/bin/claude"
run_install > "$LOG" 2>&1 || die "install failed"
grep -q 'source ~/.bashrc' "$LOG" || die "install.sh does not name ~/.bashrc at the end"
for c in dotfiles gs gamend tmux-session claude claude-work acme-app acme-wt-new acme-wt-done acme-wt-ls \
  acme-task acme-task-clean compress-pdf ci-local; do
  in_bash "type $c" > "$LOG" 2>&1 || die "$c is not defined in bash"
done
for c in shop-task shop-task-clean; do
  if in_bash "type $c" > "$LOG" 2>&1; then die "$c exists, although shop has no WT_REPO"; fi
done
in_bash "dotfiles tmux-session" > "$LOG" 2>&1 || die "dotfiles failed"
grep -q '^tmux-session ' "$LOG" || die "dotfiles hides the tmux commands"
[ "$(in_bash acme-app 2> "$LOG")" = "it's the app" ] || die "a project alias broke"
[[ "$(in_bash 'claude a "b c"' 2> "$LOG")" == *"claude .claude-work claude-secret-value a b c" ]] ||
  die "the default account does not get its config dir, secret and arguments"
[ ! -e "$HOME/hook-sourced" ] || die "bash sourced the local install.sh hook"
pass "static, generated and local commands"

# compress-pdf with a stand-in for Ghostscript that logs its input and writes its output
pdf="$HOME.pdf"
mkdir -p "$pdf/bin" "$pdf/work/sub"
cat > "$pdf/bin/gs" <<'EOF'
#!/bin/sh
for arg; do
  case "$arg" in
    -sOutputFile=*) out="${arg#-sOutputFile=}" ;;
    -*) ;;
    *) printf '%s\n' "$arg" >> "$GS_LOG" ;;
  esac
done
echo compressed > "$out"
EOF
chmod +x "$pdf/bin/gs"
pdf_names=('a$(touch pwned).pdf' "it's \"q\".pdf" sub/b.pdf)
for name in "${pdf_names[@]}"; do echo original > "$pdf/work/$name"; done
(cd "$pdf/work" && GS_LOG="$pdf/gs.log" in_bash "PATH='$pdf/bin':\$PATH; compress-pdf") > "$LOG" 2>&1 ||
  die "compress-pdf failed in bash"
[ -z "$(find "$pdf" -name pwned)" ] || die "compress-pdf ran a command from a file name in bash"
[ "$(sed 's|^\.//*||' "$pdf/gs.log" | sort)" = "$(printf '%s\n' "${pdf_names[@]}" | sort)" ] ||
  die "Ghostscript did not get each name as it is in bash: $(cat "$pdf/gs.log")"
for name in "${pdf_names[@]}"; do
  [ "$(cat "$pdf/work/$name")" = compressed ] || die "$name was not replaced by its compressed copy in bash"
done
[ -z "$(find "$pdf/work" -name '*-compressed.pdf')" ] || die "compress-pdf left a temp file in bash"
pass "compress-pdf takes each file name as it is"

# With zoxide, Omarchy's cd may jump to another directory than the one named
for c in acme-wt-new acme-wt-done acme-task acme-task-clean _dev_old _task_start _task_clean tmux-session; do
  in_bash "declare -f $c" > "$LOG" 2>&1 || die "$c is not a function"
  if grep -qw zd "$LOG"; then die "Omarchy's alias for cd got into $c"; fi
done
in_bash 'declare -f ci-local' > "$LOG" 2>&1
grep -qw zd "$LOG" || die "a local file does not see Omarchy's aliases"
: > "$CALLS"
in_bash 'cd ~/path-a' > "$LOG" 2>&1
grep -qx "zd $HOME/path-a" "$CALLS" || die "Omarchy's aliases are off at the prompt"
"$BASH" --noprofile --norc -c '. "$1"; ! shopt -q expand_aliases' _ "$REPO/omarchy/bashrc.sh" > "$LOG" 2>&1 ||
  die "aliases were turned on in a shell that had them off"
pass "Omarchy's aliases stay out of my functions and work at the prompt"

local_bin="$HOME/.config/dotfiles/local/bin"
bash_path="$(in_bash 'echo "$PATH"' 2> "$LOG")"
[[ "$bash_path" == "$HOME/.local/bin:$HOME/bin:$local_bin:$HOME/path-a:$HOME/path-b:$TMP/bin:"* ]] ||
  die "PATH order: $bash_path"
[ "$(tr ':' '\n' <<< "$bash_path" | grep -cxF "$HOME/.local/bin")" = 1 ] || die "~/.local/bin is on PATH twice"
in_bash env > "$LOG" 2>&1
grep -qx 'CI_PUBLIC_ONE=one' "$LOG" || die "the first name in DOTFILES_EXPORT was not exported"
grep -qx 'CI_PUBLIC_TWO=two' "$LOG" || die "the second name in DOTFILES_EXPORT was not exported"
if grep -Eq 'claude-secret-value|^DOTFILES_MODULES=' "$LOG"; then die "an unlisted variable was exported"; fi
if grep -r --exclude=.secrets 'claude-secret-value' "$HOME"; then die "a secret is in another file than .secrets"; fi
grep -qx 'EDITOR=stock-editor' "$LOG" || die "Omarchy's editor was replaced"
pass "PATH order, and only DOTFILES_EXPORT is exported"

# .bashrc ends with my line: another status would mark the first prompt
echo 'return 1' > "$HOME/.config/dotfiles/local/zz.sh"
[ "$(in_bash '. ~/.bashrc; echo $?' 2> "$LOG")" = 0 ] || die "a failing local file reaches the prompt"
mv "$HOME/.aliases.d" "$HOME/.config/dotfiles" "$TMP/"
"$BASH" --noprofile --norc -c '. "$1"' _ "$REPO/omarchy/bashrc.sh" > "$LOG" 2>&1 || die "bashrc.sh fails in an empty home"
[ ! -s "$LOG" ] || die "bashrc.sh is not silent in an empty home"
mv "$TMP/.aliases.d" "$HOME/"
mv "$TMP/dotfiles" "$HOME/.config/"
pass "status 0 whatever happens inside"

step "Worktree commands and tmux sessions in bash"
git init -q --bare "$HOME/origin.git"
git init -q "$HOME/acme/core"
git -C "$HOME/acme/core" commit -q --allow-empty -m init
git -C "$HOME/acme/core" remote add origin "$HOME/origin.git"
git -C "$HOME/acme/core" push -q origin HEAD:main
# What the install made and .task/ are ignored, as in a real repo
printf '%s\n' installed .task/ >> "$HOME/acme/core/.git/info/exclude"
: > "$CALLS"
in_bash "acme-wt-new demo" > "$LOG" 2>&1 || die "wt-new failed"
[ "$(git -C "$HOME/acme/acme-demo" branch --show-current)" = demo ] || die "wt-new made no worktree"
[ -e "$HOME/acme/acme-demo/installed" ] || die "wt-new did not run the install command in the worktree"
[ "$(tmux list-windows -t =acme-demo -F '#{window_name}:#{window_panes}' | xargs)" = "bash:2 code:1" ] ||
  die "wt-new made no session with the configured windows"
[ "$(in_bash acme-wt-ls 2> "$LOG")" = demo ] || die "wt-ls does not list the worktree"
git -C "$HOME/acme/acme-demo" commit -q --allow-empty -m demo
git -C "$HOME/acme/acme-demo" push > "$LOG" 2>&1 || die "the first push from a new worktree is refused"
[ "$(git -C "$HOME/origin.git" rev-parse demo)" = "$(git -C "$HOME/acme/acme-demo" rev-parse HEAD)" ] ||
  die "the push did not create the branch on origin"
# The command after a worktree was made runs in it, with the names of the task
[ "$(cat "$HOME/wt-hooks.log")" = "after acme demo $HOME/acme/acme-demo $HOME/acme/core $HOME/acme/acme-demo" ] ||
  die "WT_AFTER_NEW did not run once in the new worktree: $(cat "$HOME/wt-hooks.log")"
: > "$HOME/wt-hooks.log"
# A failing command before the removal stops it, and nothing is removed
touch "$HOME/before-done-fails"
if in_bash "acme-wt-done demo" > "$LOG" 2>&1; then die "wt-done went on after WT_BEFORE_DONE failed"; fi
grep -q 'WT_BEFORE_DONE failed' "$LOG" || die "wt-done does not say that WT_BEFORE_DONE failed"
[ -d "$HOME/acme/acme-demo" ] || die "wt-done removed the worktree after WT_BEFORE_DONE failed"
git -C "$HOME/acme/core" rev-parse -q --verify demo > /dev/null || die "wt-done removed the branch after WT_BEFORE_DONE failed"
tmux has-session -t =acme-demo 2> /dev/null || die "wt-done closed the session after WT_BEFORE_DONE failed"
if grep -q '^stop ' "$HOME/wt-hooks.log"; then die "WT_STOP ran although WT_BEFORE_DONE failed"; fi
rm "$HOME/before-done-fails"
# So does a failing command that stops what runs from the worktree
touch "$HOME/wt-stop-fails"
if in_bash "acme-wt-done demo" > "$LOG" 2>&1; then die "wt-done went on after WT_STOP failed"; fi
grep -q 'WT_STOP failed' "$LOG" || die "wt-done does not say that WT_STOP failed"
[ -d "$HOME/acme/acme-demo" ] || die "wt-done removed the worktree after WT_STOP failed"
git -C "$HOME/acme/core" rev-parse -q --verify demo > /dev/null || die "wt-done removed the branch after WT_STOP failed"
tmux has-session -t =acme-demo 2> /dev/null || die "wt-done closed the session after WT_STOP failed"
rm "$HOME/wt-stop-fails"
: > "$HOME/wt-hooks.log"
in_bash "acme-wt-done demo" > "$LOG" 2>&1 || die "wt-done failed"
[ "$(cat "$HOME/wt-hooks.log")" = "before acme demo $HOME/acme/acme-demo $HOME/acme/core $HOME/acme/acme-demo
stop acme demo $HOME/acme/acme-demo $HOME/acme/core $HOME/acme/acme-demo" ] ||
  die "WT_BEFORE_DONE and then WT_STOP did not run once in the worktree: $(cat "$HOME/wt-hooks.log")"
[ ! -e "$HOME/acme/acme-demo" ] || die "wt-done left the worktree"
if git -C "$HOME/acme/core" rev-parse -q --verify demo > /dev/null; then die "wt-done left the branch"; fi
if tmux has-session -t =acme-demo 2> /dev/null; then die "wt-done left the session"; fi
# A failing command after the worktree was made stops wt-new before the session
touch "$HOME/after-new-fails"
if in_bash "acme-wt-new demo3" > "$LOG" 2>&1; then die "wt-new went on after WT_AFTER_NEW failed"; fi
grep -q 'WT_AFTER_NEW failed' "$LOG" || die "wt-new does not say that WT_AFTER_NEW failed"
if tmux has-session -t =acme-demo3 2> /dev/null; then die "wt-new opened a session after WT_AFTER_NEW failed"; fi
rm "$HOME/after-new-fails"
in_bash "acme-wt-done demo3" > "$LOG" 2>&1 || die "wt-done failed for demo3"
# There is no terminal to attach to, so only the session counts
in_bash "tmux-session ~/acme/core 'one:2 two:1'" > "$LOG" 2>&1 || true
[ "$(tmux list-windows -t =core -F '#{window_name}:#{window_panes}' | xargs)" = "one:2 two:1" ] ||
  die "tmux-session made no session with the given windows"
tmux kill-server
if grep '^zd' "$CALLS"; then die "a command of mine ran Omarchy's cd"; fi
pass "wt-new, wt-ls, wt-done and tmux-session"

step "wt-done: only its own session, only in its own repo"
# A session whose name starts with the one of the worktree (tmux matches a prefix)
tmux new-session -d -s acme-demo-2
in_bash "acme-wt-done demo" > "$LOG" 2>&1 || true
tmux has-session -t =acme-demo-2 2> /dev/null || die "wt-done closed a session with a longer name"
tmux kill-server
# Without its main repo it would go on in the current one, here another repo
# that has a branch and a directory of the same names
git init -q "$HOME/elsewhere"
git -C "$HOME/elsewhere" commit -q --allow-empty -m init
git -C "$HOME/elsewhere" branch x
mkdir "$HOME/acme/acme-x"
mv "$HOME/acme/core" "$HOME/acme/core.away"
if in_bash "builtin cd ~/elsewhere && acme-wt-done x" > "$LOG" 2>&1; then die "wt-done went on without its main repo"; fi
mv "$HOME/acme/core.away" "$HOME/acme/core"
git -C "$HOME/elsewhere" rev-parse -q --verify x > /dev/null || die "wt-done deleted a branch of another repo"
[ -d "$HOME/acme/acme-x" ] || die "wt-done deleted a directory although its main repo is missing"
rm -rf "$HOME/elsewhere" "$HOME/acme/acme-x"
# A main repo that is only a folder inside another repo: git would act on that one
mv "$HOME/acme/core" "$HOME/acme/core.away"
git init -q "$HOME/acme"
git -C "$HOME/acme" commit -q --allow-empty -m outer
git -C "$HOME/acme" branch x
mkdir "$HOME/acme/core" "$HOME/acme/acme-x"
if in_bash "acme-wt-done x" > "$LOG" 2>&1; then die "wt-done went on in a folder inside another repo"; fi
grep -qF "$HOME/acme/core" "$LOG" || die "wt-done does not name the main repo that is not one"
git -C "$HOME/acme" rev-parse -q --verify x > /dev/null || die "wt-done deleted a branch of the outer repo"
[ -d "$HOME/acme/acme-x" ] || die "wt-done deleted a directory of the outer repo"
rm -rf "$HOME/acme/.git" "$HOME/acme/core" "$HOME/acme/acme-x"
mv "$HOME/acme/core.away" "$HOME/acme/core"
# Nothing removed is a failure
: > "$HOME/wt-hooks.log"
if in_bash "acme-wt-done nosuch" > "$LOG" 2>&1; then die "wt-done succeeded although it removed nothing"; fi
grep -q 'Nothing to clean up' "$LOG" || die "wt-done does not say that nothing was removed"
[ ! -s "$HOME/wt-hooks.log" ] || die "WT_BEFORE_DONE or WT_STOP ran without a worktree"
pass "a session with a longer name stays; a missing main repo, a folder inside another repo, or nothing removed stops it"

step "Task: what stops it leaves nothing behind"
mkdir "$TMP/tmpdir"
# task_bash <code> — in_bash with the gh stand-in, and temporary files in $TMP/tmpdir
task_bash() { PATH="$TMP/gh:$PATH" TMPDIR="$TMP/tmpdir" in_bash "$1"; }
# issue <n> <state> <author association> [url] [login] — an issue (or a PR, by
# its URL) as the GitHub API returns it, by the user author-<n> unless a login is
# given; its title and body are shell code that must never run
issue() {
  jq -n --arg url "${4:-https://github.com/acme/core/issues/$1}" --arg state "$2" --arg assoc "$3" \
    --arg login "${5:-author-$1}" \
    '{html_url: $url, state: $state, author_association: $assoc, user: {login: $login},
      title: "$(touch ~/title-ran)", body: "`touch ~/title-ran`\"; touch ~/title-ran"}' \
    > "$GH_DATA/issue-$1.json"
}
# no_task <n> <case> — issue <n> has no worktree, branch or session
no_task() {
  [ ! -e "$HOME/acme/acme-issue-$1" ] || die "$2: a worktree was left"
  if git -C "$HOME/acme/core" rev-parse -q --verify "issue-$1" > /dev/null; then die "$2: a branch was left"; fi
  if tmux has-session -t "=acme-issue-$1" 2> /dev/null; then die "$2: a session was left"; fi
}
# refused <arguments> <issue> <case> — acme-task fails and leaves nothing
refused() {
  if task_bash "acme-task $1" > "$LOG" 2>&1; then die "$3: acme-task $1 went on"; fi
  no_task "$2" "$3"
}
# comments <n> <author association>... — the comments of issue <n>, numbered
# from 0, each by the user user-<association>; their bodies are shell code too
comments() {
  local n="$1"
  shift
  jq -n --arg n "$n" '[$ARGS.positional | to_entries[] | {author_association: .value,
    user: {login: ("user-" + (.value | ascii_downcase)), type: "User"},
    html_url: "https://github.com/acme/core/issues/\($n)#issuecomment-\(.key)",
    body: "$(touch ~/title-ran)"}]' --args "$@" > "$GH_DATA/comments-$n.json"
}
# feedback <file> <login:association[:type]>... — comments or reviews in
# $GH_DATA/<file>.json, each linked by its login; the type is User unless given
feedback() {
  local file="$1"
  shift
  jq -n '[$ARGS.positional[] | split(":") | {author_association: .[1], user: {login: .[0], type: (.[2] // "User")},
    html_url: ("https://github.com/acme/core/pull/1#" + .[0]), body: "$(touch ~/title-ran)"}]' \
    --args "$@" > "$GH_DATA/$file.json"
}
issue 1 open OWNER
comments 1 OWNER MEMBER COLLABORATOR
issue 2 open NONE
comments 2 NONE
issue 3 closed MEMBER
issue 5 open OWNER https://github.com/acme/core/pull/5
issue 16 open OWNER
comments 16 OWNER CONTRIBUTOR
issue 17 open OWNER
echo 'not JSON' > "$GH_DATA/comments-17.json"
refused 2 2 "an author from outside the repo"
grep -q -- --any-author "$LOG" || die "the refusal of an outside author does not name --any-author"
grep -q 'author-2' "$LOG" && grep -qF 'https://github.com/acme/core/issues/2' "$LOG" ||
  die "the refusal of an outside author does not name the login and the link"
refused 16 16 "a comment by an author from outside the repo"
grep -q -- --any-author "$LOG" || die "the refusal of an outside comment does not name --any-author"
grep -q 'user-contributor' "$LOG" && grep -qF 'https://github.com/acme/core/issues/16#issuecomment-1' "$LOG" ||
  die "the refusal of an outside comment does not name the login and the link"
refused 17 17 "comments that gh cannot read"
# A comment counts also when its login ends in [bot]: only reviews spare bots
issue 51 open OWNER
feedback comments-51 "renovate[bot]:NONE:Bot"
refused 51 51 "a comment of a bot"
grep -qF 'https://github.com/acme/core/pull/1#renovate[bot]' "$LOG" || die "the refusal of a comment of a bot does not name it"
refused 3 3 "a closed issue"
refused 4 4 "a missing issue"
refused 5 5 "a pull request"
refused https://github.com/other/core/issues/1 1 "an issue of another repo"
# A word that is no number is a task in words: the agent starts here, in the
# main repo, to write its issue first; gh is not asked and nothing is made. A
# Claude account runs it and is named in its prompt, for the start of the task
# A prose CLAUDE_TASK_PROMPT serves only the task, so the words get the
# default prompt; they reach it unchanged, also & (which bash 5.2 turns into
# the pattern) and a placeholder
task_bash "acme-task 1x 'R&D' '\\&' '{url}' claude-ci" > "$LOG" 2>&1 || die "acme-task with words failed"
[ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/core" ] || die "the agent of a task in words runs in: $(cat "$HOME/agent")"
[[ "$(sed -n 3p "$HOME/agent")" == 'This is a task in my words: 1x R&D \& {url}. Write a short GitHub issue'*'Change no file here.'* ]] ||
  die "the agent of a task in words got: $(cat "$HOME/agent")"
[ "$(tail -n 1 "$HOME/agent")" = "Claude account: claude-ci" ] || die "the prompt of a task in words does not name its account: $(cat "$HOME/agent")"
[ "$(cat "$HOME/account" 2> /dev/null)" = claude-ci ] || die "acme-task 1x claude-ci started another agent"
rm "$HOME/agent" "$HOME/account"
no_task 1 "a task in words"
if grep -F 1x "$GH_DATA/calls"; then die "a task in words reached gh"; fi
[ -z "$(git -C "$HOME/acme/core" status --porcelain --ignored)" ] || die "a task in words changed the main repo"
if task_bash "acme-task" > "$LOG" 2>&1; then die "acme-task without words went on"; fi
grep -q 'Usage: acme-task' "$LOG" || die "acme-task without words does not show its usage"
cp "$GH_DATA/calls" "$TMP/a"
refused "1 claude-nosuch" 1 "an unknown account"
grep -q 'No command claude-nosuch' "$LOG" || die "the refusal of an unknown account does not name it"
refused "1 'claude-ci;touch ~/account-ran'" 1 "an account with shell code"
refused "1 claude-ci claude-work" 1 "a third argument"
cmp "$TMP/a" "$GH_DATA/calls" || die "gh was asked although the account was refused"
echo 'To get started with GitHub CLI, please run:  gh auth login' > "$GH_DATA/fail"
refused 1 1 "gh signed out"
rm "$GH_DATA/fail"
if in_bash 'command -v gh' > /dev/null 2>&1; then
  echo "skipped: a gh outside the test's PATH, so a missing gh cannot be tested"
else
  if TMPDIR="$TMP/tmpdir" in_bash "acme-task 1" > "$LOG" 2>&1; then die "acme-task went on without gh"; fi
  grep -q 'needs gh' "$LOG" || die "acme-task does not say that it needs gh"
  no_task 1 "without gh"
fi
# A session of that name, left from elsewhere, may run a program that must not get keys
tmux new-session -d -s acme-issue-1
if task_bash "acme-task 1" > "$LOG" 2>&1; then die "acme-task went on next to a session of its name"; fi
grep -q 'The tmux session acme-issue-1 was opened elsewhere' "$LOG" || die "acme-task does not name the session that exists"
[ ! -e "$HOME/acme/acme-issue-1" ] || die "a session of its name: a worktree was made"
tmux kill-server
# What a task does not come back from, each named, and nothing changed:
# branch_refused <n> <case> <text> — acme-task <n> says the text and creates nothing
branch_refused() {
  if task_bash "acme-task $1" > "$LOG" 2>&1; then die "$2: acme-task $1 went on"; fi
  grep -qF "$3" "$LOG" || die "$2: the refusal does not say: $3"
  [ ! -e "$HOME/acme/acme-issue-$1" ] || die "$2: a worktree was made"
  if tmux has-session -t "=acme-issue-$1" 2> /dev/null; then die "$2: a session was made"; fi
}
# pr <state> <author> <number> — a PR of a branch as `gh pr list --state all` gives it
pr() { printf '{"state": "%s", "author": {"login": "%s"}, "url": "https://github.com/acme/core/pull/%s"}' "$@"; }
for n in 13 14 15 19 21 22 23; do issue "$n" open OWNER; done
# An open PR of someone else on the branch of the issue: not taken over (old
# decision 37 named it too, and still offers no delete command)
git -C "$HOME/origin.git" branch issue-14 main
echo "[$(pr OPEN someone 40)]" > "$GH_DATA/pr-all-issue-14.json"
branch_refused 14 "a branch on origin with an open PR of someone else" "issue-14 has an open PR of someone"
grep -qF "https://github.com/acme/core/pull/40" "$LOG" || die "the refusal does not name the open PR of someone else"
if grep -F -- '--delete' "$LOG"; then die "the refusal suggests deleting a branch that has an open PR"; fi
grep -qF "$HOME/acme/core: gh pr list --head issue-14 --state all " "$GH_DATA/calls" ||
  die "gh was not asked for the PRs of the branch in the project's repo"
# A merged or a closed PR: the task is over
echo "[$(pr MERGED ci-user 41)]" > "$GH_DATA/pr-all-issue-21.json"
branch_refused 21 "a merged PR" "The PR of issue-21 is merged"
grep -qF "https://github.com/acme/core/pull/41" "$LOG" || die "the refusal does not name the merged PR"
echo "[$(pr CLOSED ci-user 42)]" > "$GH_DATA/pr-all-issue-22.json"
git -C "$HOME/origin.git" branch issue-22 main
branch_refused 22 "a closed PR" "The PR of issue-22 is closed"
grep -qF "https://github.com/acme/core/pull/42" "$LOG" || die "the refusal does not name the closed PR"
# A local branch that cannot move fast-forward to the one on origin
git -C "$HOME/acme/core" branch issue-23 origin/main
git -C "$HOME/origin.git" update-ref refs/heads/issue-23 \
  "$(git -C "$HOME/origin.git" commit-tree "main^{tree}" -p main -m "on origin")"
git -C "$HOME/acme/core" update-ref refs/heads/issue-23 \
  "$(git -C "$HOME/acme/core" commit-tree "origin/main^{tree}" -p origin/main -m "local")"
local_23="$(git -C "$HOME/acme/core" rev-parse issue-23)"
origin_23="$(git -C "$HOME/origin.git" rev-parse issue-23)"
branch_refused 23 "a diverged branch" "issue-23 and origin/issue-23 have diverged"
grep -qF "git -C '$HOME/acme/core' log --oneline --left-right issue-23...origin/issue-23" "$LOG" ||
  die "the refusal does not show how to compare the diverged branches"
[ "$(git -C "$HOME/acme/core" rev-parse issue-23)" = "$local_23" ] || die "the diverged local branch was moved"
[ "$(git -C "$HOME/origin.git" rev-parse issue-23)" = "$origin_23" ] || die "the diverged branch on origin was moved"
# Its branch checked out in the main repo, which a task must not take over
issue 25 open OWNER
git -C "$HOME/acme/core" checkout -q -b issue-25
branch_refused 25 "a branch checked out in the main repo" "issue-25 is checked out in the main repo"
git -C "$HOME/acme/core" checkout -q -
git -C "$HOME/acme/core" branch -q -D issue-25
# A worktree that git still lists, but whose folder is gone
issue 26 open OWNER
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-issue-26" -b issue-26 origin/main
rm -rf "$HOME/acme/acme-issue-26"
branch_refused 26 "a missing worktree" "The worktree of issue-26 is missing"
grep -qF "git -C '$HOME/acme/core' worktree prune" "$LOG" || die "the refusal does not say how to let git forget the worktree"
git -C "$HOME/acme/core" worktree prune
git -C "$HOME/acme/core" branch -q -D issue-26
git -C "$HOME/origin.git" branch issue-19 main
echo 'error connecting to api.github.com' > "$GH_DATA/fail-pr"
branch_refused 19 "no answer about the PRs of the branch" "gh could not tell whether issue-19 has a PR"
rm "$GH_DATA/fail-pr"
git -C "$HOME/acme/core" remote set-url origin "$HOME/nowhere.git"
branch_refused 15 "an origin that cannot be asked" "Nothing was created"
git -C "$HOME/acme/core" remote set-url origin "$HOME/origin.git"
for n in 14 15 19 21 22; do
  if git -C "$HOME/acme/core" rev-parse -q --verify "refs/heads/issue-$n" > /dev/null; then
    die "acme-task $n made a local branch"
  fi
done
[ -z "$(ls -A "$TMP/tmpdir")" ] || die "a refusal left a file in the temporary directory"
pass "an outside author of the issue or a comment, a closed or missing issue, a pull request of someone else, another repo, gh signed out or missing, a session of its name, an open PR of someone else, a merged or closed PR, a diverged branch, its branch in the main repo or a missing worktree"

step "Task: from an issue number to the agent in its own worktree and session"
: > "$CALLS"
task_bash "acme-task 1" > "$LOG" 2>&1 || die "acme-task failed"
if grep '^zd' "$CALLS"; then die "acme-task ran Omarchy's cd"; fi
[ "$(git -C "$HOME/acme/acme-issue-1" branch --show-current)" = issue-1 ] || die "no worktree on the branch issue-1"
[ -e "$HOME/acme/acme-issue-1/installed" ] || die "the worktree was not made by wt-new"
grep -qF "$HOME/acme/core: gh api repos/{owner}/{repo}/issues/1 " "$GH_DATA/calls" ||
  die "gh was not asked about the issue in the project's repo"
grep -qF "$HOME/acme/core: gh api repos/{owner}/{repo}/issues/1/comments --paginate " "$GH_DATA/calls" ||
  die "gh was not asked for all comments of the issue in the project's repo"
[ "$(tmux list-windows -t =acme-issue-1 -F '#{window_name}' | xargs)" = "bash code agent" ] ||
  die "the layout has no window agent, so acme-task adds one"
agent_ran() { [ -e "$HOME/agent" ]; }
eventually agent_ran || die "the agent did not start"
# expected_prompt <url> [language] — CLAUDE_TASK_PROMPT with the URL in place of
# {url} and the language in place of {lang}
expected_prompt() {
  printf 'Plan %s %s: "say" $(touch ~/prompt-ran) `touch ~/prompt-ran` it'\''s %s\non two lines' "$1" "${2:-}" "$1"
}
# expected_review <urls> — the default review prompt, which a prose
# CLAUDE_TASK_PROMPT leaves as it is
expected_review() {
  printf 'Review the GitHub pull request %s (several are one set; an issue among them says what they are for). Its code is here only to be read: install, build and run nothing. Tell me what it does, how it works and what is risky, and post nothing on GitHub without my approval. Talk to me in the language whose code is "", in English when it is empty.' "$1"
}
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-issue-1
1
$(expected_prompt https://github.com/acme/core/issues/1)" ] || die "the agent got: $(cat "$HOME/agent")"
[ ! -e "$HOME/prompt-ran" ] && [ ! -e "$HOME/title-ran" ] || die "the prompt or the issue ran as shell code"
if tmux capture-pane -p -t "=acme-issue-1:=agent" | grep -e prompt-ran -e title-ran; then
  die "the prompt or the issue reached the command line"
fi
[ -z "$(ls -A "$TMP/tmpdir")" ] || die "the prompt file was left behind"
[ ! -e "$HOME/account" ] || die "without an account acme-task did not start PROJECT_1_AGENT"
pass "worktree, session, window agent; the agent got the prompt as one unchanged argument"

step "Task: an open task is opened again"
# Its agent has ended: it starts again in the same window, and the layout stays
rm "$HOME/agent"
other_pane="$(tmux split-window -P -F '#{pane_id}' -t "=acme-issue-1:=agent")"
task_bash "acme-task 1 ru" > "$LOG" 2>&1 || die "acme-task 1 failed for an open task"
grep -q 'Task opened again, agent started' "$LOG" || die "acme-task 1 does not say that it opened the task again"
eventually agent_ran || die "the agent of an open task did not start again"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-issue-1
1
$(expected_prompt https://github.com/acme/core/issues/1 ru)" ] || die "the agent of the open task got: $(cat "$HOME/agent")"
[ "$(tmux list-windows -t =acme-issue-1 -F '#{window_name}' | xargs)" = "bash code agent" ] ||
  die "opening the task again changed the session"
[ "$(tmux list-panes -t "=acme-issue-1:=agent" -F '#{pane_active}' | xargs)" = "1 0" ] ||
  die "the cursor is not in the pane of the agent"
tmux kill-pane -t "$other_pane"
# Something runs in the window agent (an agent): it gets no keys. Inside tmux
# the command switches to the session; a stand-in records that
rm "$HOME/agent"
tmux respawn-pane -k -t "=acme-issue-1:=agent" 'sleep 60'
tmux select-window -t "=acme-issue-1:=bash"
cat > "$HOME/.local/bin/tmux" <<TMUX
#!/bin/sh
case "\$1" in switch-client | attach*) echo "tmux \$*" >> "\$CALLS"; exit 0 ;; esac
exec "$TMP/bin/tmux" "\$@"
TMUX
chmod +x "$HOME/.local/bin/tmux"
: > "$CALLS"
TMUX="$TMP/t/tmux-$(id -u)/default,1,0" task_bash "acme-task 1" > "$LOG" 2>&1 || die "acme-task 1 failed next to a running agent"
grep -q 'Something runs there already' "$LOG" || die "acme-task 1 does not say that something runs in the window agent"
[ ! -s "$CALLS" ] || die "acme-task 1 moved the screen of the user from a shell without a terminal, as an agent has: $(cat "$CALLS")"
# The same from a tmux window of the user, which is a terminal
rm -f "$TMP/switched"
tmux new-session -d -s user -c "$HOME" "PATH='$TMP/gh:$PATH' OMARCHY_PATH='$TMP/omarchy' GH_DATA='$GH_DATA' CALLS='$CALLS' \
  '$BASH' -i -c 'acme-task 1'; touch '$TMP/switched'"
switched() { [ -e "$TMP/switched" ]; }
eventually switched || die "acme-task 1 does not end in a tmux window: $(tmux capture-pane -p -t =user:)"
rm "$HOME/.local/bin/tmux"
sleep 1
[ ! -e "$HOME/agent" ] || die "acme-task 1 started a second agent"
if tmux capture-pane -p -t "=acme-issue-1:=agent" | grep -q ci-agent; then die "a running agent got keys"; fi
grep -qxF "tmux switch-client -t =acme-issue-1" "$CALLS" || die "acme-task 1 did not switch to the session: $(cat "$CALLS")"
tmux list-windows -t =acme-issue-1 -F '#{window_active} #{window_name}' | grep -qx '1 agent' ||
  die "acme-task 1 did not show the window agent"
script_runs() { [[ "$(tmux capture-pane -p -t "=acme-issue-1:=agent")" == *script-runs* ]]; }
# An agent that is a shell script has the name of a shell, also while it waits
# for input itself
for body in 'sleep 60; :' 'read -r line'; do
  printf '#!/bin/sh\necho script-runs\n%s\n' "$body" > "$TMP/script-agent"
  chmod +x "$TMP/script-agent"
  tmux respawn-pane -k -t "=acme-issue-1:=agent" "$TMP/script-agent"
  eventually script_runs || die "the script did not start in the window agent"
  task_bash "acme-task 1" > "$LOG" 2>&1 || die "acme-task 1 failed next to a running script"
  grep -q 'Something runs there already' "$LOG" || die "acme-task 1 takes a running shell script ($body) for a prompt"
done
# Its session is gone: it is laid out again, and the agent starts
tmux kill-session -t =acme-issue-1
task_bash "acme-task 1" > "$LOG" 2>&1 || die "acme-task 1 failed for an open task without its session"
eventually agent_ran || die "the agent did not start in the new session of the open task"
[ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/acme-issue-1" ] || die "the agent of the new session runs in: $(cat "$HOME/agent")"
[ "$(tmux list-windows -t =acme-issue-1 -F '#{window_name}:#{window_panes}' | xargs)" = "bash:2 code:1 agent:1" ] ||
  die "the new session of the open task is not laid out by TMUX_WINDOWS"
rm "$HOME/agent"
pass "its agent starts again where it ended, a running one gets no keys, a missing session is made; inside tmux it switches there"

task_bash "acme-task --any-author https://github.com/acme/core/issues/2" > "$LOG" 2>&1 ||
  die "acme-task with a URL and --any-author failed"
eventually agent_ran || die "the agent did not start for issue 2"
[ "$(sed -n 3p "$HOME/agent")" = "$(expected_prompt https://github.com/acme/core/issues/2 | head -1)" ] ||
  die "the agent of issue 2 got: $(cat "$HOME/agent")"
pass "an issue URL, and an outside author with --any-author"

rm "$HOME/agent"
issue 20 open OWNER
task_bash "acme-task 20 claude-ci" > "$LOG" 2>&1 || die "acme-task with an account failed"
eventually agent_ran || die "the agent did not start for issue 20"
[ "$(cat "$HOME/account" 2> /dev/null)" = claude-ci ] || die "acme-task 20 claude-ci started PROJECT_1_AGENT"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-issue-20
1
$(expected_prompt https://github.com/acme/core/issues/20)" ] || die "claude-ci got: $(cat "$HOME/agent")"
in_bash "acme-wt-done issue-20" > "$LOG" 2>&1 || die "wt-done failed for issue 20"
pass "a Claude account instead of PROJECT_1_AGENT, with the same prompt"

# A remote-tracking branch that origin no longer has (deleted after a merge) is
# dropped, and the task starts on a new branch from the base
stale="$(git -C "$HOME/acme/core" commit-tree "origin/main^{tree}" -p origin/main -m stale)"
git -C "$HOME/acme/core" update-ref refs/remotes/origin/issue-13 "$stale"
rm "$HOME/agent"
task_bash "acme-task 13" > "$LOG" 2>&1 || die "acme-task stopped at a stale origin/issue-13"
if git -C "$HOME/acme/core" rev-parse -q --verify refs/remotes/origin/issue-13 > /dev/null; then
  die "the stale origin/issue-13 is still there"
fi
[ "$(git -C "$HOME/acme/core" rev-parse issue-13)" = "$(git -C "$HOME/acme/core" rev-parse origin/main)" ] ||
  die "issue-13 does not start from the base"
eventually agent_ran || die "the agent did not start for issue 13"
pass "a stale remote-tracking branch is dropped"

step "Task: a removed task comes back from its branch"
# on_origin <branch> <message> — a commit on top of main, on origin only
on_origin() {
  git -C "$HOME/origin.git" update-ref "refs/heads/$1" \
    "$(git -C "$HOME/origin.git" commit-tree "main^{tree}" -p main -m "$2")"
}
# A local branch without its worktree (old decision 35 refused it): the task goes on there
issue 12 open OWNER
git -C "$HOME/acme/core" branch issue-12 \
  "$(git -C "$HOME/acme/core" commit-tree "origin/main^{tree}" -p origin/main -m "local work")"
tip_12="$(git -C "$HOME/acme/core" rev-parse issue-12)"
rm "$HOME/agent"
task_bash "acme-task 12" > "$LOG" 2>&1 || die "acme-task 12 failed for a local branch"
[ "$(git -C "$HOME/acme/acme-issue-12" rev-parse HEAD)" = "$tip_12" ] || die "the task did not go on on its local branch"
eventually agent_ran || die "the agent did not start for issue 12"
# Pushed, without a PR yet (old decision 35 refused it): from the branch on origin
issue 18 open OWNER
on_origin issue-18 pushed
rm "$HOME/agent"
task_bash "acme-task 18" > "$LOG" 2>&1 || die "acme-task 18 failed for a branch on origin"
[ "$(git -C "$HOME/acme/acme-issue-18" rev-parse HEAD)" = "$(git -C "$HOME/origin.git" rev-parse issue-18)" ] ||
  die "the task did not come back on its branch on origin"
eventually agent_ran || die "the agent did not start for issue 18"
# The user's open PR (old decision 37 refused it), and a local branch behind
# it: moved forward, then worktree, install, session and agent
issue 24 open OWNER
git -C "$HOME/acme/core" branch issue-24 origin/main
on_origin issue-24 reviewed
echo "[$(pr OPEN ci-user 43)]" > "$GH_DATA/pr-all-issue-24.json"
rm "$HOME/agent"
task_bash "acme-task 24 ua claude-ci" > "$LOG" 2>&1 || die "acme-task 24 failed for the user's open PR"
[ "$(git -C "$HOME/acme/core" rev-parse issue-24)" = "$(git -C "$HOME/origin.git" rev-parse issue-24)" ] ||
  die "the local branch did not move forward to origin"
[ "$(git -C "$HOME/acme/acme-issue-24" rev-parse HEAD)" = "$(git -C "$HOME/origin.git" rev-parse issue-24)" ] ||
  die "the task did not come back on the branch of its PR"
[ -e "$HOME/acme/acme-issue-24/installed" ] || die "the task came back without the install"
[ "$(tmux list-windows -t =acme-issue-24 -F '#{window_name}' | xargs)" = "bash code agent" ] ||
  die "the task came back without its session"
eventually agent_ran || die "the agent did not start for issue 24"
[ "$(cat "$HOME/account" 2> /dev/null)" = claude-ci ] || die "acme-task 24 claude-ci started another agent"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-issue-24
1
$(expected_prompt https://github.com/acme/core/issues/24 ua)" ] || die "the agent of issue 24 got: $(cat "$HOME/agent")"
rm "$HOME/account"
# The commits of issue 12 were never pushed, so only --force removes them
if task_bash "acme-wt-done issue-12" > "$LOG" 2>&1; then die "wt-done lost commits that are nowhere else"; fi
grep -q 'neither on origin nor in a merged PR' "$LOG" && [ "$(git -C "$HOME/acme/acme-issue-12" rev-parse HEAD)" = "$tip_12" ] ||
  die "wt-done does not keep unpushed commits, or does not say why: $(cat "$LOG")"
for n in "12 --force" 18 24; do in_bash "acme-wt-done issue-$n" > "$LOG" 2>&1 || die "wt-done failed for issue $n: $(cat "$LOG")"; done
pass "a local branch, a pushed branch, and the user's open PR with a local branch behind it"

step "Task: the number of the user's own PR leads into its task"
# A branch made by hand, pushed, with the user's open PR 30
issue 30 open OWNER https://github.com/acme/core/pull/30 ci-user
echo '{"state": "OPEN", "headRefName": "ticket-30-export"}' > "$GH_DATA/pr-view-30.json"
echo "[$(pr OPEN ci-user 30)]" > "$GH_DATA/pr-all-ticket-30-export.json"
on_origin ticket-30-export "by hand"
rm "$HOME/agent"
task_bash "acme-task 30" > "$LOG" 2>&1 || die "acme-task 30 failed for the user's own PR"
[ "$(git -C "$HOME/acme/acme-ticket-30-export" rev-parse HEAD)" = \
  "$(git -C "$HOME/origin.git" rev-parse ticket-30-export)" ] || die "PR 30 did not lead to a worktree of its branch"
eventually agent_ran || die "the agent did not start for PR 30"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-ticket-30-export
1
$(expected_prompt https://github.com/acme/core/pull/30)" ] || die "the agent of PR 30 got: $(cat "$HOME/agent")"
# A worktree of that branch made by hand elsewhere is found by its branch
in_bash "acme-wt-done ticket-30-export" > "$LOG" 2>&1 || die "wt-done failed for PR 30"
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/by-hand" ticket-30-export
rm "$HOME/agent"
task_bash "acme-task https://github.com/acme/core/pull/30" > "$LOG" 2>&1 || die "acme-task failed for the URL of PR 30"
grep -q 'Task opened again' "$LOG" || die "the URL of PR 30 did not open its task again"
eventually agent_ran || die "the agent did not start in the worktree made by hand"
[ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/by-hand" ] || die "the agent of PR 30 runs in: $(cat "$HOME/agent")"
[ ! -e "$HOME/acme/acme-ticket-30-export" ] || die "a second worktree was made for PR 30"
tmux kill-session -t =acme-ticket-30-export
git -C "$HOME/acme/core" worktree remove --force "$HOME/acme/by-hand"
# A merged PR of the user's, and somebody else's PR, are not taken
issue 31 closed OWNER https://github.com/acme/core/pull/31 ci-user
echo '{"state": "MERGED", "headRefName": "issue-31"}' > "$GH_DATA/pr-view-31.json"
if task_bash "acme-task 31" > "$LOG" 2>&1; then die "acme-task 31 went on for a merged PR"; fi
grep -q 'Pull request 31 is merged' "$LOG" || die "acme-task 31 does not say that the PR is merged"
[ ! -e "$HOME/acme/acme-issue-31" ] || die "a merged PR made a worktree"
pass "the user's own open PR, also on a branch made by hand; not a merged one"

step "Task: somebody else's PR gets a review in a worktree of its own"
# head_of <n> — a commit only the PR's ref on origin has, as for a PR from a fork
head_of() {
  git -C "$HOME/origin.git" update-ref "refs/pull/$1/head" \
    "$(git -C "$HOME/origin.git" commit-tree "main^{tree}" -p main -m "pull request $1")"
}
echo '{"state": "OPEN", "headRefName": "feature-x"}' > "$GH_DATA/pr-view-5.json"
head_of 5
: > "$HOME/wt-hooks.log"
rm -f "$HOME/agent"
# A git hook of the main repo would run on the PR's files: none runs
mkdir "$HOME/git-hooks"
printf '#!/bin/sh\ntouch "$HOME/hook-ran"\n' > "$HOME/git-hooks/post-checkout"
chmod +x "$HOME/git-hooks/post-checkout"
git -C "$HOME/acme/core" config core.hooksPath "$HOME/git-hooks"
# A main repo whose config would apply to every worktree once each has its own
# (core.worktree) is refused before anything is made or changed
git -C "$HOME/acme/core" config core.worktree "$HOME/acme/core"
if task_bash "acme-task 5" > "$LOG" 2>&1; then die "acme-task 5 went on with core.worktree in the main repo"; fi
grep -q 'core.worktree' "$LOG" || die "the refusal does not name core.worktree: $(cat "$LOG")"
[ ! -e "$HOME/acme/acme-review-5" ] || die "a refused review made a worktree"
[ -z "$(git -C "$HOME/acme/core" config --local --get extensions.worktreeConfig)" ] || die "a refused review changed the repo config"
git -C "$HOME/acme/core" config --unset core.worktree
task_bash "acme-task 5" > "$LOG" 2>&1 || die "acme-task 5 failed for somebody else's PR"
[ ! -e "$HOME/hook-ran" ] || die "the review of PR 5 ran a git hook of the main repo"
# Nor later, in any shell, also outside its tmux session: the review folder
# has its own git config, which the main repo and other worktrees do not share
[ "$(git -C "$HOME/acme/core" config --local --get extensions.worktreeConfig)" = true ] ||
  die "extensions.worktreeConfig is not on in the main repo"
[ "$(git -C "$HOME/acme/acme-review-5" config --worktree --get core.hooksPath)" = /dev/null ] ||
  die "the review folder has no core.hooksPath of its own"
# checkout_fires <dir> <branch> — a checkout there runs the marker hook
checkout_fires() {
  rm -f "$HOME/hook-ran"
  (cd "$1" && env -u TMUX git checkout -q --detach && env -u TMUX git checkout -q "$2") || die "the checkout in $1 failed"
  [ -e "$HOME/hook-ran" ]
}
if checkout_fires "$HOME/acme/acme-review-5" review-5; then die "a checkout in the review folder ran a git hook of the main repo"; fi
checkout_fires "$HOME/acme/core" "$(git -C "$HOME/acme/core" branch --show-current)" || die "the main repo lost its git hooks"
git -C "$HOME/acme/core" worktree add -q -b hooks-kept "$HOME/acme/hooks-kept"
checkout_fires "$HOME/acme/hooks-kept" hooks-kept || die "another worktree lost its git hooks"
git -C "$HOME/acme/core" worktree remove "$HOME/acme/hooks-kept"
git -C "$HOME/acme/core" branch -q -D hooks-kept
git -C "$HOME/acme/core" config --unset core.hooksPath
rm -f "$HOME/hook-ran"
grep -q 'Review started' "$LOG" || die "acme-task 5 does not say that the review started"
[ "$(git -C "$HOME/acme/acme-review-5" rev-parse HEAD)" = "$(git -C "$HOME/origin.git" rev-parse refs/pull/5/head)" ] ||
  die "the review of PR 5 is not on the PR's head"
[ "$(git -C "$HOME/acme/acme-review-5" branch --show-current)" = review-5 ] || die "the review of PR 5 is not on the branch review-5"
[ ! -e "$HOME/acme/acme-review-5/installed" ] || die "the review of PR 5 installed its dependencies"
[ ! -s "$HOME/wt-hooks.log" ] || die "the review of PR 5 ran WT_AFTER_NEW: $(cat "$HOME/wt-hooks.log")"
if git -C "$HOME/acme/core" rev-parse -q --verify "review-5@{upstream}" > /dev/null 2>&1; then
  die "the review branch has an upstream, so a push would reach origin"
fi
[ "$(tmux list-windows -t =acme-review-5 -F '#{window_name}' | xargs)" = "bash code agent" ] ||
  die "the review of PR 5 has no session with the layout and a window agent"
eventually agent_ran || die "the agent did not start for the review of PR 5"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-review-5
1
$(expected_review https://github.com/acme/core/pull/5)" ] || die "the review agent got: $(cat "$HOME/agent")"
# Again: the review is opened again, and a review folder made before its own
# git config existed gets it
rm "$HOME/agent"
git -C "$HOME/acme/acme-review-5" config --worktree --unset core.hooksPath
task_bash "acme-task 5" > "$LOG" 2>&1 || die "acme-task 5 failed for an open review"
[ "$(git -C "$HOME/acme/acme-review-5" config --worktree --get core.hooksPath)" = /dev/null ] ||
  die "the reopened review folder has no core.hooksPath of its own"
grep -q 'Review opened again, agent started' "$LOG" && grep -q 'Pull request 5: https://github.com/acme/core/pull/5' "$LOG" ||
  die "acme-task 5 did not say that the review was opened again: $(cat "$LOG")"
eventually agent_ran || die "the agent did not start again for the review of PR 5"
rm "$HOME/agent"
# Its address with a tail, as copied from the PR's pages, and #5 are its number, never a task in words
for word in https://github.com/acme/core/pull/5/files 'https://github.com/Acme/core/pull/5#discussion_r5' '#5'; do
  task_bash "acme-task '$word'" > "$LOG" 2>&1 || die "acme-task $word failed: $(cat "$LOG")"
  grep -q 'Review opened again' "$LOG" || die "acme-task $word did not open the review of PR 5: $(cat "$LOG")"
  eventually agent_ran || die "the agent did not start for $word"
  [ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/acme-review-5" ] || die "the agent for $word runs in: $(cat "$HOME/agent")"
  rm "$HOME/agent"
done
# Claude starts a review with the user's settings only: the PR's own .claude/settings*.json
# (its project hooks among them) are its content, never loaded. Another agent gets no option
task_bash "acme-task 5 claude-ci" > "$LOG" 2>&1 || die "acme-task 5 claude-ci failed for an open review"
eventually agent_ran || die "claude-ci did not start for the review of PR 5"
[ "$(cat "$HOME/account-args")" = "--setting-sources
user
$(expected_review https://github.com/acme/core/pull/5)" ] ||
  die "Claude started the review without --setting-sources user: $(cat "$HOME/account-args")"
rm "$HOME/agent" "$HOME/account" "$HOME/account-args"
# Not taken: a merged PR of somebody else, and an author from outside the repo
issue 38 closed MEMBER https://github.com/acme/core/pull/38
echo '{"state": "MERGED", "headRefName": "y"}' > "$GH_DATA/pr-view-38.json"
if task_bash "acme-task 38" > "$LOG" 2>&1; then die "acme-task 38 went on for a merged PR"; fi
grep -q 'Pull request 38 is merged' "$LOG" || die "acme-task 38 does not say that the PR is merged"
issue 39 open CONTRIBUTOR https://github.com/acme/core/pull/39
if task_bash "acme-task 39" > "$LOG" 2>&1; then die "acme-task 39 went on for an outside author"; fi
grep -q -- --any-author "$LOG" || die "the refusal of an outside PR author does not name --any-author"
[ ! -e "$HOME/acme/acme-review-38" ] && [ ! -e "$HOME/acme/acme-review-39" ] || die "a refused review made a worktree"
# An issue with open PRs of somebody else linked to it: only their review, as
# one set named after the first, with a warning; the user's own linked PR and
# a closed one do not count
issue 33 open OWNER
# a closed one do not count, and one of another repo (by an outside author) is
# only named
linked 33 "35 alice MEMBER OPEN" "34 alice MEMBER OPEN" "40 ci-user OWNER OPEN" "41 bob MEMBER CLOSED" \
  "7 carol CONTRIBUTOR OPEN other/web"
head_of 34
task_bash "acme-task 33" > "$LOG" 2>&1 || die "acme-task 33 failed for an issue with linked PRs: $(cat "$LOG")"
grep -q 'already being done' "$LOG" || die "acme-task 33 gives no warning that the task is already being done"
grep -qF 'https://github.com/other/web/pull/7' "$LOG" || die "acme-task 33 does not name the linked PR of another repo"
[ ! -e "$HOME/acme/acme-issue-33" ] || die "acme-task 33 started a task of its own"
[ "$(git -C "$HOME/acme/acme-review-34" rev-parse HEAD)" = "$(git -C "$HOME/origin.git" rev-parse refs/pull/34/head)" ] ||
  die "the review of issue 33 is not on the head of its first linked PR"
eventually agent_ran || die "the agent did not start for the review of issue 33"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-review-34
1
$(expected_review "https://github.com/acme/core/pull/34 https://github.com/acme/core/pull/35")" ] ||
  die "the review agent of issue 33 got: $(cat "$HOME/agent")"
grep -qF "$HOME/acme/core: gh api graphql " "$GH_DATA/calls" || die "gh was not asked for the linked PRs in the project's repo"
# Linked PRs of other repos only: the task of the issue starts, and they are named
issue 43 open OWNER
linked 43 "8 carol MEMBER OPEN other/web"
task_bash "acme-task 43" > "$LOG" 2>&1 || die "acme-task 43 failed for an issue linked only to a PR of another repo: $(cat "$LOG")"
grep -qF 'https://github.com/other/web/pull/8' "$LOG" || die "acme-task 43 does not name the linked PR of another repo"
[ -d "$HOME/acme/acme-issue-43" ] && [ ! -e "$HOME/acme/acme-review-8" ] || die "acme-task 43 did not start the task of the issue"
in_bash "acme-wt-done issue-43" > "$LOG" 2>&1 || die "wt-done failed for issue-43"
# The comments of a linked PR count as those of a PR: an outside author is
# refused without --any-author
issue 44 open OWNER
linked 44 "45 alice MEMBER OPEN"
comments 45 MEMBER NONE
if task_bash "acme-task 44" > "$LOG" 2>&1; then die "acme-task 44 went on with an outside comment on its linked PR"; fi
grep -qF 'https://github.com/acme/core/issues/45#issuecomment-1' "$LOG" && grep -q -- --any-author "$LOG" ||
  die "the refusal does not name the outside comment of the linked PR and --any-author: $(cat "$LOG")"
[ ! -e "$HOME/acme/acme-review-45" ] && [ ! -e "$HOME/acme/acme-issue-44" ] || die "a refused linked review made a worktree"
head_of 45
task_bash "acme-task 44 --any-author" > "$LOG" 2>&1 || die "acme-task 44 --any-author failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-review-45" ] || die "acme-task 44 --any-author did not start the review of PR 45"
# The reviews and review comments of a PR count too, also on a linked PR; an
# author of the type Bot does not count, whatever the login; --any-author skips them all
for n in 46 47 48 59; do
  issue "$n" open MEMBER "https://github.com/acme/core/pull/$n"
  echo '{"state": "OPEN", "headRefName": "feature-'"$n"'"}' > "$GH_DATA/pr-view-$n.json"
done
feedback reviews-46 alice:MEMBER stranger:NONE
feedback pull-comments-47 alice:MEMBER stranger:CONTRIBUTOR
feedback reviews-48 "copilot-pull-request-reviewer[bot]:NONE:Bot" alice:MEMBER
feedback pull-comments-48 "coderabbitai[bot]:NONE:Bot" Copilot:NONE:Bot
feedback comments-48 "renovate[bot]:NONE:Bot"
feedback pull-comments-59 "helper[bot]:NONE"
for n in 46 47 48 59; do head_of "$n"; done
# A person whose login looks like that of a bot counts
if task_bash "acme-task 59" > "$LOG" 2>&1; then die "acme-task 59 went on with a comment of a person named like a bot"; fi
grep -qF 'https://github.com/acme/core/pull/1#helper[bot]' "$LOG" || die "the refusal of acme-task 59 does not name the person"
[ ! -e "$HOME/acme/acme-review-59" ] || die "a refused review of PR 59 made a worktree"
# Bots count among the comments of a PR, but not among its reviews
if task_bash "acme-task 48" > "$LOG" 2>&1; then die "acme-task 48 went on with a comment of a bot"; fi
grep -qF 'https://github.com/acme/core/pull/1#renovate[bot]' "$LOG" || die "the refusal of acme-task 48 does not name the comment of a bot"
[ ! -e "$HOME/acme/acme-review-48" ] || die "a refused review of PR 48 made a worktree"
rm "$GH_DATA/comments-48.json"
for n in 46 47; do
  if task_bash "acme-task $n" > "$LOG" 2>&1; then die "acme-task $n went on with an outside review or review comment"; fi
  grep -qF 'https://github.com/acme/core/pull/1#stranger' "$LOG" && grep -q -- --any-author "$LOG" ||
    die "the refusal of acme-task $n does not name the outside review and --any-author: $(cat "$LOG")"
  [ ! -e "$HOME/acme/acme-review-$n" ] || die "a refused review of PR $n made a worktree"
done
grep -qF "$HOME/acme/core: gh api repos/{owner}/{repo}/pulls/46/reviews --paginate " "$GH_DATA/calls" &&
  grep -qF "$HOME/acme/core: gh api repos/{owner}/{repo}/pulls/47/comments --paginate " "$GH_DATA/calls" ||
  die "gh was not asked for all reviews and review comments in the project's repo"
task_bash "acme-task 48" > "$LOG" 2>&1 || die "acme-task 48 failed for reviews and comments of bots: $(cat "$LOG")"
task_bash "acme-task 46 --any-author" > "$LOG" 2>&1 || die "acme-task 46 --any-author failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-review-48" ] && [ -d "$HOME/acme/acme-review-46" ] || die "the reviews of PRs 46 and 48 did not start"
issue 49 open OWNER
linked 49 "50 alice MEMBER OPEN"
feedback pull-comments-50 stranger:NONE
head_of 50
if task_bash "acme-task 49" > "$LOG" 2>&1; then die "acme-task 49 went on with an outside review comment on its linked PR"; fi
grep -qF 'https://github.com/acme/core/pull/1#stranger' "$LOG" || die "the refusal of acme-task 49 does not name the outside review comment"
[ ! -e "$HOME/acme/acme-review-50" ] && [ ! -e "$HOME/acme/acme-issue-49" ] || die "a refused linked review made a worktree"
# A linked PR by an author from outside the repo is refused without --any-author
issue 36 open OWNER
linked 36 "37 stranger CONTRIBUTOR OPEN"
if task_bash "acme-task 36" > "$LOG" 2>&1; then die "acme-task 36 went on for a linked PR of an outside author"; fi
grep -q 'stranger' "$LOG" && grep -q -- --any-author "$LOG" || die "the refusal does not name the outside author and --any-author"
[ ! -e "$HOME/acme/acme-review-37" ] && [ ! -e "$HOME/acme/acme-issue-36" ] || die "a refused linked review made a worktree"
# PRs that only mention the issue ("Part of #60") don't tell what is wanted: nothing
# starts, they are named with both commands. One that is closed, one of another repo
# and the user's own don't count
issue 60 open OWNER
mentioned 60 0 "62 bob MEMBER OPEN" "61 alice MEMBER OPEN" "62 bob MEMBER OPEN" "63 alice MEMBER CLOSED" \
  "9 carol MEMBER OPEN other/web" "64 ci-user OWNER OPEN"
rm -f "$HOME/agent"
refused "60 ru" 60 "PRs that only mention the issue"
grep -q 'none closes it: https://github.com/acme/core/pull/61 https://github.com/acme/core/pull/62 *$' "$LOG" ||
  die "acme-task 60 does not name the PRs that mention it, and no other: $(cat "$LOG")"
grep -qF 'acme-task 60 ru --review' "$LOG" && grep -qF 'acme-task 60 ru --own' "$LOG" ||
  die "acme-task 60 does not name both commands: $(cat "$LOG")"
if grep -q 'other repos' "$LOG"; then die "acme-task 60 names a mere mention of another repo"; fi
[ ! -e "$HOME/acme/acme-review-61" ] || die "acme-task 60 started a review nobody asked for"
# With --review they are one set, with those that close the issue, each once, and
# the agent gets the issue too; each is checked like a PR given by its number
linked 60 "62 bob MEMBER OPEN"
mentioned 60 3 "65 dan MEMBER OPEN" "62 bob MEMBER OPEN" "61 alice MEMBER OPEN" "63 alice MEMBER CLOSED" \
  "9 carol MEMBER OPEN other/web" "64 ci-user OWNER OPEN"
head_of 61
feedback pull-comments-65 stranger:NONE
if task_bash "acme-task 60 --review" > "$LOG" 2>&1; then die "acme-task 60 --review went on with an outside review comment"; fi
grep -qF 'https://github.com/acme/core/pull/1#stranger' "$LOG" || die "the refusal of acme-task 60 --review does not name the comment: $(cat "$LOG")"
[ ! -e "$HOME/acme/acme-review-61" ] || die "a refused review of issue 60 made a worktree"
feedback pull-comments-65 Copilot:NONE:Bot
task_bash "acme-task 60 --review" > "$LOG" 2>&1 || die "acme-task 60 --review failed: $(cat "$LOG")"
grep -qF 'https://github.com/other/web/pull/9' "$LOG" || die "acme-task 60 --review does not name the PR of another repo"
grep -q 'has 3 older references' "$LOG" || die "acme-task 60 --review does not say how many references were not read"
no_task 60 "acme-task 60 --review"
eventually agent_ran || die "the agent did not start for the review of issue 60"
review_60="$(expected_review "https://github.com/acme/core/pull/61 https://github.com/acme/core/pull/62 https://github.com/acme/core/pull/65 https://github.com/acme/core/issues/60")"
[ "$(cat "$HOME/agent")" = "$HOME/acme/acme-review-61
1
$review_60" ] || die "the review agent of issue 60 got: $(cat "$HOME/agent")"
rm "$HOME/agent"
# Again, also after the first PR was merged: the same review; and it goes before an open task of the issue
mentioned 60 0 "65 dan MEMBER OPEN" "62 bob MEMBER OPEN" "61 alice MEMBER MERGED"
task_bash "acme-task 60 --own" > "$LOG" 2>&1 || die "acme-task 60 --own failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-issue-60" ] || die "acme-task 60 --own started no task"
eventually agent_ran || die "the agent did not start for the task of issue 60"
rm "$HOME/agent"
task_bash "acme-task 60 --review" > "$LOG" 2>&1 || die "acme-task 60 --review failed again: $(cat "$LOG")"
grep -q 'Review opened again' "$LOG" && grep -q 'tmux: acme-review-61' "$LOG" || die "the review of issue 60 was not opened again: $(cat "$LOG")"
[ ! -e "$HOME/acme/acme-review-62" ] || die "the review of issue 60 moved to another folder"
# An open task of the issue is opened again without a question
mentioned 60 0 "61 alice MEMBER OPEN"
task_bash "acme-task 60" > "$LOG" 2>&1 || die "acme-task 60 asks although its task is open: $(cat "$LOG")"
grep -q 'Task opened again' "$LOG" || die "acme-task 60 did not open its task again: $(cat "$LOG")"
in_bash "acme-wt-done issue-60" > "$LOG" 2>&1 || die "wt-done failed for issue-60"
# An outside author of a PR that mentions the issue, as of one that closes it
issue 66 open OWNER
mentioned 66 0 "67 stranger CONTRIBUTOR OPEN"
if task_bash "acme-task 66 --review" > "$LOG" 2>&1; then die "acme-task 66 --review went on for a PR of an outside author"; fi
grep -q 'stranger (CONTRIBUTOR)' "$LOG" && [ ! -e "$HOME/acme/acme-review-67" ] || die "the PR of an outside author was not refused: $(cat "$LOG")"
# --review without such a PR creates nothing; without it the task starts, and older references are said
issue 68 open OWNER
mentioned 68 5 "69 alice MEMBER CLOSED" "9 carol MEMBER OPEN other/web" "70 ci-user OWNER OPEN"
refused "68 --review" 68 "--review without a PR of others"
grep -q 'No open PR of somebody else' "$LOG" || die "acme-task 68 --review does not say why: $(cat "$LOG")"
[ ! -e "$HOME/acme/acme-review-69" ] || die "acme-task 68 --review took a closed PR"
task_bash "acme-task 68" > "$LOG" 2>&1 || die "acme-task 68 failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-issue-68" ] && grep -q 'has 5 older references' "$LOG" || die "acme-task 68 did not start its task or hides the older references: $(cat "$LOG")"
in_bash "acme-wt-done issue-68" > "$LOG" 2>&1 || die "wt-done failed for issue-68"
# --own goes before a PR that closes the issue
issue 71 open OWNER
linked 71 "34 alice MEMBER OPEN"
task_bash "acme-task 71 --own" > "$LOG" 2>&1 || die "acme-task 71 --own failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-issue-71" ] || die "acme-task 71 --own started no task"
in_bash "acme-wt-done issue-71" > "$LOG" 2>&1 || die "wt-done failed for issue-71"
# The issue is closed only by the last PR of a chain: its review, and the others are named
rm -f "$HOME/agent"
issue 110 open OWNER
linked 110 "115 alice MEMBER OPEN"
mentioned 110 0 "115 alice MEMBER OPEN" "113 bob MEMBER OPEN"
head_of 113
head_of 115
# The PR's commit is asked for by its hash: FETCH_HEAD, which any other fetch writes too, plays no part
echo sentinel > "$HOME/acme/core/.git/FETCH_HEAD"
task_bash "acme-task 110 ru" > "$LOG" 2>&1 || die "acme-task 110 failed: $(cat "$LOG")"
[ "$(cat "$HOME/acme/core/.git/FETCH_HEAD")" = sentinel ] || die "the start of a review writes FETCH_HEAD"
[ "$(git -C "$HOME/acme/acme-review-115" rev-parse HEAD)" = "$(git -C "$HOME/origin.git" rev-parse refs/pull/115/head)" ] ||
  die "the review of issue 110 is not on the head of PR 115"
grep -q 'left out: https://github.com/acme/core/pull/113' "$LOG" && grep -qF 'acme-task 110 ru --review' "$LOG" ||
  die "acme-task 110 does not name the PR that only mentions the issue: $(cat "$LOG")"
eventually agent_ran || die "the agent did not start for the review of issue 110"
rm "$HOME/agent"
# With --review the same folder, though a lower PR joined; its agent runs, so it is named as not told, each time
tmux respawn-pane -k -t "=acme-review-115:=agent" 'sleep 60'
for _ in 1 2; do
  task_bash "acme-task 110 --review" > "$LOG" 2>&1 || die "acme-task 110 --review failed: $(cat "$LOG")"
  grep -q 'Review opened again' "$LOG" && grep -q 'was not told of: https://github.com/acme/core/pull/113' "$LOG" ||
    die "acme-task 110 --review does not name the PR the agent does not know: $(cat "$LOG")"
done
[ ! -e "$HOME/acme/acme-review-113" ] || die "the review of issue 110 got a second folder"
# A new agent gets the whole set, and is not said to miss any
tmux respawn-pane -k -t "=acme-review-115:=agent" "bash -i"
task_bash "acme-task 110" > "$LOG" 2>&1 || die "acme-task 110 failed for its open review: $(cat "$LOG")"
grep -q 'New in this review: https://github.com/acme/core/pull/113$' "$LOG" && grep -qF 'acme-task 110 --own' "$LOG" ||
  die "acme-task 110 does not say what is new and how to start a task: $(cat "$LOG")"
eventually agent_ran || die "the agent did not start again for the review of issue 110"
[ "$(tail -n +3 "$HOME/agent")" = "$(expected_review "https://github.com/acme/core/pull/113 https://github.com/acme/core/pull/115 https://github.com/acme/core/issues/110")" ] ||
  die "the review agent of issue 110 got: $(cat "$HOME/agent")"
rm "$HOME/agent"
tmux respawn-pane -k -t "=acme-review-115:=agent" 'sleep 60'
task_bash "acme-task 110" > "$LOG" 2>&1 || die "acme-task 110 failed next to its agent: $(cat "$LOG")"
grep -q 'got no keys' "$LOG" || die "acme-task 110 does not say that its agent runs: $(cat "$LOG")"
if grep -q 'not told' "$LOG"; then die "acme-task 110 names a PR its agent was given: $(cat "$LOG")"; fi
# An agent started by the number of one PR of the set knows only that one
tmux respawn-pane -k -t "=acme-review-115:=agent" "bash -i"
issue 115 open MEMBER https://github.com/acme/core/pull/115
echo '{"state": "OPEN", "headRefName": "feature-115"}' > "$GH_DATA/pr-view-115.json"
task_bash "acme-task 115" > "$LOG" 2>&1 || die "acme-task 115 failed: $(cat "$LOG")"
eventually agent_ran || die "the agent did not start for PR 115"
rm "$HOME/agent"
tmux respawn-pane -k -t "=acme-review-115:=agent" 'sleep 60'
task_bash "acme-task 110 --review" > "$LOG" 2>&1 || die "acme-task 110 --review failed: $(cat "$LOG")"
grep -q 'was not told of: https://github.com/acme/core/pull/113' "$LOG" || die "the agent of PR 115 counts as told of PR 113: $(cat "$LOG")"
# A mark that cannot be written is said (git leaves its lock behind when it is cut off)
touch "$HOME/acme/core/.git/worktrees/acme-review-115/config.worktree.lock"
task_bash "acme-task 110 --review" > "$LOG" 2>&1 || die "acme-task 110 --review failed next to a lock: $(cat "$LOG")"
grep -q 'Cannot record dev.reviewPrs = 115 113 ' "$LOG" || die "acme-task 110 --review hides that it could not write the mark: $(cat "$LOG")"
rm "$HOME/acme/core/.git/worktrees/acme-review-115/config.worktree.lock"
# None of its PRs is among the references read: the review is named, and no task starts
linked 110
mentioned 110 3 "113 bob MEMBER MERGED"
branch_refused 110 "a review whose PR 115 was not read" "no reference to its PRs was read: 115"
grep -qF "$HOME/acme/acme-review-115" "$LOG" || die "acme-task 110 does not name the folder of its review: $(cat "$LOG")"
# All of them read and merged: that review is over, and the task starts
mentioned 110 3 "113 bob MEMBER MERGED" "115 alice MEMBER MERGED"
task_bash "acme-task 110" > "$LOG" 2>&1 || die "acme-task 110 failed after its PRs were merged: $(cat "$LOG")"
[ -d "$HOME/acme/acme-issue-110" ] || die "acme-task 110 started no task: $(cat "$LOG")"
in_bash "acme-wt-done issue-110" > "$LOG" 2>&1 || die "wt-done failed for issue-110"
# Another review of a PR of the set, started by its number: not taken over, and no second one beside it
issue 116 open OWNER
mentioned 116 0 "117 alice MEMBER OPEN" "118 bob MEMBER OPEN"
issue 118 open MEMBER https://github.com/acme/core/pull/118
echo '{"state": "OPEN", "headRefName": "feature-118"}' > "$GH_DATA/pr-view-118.json"
head_of 117
head_of 118
task_bash "acme-task 118" > "$LOG" 2>&1 || die "acme-task 118 failed: $(cat "$LOG")"
beside_118() {
  if task_bash "acme-task $1" > "$LOG" 2>&1; then die "acme-task $1 went on beside the review of PR 118"; fi
  grep -qF "$HOME/acme/acme-review-118: go on there with acme-task 118, or remove it (with its .task/) by acme-wt-done review-118" "$LOG" ||
    die "acme-task $1 does not say how to go on: $(cat "$LOG")"
  [ ! -e "$HOME/acme/acme-review-117" ] || die "acme-task $1 started a second review"
}
beside_118 "116 --review"
linked 116 "117 alice MEMBER OPEN" "118 bob MEMBER OPEN"
beside_118 116
# That of the only PR that closes the issue is its review
linked 116 "118 bob MEMBER OPEN"
task_bash "acme-task 116" > "$LOG" 2>&1 || die "acme-task 116 failed for the open review of its PR: $(cat "$LOG")"
grep -q 'Review opened again' "$LOG" || die "acme-task 116 did not open the review of PR 118 again: $(cat "$LOG")"
# A merged PR that mentions the issue lends its old review folder to nobody
issue 119 open OWNER
mentioned 119 0 "5 stranger NONE MERGED" "120 alice MEMBER OPEN"
head_of 120
task_bash "acme-task 119 --review" > "$LOG" 2>&1 || die "acme-task 119 --review failed: $(cat "$LOG")"
[ -d "$HOME/acme/acme-review-120" ] || die "acme-task 119 --review did not start in review-120: $(cat "$LOG")"
# The user's own task, by a PR of theirs that closes the issue or is on its branch, or by the local
# branch: it comes back although others mention the issue, and they are named
own_task() {
  task_bash "acme-task $1" > "$LOG" 2>&1 || die "acme-task $1 asks although $2: $(cat "$LOG")"
  [ -d "$HOME/acme/acme-issue-$1" ] && grep -q 'left out: https://github.com/acme/core/pull/113' "$LOG" ||
    die "acme-task $1 did not start its task, or hides the PR of others: $(cat "$LOG")"
  [ -z "$(git -C "$HOME/acme/acme-issue-$1" config --get-regexp '^dev[.]review')" ] || die "the task $1 is marked as a review"
  in_bash "acme-wt-done issue-$1" > "$LOG" 2>&1 || die "wt-done failed for issue-$1"
}
for n in 121 122 123; do issue "$n" open OWNER; done
linked 121 "124 ci-user OWNER OPEN"
mentioned 121 0 "113 bob MEMBER OPEN"
own_task 121 "the user's PR closes the issue"
# That PR does not name the issue; one of somebody else on that branch does not count
mentioned 122 0 "113 bob MEMBER OPEN"
echo "[$(pr OPEN someone 125)]" > "$GH_DATA/pr-open-issue-122.json"
branch_refused 122 "a PR of someone else on the branch" "none closes it: https://github.com/acme/core/pull/113"
echo "[$(pr OPEN ci-user 125)]" | tee "$GH_DATA/pr-open-issue-122.json" > "$GH_DATA/pr-all-issue-122.json"
echo 'error connecting to api.github.com' > "$GH_DATA/fail-pr"
branch_refused 122 "no answer about the PRs of the branch" "gh could not tell whether issue-122 has a PR"
rm "$GH_DATA/fail-pr"
own_task 122 "the user has a PR on its branch"
mentioned 123 0 "113 bob MEMBER OPEN"
git -C "$HOME/acme/core" branch issue-123 origin/main
own_task 123 "its branch is local"
for n in 5 34 45 46 48 61 115 118 120; do in_bash "acme-wt-done review-$n" > "$LOG" 2>&1 || die "wt-done failed for review-$n"; done
rm -f "$HOME/agent"
pass "somebody else's PR, or an issue with linked open PRs of others (one set, with a warning): a review worktree from the PR's head, nothing installed or run, no upstream; not a merged PR or an outside author"

step "Task cleanup"
# task_wt <n> — the worktree of a task with one commit, as acme-task leaves it
task_wt() {
  git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-issue-$1" -b "issue-$1" origin/main
  task_commit "$1"
}
task_commit() { git -C "$HOME/acme/acme-issue-$1" commit -q --allow-empty -m "issue $1"; }
tip() { git -C "$HOME/acme/core" rev-parse "$1"; }
# merged <branch> <commit> — GitHub has a merged PR of the branch that ends with
# the commit; an issue-<n> branch has PR number <n>, any other 100
merged() {
  local number="${1#issue-}"
  [ "$number" = "$1" ] && number=100
  jq -n --argjson number "$number" --arg oid "$2" '[{number: $number, headRefOid: $oid}]' > "$GH_DATA/pr-$1.json"
}
# A merge: the PR has every local commit
mkdir "$HOME/acme/acme-issue-1/.task"
echo plan > "$HOME/acme/acme-issue-1/.task/TASK.md"
task_commit 1
git -C "$HOME/acme/core" push -q origin issue-1 issue-1:main
merged issue-1 "$(tip issue-1)"
# A squash merge after a commit made on GitHub, which only the PR's ref on
# origin still has (as after "Update branch" and an automatic branch delete)
task_wt 6
git -C "$HOME/acme/core" push -q origin issue-6
pr_head="$(git -C "$HOME/origin.git" commit-tree "issue-6^{tree}" -p issue-6 -m review)"
git -C "$HOME/origin.git" update-ref refs/pull/6/head "$pr_head"
if git -C "$HOME/acme/core" cat-file -e "$pr_head^{commit}" 2> /dev/null; then die "the PR's last commit is local"; fi
git -C "$HOME/acme/core" push -q origin \
  "$(git -C "$HOME/acme/core" commit-tree "issue-6^{tree}" -p origin/main -m "issue 6 (#6)"):main"
merged issue-6 "$pr_head"
# Kept: untracked files; a commit after the merge; no merged PR (issue 2); the session it runs in
task_wt 7
merged issue-7 "$(tip issue-7)"
touch "$HOME/acme/acme-issue-7/notes"
# A setting that hides them from a plain git status must not hide them here
git -C "$HOME/acme/core" config status.showUntrackedFiles no
task_wt 8
merged issue-8 "$(tip issue-8)"
task_commit 8
task_wt 9
merged issue-9 "$(tip issue-9)"
tmux new-session -d -s acme-issue-9 -c "$HOME/acme/acme-issue-9"
# Kept: a merged PR whose last commit origin does not have
task_wt 11
git -C "$HOME/origin.git" update-ref refs/pull/11/head main
merged issue-11 0123456789012345678901234567890123456789
# Merged, but no task: another branch, or a worktree not named acme-issue-<n>
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-feature" -b feature origin/main
merged feature "$(tip feature)"
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/other-issue-10" -b issue-10 origin/main
merged issue-10 "$(tip issue-10)"
# Reviews, as acme-task makes them: a worktree review-<n> from the PR's head, no upstream, its
# .task/ ignored. Removed when the PR is merged or closed; kept while it is open, with
# untracked files, or when it runs in its tmux session
review_wt() {
  git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-review-$1" -b "review-$1" origin/main
  git -C "$HOME/acme/acme-review-$1" commit -q --allow-empty -m "the PR's commit"
  mkdir "$HOME/acme/acme-review-$1/.task"
  echo "look 1" > "$HOME/acme/acme-review-$1/.task/notes.md"
  printf '{"state": "%s", "headRefName": "feature-%s"}\n' "$2" "$1" > "$GH_DATA/pr-view-$1.json"
}
review_wt 50 MERGED
review_wt 51 CLOSED
review_wt 52 OPEN
review_wt 53 MERGED
touch "$HOME/acme/acme-review-53/notes"
# The review of an issue's PRs, as its mark names them: kept while one of them is open
for n in 54 56 58; do
  review_wt "$n" MERGED
  git -C "$HOME/acme/acme-review-$n" config --worktree dev.reviewIssue 60
done
git -C "$HOME/acme/acme-review-54" config --worktree dev.reviewPrs "54 55"
git -C "$HOME/acme/acme-review-56" config --worktree dev.reviewPrs "56 57"
echo '{"state": "OPEN", "headRefName": "feature-55"}' > "$GH_DATA/pr-view-55.json"
tmux new-session -d -s acme-review-50 -c "$HOME/acme/acme-review-50"
# all_there <case> — every worktree is still there
all_there() {
  for wt in issue-1 issue-2 issue-6 issue-7 issue-8 issue-9 issue-11 feature review-50 review-51 review-52 review-53 review-54 review-56 review-58; do
    [ -d "$HOME/acme/acme-$wt" ] || die "$1 removed acme-$wt"
  done
}

if in_bash 'command -v gh' > /dev/null 2>&1; then
  echo "skipped: a gh outside the test's PATH, so a missing gh cannot be tested"
else
  if in_bash "acme-task-clean --yes" > "$LOG" 2>&1; then die "acme-task-clean went on without gh"; fi
  grep -q 'needs gh' "$LOG" || die "acme-task-clean does not say that it needs gh"
  all_there "acme-task-clean without gh"
fi
echo 'error connecting to api.github.com' > "$GH_DATA/fail"
if task_bash "acme-task-clean --yes" > "$LOG" 2>&1; then die "acme-task-clean went on without GitHub"; fi
rm "$GH_DATA/fail"
all_there "acme-task-clean without GitHub"
echo '{"state": "MERGED", "headRefName": "feature-57"}' > "$GH_DATA/pr-view-57.json"
# Without origin only the task whose PR's last commit must be fetched is kept
git -C "$HOME/acme/core" remote set-url origin "$HOME/nowhere.git"
task_bash "acme-task-clean --dry-run" > "$LOG" 2>&1 || die "acme-task-clean --dry-run failed without origin"
git -C "$HOME/acme/core" remote set-url origin "$HOME/origin.git"
grep -qxF "  issue-6  the last commit of its merged PR could not be fetched from origin" "$LOG" ||
  die "without origin the task 6 is not kept with its reason"
grep -qxF "  issue-1" "$LOG" || die "without origin a task decided from local data is not removed"
all_there "acme-task-clean without origin"
# One PR of a set that GitHub says nothing about is enough
rm "$GH_DATA/pr-view-57.json"
if task_bash "acme-task-clean --yes" > "$LOG" 2>&1; then die "acme-task-clean went on without an answer about PR 57"; fi
grep -q 'did not answer about pull request 57' "$LOG" || die "acme-task-clean does not name PR 57: $(cat "$LOG")"
all_there "acme-task-clean without an answer about a PR of a set"
echo '{"state": "CLOSED", "headRefName": "feature-57"}' > "$GH_DATA/pr-view-57.json"
task_bash "acme-task-clean --dry-run" > "$LOG" 2>&1 || die "acme-task-clean --dry-run failed"
all_there "acme-task-clean --dry-run"
for line in "  issue-1" "  issue-6" "  issue-9" "  issue-2  no merged PR" "  issue-7  uncommitted or untracked files" \
  "  issue-8  commits that are not in its merged PR" "  issue-11  the last commit of its merged PR is not on origin" \
  "  review-50" "  review-51" "  review-52  its PR is open" "  review-54  open PRs of its set: 55" \
  "  review-58  the PRs of its set are not recorded (dev.reviewPrs)" "  review-56" "  review-53  uncommitted or untracked files"; do
  grep -qxF "$line" "$LOG" || die "the dry run does not list: $line"
done
if grep -e feature -e issue-10 "$LOG"; then die "a worktree that is no task is listed"; fi
grep -qF "$HOME/acme/core: gh pr list --head issue-1 --state merged " "$GH_DATA/calls" ||
  die "gh was not asked for the merged PRs of the branch in the project's repo"
task_bash "echo n | acme-task-clean" > "$LOG" 2>&1 || true
grep -qF '[y/N]' "$LOG" || die "acme-task-clean did not ask"
all_there "acme-task-clean after a no"
pass "without gh or GitHub, with --dry-run or after a no nothing is removed; without origin only what needs it is kept"

# Inside the session of issue 9
in_session="$(tmux display-message -p -t =acme-issue-9: '#{socket_path},#{pid},#{session_id} #{pane_id}')"
TMUX="${in_session% *}" TMUX_PANE="${in_session#* }" task_bash "echo y | acme-task-clean" > "$LOG" 2>&1 ||
  die "acme-task-clean failed"
for n in 1 6; do
  [ ! -e "$HOME/acme/acme-issue-$n" ] || die "the merged task $n kept its worktree"
  if git -C "$HOME/acme/core" rev-parse -q --verify "issue-$n" > /dev/null; then die "the merged task $n kept its branch"; fi
  git -C "$HOME/origin.git" rev-parse -q --verify "issue-$n" > /dev/null || die "the branch issue-$n on GitHub was deleted"
done
if tmux has-session -t =acme-issue-1 2> /dev/null; then die "the merged task 1 kept its session"; fi
for n in 50 51 56; do
  [ ! -e "$HOME/acme/acme-review-$n" ] || die "the review of the finished PR $n kept its worktree"
  if git -C "$HOME/acme/core" rev-parse -q --verify "review-$n" > /dev/null; then die "the review of PR $n kept its branch"; fi
done
if tmux has-session -t =acme-review-50 2> /dev/null; then die "the review of the merged PR 50 kept its session"; fi
for n in 52 53 54 58; do
  [ -d "$HOME/acme/acme-review-$n" ] || die "the review of PR $n was removed"
  git -C "$HOME/acme/core" rev-parse -q --verify "review-$n" > /dev/null || die "the branch of the review of PR $n was deleted"
done
grep -qF "$HOME/acme/core: gh pr view 50 --json state" "$GH_DATA/calls" ||
  die "gh was not asked for the state of the reviewed PR in the project's repo"
for n in 2 7 8 9 11; do
  [ -d "$HOME/acme/acme-issue-$n" ] || die "the task $n was removed"
  git -C "$HOME/acme/core" rev-parse -q --verify "issue-$n" > /dev/null || die "the branch of the task $n was deleted"
done
tmux has-session -t =acme-issue-2 2> /dev/null || die "the session of the kept task 2 was closed"
grep -qxF "  issue-9  this command runs in its tmux session" "$LOG" || die "the own session is not named as the reason"
[ -d "$HOME/acme/acme-feature" ] && [ -d "$HOME/acme/other-issue-10" ] || die "a worktree that is no task was removed"
pass "merged tasks and the reviews of merged or closed PRs removed with their .task/, also after a squash merge; the kept ones named with the reason"

task_bash "acme-task-clean --yes" > "$LOG" 2>&1 || die "acme-task-clean --yes failed"
if grep -qF '[y/N]' "$LOG"; then die "acme-task-clean --yes asked"; fi
[ ! -e "$HOME/acme/acme-issue-9" ] || die "acme-task-clean --yes did not remove the merged task 9"
if tmux has-session -t =acme-issue-9 2> /dev/null; then die "the merged task 9 kept its session"; fi
tmux kill-server
pass "--yes removes without a question"

step "WT_DIR: new worktrees in a folder of their own, the old ones still found"
# The folder is behind a link, has a space, and begins like a worktree next to the repo
mkdir "$HOME/real wt"
ln -s "$HOME/real wt" "$HOME/acme/acme-all wt"
wt_dir="$HOME/real wt"
issue 60 open OWNER
task_wt 60
echo 'PROJECT_1_WT_DIR="$HOME/acme/acme-all wt/"' >> "$HOME/.config/dotfiles/config.sh"
# Until the next install.sh the new tasks.sh works with the files generated before
# the setting existed, which have no functions for the folder
rm -f "$HOME/agent"
task_bash "unset -f _acme_wt_path _acme_wt_dir; acme-task 60" > "$LOG" 2>&1 || die "acme-task fails with older project files"
eventually agent_ran || die "the agent did not start with older project files"
tmux kill-session -t =acme-issue-60
run_install > "$LOG" 2>&1 || die "install failed"
: > "$HOME/wt-hooks.log"
in_bash "acme-wt-new topic/login" > "$LOG" 2>&1 || die "wt-new failed with WT_DIR"
[ "$(git -C "$wt_dir/acme-topic-login" branch --show-current)" = topic/login ] || die "wt-new made no worktree in WT_DIR"
[ ! -e "$HOME/acme/acme-topic-login" ] || die "wt-new made a worktree next to the repo in spite of WT_DIR"
[ -e "$wt_dir/acme-topic-login/installed" ] || die "WT_INSTALL did not run in WT_DIR"
[ "$(tmux display-message -p -t =acme-topic-login: '#{pane_current_path}')" = "$wt_dir/acme-topic-login" ] ||
  die "the session does not start in the worktree of WT_DIR"
in_bash acme-wt-ls > "$TMP/a" 2> "$LOG"
for name in topic-login issue-60; do
  [ "$(grep -cxF "$name" "$TMP/a")" = 1 ] || die "wt-ls does not list $name once: $(cat "$TMP/a")"
done
# An open task from before the setting: no second worktree
rm -f "$HOME/agent"
task_bash "acme-task 60" > "$LOG" 2>&1 || die "acme-task failed for a task next to the repo"
eventually agent_ran || die "the agent did not start in the old worktree"
[ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/acme-issue-60" ] || die "the agent of the old task runs in: $(cat "$HOME/agent")"
[ ! -e "$wt_dir/acme-issue-60" ] || die "a second worktree was made for the old task"
# A new task and a new review
issue 61 open OWNER
rm -f "$HOME/agent"
task_bash "acme-task 61" > "$LOG" 2>&1 || die "acme-task failed with WT_DIR"
eventually agent_ran || die "the agent did not start in WT_DIR"
[ "$(sed -n 1p "$HOME/agent")" = "$wt_dir/acme-issue-61" ] || die "the agent of the new task runs in: $(cat "$HOME/agent")"
issue 62 open OWNER https://github.com/acme/core/pull/62
echo '{"state": "OPEN", "headRefName": "feature-62"}' > "$GH_DATA/pr-view-62.json"
head_of 62
task_bash "acme-task 62" > "$LOG" 2>&1 || die "the review failed with WT_DIR"
[ "$(git -C "$wt_dir/acme-review-62" branch --show-current)" = review-62 ] || die "the review is not in WT_DIR"
# Clean-up finds the finished ones in both places, and keeps what must stay
for n in 60 61; do merged "issue-$n" "$(tip "issue-$n")"; done
echo '{"state": "MERGED", "headRefName": "feature-62"}' > "$GH_DATA/pr-view-62.json"
touch "$wt_dir/acme-issue-61/notes"
task_bash "acme-task-clean --yes" > "$LOG" 2>&1 || die "acme-task-clean failed with WT_DIR"
grep -qxF "  issue-61  uncommitted or untracked files" "$LOG" || die "the task with an untracked file in WT_DIR is not kept"
[ -e "$wt_dir/acme-issue-61/notes" ] || die "acme-task-clean removed an untracked file in WT_DIR"
[ ! -e "$HOME/acme/acme-issue-60" ] || die "acme-task-clean left the merged task next to the repo"
[ ! -e "$wt_dir/acme-review-62" ] || die "acme-task-clean left the finished review in WT_DIR"
# wt-done in both places
in_bash "acme-wt-done topic/login" > "$LOG" 2>&1 || die "wt-done failed in WT_DIR"
[ ! -e "$wt_dir/acme-topic-login" ] || die "wt-done left the worktree in WT_DIR"
[ -d "$HOME/acme/acme-feature" ] || die "the old worktree to remove is missing"
in_bash "acme-wt-done feature" > "$LOG" 2>&1 || die "wt-done failed for a worktree next to the repo"
[ ! -e "$HOME/acme/acme-feature" ] || die "wt-done left the worktree next to the repo"
[ -d "$HOME/acme/core/.git" ] || die "the main repo is damaged"
tmux kill-server
pass "made, listed, opened again, cleaned up and removed in both places; older project files go on working"

step "WT_DIR for all projects, with {repo}: <repo>.worktrees/<branch>, the old ones still found"
issue 63 open OWNER
issue 64 open OWNER
task_wt 63                                                                     # next to the repo
git -C "$HOME/acme/core" worktree add -q "$wt_dir/acme-shared" -b shared origin/main # in the former WT_DIR
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/elsewhere" -b elsewhere origin/main
grep -v '^PROJECT_1_WT_DIR=' "$HOME/.config/dotfiles/config.sh" > "$TMP/config.sh"
echo 'WT_DIR="{repo}.worktrees"' >> "$TMP/config.sh"
cat "$TMP/config.sh" > "$HOME/.config/dotfiles/config.sh"
run_install > "$LOG" 2>&1 || die "install failed"
new_dir="$HOME/acme/core.worktrees"
in_bash acme-wt-ls > "$TMP/a" 2> "$LOG"
if grep -q / "$TMP/a"; then die "wt-ls prints paths before the folder exists: $(cat "$TMP/a")"; fi
in_bash "acme-wt-new topic/login" > "$LOG" 2>&1 || die "wt-new failed with {repo}"
[ "$(git -C "$new_dir/topic-login" branch --show-current)" = topic/login ] || die "wt-new made no worktree in <repo>.worktrees"
tmux has-session -t =acme-topic-login || die "the session lost the project's name"
# keeps <case> <argument of wt-done> <folder> — wt-done refuses, and the folder stays with its file
keeps() {
  echo mine > "$3/unsaved"
  if in_bash "acme-wt-done $2" > "$LOG" 2>&1; then die "$1: wt-done $2 succeeds"; fi
  [ -e "$3/unsaved" ] || die "$1: wt-done $2 deleted $3"
}
# The folder says one branch, git another: in the new folder, and under an old name anywhere
git -C "$HOME/acme/core" worktree add -q "$new_dir/issue-63" -b issue-63-v2 origin/main
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-foo" -b precious origin/main
mkdir "$new_dir/notes"
keeps "another branch under an old name" foo "$HOME/acme/acme-foo"
keeps "a plain folder" notes "$new_dir/notes"
in_bash "acme-wt-new keep-me" > "$LOG" 2>&1 || die "wt-new failed"
git -C "$HOME/acme/core" worktree lock "$new_dir/keep-me"
keeps "a locked worktree" keep-me "$new_dir/keep-me"
tmux has-session -t =acme-keep-me || die "a refused wt-done closed the session"
git -C "$HOME/acme/core" worktree unlock "$new_dir/keep-me"
git -C "$new_dir/keep-me" checkout -q -b switched
keeps "a worktree switched to another branch" keep-me "$new_dir/keep-me"
in_bash acme-wt-ls > "$TMP/a" 2> "$LOG"
if grep -qE '^(foo|notes|keep-me)$' "$TMP/a"; then die "wt-ls lists what wt-done refuses: $(cat "$TMP/a")"; fi
# A session of another repository under the same name
git init -q "$HOME/acme/other-repo"
tmux new-session -d -s acme-taken -c "$HOME/acme/other-repo"
if in_bash "acme-wt-new taken" > "$LOG" 2>&1; then die "wt-new took the session of another repository"; fi
[ ! -e "$new_dir/taken" ] || die "a refused wt-new made a worktree"
git -C "$HOME/acme/core" worktree add -q "$new_dir/taken" -b taken origin/main
in_bash "acme-wt-done taken" > "$LOG" 2>&1 || die "wt-done failed next to another's session"
tmux has-session -t =acme-taken || die "wt-done closed the session of another repository"
[ ! -e "$new_dir/taken" ] || die "wt-done left the worktree"
# Another repository where a worktree was deleted by hand
in_bash "acme-wt-new swap" > "$LOG" 2>&1 || die "wt-new failed"
rm -rf "$new_dir/swap"
git init -q "$new_dir/swap"
keeps "another repository in the place of a worktree" swap "$new_dir/swap"
rm -rf "$new_dir/swap"
in_bash "acme-wt-done swap" > "$LOG" 2>&1 || die "wt-done failed for a worktree deleted by hand"
# a/b and a-b, one of them under an old name elsewhere
in_bash "acme-wt-new a/b" > "$LOG" 2>&1 || die "wt-new failed for a/b"
git -C "$HOME/acme/core" worktree add -q "$HOME/acme/acme-a-b" -b a-b origin/main
in_bash "acme-wt-done a-b" > "$LOG" 2>&1 || die "wt-done failed for a-b next to a/b"
[ ! -e "$HOME/acme/acme-a-b" ] && [ -d "$new_dir/a-b" ] || die "wt-done a-b took a/b"
in_bash "acme-wt-done a/b" > "$LOG" 2>&1 || die "wt-done failed for a/b"
[ ! -e "$new_dir/a-b" ] || die "wt-done left a/b"
# A dot in the branch: its session goes too
in_bash "acme-wt-new release/1.2" > "$LOG" 2>&1 || die "wt-new failed for a branch with a dot"
in_bash "acme-wt-done release/1.2" > "$LOG" 2>&1 || die "wt-done failed for a branch with a dot"
if tmux list-sessions -F '#{session_name}' | grep -q '^acme-release'; then die "the session of a branch with a dot stays"; fi
# On the branch, but in a folder dev did not choose: kept like any other one with a file that is nowhere else
keeps "a worktree elsewhere" elsewhere "$HOME/acme/elsewhere"
grep -qF "$HOME/acme/elsewhere" "$LOG" || die "wt-done does not say where the worktree is"
# A branch that begins with the project's name is not mistaken for an old worktree
in_bash "acme-wt-new acme-shop" > "$LOG" 2>&1 || die "wt-new failed for a branch acme-..."
if in_bash "acme-wt-done shop" > "$LOG" 2>&1; then die "wt-done shop removed something"; fi
[ -d "$new_dir/acme-shop" ] || die "wt-done took the worktree of another branch"
in_bash acme-wt-ls > "$TMP/a" 2> "$LOG"
for name in topic-login acme-shop issue-63 shared; do
  [ "$(grep -cxF "$name" "$TMP/a")" = 1 ] || die "wt-ls does not list $name once: $(cat "$TMP/a")"
done
grep -qxF elsewhere "$TMP/a" || die "wt-ls does not list a worktree in another folder, which wt-done removes"
rm -f "$HOME/agent"
task_bash "acme-task 63" > "$LOG" 2>&1 || die "acme-task failed for an old worktree"
eventually agent_ran || die "the agent did not start in the old worktree"
[ "$(sed -n 1p "$HOME/agent")" = "$HOME/acme/acme-issue-63" ] || die "the agent of the old task runs in: $(cat "$HOME/agent")"
rm -f "$HOME/agent"
task_bash "acme-task 64" > "$LOG" 2>&1 || die "acme-task failed with {repo}"
eventually agent_ran || die "the agent did not start in <repo>.worktrees"
[ "$(sed -n 1p "$HOME/agent")" = "$new_dir/issue-64" ] || die "the agent of the new task runs in: $(cat "$HOME/agent")"
for n in 63 64; do merged "issue-$n" "$(tip "issue-$n")"; done
task_bash "acme-task-clean --yes" > "$LOG" 2>&1 || die "acme-task-clean failed with {repo}"
[ ! -e "$HOME/acme/acme-issue-63" ] && [ ! -e "$new_dir/issue-64" ] || die "acme-task-clean left a merged task"
[ -d "$new_dir/issue-63" ] || die "acme-task-clean deleted the worktree of another branch"
for b in topic/login shared acme-shop; do in_bash "acme-wt-done $b" > "$LOG" 2>&1 || die "wt-done failed for $b"; done
[ ! -e "$new_dir/topic-login" ] && [ ! -e "$wt_dir/acme-shared" ] && [ ! -e "$new_dir/acme-shop" ] || die "wt-done left a worktree"
[ -d "$HOME/acme/elsewhere" ] && [ -d "$HOME/acme/core/.git" ] || die "wt-done removed too much"
tmux kill-server 2> /dev/null || true # its last session may have gone with the last worktree
pass "made as <repo>.worktrees/<branch>; those next to the repo and in the former WT_DIR are listed, opened, cleaned up and removed"

step "Freeing a port spares systemd and shells"
# systemd --user adopts orphaned servers; killing it would end the desktop session.
# macOS names a shell with its folder, and above it is the terminal.
# The "listener" is a sleep. Its parent takes it along on TERM, outlives it
# otherwise, and ends by itself after a minute at the latest
for port_shell in systemd zsh -zsh /bin/zsh -/bin/zsh /usr/bin/login; do
  rm -f "$TMP/listener"
  sh -c 'sleep 60 & trap "kill $! 2> /dev/null; exit" TERM; echo $! > "$1.new"; mv "$1.new" "$1"; wait; exec sleep 60' \
    _ "$TMP/listener" > /dev/null 2>&1 < /dev/null &
  port_parent=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$TMP/listener" ] || sleep 0.2; done
  port_listener="$(cat "$TMP/listener")" || die "the listener did not start"
  killable="$port_listener $port_parent"
  export port_parent port_listener killable port_shell
  # The stubs know these two processes only, and the walk ends above the parent
  failing lsof 'kill -0 "$port_listener" 2> /dev/null || exit 1; echo "$port_listener"; exit 0'
  failing ps 'case "$2 $4" in
  "ppid= $port_listener") echo "$port_parent" ;;
  "ppid= $port_parent") echo 1 ;;
  "comm= $port_parent") echo "$port_shell" ;;
esac
exit 0'
  "$BASH" --noprofile --norc -c "$bounded_kill"'
  . "$HOME/.aliases.d/_port-helpers.sh"
  _free_port 3000' > "$LOG" 2>&1 || true # its status is that of the last check of the port
  if grep '^refused' "$CALLS"; then die "_free_port signals a process it was not told about"; fi
  if kill -0 "$port_listener" 2> /dev/null; then die "_free_port left the listener"; fi
  [ "$(jobs -rp)" = "$port_parent" ] || die "_free_port killed $port_shell, the parent of the listener"
  kill "$port_parent"
  wait "$port_parent" 2> /dev/null || true
done
pass "the listener is stopped, its parent is not: systemd, a shell with or without its folder"

step "Port, test and stop commands in bash"
# The stubs know one listener on one port and one orphan of any command
failing lsof '[ "$2" = ":$busy_port" ] && kill -0 "$port_listener" 2> /dev/null || exit 1; echo "$port_listener"; exit 0'
failing pgrep 'echo "pgrep $*" >> "$CALLS"; kill -0 "$port_orphan" 2> /dev/null || exit 1; echo "$port_orphan"; exit 0'
failing ps '[ "$2" != ppid= ] || echo 1; exit 0'
# on_port <port> <command line> — run it in bash while the two processes exist
on_port() {
  sleep 60 > /dev/null 2>&1 &
  port_listener=$!
  sleep 60 > /dev/null 2>&1 &
  port_orphan=$!
  busy_port="$1" killable="$port_listener $port_orphan"
  export busy_port port_listener port_orphan killable
  : > "$CALLS"
  in_bash "$bounded_kill$2" > "$LOG" 2>&1 || die "$2 failed"
  if grep '^refused' "$CALLS"; then die "$2 signals a process it was not told about"; fi
  [ -z "$(jobs -rp)" ] || die "$2 left the listener or the orphan"
}
on_port 3003 "site-app 'a b'"
grep -qF '<site><a b>' "$LOG" || die "the app command did not run with its arguments"
grep -qx 'pgrep -f show-args site a b' "$CALLS" || die "the app command does not look for its own orphans"
on_port 3001 shop-app
grep -qF '<app>' "$LOG" || die "the app command did not run after its pretest"
grep -q '^pgrep -f .*show-args app$' "$CALLS" || die "the app runs outside _run_on_port when it has a pretest"
[ "$(in_bash "${bounded_kill}shop-test 'a b'" 2> "$LOG")" = '<test><a b>' ] || die "the test command did not run"
on_port 3002 shop-stop # the second of its two ports
grep -q 'App and API servers stopped' "$LOG" || die "the stop command did not finish"
[ "$(grep '^pgrep' "$CALLS")" = "pgrep -f show-args app
pgrep -f show-args api" ] || die "the stop command does not look for the orphans of both servers"
touch "$HOME/pretest-fails"
killable="" # the two processes are gone, their PIDs may be reused
for c in shop-app shop-test; do
  if in_bash "$bounded_kill$c" > "$LOG" 2>&1; then die "$c hides a failed pretest"; fi
  if grep -qF '<' "$LOG"; then die "$c ran after a failed pretest"; fi
done
if grep '^refused' "$CALLS"; then die "a command signals a process it was not told about"; fi
pass "-app with and without a pretest, -test and -stop"

step "Git: identity and ignore file only"
[ "$(git config --global user.name)" = "CI Tester" ] || die "identity"
if git config --file "$HOME/.gitconfig" --get init.defaultBranch; then die "my defaults override Omarchy's"; fi
[ "$(git config --file "$HOME/.gitconfig" --name-only --list | sort | xargs)" = \
  "include.path includeif.gitdir:$HOME/acme/.path user.email user.name" ] || die "more than the identity in ~/.gitconfig"
[ "$(readlink "$HOME/.config/git/ignore")" = "$REPO/git/.gitignore" ] || die "ignore file"
git init -q "$HOME/acme/x"
[ "$(git -C "$HOME/acme/x" config user.email)" = "acme@example.com" ] || die "includeIf"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
for line in ".config/git/ignore → repo" "~/.gitconfig (generated)" "~/.aliases.d/ (" "claude-accounts.sh"; do
  grep -qF "$line" "$LOG" || die "check.sh does not check $line"
done
pass "identity, includeIf, the local include and the ignore file"

step "A home that had the modules zsh and git"
new_home
config "zsh git cli claude"
run_install > "$LOG" 2>&1 || die "install failed"
grep -q 'source ~/.zshrc' "$LOG" || die "install.sh does not name ~/.zshrc with the module zsh"
git config --file "$HOME/.gitconfig" --get init.defaultBranch > /dev/null || die "the module git lost its settings"
config "omarchy cli claude"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -L "$HOME/.zshrc" ] || die ".zshrc is still linked"
if git config --file "$HOME/.gitconfig" --get init.defaultBranch; then die "the settings of the module git stayed"; fi
[ -L "$HOME/.config/git/ignore" ] || die "the ignore file was unlinked"
in_bash "type claude-work" > "$LOG" 2>&1 || die "claude-work is gone"
[ -z "$(find "$HOME" -name '*.bak.*')" ] || die "a generated file was kept as a backup"
config "cli"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -L "$HOME/.config/git/ignore" ] || die "the ignore file stays linked without git and omarchy"
pass "replaced on the next run"

step "Settings of other tools in the generated ~/.gitconfig"
new_home
config "zsh git cli"
run_install > "$LOG" 2>&1 || die "install failed"
git config --global push.default simple # my change of a setting of the module git
git config --global user.email other@example.com
sed -i.x 's/PROJECT_1_NAME=acme/PROJECT_1_NAME=renamed/; s/"zsh git cli"/"omarchy cli"/' "$HOME/.config/dotfiles/config.sh"
mkdir "$HOME/private"
printf '[core]\n\teditor = vi\n' > "$HOME/private/gitconfig"
ln -s private/gitconfig "$HOME/.gitconfig.local"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(git config --file "$HOME/.gitconfig.local" --list)" = "core.editor=vi
push.default=simple" ] || die "~/.gitconfig.local must get my change, and nothing that install.sh wrote"
[ "$(git config --global user.email)" = ci@example.com ] || die "config.sh is not the source of the identity"
pass "after the module git only my own change is moved"

# What "gh auth setup-git" writes: an empty helper resets the inherited ones
for host in github.com gist.github.com; do
  git config --global --add "credential.https://$host.helper" ""
  git config --global --add "credential.https://$host.helper" '!/usr/bin/gh auth git-credential'
done
git config --global core.editor ' my "editor" # \x'
printf '[merge "own"]\n\tdriver = true\n\trecursive\n[include]\n\tpath = ~/mine\n' >> "$HOME/.gitconfig"
# settings <file> — its settings for the keys above, with every value as it is
settings() { git config --file "$1" --list -z | tr '\0\n' '\n=' | grep -E '^(credential|merge)|mine$|my '; }
settings "$HOME/.gitconfig" | sed 's/^merge.own.recursive$/&=true/' > "$TMP/a"
[ "$(wc -l < "$TMP/a" | tr -d ' ')" = 8 ] || die "the test wrote other settings than it thinks"
cp "$HOME/.gitconfig" "$TMP/gitconfig"
snapshot > "$TMP/c"
"$BASH" "$REPO/install.sh" --dry-run > "$LOG" 2>&1 < /dev/null || die "the dry run failed"
snapshot > "$TMP/d"
cmp "$TMP/c" "$TMP/d" || die "the dry run changed a file in the home"
run_install > "$LOG" 2>&1 || die "install failed"
settings "$HOME/.gitconfig.local" > "$TMP/b"
diff <(sort "$TMP/a") <(sort "$TMP/b") || die "a setting was lost or changed on its way to ~/.gitconfig.local"
for host in github.com gist.github.com; do
  [ "$(git config --file "$HOME/.gitconfig.local" --get-all "credential.https://$host.helper")" = "
!/usr/bin/gh auth git-credential" ] || die "the order of the credential helpers changed"
done
grep -q 'credential\.….helper .*moved to ~/.gitconfig.local' "$LOG" || die "the move is not reported"
if grep -q 'git-credential' "$LOG"; then die "a value is printed"; fi
[ "$(git config --global --includes core.editor)" = ' my "editor" # \x' ] || die "an older value wins in ~/.gitconfig.local"
if grep -Eq 'credential|merge|mine' "$HOME/.gitconfig"; then die "a moved setting is still in ~/.gitconfig"; fi
[ "$(readlink "$HOME/.gitconfig.local")" = private/gitconfig ] || die "the link ~/.gitconfig.local was replaced"
pass "moved as they were, through the link"

cp "$HOME/private/gitconfig" "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$TMP/a" "$HOME/private/gitconfig" || die "a second run changed ~/.gitconfig.local"
cp "$TMP/gitconfig" "$HOME/.gitconfig" # the other tool writes the same again
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$TMP/a" "$HOME/private/gitconfig" || die "a setting that is already there was added again"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
cmp "$TMP/a" "$HOME/private/gitconfig" || die "uninstall changed ~/.gitconfig.local"
pass "nothing twice, kept by uninstall.sh"

run_install > "$LOG" 2>&1 || die "install failed"
git config --global alias.keep status
cp "$HOME/.gitconfig" "$TMP/a"
touch "$HOME/.gitconfig.local.lock" "$HOME/private/gitconfig.lock" # git cannot write the file now
run_install > "$LOG" 2>&1 || die "install failed"
cmp "$TMP/a" "$HOME/.gitconfig" || die "~/.gitconfig was overwritten before its settings were saved"
grep -q 'gitconfig.*not changed' "$LOG" || die "the failure is not reported"
rm "$HOME/.gitconfig.local.lock" "$HOME/private/gitconfig.lock" "$HOME/.gitconfig.local"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(git config --file "$HOME/.gitconfig.local" --list)" = "alias.keep=status" ] || die "a missing ~/.gitconfig.local was not created"
failing mktemp 'case "$1" in -d) d="$(PATH="${PATH#*:}" mktemp -d)"; mkdir "$d/old" "$d/new"; echo "$d"; exit ;; esac'
git config --global alias.keep log
cp "$HOME/.gitconfig" "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
rm "$HOME.stubs/mktemp"
cmp "$TMP/a" "$HOME/.gitconfig" || die "~/.gitconfig was overwritten although the comparison could not be written"
pass "a failed write keeps ~/.gitconfig"

git config --global --unset alias.keep
rm "$HOME/.gitconfig.local"
# The shell expands an unquoted "~", so git may store any of the three
for path in "~/.gitconfig.local" "$HOME/.gitconfig.local" .gitconfig.local; do
  git config --global --add include.path "$path"
  git config --global --add "includeIf.gitdir:~/acme/.path" "$path"
done
run_install > "$LOG" 2>&1 || die "install failed"
git -C "$HOME" config --global --includes --list > "$LOG" 2>&1 || die "git fails: ~/.gitconfig.local includes itself"
[ ! -e "$HOME/.gitconfig.local" ] || die "an include of ~/.gitconfig.local was moved into it"
printf '[user]\n\tname = Mine\n' > "$HOME/.gitconfig-mine"
git config --global "includeIf.gitdir:~/mine/.path" "~/.gitconfig-mine"
git config --global "includeIf.gitdir:~/gone/.path" "~/.gitconfig-gone" # no such file
git config --global "includeIf.gitdir:~/acme/.path" "~/.gitconfig-acme" # of the renamed project
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(git config --file "$HOME/.gitconfig.local" --list)" = "includeif.gitdir:~/mine/.path=~/.gitconfig-mine" ] ||
  die "only the includeIf of a hand-written file must be moved"
pass "includes: the local file never into itself, my own includeIf kept"

git config --global "url.https://x:TOKEN@example.com/.insteadOf" https://example.com/
run_install > "$LOG" 2>&1 || die "install failed"
git config --file "$HOME/.gitconfig.local" --get "url.https://x:TOKEN@example.com/.insteadOf" > /dev/null ||
  die "the url setting was not moved"
if grep -q TOKEN "$LOG"; then die "a token in the name of a setting is printed"; fi
grep -q 'url\.….insteadof .*moved' "$LOG" || die "the move of the url setting is not reported"
# bash 5 takes the NUL after an incomplete character into the value
printf '[alias]\n\tcafe = caf\351\n\tafter = status\n' >> "$HOME/.gitconfig"
LC_ALL="$utf8" run_install > "$LOG" 2>&1 || die "install failed"
[ "$(git config --file "$HOME/.gitconfig.local" --get alias.after)" = status ] || die "a setting after one that is not UTF-8 was lost"
git config --file "$HOME/.gitconfig.local" --get alias.cafe > "$TMP/b"
printf 'caf\351\n' | cmp - "$TMP/b" || die "a value that is not UTF-8 was changed"
pass "no token in a name is printed, values that are not UTF-8 survive"

git config --global alias.gone status
config "git"
run_install > "$LOG" 2>&1 || die "install failed"
if grep -q gone "$HOME/.gitconfig" "$HOME/.gitconfig.local"; then die "the module git changed its behaviour"; fi
pass "only with the module omarchy"

step "uninstall.sh removes what was generated"
new_home
config "omarchy cli claude"
mkdir -p "$HOME/.config/git"
printf '[user]\n\tname = Mine\n' > "$HOME/.gitconfig"
echo mine > "$HOME/.config/git/ignore"
snapshot > "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
snapshot | grep -v ' ./.claude-work/' > "$TMP/b" # account dirs are kept
cmp "$TMP/a" "$TMP/b" || die "uninstall left a file or did not restore one"
[ ! -e "$HOME/.aliases.d" ] && [ ! -e "$HOME/.local/state/dotfiles" ] || die "uninstall left a generated dir"
pass "the home is as before"

step "uninstall.sh and the git settings of other tools"
gitconfig="$HOME/.gitconfig"
# load_again — run the command that uninstall.sh prints
load_again() {
  local cmd
  cmd="$(grep '^  git config ' "$LOG")" || die "uninstall does not say how git loads ~/.gitconfig.local again"
  "$BASH" -c "$cmd" > "$LOG" 2>&1 || die "the printed command fails"
  [ "$(git config alias.mine)" = secret-value ] || die "the printed command does not load ~/.gitconfig.local"
}
run_install > "$LOG" 2>&1 || die "install failed" # sets my own ~/.gitconfig aside
git config --global alias.mine secret-value
snapshot > "$TMP/a"
"$BASH" "$REPO/uninstall.sh" --dry-run > "$LOG" 2>&1 || die "uninstall --dry-run failed"
grep -q "gitconfig[^/]* would move .*~/.gitconfig.local" "$LOG" || die "uninstall --dry-run does not name the move"
snapshot | cmp "$TMP/a" - || die "uninstall --dry-run changed a file"
cp "$gitconfig" "$TMP/a"
touch "$HOME/.gitconfig.local.lock" # git cannot write the file now
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
cmp "$TMP/a" "$gitconfig" || die "~/.gitconfig was removed before its settings were saved"
grep -q "gitconfig[^/]* kept: .*could not be moved" "$LOG" || die "uninstall does not say that ~/.gitconfig is kept"
rm "$HOME/.gitconfig.local.lock"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ "$(git config --file "$HOME/.gitconfig.local" --list)" = "alias.mine=secret-value" ] || die "uninstall lost a setting of another tool"
if grep -q secret-value "$LOG"; then die "uninstall prints a value"; fi
grep -A 2 '^Kept' "$LOG" | grep -q '~/.gitconfig.local' || die "uninstall does not name ~/.gitconfig.local among the kept files"
[ "$(git config user.name)" = Mine ] || die "my own ~/.gitconfig was not restored"
load_again
[ "$(git config user.name)" = Mine ] || die "the printed command damaged the restored ~/.gitconfig"
# It loads the file itself now, so there is nothing to say
run_install > "$LOG" 2>&1 || die "install failed"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ "$(git config alias.mine)" = secret-value ] || die "the restored ~/.gitconfig does not load the local file"
if grep -q '^  git config ' "$LOG"; then die "uninstall says that git does not load a file that it loads"; fi
pass "moved and kept, loaded again by a restored ~/.gitconfig"

new_home
config "omarchy cli"
run_install > "$LOG" 2>&1 || die "install failed"
git config --global alias.mine secret-value
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ ! -e "$HOME/.gitconfig" ] || die "uninstall left ~/.gitconfig"
load_again
cmp "$FIXTURES/.config/git/config" "$HOME/.config/git/config" || die "the printed command changed Omarchy's git config"
[ "$(git config init.defaultBranch)" = "$(git config --file "$HOME/.config/git/config" init.defaultBranch)" ] ||
  die "Omarchy's git config is not read any more"
new_home
config "git"
OMARCHY_VERSION_FILE=/nonexistent run_install > "$LOG" 2>&1 || die "install failed"
git config --global alias.mine secret-value
OMARCHY_VERSION_FILE=/nonexistent "$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ ! -e "$HOME/.gitconfig" ] && [ ! -e "$HOME/.gitconfig.local" ] || die "uninstall moves settings outside Omarchy"
if grep -q 'gitconfig.local' "$LOG"; then die "uninstall has another output outside Omarchy"; fi
pass "also without a ~/.gitconfig, and only on Omarchy"

step "What uninstall.sh asks"
echo n | "$BASH" "$REPO/uninstall.sh" > "$LOG" 2>&1 || die "uninstall failed"
grep -q "and my lines, extras and layout choice from Omarchy's configs? \[y/N\]" "$LOG" || die "the question does not name the changes in Omarchy's configs"
echo n | OMARCHY_VERSION_FILE=/nonexistent "$BASH" "$REPO/uninstall.sh" > "$LOG" 2>&1 || die "uninstall failed"
[ "$(cat "$LOG")" = "  Remove dotfiles links and generated files from $HOME? [y/N] " ] || die "another question outside Omarchy"
"$BASH" "$REPO/uninstall.sh" --help > "$LOG" 2>&1 || die "uninstall --help failed"
for text in "Omarchy's configs" "layout choice" "~/.gitconfig.local"; do
  grep -qF "$text" "$LOG" || die "uninstall --help does not name: $text"
done
pass "names what it changes in Omarchy's configs"

step "tmux: prefix, navigation and stock keys"
new_home
config "omarchy cli"
run_install > "$LOG" 2>&1 || die "install failed"
stock_conf="$FIXTURES/.config/tmux/tmux.conf"
tmux_conf="$HOME/.config/tmux/tmux.conf"
# t <command> — tmux on the test's own server; -u, or it prints "_" for Cyrillic
t() { tmux -u "$@"; }
# tmux_start <config> — a fresh server with one session
tmux_start() {
  tmux kill-server 2> /dev/null || true
  t -f "$1" new-session -d -s one -x 150 -y 10
}
tmux_keys() { t list-keys | awk '{ $1 = $1 } 1'; }
tmux_options() { t show-options -g && t show-options -gw; }
# changed <file> <file> <awk fields> — those fields of the lines that differ
changed() { { diff "$1" "$2" || true; } | awk "/^[<>]/ { print $3 }" | LC_ALL=C sort -u; }

tmux_start "$stock_conf"
tmux_keys > "$TMP/a"
tmux_options > "$TMP/c"
stock_right="$(t show-options -gv status-right)"
tmux_start "$tmux_conf"
tmux_keys > "$TMP/b"
tmux_options > "$TMP/d"
[ "$(t show-options -gv prefix)" = C-s ] && [ "$(t show-options -gv prefix2)" = None ] || die "prefix"
printf '%s\n' '< copy-mode-vi C-h' '< copy-mode-vi C-j' '< prefix C-Space' '< prefix C-b' \
  '> copy-mode-vi C-h' '> copy-mode-vi C-j' '> copy-mode-vi C-k' '> copy-mode-vi C-l' '> prefix C-l' '> prefix C-s' \
  '> root C-h' '> root C-j' '> root C-k' '> root C-l' > "$TMP/expected"
changed "$TMP/a" "$TMP/b" '$1, $4, $5' | diff "$TMP/expected" - || die "other keys than the planned ones differ from the stock config"
printf '%s\n' @dotfiles_waiting prefix prefix2 status-right status-right-length > "$TMP/expected"
changed "$TMP/c" "$TMP/d" '$2' | diff "$TMP/expected" - || die "other options than the planned ones differ from the stock config"
t source-file "$tmux_conf"
tmux_keys | cmp - "$TMP/b" || die "a reload changes the keys"
tmux_options | cmp - "$TMP/d" || die "a reload changes the options"
[ "$(t show-options -gv status-right)" = "$(t show-options -gv @dotfiles_waiting)$stock_right" ] ||
  die "the stock status bar was replaced, or the list is there twice"
if grep -iE '#[0-9a-f]{6}' "$REPO/omarchy/tmux.conf"; then die "a fixed colour does not follow the theme"; fi
pass "only the planned keys and options differ, also after a reload"

# A client inside the same server: keys sent to its pane go through the bindings
t new-session -d -s client -x 150 -y 10 'unset TMUX; exec tmux -u attach -t =one'
press() { t send-keys -t =client: "$@"; }
in_pane() { [ "$(t display-message -p -t =one: '#{pane_index}')" = "$1" ]; }
# shows <session> <text> — its active pane shows the text
shows() { t capture-pane -p -t "=$1:" | grep -F -e "$2" > /dev/null; }
eventually shows client '1:' || die "no client"
t split-window -h -t =one:
t split-window -v -t =one:
# tmux wraps around at the edge, so with two panes the wrong direction works too
for pair in C-h:L C-j:D C-k:U C-l:R; do
  for table in root copy-mode-vi; do
    [[ "$(t list-keys -T "$table" "${pair%:*}" | tr -d '"')" == *"select-pane -${pair#*:}" ]] ||
      die "${pair%:*} in the table $table has the wrong direction"
  done
done
for move in C-h:1 C-l:3 C-k:2 C-j:3; do
  press "${move%:*}"
  eventually in_pane "${move#*:}" || die "${move%:*} does not go to pane ${move#*:}"
done
t copy-mode -t =one:
press C-h
eventually in_pane 1 || die "C-h does not leave a pane in copy mode"
mkdir "$TMP/editor"
# A process named vim that leaves the terminal's echo on. Not a link to cat: in
# newer Ubuntu that is one binary for all coreutils, which looks at its own name
ln -s "$BASH" "$TMP/editor/vim"
t respawn-pane -k -t =one:.1 "echo started; exec '$TMP/editor/vim' -c 'while read -r _; do :; done'"
eventually shows one started || die "the editor did not start"
press C-l
eventually shows one '^L' || die "C-l does not reach Neovim"
in_pane 1 || die "C-l leaves Neovim, which moves between its own splits"
t respawn-pane -k -t =one:.1 'echo ready; exec cat'
eventually shows one ready || die "the program did not start"
press C-s C-l
eventually shows one '^L' || die "prefix + C-l does not reach the program in the pane"
in_pane 1 || die "prefix + C-l leaves the pane"
pass "Ctrl+h/j/k/l between panes, in copy mode, and passed on to Neovim"

step "tmux: sessions that wait"
waiting() { t display-message -p "$(t show-options -gv @dotfiles_waiting)"; }
[ -z "$(waiting)" ] || die "a session without a bell is listed"
t new-session -d -s two 'printf "\a"; exec sleep 60'
lists_two() { [[ "$(waiting)" == *" two:1 "* ]]; }
eventually lists_two || die "waiting list"
eventually shows client ' two:1 ' || die "the status bar does not show the list"
t switch-client -c "$(t list-clients -F '#{client_name}')" -t =two
[ -z "$(waiting)" ] || die "a visited session is still listed"
tmux kill-server
pass "listed until visited"

step "tmux: Cyrillic twins"
twins="$HOME/.config/tmux/keyboard-ua-ru.conf"
[ ! -e "$twins" ] || die "the twins are linked without keyboard-ua-ru"
config "omarchy cli keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(readlink "$twins")" = "$REPO/omarchy/keyboard-ua-ru.tmux.conf" ] || die "the twins are not linked"
run_install > "$LOG" 2>&1 || die "install failed"
if grep -q 'keyboard-ua-ru.conf.*unlinked' "$LOG"; then die "a second run links the twins anew"; fi
# Only the keys of the stock file, whatever letters a later Omarchy adds
printf 'unbind-key -a -T prefix\nsource-file "%s"\n' "$stock_conf" > "$TMP/stock-only.conf"
tmux_start "$TMP/stock-only.conf"
letters="$(t list-keys -T prefix | awk '{ for (i = 2; $i != "prefix"; i++); print $(i + 1) }' | grep -x '[A-Za-z]')"
[ -n "$letters" ] || die "no letters in the stock config"
tmux_start "$tmux_conf"
# key_command <table> <key> — its binding without the key itself
key_command() { t list-keys -T "$1" "$2" | awk -v key="$2" '{ for (i = 1; $i != key; i++); $i = ""; print }'; }
# same_command <table> <latin key> <cyrillic key>
same_command() {
  local command
  command="$(key_command "$1" "$2")" && [ -n "$command" ] && [ "$command" = "$(key_command "$1" "$3")" ]
}
# The letters of the UA-RU layout that are typed without Option
layout=" q:й w:ц e:у r:к t:е y:н u:г i:ш o:щ p:з a:ф s:і d:в f:а g:п h:р j:о k:л l:д z:я x:ч c:с v:м b:и n:т m:ь
 Q:Й W:Ц E:У R:К T:Е Y:Н U:Г I:Ш O:Щ P:З A:Ф S:І D:В F:А G:П H:Р J:О K:Л L:Д Z:Я X:Ч C:С V:М B:И N:Т M:Ь "
for key in $letters; do
  twin="${layout#*" $key:"}"
  same_command prefix "$key" "${twin%%[[:space:]]*}" || die "no twin for prefix $key"
done
for pair in v:м y:н h:р j:о k:л l:д w:ц b:и n:т N:Т q:й; do
  same_command copy-mode-vi "${pair%:*}" "${pair#*:}" || die "no twin for $pair in copy mode"
done
if changed "$TMP/b" <(tmux_keys) '$1, $4, $5' | LC_ALL=C grep -v '^> [a-z-]* [^ -~]'; then die "the twins change another key"; fi
tmux kill-server
pass "every letter of the stock config, and copy mode"

config "omarchy cli"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -L "$twins" ] || die "the twins stay linked without keyboard-ua-ru"
config "omarchy cli keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
config "cli keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -L "$twins" ] || die "the twins stay linked without omarchy"
config "tmux keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(readlink "$twins")" = "$REPO/tmux/keyboard-ua-ru.conf" ] || die "the module tmux lost its own twins"
config "omarchy cli keyboard-ua-ru"
run_install > "$LOG" 2>&1 || die "install failed"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ ! -L "$twins" ] || die "uninstall left the twins"
pass "unlinked with either module and by uninstall.sh"

step "Keyboard layout"
xkb_files="types/dotfiles symbols/ua_ru rules/evdev"
# keyboard_home — a fresh home with both modules on and no layout chosen yet
keyboard_home() {
  new_home
  config "omarchy cli keyboard-ua-ru"
  choice="$HOME/.config/omarchy/keyboard-layouts"
  before="$HOME/.local/state/dotfiles/keyboard-layouts.before"
  mkdir "$HOME/.config/omarchy"
}
# xkb_links <there|gone> — check all three links
xkb_links() {
  local file
  for file in $xkb_files; do
    if [ "$1" = there ]; then
      [ "$(readlink "$HOME/.config/xkb/$file")" = "$REPO/omarchy/xkb/$file" ] || die "$file is not linked"
    else
      [ ! -L "$HOME/.config/xkb/$file" ] || die "the link $file stays"
    fi
  done
}
our_choice="XKBLAYOUT=us,ua_ru
XKBVARIANT=,"
uninstall() { "$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1; }

keyboard_home
run_install > "$LOG" 2>&1 || die "install failed"
xkb_links there
if ! command -v xkbcli > /dev/null; then
  echo "skipped: xkbcli not found"
else
  # Another model than the default one brings rules of its own
  for model in pc105 applealu_iso; do
    xkbcli compile-keymap --layout us,ua_ru --model "$model" --options omarchy:shift_caps_compose \
      < /dev/null > "$TMP/keymap" 2> "$LOG" || die "the layout does not compile"
    grep -q Multi_key "$TMP/keymap" || die "Omarchy's own XKB option is lost"
    python3 "$REPO/test/xkb_layout.py" "$REPO/keyboards/UA-RU-layout.bundle/Contents/Resources/UA-RU-layout.keylayout" \
      "$TMP/keymap" > "$LOG" 2>&1 || die "the layout differs from the macOS one ($model)"
  done
  pass "the same characters as on macOS, Alt and Omarchy's option as before"
fi

# A layout that does not compile could leave the desktop without a keyboard
keyboard_home
failing xkbcli 'exit 1'
run_install > "$LOG" 2>&1 || die "install failed"
grep -q "ua_ru does not compile" "$LOG" || die "install.sh does not report the broken layout"
[ ! -e "$choice" ] || die "a layout that does not compile was chosen"
xkb_links gone
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "BROKEN.*ua_ru" "$LOG" || die "check.sh does not report the broken layout"
pass "not set up when it does not compile"

# The same after an earlier install, as when an update of Omarchy drops its rules
for later in "" "XKBLAYOUT=us,fr"; do
  keyboard_home
  echo "XKBLAYOUT=us,de" > "$choice"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ -z "$later" ] || echo "$later" > "$choice"
  failing xkbcli 'exit 1'
  run_install > "$LOG" 2>&1 || die "install failed"
  xkb_links gone
  [ "$(cat "$choice")" = "${later:-XKBLAYOUT=us,de}" ] || die "the choice is wrong after the layout was taken out"
  grep -q "xkb/rules/evdev.*unlinked (it does not compile)" "$LOG" || die "the removal is not reported"
  failing xkbcli 'exit 0'
  run_install > "$LOG" 2>&1 || die "install failed"
  xkb_links there
  [ "$(cat "$choice")" = "${later:-$our_choice}" ] || die "the choice is wrong after the layout compiles again"
done
pass "taken out when it no longer compiles, and back when it does"

step "Keyboard layout choice"
keyboard_home
"$BASH" "$REPO/install.sh" --dry-run > "$LOG" 2>&1 < /dev/null || die "the dry run failed"
[ "$(cat "$REPO/build/.config/omarchy/keyboard-layouts")" = "$our_choice" ] || die "the dry run shows no choice"
[ ! -e "$choice" ] && [ ! -e "$HOME/.config/xkb" ] && [ ! -e "$HOME/.local" ] || die "the dry run wrote into the home"
# What Hyprland would find at the moment it is reloaded
failing hyprctl 'echo "$1 $(grep -c ua_ru "$HOME/.config/omarchy/keyboard-layouts" 2> /dev/null || :) $(cd "$HOME/.config/xkb" && ls */* | wc -l | tr -d " ")" >> "$CALLS"'
export HYPRLAND_INSTANCE_SIGNATURE=test
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(cat "$choice")" = "$our_choice" ] || die "not selected"
[ "$(grep '^reload' "$CALLS")" = "reload 1 3" ] || die "Hyprland must be reloaded once, with the choice and the links"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
[ "$(grep -Ec "OK: .*(/xkb/|keyboard-layouts)" "$LOG")" = 4 ] || die "check.sh does not report the layout"
: > "$CALLS"
snapshot > "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
snapshot > "$TMP/b"
cmp "$TMP/a" "$TMP/b" || die "the second run changed a file"
if grep -q '^reload' "$CALLS"; then die "Hyprland was reloaded without a change"; fi
"$BASH" "$REPO/uninstall.sh" --dry-run > "$LOG" 2>&1 || die "uninstall --dry-run failed"
grep -q "keyboard-layouts.*would restore" "$LOG" || die "uninstall --dry-run does not name the choice"
[ "$(cat "$choice")" = "$our_choice" ] || die "uninstall --dry-run changed the choice"
uninstall || die "uninstall failed"
[ ! -e "$choice" ] || die "uninstall left the choice"
xkb_links gone
[ "$(grep '^reload' "$CALLS")" = "reload  3" ] || die "the choice must go before the links: $(cat "$CALLS")"
unset HYPRLAND_INSTANCE_SIGNATURE
: > "$CALLS"
run_install > "$LOG" 2>&1 || die "install failed"
if grep -q '^reload' "$CALLS"; then die "hyprctl was called although Hyprland does not run"; fi
pass "made once, after the links; removed before them"

for later in "XKBLAYOUT=us,de" "XKBLAYOUT=us,ua_ru,de" ""; do
  keyboard_home
  run_install > "$LOG" 2>&1 || die "install failed"
  if [ -n "$later" ]; then echo "$later" > "$choice"; else rm "$choice"; fi
  run_install > "$LOG" 2>&1 || die "install failed"
  grep -q "keyboard-layouts.*another layout choice" "$LOG" || die "a later choice is not reported"
  "$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
  grep -q "keyboard-layouts has another" "$LOG" || die "check.sh does not report a later choice"
  # The state dir is lost, too: a list with ua_ru in it is still the user's
  case "$later" in *ua_ru*)
    rm -r "$HOME/.local/state/dotfiles"
    run_install > "$LOG" 2>&1 || die "install failed"
  esac
  [ "$(cat "$choice" 2> /dev/null || :)" = "$later" ] || die "my later choice was overwritten"
  uninstall || die "uninstall failed"
  [ "$(cat "$choice" 2> /dev/null || :)" = "$later" ] || die "uninstall changed my later choice"
  case "$later" in *ua_ru*) grep -q "ua_ru is gone" "$LOG" || die "uninstall does not warn about ua_ru" ;; esac
done
pass "a later choice of mine is kept"

# An earlier choice, through a link, and both modules turned off and on
for modules in "cli keyboard-ua-ru" "omarchy cli"; do
  keyboard_home
  printf '# mine\nXKBLAYOUT="us,de"' > "$HOME/real"
  cp "$HOME/real" "$TMP/a"
  ln -s "$HOME/real" "$choice"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$HOME/real")" = "$our_choice" ] && [ -L "$choice" ] || die "not selected through the link"
  config "$modules"
  run_install > "$LOG" 2>&1 || die "install failed"
  cmp "$TMP/a" "$HOME/real" || die "the earlier choice is not back with the modules $modules"
  [ -L "$choice" ] && [ ! -e "$before" ] || die "the link is lost or the saved file stays"
  xkb_links gone
  run_install > "$LOG" 2>&1 || die "install failed"
  if grep -q "keyboard-layouts" "$LOG"; then die "a home without the layout is mentioned"; fi
  config "omarchy cli keyboard-ua-ru"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$HOME/real")" = "$our_choice" ] || die "not selected again"
  uninstall || die "uninstall failed"
  cmp "$TMP/a" "$HOME/real" || die "uninstall did not restore the earlier choice"
done
pass "the earlier choice comes back with a disabled module and with uninstall.sh"

keyboard_home
run_install > "$LOG" 2>&1 || die "install failed"
rm -r "$HOME/.local/state/dotfiles"
uninstall || die "uninstall failed"
[ ! -e "$choice" ] || die "without the saved file the choice stays, and its layout is gone"
pass "also when the state dir is lost"

# Without types/dotfiles the rules leave no layout at all, so they must go first
for script in install uninstall; do
  keyboard_home
  run_install > "$LOG" 2>&1 || die "install failed"
  config "omarchy cli"
  failing rm 'for arg in "$@"; do case "$arg" in */.config/xkb/*) echo "${arg##*/.config/xkb/}" >> "$CALLS" ;; esac; done'
  : > "$CALLS"
  if [ "$script" = install ]; then run_install > "$LOG" 2>&1; else uninstall; fi || die "$script failed"
  [ "$(cat "$CALLS")" = "rules/evdev
symbols/ua_ru
types/dotfiles" ] || die "$script removes the links in the wrong order: $(cat "$CALLS")"
done
# What an interrupted removal may leave
for script in install uninstall; do
  keyboard_home
  config "omarchy cli"
  mkdir -p "$HOME/.config/xkb/rules"
  ln -s "$REPO/omarchy/xkb/rules/evdev" "$HOME/.config/xkb/rules/evdev"
  "$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
  grep -q "LEFTOVER.*ua_ru" "$LOG" || die "check.sh does not report a leftover link"
  if [ "$script" = install ]; then run_install > "$LOG" 2>&1; else uninstall; fi || die "$script failed"
  xkb_links gone
done
pass "the rules go first, and a half-done removal is finished"

# Killed before the choice is written (cp) or before its saved file is final (mv)
for tool in cp mv; do
  keyboard_home
  echo "XKBLAYOUT=us,de" > "$choice"
  failing "$tool" 'case "$*" in *omarchy/keyboard-layouts\ */old | *keyboard-layouts.before.tmp\ *)
    if mkdir "$HOME/killed" 2> /dev/null; then kill -9 $PPID; exit 1; fi ;; esac'
  if { run_install > "$LOG" 2>&1; } 2> /dev/null; then die "the install was not killed"; fi
  [ -d "$HOME/killed" ] || die "the install was not killed at $tool"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$choice")" = "$our_choice" ] || die "an install interrupted at $tool is not finished"
  echo "XKBLAYOUT=us,de" > "$choice"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$choice")" = "XKBLAYOUT=us,de" ] || die "going back to the earlier choice does not count as mine"
  echo "$our_choice" > "$choice"
  uninstall || die "uninstall failed"
  [ "$(cat "$choice")" = "XKBLAYOUT=us,de" ] || die "the earlier choice is lost after an interrupt at $tool"
done
pass "an interrupted install is finished by the next one"

keyboard_home
mkdir -p "$HOME/.config/xkb/rules" "$HOME/.config/xkb/symbols"
echo 'my rules' > "$HOME/.config/xkb/rules/evdev"
ln -s /my/symbols "$HOME/.config/xkb/symbols/ua_ru"
run_install > "$LOG" 2>&1 || die "install failed"
xkb_links there
uninstall || die "uninstall failed"
[ "$(cat "$HOME/.config/xkb/rules/evdev")" = 'my rules' ] &&
  [ "$(readlink "$HOME/.config/xkb/symbols/ua_ru")" = /my/symbols ] || die "my own XKB files are lost"
pass "XKB files of my own are set aside and restored"

# Backups that are links to another copy of the repo: its rules need its types
other="$TMP/other-xkb"
cp -R "$REPO/omarchy/xkb" "$other"
for answers in yes "no to the types"; do
  keyboard_home
  run_install > "$LOG" 2>&1 || die "install failed"
  for file in types/dotfiles rules/evdev; do ln -s "$other/$file" "$HOME/.config/xkb/$file.bak.20200101000000"; done
  failing mv 'case "$*" in *rules/evdev.bak.*) readlink "$HOME/.config/xkb/types/dotfiles" >> "$CALLS" ;; esac'
  : > "$CALLS"
  if [ "$answers" = yes ]; then
    uninstall || die "uninstall failed"
    [ "$(cat "$CALLS")" = "$other/types/dotfiles" ] || die "the rules were restored before their types: $(cat "$CALLS")"
    [ "$(readlink "$HOME/.config/xkb/rules/evdev")" = "$other/rules/evdev" ] || die "the rules were not restored"
  else
    printf 'y\nn\ny\n' | "$BASH" "$REPO/uninstall.sh" > "$LOG" 2>&1 || die "uninstall failed"
    [ ! -e "$HOME/.config/xkb/types/dotfiles" ] || die "the types were restored after a no"
    [ ! -e "$HOME/.config/xkb/rules/evdev" ] || die "rules without their types were restored"
    grep -q "backup not restored" "$LOG" || die "uninstall does not say why the rules stay a backup"
  fi
done
pass "restored after the removal, rules never without their types"

# The first cat into the file writes half of it and fails
half_write='case "$1" in */new) if mkdir "$HOME/failed" 2> /dev/null; then head -c 5 "$1"; exit 1; fi ;; esac'
for earlier in "XKBLAYOUT=us,de" ""; do
  keyboard_home
  [ -z "$earlier" ] || echo "$earlier" > "$choice"
  failing cat "case \"\$(/bin/cat \"\$1\" 2> /dev/null)\" in *ua_ru*) $half_write ;; esac"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ -d "$HOME/failed" ] || die "the write did not fail"
  grep -q "layout choice could not be written" "$LOG" || die "the failed write is not reported"
  [ "$(cat "$choice" 2> /dev/null || :)" = "$earlier" ] && [ ! -e "$before" ] || die "a failed write left traces"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$choice")" = "$our_choice" ] || die "not selected after a failed write"
done
keyboard_home
echo "XKBLAYOUT=us,de" > "$choice"
run_install > "$LOG" 2>&1 || die "install failed"
for script in install uninstall; do
  rm -rf "$HOME/failed"
  failing cat "case \"\$(/bin/cat \"\$1\" 2> /dev/null)\" in *us,de*) $half_write ;; esac"
  if [ "$script" = install ]; then
    config "omarchy cli"
    run_install > "$LOG" 2>&1 || die "install failed"
  elif uninstall; then
    die "uninstall must stop when the choice cannot be restored"
  fi
  [ -d "$HOME/failed" ] || die "the write did not fail"
  grep -q "could not be restored" "$LOG" || die "$script: the failed restore is not reported"
  [ "$(cat "$choice")" = "$our_choice" ] || die "$script: a failed restore damaged the choice"
  xkb_links there
done
uninstall || die "uninstall failed"
[ "$(cat "$choice")" = "XKBLAYOUT=us,de" ] || die "not restored after a failed write"
if [ "$(id -u)" != 0 ]; then # root can write to any file
  keyboard_home
  echo "XKBLAYOUT=us,de" > "$choice"
  run_install > "$LOG" 2>&1 || die "install failed"
  chmod 400 "$choice"
  if uninstall; then die "uninstall must stop when the choice cannot be written"; fi
  restore_cmd="$(grep '^  cp ' "$LOG")" || die "uninstall does not say how to keep the earlier choice"
  "$BASH" -c "$restore_cmd" > "$LOG" 2>&1 || die "the printed command fails"
  uninstall || die "uninstall failed"
  [ "$(cat "$choice")" = "XKBLAYOUT=us,de" ] || die "the printed command does not bring the earlier choice back"
else
  echo "skipped: a choice that cannot be written (root can write to any file)"
fi
pass "a failed write keeps the file, and the layout it names"

step "Keyboard switch"
if ! command -v nvim > /dev/null; then
  echo "skipped: nvim not found"
else
  keyboard_home
  run_install > "$LOG" 2>&1 || die "install failed"
  # Stand-ins for Omarchy's helpers that print each call; arg[2] is the dictation
  # they know: installed, removed, or a helper that another version lacks
  cat > "$TMP/switch.lua" <<'LUA'
local function log(name)
  return function(...)
    local words = { name }
    for _, value in ipairs({ ... }) do
      if type(value) == "table" then
        local set = {}
        for key, on in pairs(value) do set[#set + 1] = key .. "=" .. tostring(on) end
        table.sort(set)
        value = table.concat(set, " ")
      end
      words[#words + 1] = value
    end
    io.write(table.concat(words, "|"), "\n")
  end
end
hl = { unbind = log("unbind") }
o = { rebind = log("rebind"), bind_hold = log("hold") }
o.dictation_installed = function() return arg[2] ~= "removed" end
if arg[2] ~= "installed" then o[arg[2]] = nil end
dofile(arg[1])
LUA
  switch="rebind|CTRL + SPACE|Switch input language|omarchy-input-method cycle"
  for dictation in installed removed dictation_installed bind_hold; do
    expected="$switch"
    [ "$dictation" != installed ] || expected="$switch
unbind|ALT + Alt_R
hold|ALT + Alt_R|Start dictation (push-to-talk)|omarchy-dictation start|Stop dictation (push-to-talk)|omarchy-dictation stop|ignore_mods=true long_press=true non_consuming=true"
    nvim --clean --headless -l "$TMP/switch.lua" "$HOME/.config/hypr/bindings.lua" "$dictation" > "$LOG" 2>&1 ||
      die "bindings.lua fails (dictation: $dictation)"
    [ "$(cat "$LOG")" = "$expected" ] || die "wrong bindings (dictation: $dictation)"
  done
  pass "Ctrl+Space, and dictation only while Right Alt is held alone"
fi

step "Neovim: LazyVim extras"
# has_extra <name> — true when LazyVim's list holds the extra exactly once
has_extra() {
  jq -e --arg extra "lazyvim.plugins.extras.$1" '[.extras[] | select(. == $extra)] | length == 1' "$extras" > /dev/null
}
new_home
extras="$HOME/.config/nvim/lazyvim.json"
record="$HOME/.local/state/dotfiles/nvim-extras.json"
config "omarchy cli"
# One extra is Omarchy's already
echo 'NVIM_EXTRAS="lang.prisma editor.neo-tree"' >> "$HOME/.config/dotfiles/config.sh"
mode_and_inode "$extras" > "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
for extra in editor.neo-tree lang.typescript lang.prisma; do has_extra "$extra" || die "$extra is not merged"; done
mode_and_inode "$extras" | cmp - "$TMP/a" || die "lazyvim.json was replaced or has another mode"
jq --indent 2 -S . "$extras" > "$TMP/b"
[ "$(cat "$TMP/b")" = "$(cat "$extras")" ] && [ -n "$(tail -c 1 "$extras")" ] || die "not formatted as LazyVim does"
[ -f "$record" ] || die "nothing is recorded"
if grep -q neo-tree "$record"; then die "Omarchy's extra is recorded as mine"; fi
cmp "$FIXTURES/.config/nvim/lazyvim.json" \
  "$(find "$HOME/.config/dotfiles/backups" -path "*/omarchy/.config/nvim/lazyvim.json")" || die "lazyvim.json was not backed up"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "OK: .*lazyvim.json" "$LOG" || die "check.sh does not report the extras"
snapshot > "$TMP/a"
run_install > "$LOG" 2>&1 || die "install failed"
snapshot | cmp - "$TMP/a" || die "the second run changed a file"
pass "merged into Omarchy's list"

# I add one of my own in :LazyExtras, and turn off one that came from my list
jq '.extras += ["lazyvim.plugins.extras.lang.go"] | .extras -= ["lazyvim.plugins.extras.lang.yaml"]' "$extras" > "$TMP/a"
cat "$TMP/a" > "$extras"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "LOST.*lazyvim.json" "$LOG" || die "check.sh misses a lost extra"
config "omarchy cli"
echo 'NVIM_EXTRAS="lang.go"' >> "$HOME/.config/dotfiles/config.sh"
run_install > "$LOG" 2>&1 || die "install failed"
if has_extra lang.prisma; then die "an extra that is no longer wanted stays"; fi
for extra in editor.neo-tree lang.go lang.yaml; do has_extra "$extra" || die "$extra is missing"; done
if grep -q lang.go "$record"; then die "an extra of the user is recorded as mine"; fi
# omarchy-nvim-refresh
cp "$FIXTURES/.config/nvim/lazyvim.json" "$extras"
run_install > "$LOG" 2>&1 || die "install failed"
has_extra lang.yaml || die "the extras are not restored"
jq '.extras += ["lazyvim.plugins.extras.lang.rust"]' "$extras" > "$TMP/a"
cat "$TMP/a" > "$extras"
"$BASH" "$REPO/uninstall.sh" --dry-run > "$LOG" 2>&1 || die "uninstall failed"
grep -q "lazyvim.json.*would remove" "$LOG" || die "uninstall --dry-run does not name the extras"
has_extra lang.yaml || die "uninstall --dry-run removed an extra"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
jq -S '.extras += ["lazyvim.plugins.extras.lang.rust"]' "$FIXTURES/.config/nvim/lazyvim.json" > "$TMP/a"
jq -S . "$extras" | cmp - "$TMP/a" || die "uninstall must take out my extras and nothing else"
pass "dropped, restored and withdrawn, the user's own stay"

step "Neovim: lazyvim.json that cannot be changed"
new_home
extras="$HOME/.config/nvim/lazyvim.json"
record="$HOME/.local/state/dotfiles/nvim-extras.json"
config "omarchy cli"
for text in 'not json' '' '[]' '{"extras": "x"}'; do
  printf '%s' "$text" > "$extras"
  run_install > "$LOG" 2>&1 || die "install failed"
  [ "$(cat "$extras")" = "$text" ] || die "an invalid lazyvim.json was changed"
  grep -q "lazyvim.json.*not a valid" "$LOG" || die "install.sh does not name the invalid file"
  [ ! -e "$record" ] || die "extras were recorded but not added"
done
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
grep -q "BROKEN.*lazyvim.json" "$LOG" || die "check.sh does not name the invalid file"
mv "$extras" "$HOME/real.json"
cp "$FIXTURES/.config/nvim/lazyvim.json" "$HOME/real.json"
ln -s "$HOME/real.json" "$extras"
run_install > "$LOG" 2>&1 || die "install failed"
[ -L "$extras" ] && grep -q lang.yaml "$HOME/real.json" || die "a symlinked lazyvim.json is not written through"
cp "$extras" "$TMP/a"
cp "$record" "$TMP/b"
echo 'NVIM_EXTRAS="lang.prisma"' >> "$HOME/.config/dotfiles/config.sh"
# The first cat into the file writes half of it and fails
failing cat 'case "$1" in */new) if mkdir "$HOME/failed" 2> /dev/null; then head -c 20 "$1"; exit 1; fi ;; esac'
run_install > "$LOG" 2>&1 || die "install failed"
[ -d "$HOME/failed" ] || die "the write did not fail"
cmp "$TMP/a" "$extras" || die "a failed write changed lazyvim.json"
cmp "$TMP/b" "$record" || die "a failed write changed the record"
grep -q "lazyvim.json.*could not be written" "$LOG" || die "the failed write is not reported"
config "cli"
run_install > "$LOG" 2>&1 || die "install failed"
jq -S . "$FIXTURES/.config/nvim/lazyvim.json" > "$TMP/a"
jq -S . "$extras" | cmp - "$TMP/a" || die "the extras stay after omarchy was removed"
[ ! -e "$record" ] || die "the record stays after omarchy was removed"
config "omarchy cli"
rm -r "$HOME/.config/nvim"
run_install > "$LOG" 2>&1 || die "install failed"
grep -q "config/nvim[^/].*not found" "$LOG" || die "install.sh does not report the missing config"
[ ! -e "$HOME/.config/nvim" ] || die "a config dir was made up: omarchy-nvim-setup would leave it as it is"
pass "reported, and left as it was"

step "Neovim: links"
new_home
config "omarchy cli"
plugin_link="$HOME/.config/nvim/lua/plugins/dotfiles.lua"
# Links of my own into the repo in a kept dir, as deep as the plugin file
mkdir -p "$HOME/.config/dotfiles/local/nvim"
ln -s "$REPO/editor" "$HOME/.config/dotfiles/local/nvim/mine"
"$BASH" "$REPO/install.sh" --dry-run > "$LOG" 2>&1 < /dev/null || die "the dry run failed"
[ -f "$REPO/build/.config/nvim/lua/plugins/dotfiles.lua" ] || die "the dry run shows no plugin file"
grep -q lang.yaml "$REPO/build/.config/nvim/lazyvim.json" || die "the dry run shows no extras"
cmp "$FIXTURES/.config/nvim/lazyvim.json" "$HOME/.config/nvim/lazyvim.json" || die "the dry run changed lazyvim.json"
[ ! -e "$HOME/.local" ] && [ ! -e "$plugin_link" ] || die "the dry run wrote into the home"
run_install > "$LOG" 2>&1 || die "install failed"
[ "$(readlink "$plugin_link")" = "$REPO/omarchy/nvim.lua" ] || die "the plugin file is not linked"
[ "$(readlink "$HOME/.config/nvim/mermaid.json")" = "$REPO/editor/nvim/mermaid.json" ] || die "mermaid.json is not linked"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
[ "$(grep -c "OK: .*nvim/.*→ repo" "$LOG")" = 2 ] || die "check.sh does not report the links"
config "cli"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -L "$plugin_link" ] && [ ! -L "$HOME/.config/nvim/mermaid.json" ] || die "the links stay without omarchy"
config "omarchy cli"
run_install > "$LOG" 2>&1 || die "install failed"
"$BASH" "$REPO/uninstall.sh" --yes > "$LOG" 2>&1 || die "uninstall failed"
[ ! -L "$plugin_link" ] && [ ! -L "$HOME/.config/nvim/mermaid.json" ] || die "uninstall left the links"
[ -L "$HOME/.config/dotfiles/local/nvim/mine" ] || die "uninstall removed a link of a local extension"
pass "made, checked and removed"

step "Switching between omarchy and the modules it replaces"
# On a copy of the repo, because ~/.config/nvim becomes a link into it
copy="$TMP/repo"
mkdir "$copy"
cp -R "$REPO"/[!.]* "$copy/"
ln -s "$copy" "$TMP/repo-alias"
run_copy() { "$BASH" "$copy/$1" "${@:2}" > "$LOG" 2>&1 < /dev/null || die "$1 failed"; }
repo_unchanged() { diff -r "$REPO/editor" "$copy/editor" || die "the repo was changed: $1"; }
# is_stock <dir or file> <path in the stock home>
is_stock() { diff -r "$1" "$TMP/stock/$2" || die "$1 is not Omarchy's clean file"; }
new_home
mkdir "$HOME/.config/nvim/lua/plugins" # Omarchy has it, with files that no test needs
cp -R "$HOME" "$TMP/stock"
nvim_dir="$HOME/.config/nvim"
record="$HOME/.local/state/dotfiles/nvim-extras.json"
config "omarchy cli"
run_copy install.sh
config "nvim cli"
run_copy install.sh
repo_unchanged "omarchy to nvim"
[ "$(readlink "$nvim_dir")" = "$copy/editor/nvim" ] || die "the module nvim is not linked"
is_stock "$nvim_dir".bak.* .config/nvim
[ ! -e "$record" ] || die "the record stays"
config "omarchy cli"
run_copy install.sh
repo_unchanged "nvim to omarchy"
[ ! -e "$nvim_dir" ] || die "Omarchy's config dir was made up"
mv "$nvim_dir".bak.* "$nvim_dir"
run_copy install.sh
grep -q lang.yaml "$nvim_dir/lazyvim.json" || die "the extras are not back"
pass "Omarchy's Neovim config is set aside clean, the repo's is never written"

# The extras cannot be taken out, and then the link to the repo is in their place
failing jq 'exit 1'
config "nvim cli"
run_copy install.sh
rm "$HOME.stubs/jq"
[ -f "$record" ] || die "the record is gone although the extras stay"
cp "$record" "$TMP/a"
run_copy install.sh
repo_unchanged "install.sh with a leftover record"
cmp "$TMP/a" "$record" || die "the record of the extras in the .bak dir is gone"
grep -q "nvim-extras.json.*kept" "$LOG" || die "install.sh does not say that the record is kept"
run_copy uninstall.sh --yes
repo_unchanged "uninstall.sh with a leftover record"
is_stock "$nvim_dir" .config/nvim
[ ! -e "$record" ] || die "uninstall left the record"
pass "a leftover record waits for the config it belongs to"

# A link to the repo that install.sh and uninstall.sh do not recognise as theirs
for modules in "omarchy cli" "cli"; do
  for script in install.sh uninstall.sh; do
    new_home
    config "omarchy cli"
    run_copy install.sh
    rm -r "$HOME/.config/nvim"
    ln -s "$TMP/repo-alias/editor/nvim" "$HOME/.config/nvim"
    config "$modules"
    if [ "$script" = install.sh ]; then run_copy install.sh; else run_copy uninstall.sh --yes; fi
    repo_unchanged "$script, modules $modules, linked by another path"
  done
done
pass "also when it is linked by another path"

new_home
config "omarchy cli keyboard-ua-ru"
run_copy install.sh
config "zsh tmux nvim ghostty cli keyboard-ua-ru"
run_copy install.sh
diff -r "$REPO/tmux" "$copy/tmux" && diff -r "$REPO/terminal" "$copy/terminal" && diff -r "$REPO/omarchy" "$copy/omarchy" ||
  die "the repo was changed"
for f in .bashrc .config/tmux/tmux.conf .config/hypr/bindings.lua; do is_stock "$HOME/$f" "$f"; done
is_stock "$HOME/.config/ghostty/config".bak.* .config/ghostty/config
[ "$(readlink "$HOME/.config/tmux/keyboard-ua-ru.conf")" = "$copy/tmux/keyboard-ua-ru.conf" ] || die "the twins are not those of the module tmux"
pass "the include lines and the twins' link"

step "A repo that was moved"
# moved_repo — install from a copy of the repo in a home with both modules, then move it
moved_repo() {
  keyboard_home
  echo mine > "$HOME/.config/nvim/mermaid.json"
  rm -rf "$TMP/old-place" "$TMP/new-place"
  mkdir "$TMP/old-place"
  cp -R "$REPO"/[!.]* "$TMP/old-place/"
  copy="$TMP/old-place"
  run_copy install.sh
  # Older than a backup that the next run makes
  mv "$HOME/.config/nvim/mermaid.json".bak.* "$HOME/.config/nvim/mermaid.json.bak.20200101000000"
  mv "$TMP/old-place" "$TMP/new-place"
  copy="$TMP/new-place"
  failing rm 'for arg in "$@"; do case "$arg" in */.config/xkb/*) echo "xkb ${arg##*/.config/xkb/}" >> "$CALLS" ;; esac; done'
  : > "$CALLS"
}
# old_links — the links to the old place under the names of the module omarchy
old_links() {
  find "$HOME/.config" -type l ! -path '*/.config/git/*' | while IFS= read -r f; do
    case "$(readlink "$f")" in "$TMP/old-place"/*) echo "$f" ;; esac
  done
}
rules_first() {
  [ "$(grep '^xkb' "$CALLS" | head -n 3)" = "xkb rules/evdev
xkb symbols/ua_ru
xkb types/dotfiles" ] || die "the links are removed in the wrong order: $(cat "$CALLS")"
}

moved_repo
[ "$(old_links | wc -l | tr -d ' ')" = 6 ] || die "the test expects six links: $(old_links)"
run_copy uninstall.sh --dry-run
[ "$(grep -Ec "/(dotfiles.lua|mermaid.json|keyboard-ua-ru.conf|types/dotfiles|ua_ru|evdev)[^/]* would remove" "$LOG")" = 6 ] ||
  die "uninstall --dry-run does not name the links to the old place"
run_copy uninstall.sh --yes
[ -z "$(old_links)" ] || die "uninstall left links to the old place: $(old_links)"
[ ! -e "$choice" ] || die "uninstall left the layout choice"
rules_first
[ "$(cat "$HOME/.config/nvim/mermaid.json")" = mine ] || die "uninstall did not restore my file"
pass "uninstall.sh removes the links to the old place"

moved_repo
HYPRLAND_INSTANCE_SIGNATURE="test" run_copy install.sh
grep -q '^hyprctl reload' "$CALLS" || die "Hyprland is not reloaded when the layout is linked anew"
[ "$(readlink "$HOME/.config/nvim/lua/plugins/dotfiles.lua")" = "$copy/omarchy/nvim.lua" ] || die "the plugin file is not linked anew"
[ -n "$(old_links)" ] || die "the test expects backups of the old links"
run_copy uninstall.sh --yes
[ -z "$(old_links)" ] || die "uninstall restored or left links to the old place: $(old_links)"
[ "$(cat "$HOME/.config/nvim/mermaid.json")" = mine ] || die "uninstall did not restore my file from before the first install"
pass "their backups are not restored, an older one of mine is"

moved_repo
config "cli"
run_copy install.sh
[ -z "$(old_links)" ] || die "links to the old place stay without omarchy: $(old_links)"
[ ! -e "$choice" ] || die "the layout choice stays without omarchy"
rules_first
grep -q "dotfiles.lua.*unlinked (module omarchy disabled)" "$LOG" || die "the removal is not reported"
# A link of mine that dangles, and one to a copy of the repo that is still there
ln -s /gone/mermaid.json "$HOME/.config/nvim/mermaid.json"
ln -s "$REPO/omarchy/nvim.lua" "$HOME/.config/nvim/lua/plugins/dotfiles.lua"
run_copy install.sh
run_copy uninstall.sh --yes
[ "$(readlink "$HOME/.config/nvim/mermaid.json")" = /gone/mermaid.json ] &&
  [ "$(readlink "$HOME/.config/nvim/lua/plugins/dotfiles.lua")" = "$REPO/omarchy/nvim.lua" ] || die "a foreign link was removed"
pass "removed with the module omarchy, foreign links stay"

step "Neovim: plugin file"
if ! command -v nvim > /dev/null; then
  echo "skipped: nvim not found"
else
  new_home
  config "omarchy cli mermaid keyboard-ua-ru"
  cat >> "$HOME/.config/dotfiles/config.sh" <<'CONFIG'
NVIM_EXTRAS="lang.prisma"
NVIM_PLUGINS="ci/plugin-one ci/plugin-two"
CONFIG
  mkdir -p "$HOME/.config/dotfiles/local/nvim/plugins"
  echo 'return { "ci/local-plugin" }' > "$HOME/.config/dotfiles/local/nvim/plugins/ci.lua"
  echo 'vim.g.ci_local_init = (vim.g.ci_local_init or 0) + 1' > "$HOME/.config/dotfiles/local/nvim/init.lua"
  run_install > "$LOG" 2>&1 || die "install failed"
  mkdir -p "$HOME.stubs"
  for tool in hyprctl google-chrome-stable; do
    printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$tool" > "$HOME.stubs/$tool"
  done
  chmod +x "$HOME.stubs"/*
  PATH="$HOME.stubs:$PATH"
  lua_test() { nvim --clean --headless -l "$REPO/test/omarchy-nvim.lua" "$@" > "$LOG" 2>&1; }
  : > "$CALLS"
  CHROME="$HOME.stubs/google-chrome-stable" lua_test || die "plugin file"
  [ "$(cat "$CALLS")" = "hyprctl switchxkblayout all 0" ] || die "':' must switch to the Latin layout once, with hyprctl"
  printf '#!/bin/sh\necho "macism $*" >> "$CALLS"\n' > "$HOME.stubs/macism"
  chmod +x "$HOME.stubs/macism"
  : > "$CALLS"
  PUPPETEER_EXECUTABLE_PATH=/mine CHROME=/mine lua_test || die "plugin file with macism"
  [ "$(cat "$CALLS")" = "macism com.apple.keylayout.ABC" ] || die "':' must use macism when it is there"
  pass "specs, options, keys and autocommands, in LazyVim's order"

  # A copy of the repo with two files that fail
  mkdir -p "$TMP/broken/editor" "$TMP/broken/omarchy"
  cp -R "$REPO/editor/nvim" "$TMP/broken/editor/"
  cp "$REPO/omarchy/nvim.lua" "$TMP/broken/omarchy/"
  echo 'error("boom")' > "$TMP/broken/editor/nvim/lua/plugins/matchup.lua"
  echo 'not lua' > "$TMP/broken/editor/nvim/lua/config/options.lua"
  ln -sf "$TMP/broken/omarchy/nvim.lua" "$HOME/.config/nvim/lua/plugins/dotfiles.lua"
  lua_test broken || die "a broken file"
  pass "an error costs only the file it is in"
fi

step "Mermaid: the browser of mmdc"
new_home
config "omarchy cli mermaid"
mkdir "$HOME.stubs"
printf '#!/bin/sh\necho "${PUPPETEER_EXECUTABLE_PATH-unset}" >> "$CALLS"\n' > "$HOME.stubs/mmdc"
printf '#!/bin/sh\n' > "$HOME.stubs/google-chrome-stable"
chmod +x "$HOME.stubs"/*
PATH="$HOME.stubs:$PATH"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
PUPPETEER_EXECUTABLE_PATH=/mine "$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
OMARCHY_VERSION_FILE=/nonexistent "$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
rm "$HOME.stubs/google-chrome-stable"
"$BASH" "$REPO/check.sh" > "$LOG" 2>&1 || die "check.sh failed"
[ "$(cat "$CALLS")" = "$HOME.stubs/google-chrome-stable
/mine
unset
unset" ] || die "mmdc must get Chrome's path on Omarchy only, and only when none is set: $(cat "$CALLS")"
pass "Google Chrome, unless another one is set"

step "Packages"
# Linux may have the optional tools in /usr/bin, so link everything but them
mkdir "$TMP/sys"
for dir in /usr/bin /bin /usr/sbin /sbin; do
  ln -s "$dir"/* "$TMP/sys/" 2> /dev/null || true # names that are in both /usr/bin and /bin
done
for tool in fzf fd fdfind rg jq gh lsof mmdc magick convert gs ffmpeg claude openvpn; do rm -f "$TMP/sys/$tool"; done
new_home
config "omarchy cli mermaid media claude vpn" # openvpn has no package there
# jq is linked among the stubs, git must not reach the network
failing git 'case "$1" in clone) echo "git $*" >> "$CALLS"; exit 1 ;; esac'
mkdir "$HOME.tools"
for tool in "$TMP"/bin/*; do ln -s "$tool" "$HOME.tools/"; done
rm "$HOME.tools/jq"
PATH="$HOME.stubs:$HOME.tools:$TMP/sys"
run_install > "$LOG" 2>&1 || die "install failed"
[ ! -s "$CALLS" ] || die "something was installed without a yes"
"$BASH" "$REPO/install.sh" --yes > "$LOG" 2>&1 < /dev/null || die "install failed"
printf 'pkg add %s\n' claude-code fd ffmpeg fzf ghostscript github-cli imagemagick jq lsof mermaid-cli ripgrep > "$TMP/a"
sort "$CALLS" > "$TMP/b"
diff "$TMP/a" "$TMP/b" || die "packages must go through omarchy pkg add, and nothing else"
grep -q "lazyvim.json.*jq not found" "$LOG" || die "install.sh does not say that the extras need jq"
pass "installed by omarchy pkg add only"

printf '\n\033[1;32mAll Omarchy checks passed.\033[0m\n'
