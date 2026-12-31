#!/usr/bin/env bash
# ===========================================
# run.sh — Fresh-install test (runs inside test/Dockerfile)
# ===========================================
# Walks through the README Quick Start on a clean Ubuntu user and asserts the
# result. Stops with a non-zero exit on the first failed check.

# shellcheck disable=SC2088  # "~" in messages is display text, not a path

set -euo pipefail

REPO="$HOME/.dotfiles"
CONF_HOME="$HOME/.config/dotfiles"
CONFIG="$CONF_HOME/config.sh"
SECRETS="$CONF_HOME/.secrets"
LOCAL="$CONF_HOME/local"
SETTINGS="$HOME/.local/state/dotfiles/settings.lua"

step() { printf '\n\033[1;34m== %s ==\033[0m\n' "$1"; }
pass() { printf '\033[1;32m✓ %s\033[0m\n' "$1"; }
die()  { printf '\033[1;31m✗ %s\033[0m\n' "$1" >&2; exit 1; }

# set_modules "<list>" — rewrite DOTFILES_MODULES in config.sh
set_modules() {
  sed -i "s/^DOTFILES_MODULES=.*/DOTFILES_MODULES=\"$1\"/" "$CONFIG"
}

# ------------------------------------
# Config bootstrap
# ------------------------------------

step "First run creates config.sh and .secrets, then stops"
"$REPO/install.sh"
[ -f "$CONFIG" ] || die "config.sh was not created"
[ -f "$SECRETS" ] || die ".secrets was not created"
[ "$(stat -c %a "$SECRETS")" = 600 ] || die ".secrets is not chmod 600"
pass "config.sh and .secrets (600) created"

step "Placeholder git identity is rejected"
if "$REPO/install.sh" --yes > /dev/null 2>&1; then
  die "install.sh accepted the placeholder git identity"
fi
pass "placeholder identity rejected"

step "Fill in config, secrets and a local extensions dir"
sed -i \
  -e 's/^GIT_USER_NAME=.*/GIT_USER_NAME="CI Tester"/' \
  -e 's/^GIT_USER_EMAIL=.*/GIT_USER_EMAIL="ci@example.com"/' \
  "$CONFIG"
set_modules "zsh git cli tmux nvim mermaid starship sesh ghostty vpn claude"
mkdir -p "$HOME/ci-path"
cat >> "$CONFIG" <<'EOF'
CI_PUBLIC_VAR=exported
DOTFILES_EXPORT="CI_PUBLIC_VAR"
DOTFILES_PATH="$HOME/ci-path"
CLAUDE_ACCOUNT_1_NAME=ci
CLAUDE_ACCOUNT_1_ENV="CI_ACCOUNT_ENV=plain"
CLAUDE_ACCOUNT_1_SECRET_ENV="CI_ACCOUNT_TOKEN=CI_CLAUDE_TOKEN"
CLAUDE_ACCOUNT_1_PRE_CMD="ci_pre"
CLAUDE_ACCOUNT_2_NAME=other
CLAUDE_DEFAULT_ACCOUNT=ci
PROJECT_1_NAME=acme
PROJECT_1_TEST="echo 'quoted test'"
PROJECT_1_APP="echo \"it's the app\""
PROJECT_1_APP_PORT=39999
PROJECT_1_PRETEST="true"
PROJECT_1_WT_REPO="$HOME/projects/acme-core"
PROJECT_2_NAME=shop
PROJECT_2_WT_REPO="$HOME/projects/shop-core"
PROJECT_2_TMUX_WINDOWS="bash:1 agent:1"
CLAUDE_TASK_PROMPT='Plan {url} {lang}: "say" $(touch ~/prompt-ran) `touch ~/prompt-ran` it'\''s {url}
on two lines'
NVIM_EXTRAS="lang.prisma"
NVIM_PLUGINS="ThePrimeagen/vim-be-good"
EOF
printf '[aws.profile_aliases]\n"ci@example.com" = "ci"\n' > "$CONF_HOME/starship.local.toml"
printf 'bind-key F9 display-message "local-binding-ok"\n' > "$CONF_HOME/tmux.local.conf"
cat >> "$SECRETS" <<'EOF'
CI_PRIVATE_TOKEN=must-not-leak
CI_CLAUDE_TOKEN=claude-secret-value
EOF

mkdir -p "$LOCAL/bin"
cat > "$LOCAL/ci.sh" <<'EOF'
# desc: CI local command
ci-local() { echo "local-ok"; }
ci_pre() { echo "pre-ok"; }
EOF
# Fake claude binary: shows what the account function passes to it, and records
# where it runs, how many arguments it got and the first
cat > "$LOCAL/bin/claude" <<'EOF'
#!/usr/bin/env bash
echo "FAKE_CLAUDE dir=${CLAUDE_CONFIG_DIR##*/} env=${CI_ACCOUNT_ENV:-} token=${CI_ACCOUNT_TOKEN:-} leak=${CI_PRIVATE_TOKEN:-}"
printf '%s\n%s\n%s' "$PWD" "$#" "$1" > "$HOME/.ci-claude-args.new"
mv "$HOME/.ci-claude-args.new" "$HOME/.ci-claude-args"
EOF
mkdir -p "$LOCAL/nvim"
echo 'vim.fn.writefile({ "ok" }, vim.env.HOME .. "/.ci-nvim-local")' > "$LOCAL/nvim/init.lua"
cat > "$LOCAL/install.sh" <<'EOF'
#!/usr/bin/env bash
touch "$HOME/.ci-hook-ran"
EOF
chmod +x "$LOCAL/bin/claude" "$LOCAL/install.sh"
pass "config, secrets and local extensions set"

