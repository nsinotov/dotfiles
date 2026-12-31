# ===========================================
# Dotfiles configuration — settings, no secrets
# ===========================================
# install.sh copies this to ~/.config/dotfiles/config.sh on the first run.
# Sourced by .zshrc (on Omarchy by ~/.bashrc), install.sh, check.sh, uninstall.sh
# and tools/vpn (zsh/bash syntax). Re-run install.sh after changes. Tokens go to
# ~/.config/dotfiles/.secrets and are referenced by name; neither file belongs
# in a public repo, and token values belong in no repo at all.

# ------------------------------------
# Git identity (module: git)
# ------------------------------------

GIT_USER_NAME="Your Name"
GIT_USER_EMAIL="your@email.com"

# ------------------------------------
# Modules — what install.sh sets up (nothing unless listed)
# ------------------------------------
# Each module installs its own packages (Homebrew on macOS, apt on Linux,
# `omarchy pkg add` on Omarchy):
#   zsh        .zshrc, zsh, Oh My Zsh + plugins; loads projects, Claude
#              accounts and local extensions
#   git        generated ~/.gitconfig (identity below) + global ignore
#   cli        fzf, ripgrep, fd, jq, gh
#   tmux       tmux config, TPM and plugins
#   nvim       Neovim (LazyVim) config, ripgrep, fd, lazygit, C compiler
#   mermaid    inline Mermaid diagrams in Neovim markdown (Pele-like look,
#              Catppuccin colors), mermaid-cli, ImageMagick (needs nvim)
#   starship   Starship prompt
#   sesh       sesh session picker, zoxide, fzf (needs tmux)
#   ghostty    Ghostty terminal + Monaspice Nerd Font
#   aerospace  AeroSpace tiling WM + JankyBorders (macOS only)
#   hyprmac    HyprMac tiling WM, Hyprland-style dwindle layout, jq (macOS
#              only)
#              aerospace and hyprmac do the same job: list one. Listing both
#              is the exception, to compare them; only then install.sh adds
#              the `wm` switcher to ~/bin (one may run at a time)
#   vpn        tools/vpn OpenVPN manager in ~/bin, openvpn, fzf
#   media      compress-pdf/-mov/-mp4 aliases, ghostscript, ffmpeg
#   claude     Claude Code + account functions (CLAUDE_ACCOUNT_<N>_*, needs zsh),
#              status line, attention bell, jq
#   keyboard-ua-ru  UA-RU layout (macOS) + Cyrillic bindings for the enabled
#                   tmux / ghostty / nvim modules, macism; with omarchy its own
#                   XKB layout and Ctrl+Space to switch
#   omarchy    commands, tmux keys, Neovim plugins and git identity on top of
#              Omarchy's own configs (only on Omarchy, skipped elsewhere).
#              Replaces zsh, git, tmux, nvim, starship, sesh, ghostty, aerospace
#              and hyprmac: on Omarchy install.sh stops when one of them is
#              listed too. A list for Omarchy:
#              "omarchy cli mermaid media claude keyboard-ua-ru"
# When a module or feature needs another module (claude, projects and local
# *.sh → zsh; sesh and PROJECT_<N>_TMUX_WINDOWS → tmux; mermaid → nvim;
# PROJECT_<N>_GIT_EMAIL → git), install.sh warns and asks before adding it.
# On Omarchy the module omarchy stands in for zsh, git, tmux and nvim.
# Removing a module removes its links on the next run.

DOTFILES_MODULES="zsh git cli tmux nvim starship sesh ghostty aerospace"

# ------------------------------------
# Shell
# ------------------------------------

# Extra PATH entries, space-separated, first wins (missing dirs are skipped)
# DOTFILES_PATH="$HOME/.cargo/bin $HOME/go/bin"

# Local extensions dirs, space-separated. In each dir, *.sh files are sourced
# by .zshrc, bin/ is added to PATH, and an executable install.sh runs at the
# end of install.sh. Default: ~/.config/dotfiles/local
# DOTFILES_LOCAL_DIRS="$HOME/.config/dotfiles/local $HOME/src/private-dotfiles"

