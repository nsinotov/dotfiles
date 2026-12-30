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
  .config/git/ignore .gitconfig .aerospace.toml bin/vpn bin/wm \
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
# Not named acme-<name>, so wt-done cannot address it and wt-ls must skip it
git -C "$wt_root/acme-core" worktree add "$wt_root/elsewhere" -b other > /dev/null 2>&1
wt_names="$(env -i HOME="$BUILD" PATH="$PATH" zsh -fc "
  source '$BUILD/.aliases.d/project-acme.sh'; acme-wt-ls")"
[ "$wt_names" = "feature-login" ] || die "wt-ls printed: $wt_names"
pass "only worktrees named acme-<name>, without the main repo"

step "Task commands: docs, help and defaults"
task_docs="$(env -i HOME="$BUILD" PATH="$PATH" zsh -fc "
  DOTFILES_DIR='$REPO'; source '$REPO/shell/aliases/dotfiles.sh'; dotfiles acme-task; dotfiles acme-task-clean")"
[[ "$task_docs" == *"acme-task — Start or open again"*"acme-task <issue> [<language>] [claude-<account>] [--review|--own] [--any-author] | <task in words>"*Details*"a window agent added to the tmux session acme-issue-<n>"* ]] ||
  die "dotfiles acme-task misses the usage or where the agent starts"
[[ "$task_docs" == *"acme-task-clean — Remove the tasks"*"acme-task-clean [--dry-run] [--yes]"*Details*".task/ goes with the worktree"* ]] ||
  die "dotfiles acme-task-clean misses the usage or .task/"
task_help="$(env -i HOME="$BUILD" PATH="$PATH" zsh -fc "
  source '$BUILD/.aliases.d/project-acme.sh'; acme-task --help; acme-task-clean --help")"
[[ "$task_help" == *"Usage: acme-task <issue> [<language>] [claude-<account>]"*"[--review|--own] [--any-author]"*"acme-task <task in words>"*Arguments:*"<language>"*"claude-<account>"*--review*--own*--any-author*"<task in words>"*Examples:*"acme-task 42 ru claude-work"*"acme-task add a CSV export"* ]] ||
  die "acme-task --help is not Usage / description / Arguments / Examples"
[[ "$task_help" == *"Usage: acme-task-clean [--dry-run] [--yes]"*".task/ is ignored by git"*Arguments:*--dry-run*Examples:* ]] ||
  die "acme-task-clean --help is not Usage / description / Arguments / Examples, or misses .task/"
# What stops acme-task, and what keeps a task, in both the docs and --help
for text in "authors of its comments" "told apart by their form" "{lang}" "a wrong" "English with a warning" "is opened again" \
  "Inside tmux it switches there" "comes back from its branch" "moved fast-forward" "a merged or closed PR" \
  "an open PR of someone else" "has diverged from origin's" "review-<n>" "nothing is installed" "with a warning" \
  "stale origin/issue-<n>" "last commit origin does not have" "could not be fetched from origin" \
  "the merged PR and opens nothing" "is taken as the account" "first word is a number" "same language and account" "the agent is told" "reviews and review comments" "type Bot does not count" "only mention the issue" "an unknown option" "PRs its agent was not told of are named" "all of them are" "WT_BEFORE_DONE that fails" "its own git config" "extensions.worktreeConfig" \
  "--setting-sources user" "review-<n> whose PR is merged or closed" "a review whose PR is open"; do
  [[ "$task_docs" == *"$text"* ]] || die "dotfiles acme-task or acme-task-clean does not say: $text"
  [[ "$task_help" == *"$text"* ]] || die "--help of acme-task or acme-task-clean does not say: $text"
done
project_acme="$BUILD/.aliases.d/project-acme.sh"
grep -qF "  _task_start 'acme' '$CONF/projects/acme-core' 'claude' '" "$project_acme" || die "the default agent is not claude"
grep -qF "wait for my approval before you change anything. Talk to me in the language whose code is \"{lang}\", in English when it is empty.' 'tmux' \\" \
  "$project_acme" || die "the default prompt has no {lang}, or the layout without a window agent does not add one"