# ------------------------------------
# Full install
# ------------------------------------

step "Full install (--yes)"
"$REPO/install.sh" --yes

step "Enabled modules are linked into the repo"
for pair in \
  ".zshrc:shell/.zshrc" \
  ".tmux.conf:tmux/.tmux.conf" \
  ".config/nvim:editor/nvim" \
  ".config/tmux/nested-toggle.conf:tmux/nested-toggle.conf" \
  ".config/git/ignore:git/.gitignore" \
  ".config/sesh/sesh.toml:tools/sesh.toml" \
  ".config/ghostty/config:terminal/ghostty/config" \
  "bin/dev:tools/dev" \
  "bin/vpn:tools/vpn"; do
  dst="$HOME/${pair%%:*}" src="$REPO/${pair#*:}"
  [ "$(readlink "$dst")" = "$src" ] || die "$dst does not link to $src"
done
pass "all enabled configs linked"

step "Cyrillic bindings are off without keyboard-ua-ru"
[ ! -e "$HOME/.config/tmux/keyboard-ua-ru.conf" ] || die "tmux Cyrillic include linked"
[ ! -e "$HOME/.config/ghostty/keyboard-ua-ru" ] || die "Ghostty Cyrillic include linked"
! grep -q '"keyboard-ua-ru"' "$SETTINGS" || die "settings.lua lists keyboard-ua-ru"
nvim_kbd="$(nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" \
  -c 'lua io.write(tostring(require("lib.dotfiles").module("keyboard-ua-ru")))' -c 'qa!' 2>&1)"
[ "$nvim_kbd" = false ] || die "nvim sees keyboard-ua-ru as enabled ($nvim_kbd)"
pass "no Cyrillic includes, nvim flag off"

# mermaid_specs — number of lazy specs the nvim mermaid plugin file returns (0 when off)
mermaid_specs() {
  nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" \
    -c 'lua io.write(#dofile(vim.env.HOME .. "/.config/nvim/lua/plugins/mermaid.lua"))' -c 'qa!' 2>&1
}

step "Mermaid diagrams are on with the mermaid module"
grep -q '"mermaid"' "$SETTINGS" || die "settings.lua does not list mermaid"
[ "$(mermaid_specs)" -gt 0 ] || die "nvim mermaid specs are empty with the module enabled"
[ -f "$HOME/.config/nvim/mermaid.json" ] || die "mermaid.json not reachable through the nvim config"
jq empty "$HOME/.config/nvim/mermaid.json" || die "mermaid.json is not valid JSON"
pass "settings.lua lists mermaid, nvim loads its specs, mermaid.json valid"

step "The Mermaid preview key finds the block under the cursor"
mermaid_doc="$(mktemp -d)/diagram.md"
printf '%s\n' 'text' '```mermaid' 'flowchart TD' '  A --> B' '```' 'more text' > "$mermaid_doc"
# mermaid_block_lines <row> — source lines lib/mermaid.lua finds with the cursor on that row
mermaid_block_lines() {
  nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" "$mermaid_doc" \
    -c "lua vim.api.nvim_win_set_cursor(0, { $1, 0 }) io.write(#(require('lib.mermaid').block() or {}))" -c 'qa!' 2>&1
}
[ "$(mermaid_block_lines 3)" = 2 ] || die "lib/mermaid.lua does not find the block inside the fence"
[ "$(mermaid_block_lines 6)" = 0 ] || die "lib/mermaid.lua finds a block outside the fence"
grep -q '"<leader>cv"' "$HOME/.config/nvim/lua/plugins/mermaid.lua" || die "mermaid.lua does not map the preview key"
pass "block found inside the fence only, preview key mapped"

step "Local additions, nvim settings and local nvim code"
starship_cfg="$HOME/.config/starship.toml"
[ -f "$starship_cfg" ] && [ ! -L "$starship_cfg" ] || die "starship.toml not generated from the local file"
grep -q '"ci@example.com" = "ci"' "$starship_cfg" || die "starship.local.toml not appended"
nvim_specs="$(nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" \
  -c 'lua io.write(vim.inspect(require("lib.dotfiles").optional_specs()))' -c 'qa!' 2>&1)"
[[ "$nvim_specs" == *lazyvim.plugins.extras.lang.prisma*vim-be-good* ]] || die "NVIM_EXTRAS/NVIM_PLUGINS not applied ($nvim_specs)"
nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" \
  -c 'lua require("lib.dotfiles").load_local_init()' -c 'qa!' > /dev/null 2>&1
[ -f "$HOME/.ci-nvim-local" ] || die "local nvim/init.lua was not loaded"
pass "starship merge, nvim extras/plugins, local nvim init"

step "Generated git config"
[ "$(git config --global user.email)" = "ci@example.com" ] || die "git user.email not set"
[[ "$(git config --global --get-all include.path)" == *.gitconfig.local* ]] || die "~/.gitconfig.local not included"
tmp_repo="$(mktemp -d)"
git -C "$tmp_repo" init -q
git -C "$tmp_repo" check-ignore -q .DS_Store || die "global ignore (~/.config/git/ignore) not active"
rm -rf "$tmp_repo"
pass "identity, local include and global ignore work"