# Names of variables (from this file or .secrets) to export to child processes.
# Everything else stays a shell variable.
# DOTFILES_EXPORT="NPM_TOKEN"

# Default layout for tmux-session (same format as PROJECT_<N>_TMUX_WINDOWS)
# TMUX_SESSION_WINDOWS="bash:4:tiled agent:1 code:1"

# EDITOR="nvim"

# ------------------------------------
# Tool options
# ------------------------------------

# Extra LazyVim extras (names after "lazyvim.plugins.extras.") and extra plugins
# (GitHub owner/repo, default settings) on top of the tracked nvim config
# NVIM_EXTRAS="ai.claudecode lang.prisma lang.tailwind"
# NVIM_PLUGINS="ThePrimeagen/vim-be-good"

# F12 toggles tmux key passthrough for a nested (SSH) session. Keep it on
# workstations; set false on servers so a double F12 can't lock both ends.
# TMUX_NESTED_TOGGLE=false

# tools/claude-statusline.sh is added to every Claude account's settings.json
# (an existing, different statusLine is never replaced); false opts out
# CLAUDE_STATUSLINE=false

# tools/claude-bell.sh is added to every Claude account's settings.json as a
# Stop and a Notification hook, next to your own hooks: the terminal bell rings
# when Claude finishes a turn or waits for you (not while background work will
# wake it up again), and the tmux status bar lists that session; false removes
# the two hooks
# CLAUDE_BELL=false

# Per-machine additions appended to tracked configs (untracked files, only
# extra [tables] — top-level keys would land in the previous table):
#   ~/.config/dotfiles/starship.local.toml   e.g. [aws.profile_aliases]
#   ~/.config/dotfiles/aerospace.local.toml  e.g. [[on-window-detected]] rules
# Per-machine tmux bindings, loaded by .tmux.conf when the file exists:
#   ~/.config/dotfiles/tmux.local.conf       e.g. bind-key i run-shell "my-script"
# Per-machine Ghostty settings such as the font, loaded by the Ghostty config
# when the file exists (README § Terminal font shows how to replace the font):
#   ~/.config/dotfiles/ghostty.local.conf    e.g. font-size = 16
# Per-machine HyprMac settings (JSON), merged over tools/hyprmac.jq:
#   ~/.config/dotfiles/hyprmac.local.json    e.g. { "gapSize": 12 }

# ------------------------------------
# Projects
# ------------------------------------
# Each project generates <name>-app, -api, -stop, -test, -e2e, -storybook,
# -install, -reinstall, worktree and task commands. See shell/templates/project.sh.tpl.

# PROJECT_1_NAME=acme
# PROJECT_1_DIR="$HOME/projects/acme"            # with GIT_EMAIL: per-directory identity
# PROJECT_1_GIT_EMAIL="jane@acme.example"
# PROJECT_1_APP="yarn nx serve web"
# PROJECT_1_APP_PORT=3000                        # kill whatever listens here first
# PROJECT_1_API="yarn nx serve api"
# PROJECT_1_API_PORT=8080
# PROJECT_1_TEST="yarn nx affected --target=test"
# PROJECT_1_E2E="yarn nx e2e web-e2e"
# PROJECT_1_STORYBOOK="yarn storybook"
# PROJECT_1_INSTALL="yarn"
# PROJECT_1_REINSTALL="rm -rf node_modules && yarn"
# PROJECT_1_PRETEST="$HOME/.config/dotfiles/local/bin/preflight-check"
# PROJECT_1_ENV="NX_DAEMON=false"                # only for app/api/test/e2e/storybook
# PROJECT_1_WT_REPO="$HOME/projects/acme/repo"
# PROJECT_1_WT_DIR="$HOME/projects/worktrees"    # folder of its worktrees (default: WT_DIR below)
# PROJECT_1_WT_BRANCH=main
# PROJECT_1_WT_ENV_FILES=".env apps/web/.env"
# PROJECT_1_WT_INSTALL="yarn"
# PROJECT_1_WT_STOP="yarn stop"                  # run in a worktree before acme-wt-done removes it
#                                                # (a failure stops the removal)
# PROJECT_1_TMUX_WINDOWS="bash:4:tiled agent:1 code:1"
# PROJECT_1_AGENT=claude-work                    # what <name>-task starts (default: claude);
#                                                # <name>-task <issue> ru claude-<account> starts another one

