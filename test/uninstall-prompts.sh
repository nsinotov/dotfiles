#!/usr/bin/env bash
# ===========================================
# Uninstall prompts — uninstall.sh asks about every backup and removes every link
# ===========================================
# Pipes answers into uninstall.sh and checks the home afterwards. Every run gets
# a home of its own, so it touches nothing on the machine.
# Run by test/run.sh and test/macos-dry-run.sh, or on its own.

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
LOG="$TMP/output.log"
trap 'rm -rf "$TMP"' EXIT

# Links into the repo that have a backup; ~/bin/vpn is one without
BACKED_UP=(.zshrc .tmux.conf .config/starship.toml .config/ghostty/config .config/git/ignore)
STAMP=20200101000000

# The output of the last run explains most failures
fail() {
  cat "$LOG" >&2
  printf '\nFAIL: %s\n' "$1" >&2
  exit 1
}

# link <target in the repo> <path in the home>
link() {
  mkdir -p "$(dirname "$HOME/$2")"
  ln -s "$REPO/$1" "$HOME/$2"
}

# uninstall <answer>... — run uninstall.sh in a new home; after the last answer
# the input ends
uninstall() {
  local path
  HOME="$(mktemp -d "$TMP/home.XXXXXX")"
  link shell/.zshrc .zshrc
  link tmux/.tmux.conf .tmux.conf
  link prompt/starship.toml .config/starship.toml
  link terminal/ghostty/config .config/ghostty/config
  link git/.gitignore .config/git/ignore
  link tools/vpn bin/vpn
  for path in "${BACKED_UP[@]}"; do echo "my $path" > "$HOME/$path.bak.$STAMP"; done
  # An empty environment: no XDG_* or other setting of the real shell reaches the script
  printf '%s\n' "$@" | env -i HOME="$HOME" PATH="$PATH" OMARCHY_VERSION_FILE=/nonexistent \
    "$BASH" "$REPO/uninstall.sh" > "$LOG" 2>&1 || fail "uninstall.sh failed"
}

# asked — the paths whose backup was offered, in the order of the questions,
# which depends on the file system
asked() { sed -n "s|.*Restore $HOME/\(.*\) from .*? \[y/N\].*|\1|p" "$LOG"; }

# expect <what happens> [<path>...] — no link is left, each backup was offered
# once, those of the given paths are still backups and the others are restored
expect() {
  local what="$1" left path
  shift
  left="$(find "$HOME" -type l)"
  [ -z "$left" ] || fail "$what: links into the repo remain: $left"
  for path in "${BACKED_UP[@]}"; do
    if [[ " $* " == *" $path "* ]]; then
      [ ! -e "$HOME/$path" ] || fail "$what: ~/$path was restored without a yes"
      [ "$(cat "$HOME/$path.bak.$STAMP")" = "my $path" ] || fail "$what: the backup of ~/$path is gone"
    else
      [ "$(cat "$HOME/$path" 2> /dev/null)" = "my $path" ] || fail "$what: ~/$path was not restored"
      [ ! -e "$HOME/$path.bak.$STAMP" ] || fail "$what: the backup of ~/$path is still there"
    fi
  done
  [ "$(asked | sort)" = "$(printf '%s\n' "${BACKED_UP[@]}" | sort)" ] || fail "$what: not one question per backup"
}

# The first answer is for the question whether to remove anything at all
uninstall y y y y y y
expect "yes to everything"

uninstall y y y n y y
expect "no to the third backup" "$(asked | sed -n 3p)"

uninstall y
expect "input that ends after the first question" "${BACKED_UP[@]}"

echo "uninstall-prompts: all checks passed"