step "Packages and frameworks"
for cmd in nvim tmux fzf rg jq gh zoxide; do
  command -v "$cmd" > /dev/null || die "$cmd not installed"
done
command -v fd > /dev/null || command -v fdfind > /dev/null || die "fd not installed"
for dir in \
  .oh-my-zsh \
  .oh-my-zsh/custom/plugins/zsh-autosuggestions \
  .oh-my-zsh/custom/plugins/zsh-syntax-highlighting \
  .tmux/plugins/tpm \
  .tmux/plugins/vim-tmux-navigator; do
  [ -d "$HOME/$dir" ] || die "~/$dir missing"
done
pass "apt packages, Oh My Zsh + plugins, TPM + tmux plugins installed"

step "Claude accounts and local hook"
accounts="$HOME/.aliases.d/claude-accounts.sh"
[ -f "$accounts" ] || die "claude-accounts.sh not generated"
! grep -q 'claude-secret-value' "$accounts" || die "secret value written to claude-accounts.sh"
[ -d "$HOME/.claude-ci" ] && [ -d "$HOME/.claude-other" ] || die "account config dirs not created"
[ -f "$HOME/.ci-hook-ran" ] || die "local install.sh hook did not run"
[ "$(jq -r '.statusLine.command' "$HOME/.claude-ci/settings.json")" = "$REPO/tools/claude-statusline.sh" ] ||
  die "status line not added to claude-ci settings.json"
for event in Stop StopFailure Notification; do
  [ "$(jq -r --arg e "$event" '.hooks[$e][0].hooks[0].command' "$HOME/.claude-other/settings.json")" = \
    "$REPO/tools/claude-bell.sh" ] || die "bell hook not added to $event in claude-other settings.json"
done
"$REPO/test/claude-bell.sh" || die "claude-bell.sh rings at the wrong moments"
pass "no plaintext secret, config dirs created, status line and bell hooks set, hook ran"

step "zsh is the login shell"
[ "$(getent passwd "$(id -un)" | cut -d: -f7)" = "$(command -v zsh)" ] || die "login shell was not changed to zsh"
pass "login shell is zsh"

step "Backups are private"
[ "$(stat -c %a "$CONF_HOME/backups")" = 700 ] || die "backups dir is not chmod 700"
pass "backups dir is 700"

# ------------------------------------
# Shell startup
# ------------------------------------

step "Interactive zsh starts cleanly"
rm -f "$HOME/.ci-hook-ran"  # left by the install hook; a shell must not run it again
zsh_out="$(zsh -i -c '
  echo "DOTFILES_DIR=$DOTFILES_DIR"
  type dotfiles tmux-session gs > /dev/null && echo "FUNCS=ok"
  echo "LEAK=$(printenv CI_PRIVATE_TOKEN || true)"
  echo "EXPORTED=$(printenv CI_PUBLIC_VAR || true)"
  echo "LOCAL=$(ci-local)"
  [[ "$(dotfiles)" == *ci-local* ]] && echo "LISTING=ok"
  [[ "$(dotfiles dev)" == *"worktree rm <branch>"* ]] && echo "DOC_SCRIPT_ARGS=ok"
  [[ "$(dotfiles tmux-session)" == *Examples*tmux-session\ ~/projects/acme* ]] && echo "DOC_STATIC=ok"
  [[ "$(dotfiles vpn)" == *"vpn up"* ]] && echo "DOC_SCRIPT=ok"
  [[ "$(dotfiles -v)" == *"e.g. gl main..HEAD"* ]] && echo "DOC_VERBOSE=ok"
  [[ "$(dotfiles claude)" == *claude-ci* ]] && echo "DOC_FILTER=ok"
  [[ "$(dotfiles)" != *compress-pdf* ]] && ! type compress-pdf > /dev/null 2>&1 && echo "DOC_MODULE=ok"
  claude --version
' 2>&1)"
echo "$zsh_out"
if grep -Eiq 'not found|no such file|error' <<< "$zsh_out"; then
  die "zsh startup printed errors"
fi
grep -q "^DOTFILES_DIR=$REPO$" <<< "$zsh_out" || die "DOTFILES_DIR not derived from the .zshrc symlink"
grep -q '^FUNCS=ok$'           <<< "$zsh_out" || die "static aliases or generated functions not loaded"
grep -q '^LEAK=$'              <<< "$zsh_out" || die "secret was exported to child processes"
grep -q '^EXPORTED=exported$'  <<< "$zsh_out" || die "DOTFILES_EXPORT variable was not exported"
grep -q '^LOCAL=local-ok$'     <<< "$zsh_out" || die "local extension not sourced"
[ ! -e "$HOME/.ci-hook-ran" ] || die "zsh sourced the local install.sh hook"
grep -q '^LISTING=ok$'         <<< "$zsh_out" || die "dotfiles listing misses local extensions"
for doc in SCRIPT_ARGS STATIC SCRIPT VERBOSE FILTER MODULE; do
  grep -q "^DOC_$doc=ok$" <<< "$zsh_out" || die "dotfiles docs check DOC_$doc failed"