# Folder of the new worktrees of every project without one of its own (default:
# next to WT_REPO, as <name>-<branch>). {repo} stands for the path of WT_REPO: in
# this example acme's go to ~/projects/acme/repo.worktrees/<branch>
# WT_DIR="{repo}.worktrees"

# Prompt that <name>-task gives the agent. A slash command serves a task, the
# review of somebody else's PR and a task in words alike (an orchestrator tells
# them apart); any other prompt is only the task's, and the review and the task
# in words keep their defaults, which tell the agent to run nothing and to
# change no file. {url} stands for the issue or PR, the PRs to review (with
# --review the issue after them), or the words, and {lang} for the language
# word after the number (empty, meaning English, without one or with a wrong
# one). A prompt without {lang} gets the language added: after a slash command as its argument, else on a line
# "Chat language: <code>". The Claude account of a task in words is added the
# same way (else on a line "Claude account: claude-<name>"), so that its task
# starts under it too. Without it, each case has its default: plan the issue
# with you before any
# change; review the PR without installing or running anything; write the
# issue of the words with you, then start its task.
# CLAUDE_TASK_PROMPT="/my-flow {url} {lang}"

# Commands for every project's worktrees, run in the worktree with WT_PROJECT,
# WT_BRANCH, WT_PATH and WT_REPO (the main repo) set: after <name>-wt-new made
# and installed one (a failure stops before the tmux session), and before
# <name>-wt-done removes one (a failure stops the removal)
# WT_AFTER_NEW="$HOME/.config/dotfiles/local/bin/restore-task-files"
# WT_BEFORE_DONE="$HOME/.config/dotfiles/local/bin/save-task-files"

# ------------------------------------
# Claude Code accounts (module: claude)
# ------------------------------------
# Each account generates claude-<name>; `claude` runs CLAUDE_DEFAULT_ACCOUNT
# (default: the first account). See shell/templates/claude-account.sh.tpl.
#
#   NAME        required, function suffix
#   CONFIG_DIR  default ~/.claude-<name>
#   ENV         non-secret KEY=value pairs, space-separated
#   SECRET_ENV  KEY=SECRET_VAR pairs; the value is read from $SECRET_VAR
#               (defined in .secrets) at launch, never written to disk
#   PRE_CMD     command run before launch, aborts on failure — e.g. a function
#               from your local extensions that starts a proxy
#   LINK_HOME   true → CONFIG_DIR becomes a symlink to ~/.claude, for tools that
#               only manage ~/.claude (at most one account)

# Company proxy: token from .secrets, proxy started by a local function
# CLAUDE_ACCOUNT_1_NAME=proxy
# CLAUDE_ACCOUNT_1_ENV="ANTHROPIC_BASE_URL=http://localhost:8080"
# CLAUDE_ACCOUNT_1_SECRET_ENV="ANTHROPIC_AUTH_TOKEN=CLAUDE_PROXY_TOKEN"
# CLAUDE_ACCOUNT_1_PRE_CMD="proxy_start"
# CLAUDE_ACCOUNT_1_LINK_HOME=true

# Company subscription: plain /login on first launch
# CLAUDE_ACCOUNT_2_NAME=work

# Personal subscription
# CLAUDE_ACCOUNT_3_NAME=personal

# Google Vertex AI
# CLAUDE_ACCOUNT_4_NAME=vertex
# CLAUDE_ACCOUNT_4_ENV="CLAUDE_CODE_USE_VERTEX=1 CLOUD_ML_REGION=global ANTHROPIC_VERTEX_PROJECT_ID=my-gcp-project"

# CLAUDE_DEFAULT_ACCOUNT=personal

# ------------------------------------
# VPN (module: vpn)
# ------------------------------------

# VPN_CONFIG_PATH="$HOME/.config/vpn/profile.ovpn"
# VPN_OPENVPN_BIN="/opt/homebrew/opt/openvpn/sbin/openvpn"   # auto-detected if unset
