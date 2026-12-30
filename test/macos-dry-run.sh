#!/usr/bin/env bash
# ===========================================
# macos-dry-run.sh — macOS checks without touching $HOME (CI and local)
# ===========================================
# Runs install.sh --dry-run with every module enabled under the system bash
# (3.2 on macOS, what a fresh Mac has), then checks the generated files in
# build/, the keyboard bundle and the `dotfiles` command, and runs
# test/omarchy.sh, which needs tmux. Uses a temporary config dir, so the real
# ~/.config/dotfiles is never read.

# shellcheck disable=SC2088  # "~" in messages is display text, not a path

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$REPO/build"
CONF="$(mktemp -d)"
trap 'rm -rf "$CONF"' EXIT

step() { printf '\n\033[1;34m== %s ==\033[0m\n' "$1"; }
pass() { printf '\033[1;32m✓ %s\033[0m\n' "$1"; }
die()  { printf '\033[1;31m✗ %s\033[0m\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || die "macOS only (use the Docker test on Linux)"

step "Sample config with every module"
mkdir -p "$CONF/dotfiles/local"
cat > "$CONF/dotfiles/config.sh" <<'EOF'
GIT_USER_NAME="CI Tester"
GIT_USER_EMAIL="ci@example.com"
DOTFILES_MODULES="zsh git cli tmux nvim mermaid starship sesh ghostty aerospace hyprmac vpn media claude keyboard-ua-ru"
PROJECT_1_NAME=acme
PROJECT_1_APP="yarn start"
PROJECT_1_APP_PORT=3000
PROJECT_1_TMUX_WINDOWS="api:3:main-vertical code:2"
CLAUDE_ACCOUNT_1_NAME=work
NVIM_EXTRAS="lang.prisma"
EOF
# The worktree repo lives in the temp dir, so the wt-ls step can create it.
# It is named acme-core on purpose: it shares the acme- prefix of its worktrees.
echo "PROJECT_1_WT_REPO=\"$CONF/projects/acme-core\"" >> "$CONF/dotfiles/config.sh"
printf '[[on-window-detected]]\nif.app-id = "com.example.app"\nrun = "layout floating"\n' \
  > "$CONF/dotfiles/aerospace.local.toml"
# A pinned app, one more floating app, a wider gap and a keybind
cat > "$CONF/dotfiles/hyprmac.local.json" <<'EOF'
{
  "gapSize": 12,
  "windowRules": [{ "bundleID": "com.example.app", "workspace": 8 }],
  "excludedBundleIDs": ["com.example.float"],
  "keybinds": [{ "keyCode": 4, "modifiers": 9, "action": { "toggleSplit": {} } }]
}
EOF
pass "config in $CONF"

step "install.sh --dry-run under /bin/bash $(/bin/bash -c 'echo $BASH_VERSION')"
env -i HOME="$HOME" PATH="$PATH" XDG_CONFIG_HOME="$CONF" /bin/bash "$REPO/install.sh" --dry-run
pass "dry run finished"

step "Generated files"
for f in \
  .zshrc .tmux.conf .config/nvim/init.lua .config/starship.toml .config/ghostty/config \
  .config/tmux/keyboard-ua-ru.conf .config/tmux/nested-toggle.conf .config/ghostty/keyboard-ua-ru \
  .config/git/ignore .gitconfig .aerospace.toml bin/dev bin/vpn bin/wm \
  .aliases.d/project-acme.sh .aliases.d/claude-accounts.sh .claude-work/settings.json \
  .local/state/dotfiles/settings.lua .local/state/dotfiles/hyprmac.json \
  "Library/Application Support/HyprMac/config.json" \
  "Library/Keyboard Layouts/UA-RU-layout.bundle/Contents/Info.plist"; do
  [ -e "$BUILD/$f" ] || die "~/$f was not generated"
done
grep -q 'com.example.app' "$BUILD/.aerospace.toml" || die "aerospace.local.toml not appended"
hyprmac_json="$BUILD/Library/Application Support/HyprMac/config.json"
[ ! -w "$hyprmac_json" ] || die "HyprMac config must be read-only, or HyprMac saves its Settings into it"
jq -e '.version == 2 and .enabled and .outerPadding == 8 and .doubleTapHyprTogglesCapsLock' \
  "$hyprmac_json" > /dev/null || die "HyprMac config misses the keys HyprMac requires"
jq -e 'has("hyprKey") or has("focusBorderColorHex") | not' "$hyprmac_json" > /dev/null ||
  die "the tracked HyprMac config must stay stock (no own Hypr key or colors)"
jq -e '.gapSize == 12 and .windowRules == [{bundleID: "com.example.app", workspace: 8}]
  and (.excludedBundleIDs | index("com.example.float") and index("com.apple.finder"))
  and .keybinds == [{keyCode: 4, modifiers: 9, action: {toggleSplit: {}}}]' \
  "$hyprmac_json" > /dev/null || die "hyprmac.local.json not merged"
grep -q '^source-file -q ~/.config/dotfiles/tmux.local.conf$' "$BUILD/.tmux.conf" || die "tmux.local.conf include missing"
grep -qF 'config-file = ?~/.config/dotfiles/ghostty.local.conf' "$BUILD/.config/ghostty/config" ||
  die "ghostty.local.conf include missing"
grep -q '^font-family = MonaspiceNe Nerd Font Mono$' "$BUILD/.config/ghostty/config" ||
  die "Ghostty font-family is not the name the Monaspice cask installs (MonaspiceNe, no space)"
grep -q '"lang.prisma"' "$BUILD/.local/state/dotfiles/settings.lua" || die "NVIM_EXTRAS missing from settings.lua"
grep -q '"mermaid"' "$BUILD/.local/state/dotfiles/settings.lua" || die "mermaid module missing from settings.lua"
# Attention bell: the hook in the account settings, and the tmux status bar that shows it
bell_cmd="$REPO/tools/claude-bell.sh"
jq -e --arg cmd "$bell_cmd" '[.hooks.Stop, .hooks.Notification] | all(.[0].hooks[0].command == $cmd)' \
  "$BUILD/.claude-work/settings.json" > /dev/null || die "bell hooks missing from the Claude account settings"
"$REPO/test/claude-bell.sh" || die "claude-bell.sh rings at the wrong moments"
grep -qF '#{?session_alerts,' "$BUILD/.tmux.conf" || die "tmux status bar does not list sessions with a bell"
pass "all module outputs present"

step "Keyboard bundle and shell syntax"
plutil -lint "$REPO/keyboards/UA-RU-layout.bundle/Contents/Info.plist" > /dev/null || die "Info.plist is invalid"
for f in "$REPO"/shell/.zshrc "$REPO"/shell/aliases/*.sh "$BUILD"/.aliases.d/*.sh; do
  zsh -n "$f" || die "zsh syntax error in $f"
done
pass "Info.plist valid, zsh files parse"

step "vpn down cleans up with route and scutil on macOS"
vpn_stub="$(mktemp -d)"
export VPN_STUB_LOG="$vpn_stub/calls.log"
: > "$VPN_STUB_LOG"
# Network tools only record their call; sudo records the command it wraps and
# really runs only the harmless ones, so the test never changes the network
for cmd in ip resolvectl route ifconfig scutil openvpn dscacheutil killall; do
  printf '#!/bin/sh\necho "%s $*" >> "$VPN_STUB_LOG"\n' "$cmd" > "$vpn_stub/$cmd"
done
printf '#!/bin/sh\necho "$*" >> "$VPN_STUB_LOG"\ncase "$1" in kill | rm | chown) exec "$@" ;; esac\n' > "$vpn_stub/sudo"
chmod +x "$vpn_stub"/*
touch "$vpn_stub/test.ovpn"
mkdir -p "$vpn_stub/state/vpn"
sleep 300 &
vpn_fake_pid=$!
echo "$vpn_fake_pid" > "$vpn_stub/state/vpn/openvpn.pid"
vpn_out="$(PATH="$vpn_stub:$PATH" XDG_STATE_HOME="$vpn_stub/state" VPN_CONFIG_PATH="$vpn_stub/test.ovpn" \
  /bin/bash "$REPO/tools/vpn" down 2>&1)"
[[ "$vpn_out" == *"VPN stopped"* ]] || die "vpn down did not report a stop: $vpn_out"
kill -0 "$vpn_fake_pid" 2>/dev/null && die "vpn down left the openvpn process running"
grep -q '^route -n delete -net 0.0.0.0/1$' "$VPN_STUB_LOG" || die "vpn down did not remove the override routes"
grep -q '^scutil$' "$VPN_STUB_LOG" || die "vpn down did not reset DNS with scutil"
grep -q '^dscacheutil -flushcache$' "$VPN_STUB_LOG" || die "vpn down did not flush the DNS cache"
if grep -Eq '^(ip|resolvectl) ' "$VPN_STUB_LOG"; then
  die "vpn down called Linux-only tools on macOS"
fi
rm -rf "$vpn_stub"
pass "process stopped, routes and DNS reset the macOS way"

step "wm switches between AeroSpace and HyprMac"
wm_stub="$(mktemp -d)"
export WM_STUB="$wm_stub"
# A "running" app is a file; the stubs record their call and update that state
printf '#!/bin/sh\n[ -e "$WM_STUB/run-$2" ]\n' > "$wm_stub/pgrep"
printf '#!/bin/sh\necho "pkill $*" >> "$WM_STUB/calls.log"\nrm -f "$WM_STUB/run-$2"\n' > "$wm_stub/pkill"
printf '#!/bin/sh\necho "open $*" >> "$WM_STUB/calls.log"\ntouch "$WM_STUB/run-$3"\n' > "$wm_stub/open"
printf '#!/bin/sh\necho "aerospace $*" >> "$WM_STUB/calls.log"\n' > "$wm_stub/aerospace"
chmod +x "$wm_stub"/*
touch "$wm_stub/run-AeroSpace" "$wm_stub/run-borders"
PATH="$wm_stub:$PATH" /bin/bash "$REPO/tools/wm" hyprmac > /dev/null || die "wm hyprmac failed"
[ "$(cat "$wm_stub/calls.log")" = "aerospace enable off
pkill -x AeroSpace
pkill -x borders
open -g -a HyprMac" ] || die "wm hyprmac did not stop AeroSpace cleanly and start HyprMac: $(cat "$wm_stub/calls.log")"
wm_out="$(PATH="$wm_stub:$PATH" /bin/bash "$REPO/tools/wm" status)"
[[ "$wm_out" == *"AeroSpace  stopped"*"HyprMac    running"* ]] || die "wm status is wrong: $wm_out"
: > "$wm_stub/calls.log"
PATH="$wm_stub:$PATH" /bin/bash "$REPO/tools/wm" toggle > /dev/null || die "wm toggle failed"
[ "$(cat "$wm_stub/calls.log")" = "pkill -x HyprMac
open -g -a AeroSpace" ] || die "wm toggle did not switch back to AeroSpace: $(cat "$wm_stub/calls.log")"
# AeroSpace quit by hand leaves JankyBorders behind; a switch still stops it
rm -f "$wm_stub/run-AeroSpace"
touch "$wm_stub/run-borders"
: > "$wm_stub/calls.log"
PATH="$wm_stub:$PATH" /bin/bash "$REPO/tools/wm" hyprmac > /dev/null || die "wm hyprmac failed without AeroSpace"
[ "$(cat "$wm_stub/calls.log")" = "pkill -x borders
open -g -a HyprMac" ] || die "wm hyprmac left JankyBorders running: $(cat "$wm_stub/calls.log")"
/bin/bash "$REPO/tools/wm" --help | grep -q '^Usage: wm ' || die "wm --help is missing"
rm -rf "$wm_stub"
unset WM_STUB
pass "one is stopped before the other starts, both ways"

step "dotfiles command"
listing="$(env -i HOME="$BUILD" PATH="$PATH" zsh -fc "
  DOTFILES_DIR='$REPO'; DOTFILES_MODULES='media tmux'
  source '$REPO/shell/aliases/dotfiles.sh'; dotfiles; dotfiles acme-wt-new")"
[[ "$listing" == *"acme-wt-new <branch> [base-branch]"* ]] || die "listing misses project commands"
[[ "$listing" == *compress-pdf* ]] || die "listing misses media commands"
[[ "$listing" == *Examples*"acme-wt-new feature/login"* ]] || die "per-command docs missing"
pass "listing and per-command docs"

step "compress-pdf takes each file name as it is"
pdf="$(mktemp -d)"
mkdir -p "$pdf/bin" "$pdf/work/sub"
# A stand-in for Ghostscript: logs its input, writes its output, and fails
# after writing when GS_FAIL is set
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
[ -z "${GS_FAIL:-}" ]
EOF
chmod +x "$pdf/bin/gs"
pdf_names=('a$(touch pwned).pdf' "it's \"q\".pdf" sub/b.pdf)
for name in "${pdf_names[@]}"; do echo original > "$pdf/work/$name"; done
# compress_pdf [VAR=value]... — run the alias in zsh in $pdf/work; zsh -c parses
# the whole string before it runs, so eval expands the alias sourced there
compress_pdf() {
  env -i HOME="$BUILD" PATH="$pdf/bin:$PATH" GS_LOG="$pdf/gs.log" "$@" zsh -fc "
    DOTFILES_MODULES=media; source '$REPO/shell/aliases/media.sh'
    cd '$pdf/work' && eval compress-pdf"
}
compress_pdf
[ -z "$(find "$pdf" -name pwned)" ] || die "compress-pdf ran a command from a file name"
# BSD find prints .//name
[ "$(sed 's|^\.//*||' "$pdf/gs.log" | sort)" = "$(printf '%s\n' "${pdf_names[@]}" | sort)" ] ||
  die "Ghostscript did not get each name as it is: $(cat "$pdf/gs.log")"
for name in "${pdf_names[@]}"; do
  [ "$(cat "$pdf/work/$name")" = compressed ] || die "$name was not replaced by its compressed copy"
done
[ -z "$(find "$pdf/work" -name '*-compressed.pdf')" ] || die "compress-pdf left a temp file"
for name in "${pdf_names[@]}"; do echo original > "$pdf/work/$name"; done
compress_pdf GS_FAIL=1
for name in "${pdf_names[@]}"; do
  [ "$(cat "$pdf/work/$name")" = original ] || die "a failed Ghostscript replaced $name"
done
rm -rf "$pdf"
pass "no command from a name, quotes kept, subfolders done, original kept when Ghostscript fails"

step "wt-ls prints the names wt-done accepts"
wt_root="$CONF/projects"
git init -q "$wt_root/acme-core"
git -C "$wt_root/acme-core" -c user.name=ci -c user.email=ci@example.com -c commit.gpgsign=false \
  commit -q --allow-empty -m init
git -C "$wt_root/acme-core" worktree add "$wt_root/acme-feature-login" -b feature/login > /dev/null 2>&1
# Not named acme-<name>, as one made by hand: wt-done finds it by its branch
git -C "$wt_root/acme-core" worktree add "$wt_root/elsewhere" -b other > /dev/null 2>&1
project_acme="$BUILD/.aliases.d/project-acme.sh"
# old <shell> <command> — a generated command, with the config of this test
old() {
  env -i HOME="$BUILD" PATH="$PATH" XDG_CONFIG_HOME="$CONF" DOTFILES_DIR="${DEV_REPO:-$REPO}" "$1" -c "
    source '$REPO/shell/aliases/tasks.sh'; source '$project_acme'; $2"
}
for shell in zsh /bin/bash; do
  wt_names="$(old "$shell" acme-wt-ls)"
  [ "$wt_names" = "$(printf 'feature-login\nother')" ] || die "$shell: wt-ls printed: $wt_names"
done
pass "the worktrees of the project, without the main repo, in zsh and bash"

step "The old project commands only call dev"
# What they do is checked by test/dev.sh and test/omarchy.sh
task_docs="$(env -i HOME="$BUILD" PATH="$PATH" zsh -fc "
  DOTFILES_DIR='$REPO'; source '$REPO/shell/aliases/dotfiles.sh'; dotfiles acme-task; dotfiles acme-task-clean")"
[[ "$task_docs" == *"acme-task — Start or open again"*"deprecated: dev task, dev review"*"acme-task <issue> [<language>] [claude-<account>] [--review|--own] [--any-author] | <task in words>"*"acme-task-clean — Remove the tasks"*"deprecated: dev rm --finished"*".task/ goes with the worktree"* ]] ||
  die "dotfiles acme-task and acme-task-clean miss the usage, what replaces them, or .task/: $task_docs"
# In place of dev: writes each argument it gets on a line of its own
mkdir -p "$CONF/stand-in/tools"
printf '#!/bin/sh\npwd\nprintf "%%s\\n" "$@"\n' > "$CONF/stand-in/tools/dev"
chmod +x "$CONF/stand-in/tools/dev"
for shell in zsh /bin/bash; do
  for name in task task-clean wt-new wt-done wt-ls; do
    help="$(DEV_REPO="$CONF/stand-in" old "$shell" "acme-$name --help")"
    [[ "$help" == "Usage: acme-$name"*"Deprecated: use dev "*Examples:*"acme-$name"* ]] ||
      die "$shell: acme-$name --help is not Usage / description / Examples, or misses dev: $help"
  done
  got="$(DEV_REPO="$CONF/stand-in" old "$shell" "acme-task 'a  \$(x)' \"it's\" '' '*'")"
  [ "$got" = "$(printf '%s\n' "$PWD" old acme task 'a  $(x)' "it's" '' '*')" ] || die "$shell: acme-task gives dev: $got"
  # A removal may take the current folder away, so the shell itself leaves it
  got="$(DEV_REPO="$CONF/stand-in" old "$shell" "cd '$wt_root/acme-feature-login'; acme-wt-done feature/login --force; pwd")"
  [ "$got" = "$(printf '%s\n' "$wt_root/acme-core" old acme wt-done feature/login --force "$wt_root/acme-core")" ] ||
    die "$shell: acme-wt-done gives dev: $got"
  # What the files of an older install.sh call
  got="$(DEV_REPO="$CONF/stand-in" old "$shell" "_task_start acme '$wt_root/acme-core' claude Plan tmux Review Words 42 ru; _task_clean acme '$wt_root/acme-core' --yes")"
  [ "$got" = "$(printf '%s\n' "$PWD" old acme task 42 ru "$PWD" old acme task-clean --yes)" ] || die "$shell: an older acme-task gives dev: $got"
done
# The agent plugin finds the task command of a repository by this path
grep -qF "  _dev_old 'acme' '$CONF/projects/acme-core' task " "$project_acme" || die "acme-task does not hold the path of its repo"
pass "documented, with what replaces them; their words reach dev unchanged, in zsh and bash"

step "wm exists only in comparison mode (both window managers enabled)"
# After the steps that read build/: a second dry run rebuilds it with HyprMac
# as the only window manager
sed -i '' 's/ aerospace hyprmac / hyprmac /' "$CONF/dotfiles/config.sh"
env -i HOME="$HOME" PATH="$PATH" XDG_CONFIG_HOME="$CONF" /bin/bash "$REPO/install.sh" --dry-run > /dev/null
[ ! -e "$BUILD/bin/wm" ] || die "wm was installed with a single window manager"
[ ! -e "$BUILD/.aerospace.toml" ] || die "AeroSpace config generated although the module is off"
[ -e "$BUILD/Library/Application Support/HyprMac/config.json" ] || die "HyprMac config missing"
pass "no wm with one window manager"

step "uninstall.sh asks about every backup and removes every link"
/bin/bash "$REPO/test/uninstall-prompts.sh" || die "uninstall.sh loses answers or keeps links"
pass "a yes restores the backup, a no or the end of input keeps it"

step "Module omarchy"
# Last, because its dry runs rebuild build/ too
/bin/bash "$REPO/test/omarchy.sh" || die "the Omarchy checks failed"

printf '\n\033[1;32mAll macOS checks passed.\033[0m\n'