done
grep -q '^pre-ok$'             <<< "$zsh_out" || die "PRE_CMD did not run"
grep -q 'FAKE_CLAUDE dir=.claude-ci env=plain token=claude-secret-value leak=$' <<< "$zsh_out" ||
  die "default account did not pass config dir, env and secret (or leaked others)"
zsh -i -c 'print -l $path' 2>/dev/null | grep -qx "$HOME/ci-path" || die "DOTFILES_PATH not on PATH"
pass "no errors, aliases and local extensions loaded, secrets scoped, accounts work"

step "compress-pdf takes each file name as it is (GNU find)"
# The module media is off here, so only this shell loads its aliases; zsh -c
# parses the whole string before it runs, so eval expands the alias.
# A stand-in for Ghostscript logs its input and writes its output.
pdf="$(mktemp -d)"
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
PATH="$pdf/bin:$PATH" GS_LOG="$pdf/gs.log" zsh -fc "
  DOTFILES_MODULES=media; source '$REPO/shell/aliases/media.sh'
  cd '$pdf/work' && eval compress-pdf" || die "compress-pdf failed"
[ -z "$(find "$pdf" -name pwned)" ] || die "compress-pdf ran a command from a file name"
[ "$(sed 's|^\./||' "$pdf/gs.log" | sort)" = "$(printf '%s\n' "${pdf_names[@]}" | sort)" ] ||
  die "Ghostscript did not get each name as it is: $(cat "$pdf/gs.log")"
for name in "${pdf_names[@]}"; do
  [ "$(cat "$pdf/work/$name")" = compressed ] || die "$name was not replaced by its compressed copy"
done
[ -z "$(find "$pdf/work" -name '*-compressed.pdf')" ] || die "compress-pdf left a temp file"
rm -rf "$pdf"
pass "no command from a name, quotes kept, subfolders done"

step "dev, its completion, and a removal that keeps what is not saved, in zsh"
# The main repo is named acme-core on purpose: it shares the acme- prefix of its worktrees
wt_root="$HOME/projects"
git init -q "$wt_root/acme-core"
git -C "$wt_root/acme-core" commit -q --allow-empty -m init
git -C "$wt_root/acme-core" worktree add "$wt_root/acme-feature-login" -b feature/login > /dev/null 2>&1
# Not named acme-<name>, as one made by hand: it is found by its branch
git -C "$wt_root/acme-core" worktree add "$wt_root/elsewhere" -b other > /dev/null 2>&1
cd "$wt_root/elsewhere"
[ "$(zsh -i -c 'dev worktree ls --json' 2>/dev/null | jq -r 'map(.branch) | sort | join(" ")')" = "feature/login other" ] ||
  die "dev worktree ls does not list the worktrees of the repository it runs in"
[ "$(zsh -i -c 'dev run test' 2>/dev/null)" = "quoted test" ] || die "a command with single quotes broke"
[ "$(zsh -i -c 'dev run app' 2>/dev/null)" = "it's the app" ] || die "a command with pretest + port + quotes broke"
cd "$HOME"
[ "$(zsh -i -c 'print -r -- $_comps[dev]' 2>/dev/null)" = _dev_complete_zsh ] || die "dev has no completion in zsh"
# offered <words> — what the Tab key gets for the last of them, without the zsh around it
offered() {
  zsh -i -c 'compadd() { shift; print -r -- "$@"; }; words=("$@"); CURRENT=$#; _dev_complete_zsh' _ "$@" 2>/dev/null | xargs
}
[ "$(offered dev r)" = "review resume run" ] || die "completion of dev r: $(offered dev r)"
[ "$(offered dev worktree rm -C "$wt_root/acme-core" '')" = "feature/login other" ] ||
  die "completion of dev worktree rm: $(offered dev worktree rm -C "$wt_root/acme-core" '')"
echo work > "$wt_root/elsewhere/notes"
if done_out="$(zsh -i -c 'cd "$1" && dev worktree rm other' _ "$wt_root/acme-core" 2>&1)"; then die "a file that is nowhere else was removed"; fi
grep -q -- --force <<< "$done_out" || die "dev worktree rm does not say how to go on: $done_out"
[ -e "$wt_root/elsewhere/notes" ] || die "dev worktree rm removed a file that is nowhere else"
# From inside, where the shell would be left in a removed folder
if done_out="$(zsh -i -c 'cd "$1" && dev worktree rm --force other' _ "$wt_root/elsewhere" 2>&1)"; then die "the current folder was removed"; fi
grep -qF "cd '$wt_root/acme-core' && dev worktree rm 'other'" <<< "$done_out" || die "it does not say where to go: $done_out"
zsh -i -c 'dev worktree rm --force other -C "$1"' _ "$wt_root/acme-core" > /dev/null 2>&1 || die "dev worktree rm --force failed"
[ ! -e "$wt_root/elsewhere" ] || die "dev worktree rm --force kept the worktree"
pass "dev is on PATH, runs the project's commands, Tab offers its words, a removal asks for --force"

step "dev worktree new checks out a branch that already exists locally"
git init -q --bare "$wt_root/origin.git"
git -C "$wt_root/acme-core" remote add origin "$wt_root/origin.git"
git -C "$wt_root/acme-core" push -q origin HEAD:main
git -C "$wt_root/acme-core" branch existing/local
zsh -i -c 'cd ~/projects/acme-core && dev worktree new existing/local' > /dev/null 2>&1 || die "dev worktree new failed on an existing local branch"
[ "$(git -C "$wt_root/acme-existing-local" branch --show-current)" = "existing/local" ] ||
  die "dev worktree new did not check out the existing local branch"
