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
# Stop, a StopFailure and a Notification hook, next to your own hooks: the terminal
# bell rings when Claude finishes a turn or waits for you (not while background work
# will wake it up again), and the tmux status bar lists that session. A background
# session that dev started shows a system notification instead, also when an error
# ends its turn. false removes these hooks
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
# `dev` (dev help) works in any git repository without a block here. A block
# gives one repository, WT_REPO, settings of its own: what `dev run <name>` runs
# there, and how `dev task`, `dev review` and `dev worktree` set up and remove its
# worktrees. The repositories directly in DIR share its NAME, AGENT, TMUX_WINDOWS
# and WT_DIR. When two blocks have the same WT_REPO, the first one counts.

# PROJECT_1_NAME=acme
# PROJECT_1_DIR="$HOME/projects/acme"            # folder of its repositories; with GIT_EMAIL: identity there
# PROJECT_1_GIT_EMAIL="jane@acme.example"
# PROJECT_1_APP="yarn nx serve web"              # dev run app
# PROJECT_1_APP_PORT=3000                        # dev run app starts only when it is free
# PROJECT_1_API="yarn nx serve api"
# PROJECT_1_API_PORT=8080
# PROJECT_1_TEST="yarn nx affected --target=test"
# PROJECT_1_E2E="yarn nx e2e web-e2e"
# PROJECT_1_STORYBOOK="yarn storybook"
# PROJECT_1_INSTALL="yarn"
# PROJECT_1_REINSTALL="rm -rf node_modules && yarn"
# PROJECT_1_PRETEST="$HOME/.config/dotfiles/local/bin/preflight-check" # before all of these but
#                                                # E2E, and before WT_INSTALL; a failure stops
# PROJECT_1_ENV="NX_DAEMON=false"                # only for app/api/test/e2e/storybook
# PROJECT_1_WT_REPO="$HOME/projects/acme/repo"   # the repository these settings are for
# PROJECT_1_WT_DIR="$HOME/projects/worktrees"    # folder of its worktrees (default: WT_DIR below)
# PROJECT_1_WT_BRANCH=main
# PROJECT_1_WT_ENV_FILES=".env apps/web/.env"
# PROJECT_1_WT_INSTALL="yarn"
# PROJECT_1_WT_STOP="yarn stop"                  # run in a worktree before it is removed (a
#                                                # failure stops that), but not in a review
# PROJECT_1_TMUX_WINDOWS="bash:4:tiled agent:1 code:1"
# PROJECT_1_AGENT=claude-work                    # what dev task and dev review start
#                                                # (default: claude); --agent names another one
# PROJECT_1_AGENT_SESSION=background             # where they start it (default: AGENT_SESSION below)

# Folder of the new worktrees of every repository without one of its own (default:
# next to it, as <name>-<branch>). {repo} stands for the path of the repository: in
# this example acme's go to ~/projects/acme/repo.worktrees/<branch>
# WT_DIR="{repo}.worktrees"

# Where dev task and dev review start the agent: tmux (default), or background, a
# background session of Claude Code, which dev open shows and which needs no tmux.
# For one call: --background or --tmux. Not for accounts with ENV, SECRET_ENV or PRE_CMD
# AGENT_SESSION=background

# Prompt that dev task gives the agent. A slash command serves a task, a review
# and a task in words (dev task --new) alike, as an orchestrator tells them apart.
# Any other prompt is only the task's; the review and the task in words keep their
# defaults, which tell the agent to run nothing and to change no file. {url} stands
# for the issue or PR, the PRs to review (after them the issue they belong to), or
# the words; {lang} for the code given with --lang (empty, meaning English,
# without it). A prompt without {lang} gets the language added: after a slash
# command as its argument, else on a line "Chat language: <code>". The agent of a
# task in words is added the same way (else on a line "Claude account: <name>"),
# so that its task starts under it too. Default: plan the issue with you before
# any change.
# CLAUDE_TASK_PROMPT="/my-flow {url} {lang}"

# Commands for every project's worktrees, also those of the repositories in its
# DIR, run in the worktree with WT_PROJECT, WT_BRANCH, WT_PATH and WT_REPO (the
# main repo) set: after dev made and installed one (a failure stops before the
# tmux session), and before dev worktree rm removes one (a failure stops the
# removal; without this command a worktree that has a .task/ needs --force)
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