grep -qF "    'Review the GitHub pull request {url} (several are one set; an issue among them says what they are for). Its code is here only to be read: install, build and run nothing." \
  "$project_acme" || die "the default review prompt is missing"
grep -qF "'This is a task in my words: {url}. Write a short GitHub issue for it" "$project_acme" &&
  grep -qF "start it through my interactive shell, as other shells may lack parts of the command: \"\$SHELL\" -ic \"acme-task <number>\". Add inside the quotes only the code of the language we talk in (none for English) and the claude-<account> word of the line \"Claude account:\", if there is one. Change no file here." "$project_acme" ||
  die "the default prompt for a task in words is missing or does not start acme-task through the interactive shell"
grep -qF 'tmux kill-session -t "=$session_name"' "$project_acme" || die "wt-done closes a session by a prefix of its name"
pass "docs, --help, default agent and prompt"

step "Task commands: the words, the language and the Claude account, in zsh and bash"
git init -q --bare "$wt_root/origin.git"
git -C "$wt_root/acme-core" remote add origin "$wt_root/origin.git"
git -C "$wt_root/acme-core" push -q origin HEAD:refs/pull/42/head
# task_start <shell> <arguments>... — the shared part of acme-task for a project
# without TMUX_WINDOWS and with the default agent, so it prints the command.
# The prompt of a task is $PROMPT, by default "Plan {url} {lang}"; that of a
# task in words $WORDS, by default "Issue for: {url}". gh and acme-wt-new are stand-ins that log
# their calls in $CONF/calls; claude and claude-work log in $CONF/agent where
# they run and what they get; claude-dated is a function of the user's own.
# $GH_ISSUE is what gh says of the issue: "<url> <state> <association> <login>",
# $GH_LINKED of its PRs: "<n> closes|mentions <state> <login> <association> <url>"
lang_prompt='Plan {url} {lang}'
words_prompt='Issue for: {url}'
task_start() {
  local shell="$1"
  shift
  : > "$CONF/calls"
  : > "$CONF/agent"
  env -i HOME="$BUILD" PATH="$PATH" CALLS="$CONF/calls" AGENT_LOG="$CONF/agent" GH_ISSUE="${GH_ISSUE:-}" GH_LINKED="${GH_LINKED:-}" "$shell" -c '
    for f in "$1/shell/aliases/tasks.sh" "$2/.aliases.d/project-acme.sh" "$2/.aliases.d/claude-accounts.sh"; do . "$f"; done
    repo="$3" prompt="$4" words="$5"
    shift 5
    claude() { printf "%s\n%s\n%s" "$PWD" "$#" "$1" > "$AGENT_LOG"; }
    claude-work() { claude "$@"; }
    claude-dated() { :; }
    acme-wt-new() { echo "wt-new $*" >> "$CALLS"; }
    gh() {
      echo "gh $*" >> "$CALLS"
      case "$1 $2" in
        "api "*/comments | "api "*/reviews | "pr list") ;;
        "api graphql") printf "%s" "$GH_LINKED" ;;
        "api user") echo owner ;;
        "pr view") echo "OPEN feature-42" ;;
        *) echo "${GH_ISSUE:-https://github.com/acme/core/issues/42 open OWNER owner}" ;;
      esac
    }
    _task_start acme "$repo" claude "$prompt" "" "Review {url} {lang}" "$words" "$@"' \
    _ "$REPO" "$BUILD" "$wt_root/acme-core" "${PROMPT:-$lang_prompt}" "${WORDS:-$words_prompt}" "$@" 2>&1
}
for shell in zsh /bin/bash; do
  # starts <agent> <language> <arguments>... — the printed command starts the
  # agent with the prompt, {lang} replaced by the language
  starts() {
    local agent="$1" lang="$2"
    shift 2
    out="$(task_start "$shell" "$@")" || die "$shell: acme-task $* failed: $out"
    [[ "$out" == *"acme-issue-42' && $agent 'Plan https://github.com/acme/core/issues/42 $lang'" ]] ||
      die "$shell: acme-task $* does not start $agent in $lang: $out"
  }
  starts claude "" 42
  starts claude-work "" 42 claude-work
  # The form of each word decides, in any order after the number
  starts claude-work ru 42 ru claude-work
  starts claude-work ua 42 claude-work ua
  starts claude-work ua claude-work 42 ua
  starts claude "pt-BR" https://github.com/acme/core/issues/42 pt-BR
  starts claude-work "" claude-work 42
  grep -q '/comments' "$CONF/calls" || die "$shell: an account turned the check of the comments off"
  starts claude-dated "" 42 claude-dated
  starts claude-work zh --any-author 42 zh claude-work
  for args in "--any-author 42 claude-work" "42 --any-author claude-work" "42 claude-work --any-author"; do
    # shellcheck disable=SC2086  # a word list
    starts claude-work "" $args
    if grep '/comments' "$CONF/calls"; then die "$shell: --any-author has no effect in: $args"; fi
  done
  # A wrong language word: English, with a warning
  for value in RU r russ ru-br ru-B ru-BRA "ru x" "ru;x" 'ru$(x)' $'ru\nx' work claude "" 42x; do
    starts claude "" 42 "$value"
    [[ "$out" == *"Not a language code"*"English"* ]] || die "$shell: acme-task 42 $value gives no warning: $out"
  done
  # A prompt without {lang} gets the language too: after a slash command as its
  # argument, after other text on a line of its own
  out="$(PROMPT="Plan {url}" task_start "$shell" 42)" || die "$shell: acme-task 42 failed without {lang}: $out"
  [[ "$out" == *"claude 'Plan https://github.com/acme/core/issues/42'" ]] || die "$shell: a prompt without {lang} changed: $out"
  out="$(PROMPT="Plan {url}" task_start "$shell" 42 ru)" || die "$shell: acme-task 42 ru failed without {lang}: $out"
  [[ "$out" == *"claude 'Plan https://github.com/acme/core/issues/42
Chat language: ru'" ]] || die "$shell: the language was not added to a prompt without {lang}: $out"
  out="$(PROMPT="/plan {url}" task_start "$shell" 42 ru)" || die "$shell: acme-task 42 ru failed for a slash command: $out"
  [[ "$out" == *"claude '/plan https://github.com/acme/core/issues/42 ru'" ]] ||
    die "$shell: the language was not added to a slash command: $out"
  # refuses <text> <arguments>... — stops with the text before gh or wt-new is called
  refuses() {
    local text="$1" out
    shift
    if out="$(task_start "$shell" "$@")"; then die "$shell: acme-task $* went on"; fi
    [[ "$out" == *"$text"* ]] || die "$shell: the refusal of acme-task $* does not say: $text: $out"
    [ ! -s "$CONF/calls" ] && [ ! -s "$CONF/agent" ] || die "$shell: acme-task $* went as far as: $(cat "$CONF/calls" "$CONF/agent")"
  }
  refuses "No command claude-nosuch" 42 claude-nosuch
  for value in claude- "claude-work x" "claude-work;x" 'claude-$(x)' 'claude-`x`' "claude-'x'" \
    'claude-"x"' claude-work/x $'claude-work\nx'; do
    refuses "letters, digits, _ and -" 42 "$value"
  done
  # An address is read with any tail, and #42 as 42
  for value in '#42' https://github.com/acme/core/issues/42/ 'https://github.com/acme/core/issues/42#issuecomment-1' \
    'https://www.github.com/Acme/Core/pull/42/files?w=1#discussion_r5' github.com/acme/core/pull/42; do
    starts claude ru "$value" ru
  done
  # One of another repo is refused, with a tail too
  for value in https://github.com/other/core/pull/42/files https://ghe.example/acme/core/issues/42/; do
    if out="$(task_start "$shell" "$value")"; then die "$shell: acme-task $value went on: $out"; fi
    [[ "$out" == *"Not an issue or PR of this project's repo"* ]] && [ ! -s "$CONF/agent" ] ||
      die "$shell: acme-task $value is not refused as of another repo: $out"
    if grep wt-new "$CONF/calls"; then die "$shell: acme-task $value made a worktree"; fi
  done
  # A second word of one kind creates nothing
  refuses "Only one claude-<account>: claude-work, claude-dated" 42 claude-work claude-dated
  refuses "Only one <language>: ru, ua" 42 ru ua
  refuses "Only one <language>: ru, x" 42 ru x
  refuses "Only one <issue>: 42, 43" 42 43
  refuses "Only one --any-author" --any-author 42 --any-author
  refuses "Only one of --review and --own" 42 --review --own
  refuses "Only one of --review and --own" --own 42 ru --own
  # An unknown option is no language, and an address on GitHub no task in words
  refuses "Unknown option: --reviews" 42 --reviews
  refuses "Unknown option: --reviews" --reviews 42
  refuses "Unknown option: --help" 42 ru --help
  refuses "Unknown option: -42" 42 -42
  refuses "Only one <issue>: 42, 42" 42 '#42'
  for value in https://github.com/acme/core/pull/new/x github.com/acme/core/pulls https://GitHub.com/acme/core/pull/42x; do
    refuses "Not the address of an issue or PR: $value" "$value" ru
  done
  refuses "Only one <issue>: 42, 43" 42 https://github.com/acme/core/pull/43/files
  refuses "--review goes with the number or URL of an issue" --review add an export
  # Without words there is nothing to do
  refuses "Usage: acme-task <issue>" 
  refuses "Usage: acme-task <issue>" claude-work --any-author
  # A task in words: the agent starts here, in the main repo, with the words in
  # its prompt, to write the issue first; gh is not asked and nothing is made.
  # The account runs the agent and is named in the prompt, for the task's start
  out="$(task_start "$shell" implement 'CSV $(touch pwned)' "it's \`x\`" export claude-work)" ||
    die "$shell: acme-task with words failed: $out"
  [ "$(cat "$CONF/agent")" = "$wt_root/acme-core
1
Issue for: implement CSV \$(touch pwned) it's \`x\` export
Claude account: claude-work" ] || die "$shell: the agent of a task in words got: $(cat "$CONF/agent")"
  [ ! -s "$CONF/calls" ] || die "$shell: a task in words went as far as: $(cat "$CONF/calls")"
  [ -z "$(find "$wt_root" "$BUILD" -name pwned)" ] || die "$shell: the words ran as shell code"
  [ -z "$(git -C "$wt_root/acme-core" status --porcelain --ignored)" ] || die "$shell: a task in words changed the main repo"
  task_start "$shell" add an export > /dev/null || die "$shell: acme-task add an export failed"
  [ "$(sed -n 3,4p "$CONF/agent")" = "Issue for: add an export" ] || die "$shell: a task in words without an account got: $(cat "$CONF/agent")"
  # The words stay as they are, also & (which bash 5.2 turns into the pattern)
  # and the placeholders themselves
  task_start "$shell" export 'R&D' '\&' '{url}' '{lang}' > /dev/null || die "$shell: acme-task export R&D failed"
  [ "$(sed -n 3p "$CONF/agent")" = 'Issue for: export R&D \& {url} {lang}' ] ||
    die "$shell: the words of a task in words changed: $(cat "$CONF/agent")"
  # A prose prompt gets the account on a line of its own, also with a URL in it
  WORDS="Issue for {url} as in https://example.com/x" task_start "$shell" add an export claude-work > /dev/null ||
    die "$shell: acme-task add an export claude-work failed for a prose prompt with a URL"
  [ "$(sed -n 3,4p "$CONF/agent")" = "Issue for add an export as in https://example.com/x
Claude account: claude-work" ] || die "$shell: the account was not put on a line of its own: $(cat "$CONF/agent")"
  # After the first word an option of the command is a word of the task
  task_start "$shell" add an option --own to 42 > /dev/null || die "$shell: acme-task add an option --own failed"
  [ "$(sed -n 3p "$CONF/agent")" = "Issue for: add an option --own to 42" ] || die "$shell: --own was taken out of the words: $(cat "$CONF/agent")"
  # So is a quoted sentence that starts with a dash or an address
  for value in "- a dash first" "https://github.com/acme/core/pull/42 breaks it"; do
    task_start "$shell" "$value" > /dev/null || die "$shell: acme-task '$value' failed"
    [ "$(sed -n 3p "$CONF/agent")" = "Issue for: $value" ] || die "$shell: '$value' is no task in words: $(cat "$CONF/agent")"
  done
  # PRs of others that only mention the issue: nothing starts without --review or --own
  mentions="101 mentions OPEN alice MEMBER https://github.com/acme/core/pull/101
42 mentions OPEN alice MEMBER https://github.com/acme/core/pull/42
9 mentions OPEN carol MEMBER https://github.com/other/web/pull/9"
  if out="$(GH_LINKED="$mentions" task_start "$shell" 42 ru claude-work)"; then die "$shell: acme-task 42 went on for a mere mention: $out"; fi
  [[ "$out" == *"pull/42 https://github.com/acme/core/pull/101"*"acme-task 42 ru claude-work --review"*"acme-task 42 ru claude-work --own"* ]] ||
    die "$shell: acme-task 42 does not name the PRs and both commands: $out"
  if grep wt-new "$CONF/calls"; then die "$shell: a mere mention made a worktree"; fi
  GH_LINKED="$mentions" starts claude ru --own 42 ru
  for args in "42 --review ru" "--review 42 ru" "42 ru --review"; do
    # shellcheck disable=SC2086  # a word list
    out="$(GH_LINKED="$mentions" task_start "$shell" $args)" || die "$shell: acme-task $args failed: $out"
    [[ "$out" == *"/acme-review-42' && claude --setting-sources user 'Review https://github.com/acme/core/pull/42 https://github.com/acme/core/pull/101 https://github.com/acme/core/issues/42 ru'"* ]] ||
      die "$shell: acme-task $args does not start the review of the set: $out"
  done
  git -C "$wt_root/acme-core" worktree remove --force "$wt_root/acme-review-42"
  git -C "$wt_root/acme-core" branch -q -D review-42
  # An option that contradicts whose PR it is: nothing starts
  if out="$(GH_ISSUE="https://github.com/acme/core/pull/42 open MEMBER someone" task_start "$shell" 42 --own)"; then
    die "$shell: acme-task --own went on for somebody else's PR: $out"
  fi
  [[ "$out" == *"Pull request 42 is by someone"* ]] || die "$shell: the refusal of --own does not say why: $out"
  if out="$(GH_ISSUE="https://github.com/acme/core/pull/42 open OWNER owner" task_start "$shell" 42 --review)"; then
    die "$shell: acme-task --review went on for the user's own PR: $out"
  fi
  [[ "$out" == *"Pull request 42 is your own"* ]] || die "$shell: the refusal of --review does not say why: $out"
  # Somebody else's PR without a tmux layout: the review folder keeps git hooks
  # off through its own git config, and the printed command starts the agent
  out="$(GH_ISSUE="https://github.com/acme/core/pull/42 open MEMBER someone" task_start "$shell" 42)" ||
    die "$shell: acme-task 42 failed for somebody else's PR: $out"
  [[ "$out" == *"(nothing was installed or run there):"*"cd '$wt_root/acme-review-42' && claude --setting-sources user 'Review https://github.com/acme/core/pull/42 '"* ]] ||
    die "$shell: the command for the review is not printed: $out"
  [ "$(git -C "$wt_root/acme-review-42" config --worktree --get core.hooksPath)" = /dev/null ] ||
    die "$shell: the review folder has no core.hooksPath of its own"
  git -C "$wt_root/acme-core" worktree remove --force "$wt_root/acme-review-42"
  git -C "$wt_root/acme-core" branch -q -D review-42
  # After a slash command the account is one more argument, like the language
  WORDS="/flow {url} {lang}" task_start "$shell" claude-work add an export > /dev/null ||
    die "$shell: acme-task claude-work add an export failed for a slash command"
  [ "$(sed -n 3,4p "$CONF/agent")" = "/flow add an export  claude-work" ] ||
    die "$shell: the account was not added to a slash command: $(cat "$CONF/agent")"
done
pass "the issue, a language (English with a warning when wrong) and a claude-<name> command that exists, in any order; a second word of a kind and no words are refused before gh is asked; words start the agent here to write the issue, with the account named in its prompt"

step "A worktree session has its windows and panes, in zsh and bash"
# zsh reads "$name:a" as a path modifier, so a name with an "a" shows a missing brace
tmux_dir="$(mktemp -d)"
for shell in zsh /bin/bash; do
  errors="$(env -i HOME="$BUILD" PATH="$PATH" TERM="${TERM:-dumb}" TMUX_TMPDIR="$tmux_dir" "$shell" -c "
    source '$project_acme'; _tmux_resurrect_save() { :; }
    _acme_wt_session acme-panes '$BUILD'" 2>&1 > /dev/null)" || true
  windows="$(env -u TMUX TMUX_TMPDIR="$tmux_dir" tmux list-windows -t =acme-panes -F '#{window_name}:#{window_panes}' 2> /dev/null | xargs)" || true
  columns="$(env -u TMUX TMUX_TMPDIR="$tmux_dir" tmux list-panes -t =acme-panes:=api -F '#{pane_left}' 2> /dev/null | sort -u | wc -l | xargs)" || true
  env -u TMUX TMUX_TMPDIR="$tmux_dir" tmux kill-server 2> /dev/null || true
  [ "$windows" = "api:3 code:2" ] || die "$shell: the session has the windows $windows: $errors"
  [ "$columns" = 2 ] || die "$shell: the layout main-vertical was not applied: $errors"
  [ -z "$errors" ] || die "$shell: tmux complains: $errors"
done
rm -rf "$tmux_dir"
pass "one with three panes, one with two, no error from tmux"

step "wt-new reuses an existing local branch"
grep -q 'show-ref --verify --quiet "refs/heads/$branch"' "$BUILD/.aliases.d/project-acme.sh" ||
  die "wt-new does not check for an existing local branch"
pass "local branch check generated"

step "wm exists only in comparison mode (both window managers enabled); a slash command prompt"
# After the steps that read build/: a second dry run rebuilds it with HyprMac
# as the only window manager, and with a CLAUDE_TASK_PROMPT that is a slash
# command, which serves the task, the review and the task in words alike
sed -i '' 's/ aerospace hyprmac / hyprmac /' "$CONF/dotfiles/config.sh"
echo "CLAUDE_TASK_PROMPT='/flow {url} {lang}'" >> "$CONF/dotfiles/config.sh"
env -i HOME="$HOME" PATH="$PATH" XDG_CONFIG_HOME="$CONF" /bin/bash "$REPO/install.sh" --dry-run > /dev/null
[ ! -e "$BUILD/bin/wm" ] || die "wm was installed with a single window manager"
[ ! -e "$BUILD/.aerospace.toml" ] || die "AeroSpace config generated although the module is off"
[ -e "$BUILD/Library/Application Support/HyprMac/config.json" ] || die "HyprMac config missing"
[ "$(grep -o "'/flow {url} {lang}'" "$BUILD/.aliases.d/project-acme.sh" | wc -l | tr -d ' ')" = 3 ] ||
  die "a slash command CLAUDE_TASK_PROMPT does not serve all three prompts"
pass "no wm with one window manager; a slash command prompt serves all three"

step "uninstall.sh asks about every backup and removes every link"
/bin/bash "$REPO/test/uninstall-prompts.sh" || die "uninstall.sh loses answers or keeps links"
pass "a yes restores the backup, a no or the end of input keeps it"

step "Module omarchy"
# Last, because its dry runs rebuild build/ too
/bin/bash "$REPO/test/omarchy.sh" || die "the Omarchy checks failed"

printf '\n\033[1;32mAll macOS checks passed.\033[0m\n'