pass "existing local branch reused"

step "Task commands in zsh"
# A stand-in for gh: every issue is open, by the owner, with one comment by the
# owner, and no PR linked to it; no branch has an open PR; `pr list --state merged` prints the
# "<number> <commit>" lines in ~/.ci-gh-merged as the merged PRs and their last commits
gh_stub="$(mktemp -d)"
cat > "$gh_stub/gh" <<'EOF'
#!/bin/sh
case "$1 $2" in
  "api user") echo owner ;;
  "api graphql") ;;
  "api "*/comments) echo "OWNER owner https://github.com/acme/core/issues/1#issuecomment-1" ;;
  "api "*)
    printf '{"html_url": "https://github.com/acme/core/issues/%s", "state": "open",
      "author_association": "OWNER", "user": {"login": "owner"}, "title": "$(touch ~/title-ran)"}' \
      "${2##*/}" | jq -r "$4" ;;
  "pr list")
    case "$*" in *"--state merged"*) cat "$HOME/.ci-gh-merged" 2> /dev/null || true ;; esac ;;
esac
EOF
chmod +x "$gh_stub/gh"
# expected_args <worktree> <issue> [language] — what the fake claude records for the task
expected_args() {
  printf '%s\n1\nPlan %s %s: "say" $(touch ~/prompt-ran) `touch ~/prompt-ran` it'\''s %s\non two lines' \
    "$1" "https://github.com/acme/core/issues/$2" "${3:-}" "https://github.com/acme/core/issues/$2"
}
claude_ran() { [ -e "$HOME/.ci-claude-args" ]; }
# Without TMUX_WINDOWS it prints the command; run as printed, it gives the prompt unchanged
task_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/acme-core && dev task 3' 2>&1 > /dev/null)" || die "dev task failed: $task_out"
[ "$(git -C "$wt_root/acme-issue-3" branch --show-current)" = issue-3 ] || die "dev task made no worktree"
task_cmd="$(sed '1,/^Start the agent in the worktree:$/d' <<< "$task_out")"
rm -f "$HOME/.ci-claude-args"
zsh -i -c "${task_cmd#  }" > /dev/null 2>&1 || die "the printed command failed: $task_cmd"
[ "$(cat "$HOME/.ci-claude-args")" = "$(expected_args "$wt_root/acme-issue-3" 3)" ] ||
  die "the printed command gave claude: $(cat "$HOME/.ci-claude-args")"
# The task exists: the same command again, in the language given
task_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/acme-core && dev task 3 --lang ru' 2>&1 > /dev/null)" || die "dev task for an open task failed: $task_out"
grep -q 'has its worktree already' <<< "$task_out" || die "dev task does not say that the task exists: $task_out"
task_cmd="$(sed '1,/^Start the agent in the worktree:$/d' <<< "$task_out")"
rm -f "$HOME/.ci-claude-args"
zsh -i -c "${task_cmd#  }" > /dev/null 2>&1 || die "the printed command failed: $task_cmd"
[ "$(cat "$HOME/.ci-claude-args")" = "$(expected_args "$wt_root/acme-issue-3" 3 ru)" ] ||
  die "the printed command for the open task gave claude: $(cat "$HOME/.ci-claude-args")"
# With a window agent in the layout, the agent starts there
git init -q "$wt_root/shop-core"
git -C "$wt_root/shop-core" commit -q --allow-empty -m init
git init -q --bare "$wt_root/shop.git"
git -C "$wt_root/shop-core" remote add origin "$wt_root/shop.git"
git -C "$wt_root/shop-core" push -q origin HEAD:main
rm -f "$HOME/.ci-claude-args"
task_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/shop-core && dev task 4' 2>&1)" || die "dev task failed: $task_out"
for _ in $(seq 100); do claude_ran && break; sleep 0.2; done
claude_ran || die "claude did not start in the window agent"
[ "$(cat "$HOME/.ci-claude-args")" = "$(expected_args "$wt_root/shop-issue-4" 4)" ] ||
  die "claude in the window agent got: $(cat "$HOME/.ci-claude-args")"
[ "$(tmux list-windows -t =shop-issue-4 -F '#{window_name}' | xargs)" = "bash agent" ] ||
  die "dev task changed the layout"
[ ! -e "$HOME/prompt-ran" ] && [ ! -e "$HOME/title-ran" ] || die "the prompt or the issue ran as shell code"
# Its agent has ended, so it starts again in the zsh of the window agent
rm -f "$HOME/.ci-claude-args"
task_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/shop-core && dev task 4' 2>&1)" || die "dev task for an open task failed: $task_out"
grep -q 'Task opened again, agent started' <<< "$task_out" || die "dev task did not open the task again: $task_out"
for _ in $(seq 100); do claude_ran && break; sleep 0.2; done
claude_ran || die "claude did not start again in the window agent"
[ "$(cat "$HOME/.ci-claude-args")" = "$(expected_args "$wt_root/shop-issue-4" 4)" ] ||
  die "claude in the open task got: $(cat "$HOME/.ci-claude-args")"
pass "dev task prints the command, or starts claude in the window agent, also again for an open task"

