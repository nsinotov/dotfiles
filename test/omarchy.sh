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
  HOME="$(mktemp -d "$TMP/home.XXXXXX")"
  CALLS="$HOME.calls"
  PATH="$TMP/bin:/usr/bin:/bin:/usr/sbin:/sbin"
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

printf '\n\033[1;32mAll Omarchy checks passed.\033[0m\n'