# With an account, its function runs instead of the default one, in the tmux shell too
rm -f "$HOME/.ci-claude-args"
task_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/shop-core && dev task 5 --agent claude-other --lang ua' 2>&1)" || die "dev task 5 claude-other ua failed: $task_out"
for _ in $(seq 100); do claude_ran && break; sleep 0.2; done
claude_ran || die "claude-other did not start in the window agent"
[ "$(cat "$HOME/.ci-claude-args")" = "$(expected_args "$wt_root/shop-issue-5" 5 ua)" ] ||
  die "claude-other got: $(cat "$HOME/.ci-claude-args")"
tmux capture-pane -p -t "=shop-issue-5:=agent" | grep -q 'FAKE_CLAUDE dir=.claude-other ' ||
  die "dev task 5 claude-other did not run the account other"
if PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/shop-core && dev task 6 --agent claude-nosuch' > /dev/null 2>&1; then die "dev task took an unknown account"; fi
[ ! -e "$wt_root/shop-issue-6" ] || die "an unknown account left a worktree"
pass "dev task starts the given Claude account in the given language and refuses an unknown one"

# Clean-up: issue-3 is merged, issue-4 has an untracked file
printf '3 %s\n' "$(git -C "$wt_root/acme-core" rev-parse issue-3)" > "$HOME/.ci-gh-merged"
clean_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/acme-core && dev worktree rm --finished --dry-run' 2>&1)" ||
  die "dev worktree rm --finished --dry-run failed: $clean_out"
grep -q '^would-remove	issue-3	' <<< "$clean_out" || die "dev worktree rm --finished --dry-run does not list issue-3: $clean_out"
PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/acme-core && dev worktree rm --finished' > /dev/null 2>&1 < /dev/null || true
[ -d "$wt_root/acme-issue-3" ] || die "dev worktree rm --finished removed a task without a yes"
PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/acme-core && dev worktree rm --finished --yes' > /dev/null 2>&1 || die "dev worktree rm --finished failed"
[ ! -e "$wt_root/acme-issue-3" ] || die "dev worktree rm --finished left the merged task"
touch "$wt_root/shop-issue-4/notes"
printf '4 %s\n' "$(git -C "$wt_root/shop-core" rev-parse issue-4)" > "$HOME/.ci-gh-merged"
clean_out="$(PATH="$gh_stub:$PATH" zsh -i -c 'cd ~/projects/shop-core && dev worktree rm --finished --yes' 2>&1)" || die "dev worktree rm --finished failed: $clean_out"
grep -qx 'kept	issue-4	uncommitted or untracked files' <<< "$clean_out" ||
  die "dev worktree rm --finished did not keep issue-4: $clean_out"
[ -d "$wt_root/shop-issue-4" ] || die "dev worktree rm --finished removed a task with an untracked file"
tmux kill-server
rm -rf "$wt_root" "$gh_stub" "$HOME/.ci-gh-merged" "$HOME/.ci-claude-args"
# A tmux layout requires the module tmux, which a later step turns off
sed -i '/^PROJECT_2_TMUX_WINDOWS=/d' "$CONFIG"
pass "dev worktree rm --finished needs a yes, removes a merged task and keeps one with an untracked file"

# ------------------------------------
# VPN script
# ------------------------------------

step "vpn down cleans up with ip and resolvectl on Linux"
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
grep -q '^ip route del 0.0.0.0/1$' "$VPN_STUB_LOG" || die "vpn down did not remove routes with ip"
grep -q '^resolvectl flush-caches$' "$VPN_STUB_LOG" || die "vpn down did not flush the resolved cache"
if grep -Eq '^(route|scutil|dscacheutil|ifconfig) ' "$VPN_STUB_LOG"; then
  die "vpn down called macOS-only tools on Linux"
fi
rm -rf "$vpn_stub"
pass "process stopped, routes removed with ip, DNS cache flushed"

# ------------------------------------
# Module toggling
# ------------------------------------

step "Enabling keyboard-ua-ru links the Cyrillic includes"
set_modules "zsh git cli tmux nvim starship sesh ghostty vpn claude keyboard-ua-ru"
"$REPO/install.sh" --yes > /dev/null
[ "$(readlink "$HOME/.config/tmux/keyboard-ua-ru.conf")" = "$REPO/tmux/keyboard-ua-ru.conf" ] ||
  die "tmux Cyrillic include not linked"
[ "$(readlink "$HOME/.config/ghostty/keyboard-ua-ru")" = "$REPO/terminal/ghostty/keyboard-ua-ru" ] ||
  die "Ghostty Cyrillic include not linked"
grep -qF 'config-file = ?~/.config/dotfiles/ghostty.local.conf' "$HOME/.config/ghostty/config" ||
  die "ghostty.local.conf include missing"
TERM=xterm-256color tmux -L ci -f "$HOME/.tmux.conf" new-session -d
[[ "$(tmux -L ci list-keys -T prefix)" == *" е "* ]] || die "tmux did not load Cyrillic bindings"
[[ "$(tmux -L ci list-keys -T prefix)" == *"local-binding-ok"* ]] || die "tmux did not load tmux.local.conf"
tmux -L ci kill-server
nvim_kbd="$(nvim --headless -u NONE --cmd "set rtp+=$HOME/.config/nvim" \
  -c 'lua io.write(tostring(require("lib.dotfiles").module("keyboard-ua-ru")))' -c 'qa!' 2>&1)"
[ "$nvim_kbd" = true ] || die "nvim does not see keyboard-ua-ru ($nvim_kbd)"
pass "tmux loads Cyrillic and tmux.local.conf bindings, Ghostty includes in place, nvim flag on"

step "TMUX_NESTED_TOGGLE=false removes the F12 include"
echo "TMUX_NESTED_TOGGLE=false" >> "$CONFIG"
"$REPO/install.sh" --yes > /dev/null
[ ! -e "$HOME/.config/tmux/nested-toggle.conf" ] || die "nested-toggle.conf still linked"
[ -L "$HOME/.tmux.conf" ] || die "tmux config should stay linked"
sed -i '/^TMUX_NESTED_TOGGLE=false$/d' "$CONFIG"
pass "F12 include removed, tmux config kept"

step "CLAUDE_BELL=false removes the bell hooks and keeps the user's own"
ci_settings="$HOME/.claude-ci/settings.json"
jq '.hooks.Stop += [{hooks: [{type: "command", command: "true"}]}]' "$ci_settings" > "$ci_settings.tmp"
mv "$ci_settings.tmp" "$ci_settings"
echo "CLAUDE_BELL=false" >> "$CONFIG"
"$REPO/install.sh" --yes > /dev/null
[ "$(jq -c '.hooks' "$ci_settings")" = '{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}' ] ||
  die "opting out did not leave only the user's hook: $(jq -c '.hooks' "$ci_settings")"
[ "$(jq 'has("hooks")' "$HOME/.claude-other/settings.json")" = false ] || die "an empty hooks key was left behind"
sed -i '/^CLAUDE_BELL=false$/d' "$CONFIG"
"$REPO/install.sh" --yes > /dev/null
[ "$(jq -c '[.hooks.Stop[].hooks[].command]' "$ci_settings")" = "[\"true\",\"$REPO/tools/claude-bell.sh\"]" ] ||
  die "bell hook not added back next to the user's hook: $(jq -c '.hooks.Stop' "$ci_settings")"
pass "bell hooks removed on opt-out and added back, the user's hook untouched"

step "A bell in another tmux session is listed in the status bar"
TERM=xterm-256color tmux -L ci -f "$HOME/.tmux.conf" new-session -d -s here
tmux -L ci new-session -d -s waiting
printf '\a' > "$(tmux -L ci display-message -p -t waiting: '#{pane_tty}')"
sleep 1
bar="$(tmux -L ci display-message -p -t here: "$(tmux -L ci show -gv status-right)")"
tmux -L ci kill-server
[[ "$bar" == *" waiting:1 "* ]] || die "the status bar does not list the session and window with a bell: $bar"
[[ "$bar" != *" here:"* ]] || die "the status bar lists a session without a bell: $bar"
pass "the session with a bell is listed with its window, the quiet one is not"

step "macOS-only window managers set up nothing on Linux"
set_modules "zsh git cli tmux nvim starship sesh ghostty vpn claude keyboard-ua-ru aerospace hyprmac"
"$REPO/install.sh" --yes > /dev/null
for path in .aerospace.toml bin/wm .local/state/dotfiles/hyprmac.json "Library/Application Support/HyprMac"; do
  [ ! -e "$HOME/$path" ] || die "~/$path was created on Linux"
done
[[ "$("$REPO/tools/wm" 2>&1 || true)" == *"macOS apps"* ]] || die "wm does not explain that it is macOS only"
pass "aerospace and hyprmac skipped, wm refuses to run"

step "A hand-written config is backed up before a generated one replaces it"
rm -f "$HOME/.config/starship.toml"
echo "# my own starship config" > "$HOME/.config/starship.toml"
"$REPO/install.sh" --yes > /dev/null
starship_bak="$(find "$HOME/.config" -maxdepth 1 -name 'starship.toml.bak.*' | head -n 1)"
[ -n "$starship_bak" ] || die "hand-written starship.toml was not backed up"
grep -q '^# my own starship config$' "$starship_bak" || die "the backup is not the hand-written file"
grep -q '^# Auto-generated by install.sh' "$HOME/.config/starship.toml" || die "starship.toml was not regenerated"
rm -f "$starship_bak"
# The same for a symlink to a config kept elsewhere
echo "# my linked starship config" > "$HOME/own-starship.toml"
ln -sf "$HOME/own-starship.toml" "$HOME/.config/starship.toml"
"$REPO/install.sh" --yes > /dev/null
starship_bak="$(find "$HOME/.config" -maxdepth 1 -name 'starship.toml.bak.*' | head -n 1)"
[ "$(readlink "$starship_bak")" = "$HOME/own-starship.toml" ] || die "the user's starship.toml link was not backed up"
grep -q '^# my linked starship config$' "$HOME/own-starship.toml" || die "install.sh wrote through the user's link"
[ ! -L "$HOME/.config/starship.toml" ] || die "starship.toml was not regenerated over the link"
rm -f "$starship_bak" "$HOME/own-starship.toml"
pass "old file kept as .bak, generated config in place"

step "A generated config is replaced by the link, not backed up, once its local file is gone"
mv "$CONF_HOME/starship.local.toml" "$CONF_HOME/starship.local.toml.off"
"$REPO/install.sh" --yes > /dev/null
[ "$(readlink "$HOME/.config/starship.toml")" = "$REPO/prompt/starship.toml" ] || die "starship.toml not linked to the repo"
if find "$HOME/.config" -maxdepth 1 -name 'starship.toml.bak.*' | grep -q .; then
  die "the generated starship.toml was kept as a backup"
fi
mv "$CONF_HOME/starship.local.toml.off" "$CONF_HOME/starship.local.toml"
"$REPO/install.sh" --yes > /dev/null
[ ! -L "$HOME/.config/starship.toml" ] || die "starship.toml was not regenerated from the local file"
pass "linked without a backup, generated again with the local file"

step "Disabling modules removes their links"
set_modules "zsh git cli nvim starship vpn claude"
"$REPO/install.sh" --yes > /dev/null
for path in .tmux.conf .config/ghostty/config .config/tmux/keyboard-ua-ru.conf .config/ghostty/keyboard-ua-ru \
  .config/sesh/sesh.toml .config/tmux/nested-toggle.conf; do
  [ ! -e "$HOME/$path" ] || die "~/$path still linked after disabling its module"
done
[ "$(mermaid_specs)" = 0 ] || die "nvim mermaid specs still load after disabling the module"
pass "tmux, sesh, ghostty, Cyrillic and nested-toggle links removed, mermaid specs off"

step "Missing requirements are reported and added on approval"
set_modules "git claude mermaid"
req_out="$("$REPO/install.sh" --yes 2>&1)"
grep -q "claude needs module 'zsh'" <<< "$req_out" || die "no warning that claude needs zsh"
grep -q "mermaid needs module 'nvim'" <<< "$req_out" || die "no warning that mermaid needs nvim"
grep -q "local extensions needs module 'zsh'" <<< "$req_out" || die "no warning that local extensions need zsh"
[ "$(readlink "$HOME/.zshrc")" = "$REPO/shell/.zshrc" ] || die "zsh was not kept after approval"
req_check="$("$REPO/check.sh" 2>&1)"
grep -q "REQUIRES: claude needs module 'zsh'" <<< "$req_check" || die "check.sh does not report the unmet requirement"
grep -q "REQUIRES: mermaid needs module 'nvim'" <<< "$req_check" || die "check.sh does not report mermaid → nvim"
pass "warned, zsh and nvim added for the run, check.sh reports both"

step "Nothing is installed without modules"
set_modules ""
if "$REPO/install.sh" --yes > /dev/null 2>&1; then
  die "install.sh ran with an empty module list"
fi
pass "empty DOTFILES_MODULES is rejected"

set_modules "zsh git cli nvim starship vpn claude"
"$REPO/install.sh" --yes > /dev/null

# ------------------------------------
# check.sh and idempotency
# ------------------------------------

step "check.sh reports a healthy install"
check_out="$("$REPO/check.sh" 2>&1)"
echo "$check_out"
if grep -Eq 'WRONG LINK|NOT LINKED|INSECURE|MISSING' <<< "$check_out"; then
  die "check.sh found problems"
fi
"$REPO/check.sh" --help | grep -q '^Usage: ./check.sh' || die "check.sh --help is missing"
if "$REPO/check.sh" --bogus > /dev/null 2>&1; then
  die "check.sh accepted an unknown option"
fi
pass "check.sh clean, --help works, unknown options rejected"

step "Re-running install.sh is idempotent"
"$REPO/install.sh" --yes > /dev/null
if find "$HOME" -maxdepth 3 -name '*.bak.*' | grep -q .; then
  die "re-run backed up files it had already installed"
fi
[ "$(readlink "$HOME/.zshrc")" = "$REPO/shell/.zshrc" ] || die "~/.zshrc link changed on re-run"
[ "$(jq '.hooks.Notification | length' "$HOME/.claude-ci/settings.json")" = 1 ] || die "bell hook added twice on re-run"
pass "second run changed nothing"

# ------------------------------------
# Uninstall
# ------------------------------------

step "uninstall.sh removes links and generated files, keeps config"
"$REPO/uninstall.sh" --yes > /dev/null
left="$(find "$HOME" -maxdepth 4 -type l -lname "$REPO/*" 2>/dev/null)"
[ -z "$left" ] || die "links into the repo remain: $left"
[ ! -e "$HOME/.gitconfig" ] || die "~/.gitconfig not removed"
[ ! -e "$HOME/.aliases.d" ] || die "~/.aliases.d not removed"
[ ! -e "$HOME/.config/starship.toml" ] || die "generated starship.toml not removed"
[ -f "$CONFIG" ] && [ -f "$SECRETS" ] && [ -f "$LOCAL/ci.sh" ] || die "config, secrets or local files were removed"
[ "$(jq 'has("statusLine")' "$HOME/.claude-ci/settings.json")" = false ] || die "status line entry not removed"
[ "$(jq -c '[.hooks[][].hooks[].command]' "$HOME/.claude-ci/settings.json")" = '["true"]' ] ||
  die "bell hooks not removed, or the user's own hook was"
[ "$(jq 'has("hooks")' "$HOME/.claude-other/settings.json")" = false ] || die "bell hooks not removed from claude-other"
pass "links and generated files gone, config and local files kept"

step "uninstall.sh asks about every backup and removes every link"
"$REPO/test/uninstall-prompts.sh" || die "uninstall.sh loses answers or keeps links"
pass "a yes restores the backup, a no or the end of input keeps it"

printf '\n\033[1;32mAll fresh-install checks passed.\033[0m\n'
