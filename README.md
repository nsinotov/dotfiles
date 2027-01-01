# dotfiles

[![CI](https://github.com/nsinotov/dotfiles/actions/workflows/ci.yml/badge.svg)](https://github.com/nsinotov/dotfiles/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A modular macOS (and Linux) developer setup: zsh, tmux, Neovim, Ghostty and
AeroSpace in one Catppuccin theme. Pick the modules you want, and a single
installer sets them up with their packages.

![tmux session with Neovim, Claude Code, a shell and top](docs/screenshots/tmux.png)

- **Opt-in modules.** Nothing is installed unless you list it. Each module brings its own packages and bindings.
- **Three layers.** Generic modules live in this repo. Your settings, per-machine tweaks and local code stay untracked, best kept in a [private companion repo](#private-companion-repo-optional). Secrets live in a password manager and never in a repository.
- **Tasks, reviews and worktrees.** `dev` works in any git repository: it starts an agent on an issue or a review in a worktree of its own, runs the app and the tests, and removes nothing that is not saved.
- **Several Claude Code accounts.** Isolated accounts with per-account env, secrets read at launch, a status line, and a bell that shows in tmux which session has an agent waiting for you.
- **Self-documenting.** `dotfiles` lists every command with its parameters; `dotfiles <command>` shows full docs and examples.
- **Tested.** CI replays a fresh install on Ubuntu, dry-runs every module on macOS with the stock bash 3.2, checks the `omarchy` module against Omarchy's stock files, and lints the bash scripts.

## Contents

[Quick Start](#quick-start) ·
[Modules](#modules) ·
[Configuration](#configuration) ·
[Keybindings](#keybindings) ·
[Window Managers](#window-managers) ·
[Omarchy](#omarchy) ·
[Commands](#commands) ·
[Tasks and Worktrees: `dev`](#tasks-and-worktrees-dev) ·
[Projects](#projects) ·
[Local Extensions](#local-extensions) ·
[Claude Code](#claude-code) ·
[Updating](#updating) ·
[Fork and Customize](#fork-and-customize) ·
[Troubleshooting](#troubleshooting) ·
[Uninstall](#uninstall) ·
[Backups](#backups) ·
[Repository Layout](#repository-layout)

## Quick Start

```bash
# 1. Clone anywhere; the scripts find their own location
git clone https://github.com/nsinotov/dotfiles.git ~/.dotfiles
cd ~/.dotfiles

# 2. The first run creates ~/.config/dotfiles/config.sh and .secrets, then stops
./install.sh

# 3. Edit config.sh: GIT_USER_NAME, GIT_USER_EMAIL and DOTFILES_MODULES
$EDITOR ~/.config/dotfiles/config.sh

# 4. Install. It offers to install Homebrew, each module's packages, Oh My Zsh and TPM.
#    --yes accepts every prompt; --dry-run writes everything to build/ instead of $HOME.
./install.sh

# 5. Verify, then open a new shell
./check.sh
exec zsh
```

![install.sh --dry-run with a demo config](docs/screenshots/install.png)

Files that `install.sh` replaces are backed up next to the original as `<file>.bak.<timestamp>`. Move personal git settings from the old `~/.gitconfig` into `~/.gitconfig.local`; it is included last, so it wins.

**Requirements:** macOS with Xcode Command Line Tools and Homebrew (`install.sh` offers both), Linux with apt, or Omarchy (see [Omarchy](#omarchy)). git is the only prerequisite. Tools without an apt package (starship, sesh, lazygit, mermaid-cli, Ghostty, Claude Code) are listed by `install.sh` for manual installation.

## Modules

`DOTFILES_MODULES` in `config.sh` lists what `install.sh` sets up. Removing a module and re-running `install.sh` removes its links.

| Module | Sets up | Packages |
| --- | --- | --- |
| `zsh` | `.zshrc`, Oh My Zsh + plugins, zsh as login shell; loads Claude accounts and local extensions | zsh |
| `git` | Generated `~/.gitconfig` (identity, per-project emails), global ignore | — |
| `cli` | Everyday command-line tools | fzf, ripgrep, fd, jq, gh |
| `tmux` | `.tmux.conf`, TPM and plugins, F12 nested-session toggle | tmux |
| `nvim` | Neovim (LazyVim) config | neovim, ripgrep, fd, lazygit, C compiler |
| `mermaid` | Inline Mermaid diagrams in Neovim markdown, styled after [Pele](https://pele.run) in Catppuccin colors (Ghostty, also inside tmux) | mermaid-cli, ImageMagick, Chrome headless shell for mermaid-cli |
| `starship` | Starship prompt | starship |
| `sesh` | Session picker (`prefix t` in tmux) | sesh, zoxide, fzf |
| `ghostty` | Ghostty config | Ghostty, Monaspice Nerd Font (casks) |
| `aerospace` | AeroSpace tiling window manager (macOS) | AeroSpace (cask), JankyBorders |
| `hyprmac` | HyprMac tiling window manager with Hyprland's dwindle layout (macOS). Choose it or `aerospace`, see [Window Managers](#window-managers) | HyprMac (cask), jq |
| `vpn` | `vpn` OpenVPN manager in `~/bin` | openvpn, fzf |
| `media` | `compress-pdf`, `compress-mov`, `compress-mp4` | ghostscript, ffmpeg |
| `claude` | Claude Code account functions, status line and attention bell | Claude Code (cask), jq |
| `keyboard-ua-ru` | UA-RU layout (macOS, and Omarchy with `omarchy`), plus Cyrillic bindings for the enabled tmux, Ghostty and nvim modules | macism (macOS) |
| `omarchy` | Commands, tmux keys, Neovim plugins and git identity on top of Omarchy's own configs. Replaces `zsh`, `git`, `tmux`, `nvim`, `starship`, `sesh`, `ghostty` and the window managers, see [Omarchy](#omarchy) | lsof |

Some modules and features depend on others: `claude` and local `*.sh` extensions need `zsh`; `sesh` and `PROJECT_<N>_TMUX_WINDOWS` need `tmux`; `mermaid` needs `nvim`; `PROJECT_<N>_GIT_EMAIL` needs `git`. `install.sh` warns about each and asks whether to set it up for that run, and `check.sh` reports them. On Omarchy the `omarchy` module stands in for `zsh`, `git`, `tmux` and `nvim`.

## Configuration

The setup has three layers, and each has one home:

| Layer | Lives in | Holds |
| --- | --- | --- |
| Modules | This repo | Generic tool configs and the installer. Nothing personal |
| Personal layer | `~/.config/dotfiles/` (untracked), best symlinked from a [private companion repo](#private-companion-repo-optional) such as `dotfiles-private` | Your settings, per-machine additions to the tracked configs, local code |
| Secrets | A password manager such as 1Password | Tokens and keys. No repository holds them, not even a private one (see [Secrets](#secrets)) |

The personal layer is these files in `~/.config/dotfiles/`:

| File | Holds |
| --- | --- |
| `config.sh` | Identity, modules, projects, Claude accounts, tool options. No secrets; safe to keep in a private repo. Template: [`config.example.sh`](config.example.sh) |
| `.secrets` | Tokens only (`chmod 600`), referenced by name from `config.sh`. A local file that is never committed. Template: [`.secrets.example`](.secrets.example) |
| `starship.local.toml`, `aerospace.local.toml` | Per-machine additions appended to the tracked Starship and AeroSpace configs (extra `[tables]` only) |
| `hyprmac.local.json` | Per-machine HyprMac settings, merged over the tracked config (see [Window Managers](#window-managers)) |
| `tmux.local.conf` | Per-machine tmux bindings, loaded by `.tmux.conf` when present (`prefix r` reloads it) |
| `ghostty.local.conf` | Per-machine Ghostty settings such as the font and its size, loaded by the Ghostty config when present (see [Terminal font](#terminal-font)) |
| `local/` | Local extensions (see [below](#local-extensions)) |

`.zshrc` loads `config.sh` and `.secrets` as shell variables without exporting them; list names that child processes need in `DOTFILES_EXPORT`.

| Option | Effect |
| --- | --- |
| `DOTFILES_PATH` | Extra PATH entries, first wins |
| `DOTFILES_LOCAL_DIRS` | Local extension dirs, e.g. a private repo checkout. Replaces the default, so list `~/.config/dotfiles/local` too if you still use it |
| `DOTFILES_EXPORT` | Variables to export to child processes |
| `NVIM_EXTRAS` | Extra LazyVim extras, e.g. `"ai.claudecode lang.prisma"` |
| `NVIM_PLUGINS` | Extra Neovim plugins as `owner/repo`, e.g. `"ThePrimeagen/vim-be-good"` |
| `TMUX_NESTED_TOGGLE=false` | Drop the F12 nested-session toggle (set it on servers) |
| `CLAUDE_STATUSLINE=false` | Don't add the status line to Claude accounts |
| `CLAUDE_BELL=false` | Don't add the attention-bell hooks to Claude accounts, and remove them when present |
| `AGENT_SESSION=background` | `dev task` and `dev review` start agents as background sessions of Claude Code instead of in tmux |
| `EDITOR`, `TMUX_SESSION_WINDOWS` | Override the defaults |

### Terminal font

The `ghostty` module sets Monaspice Nerd Font at size 14 (Neon, with Radon for italics). To use another font or size on one machine, put plain [Ghostty settings](https://ghostty.org/docs/config/reference) into the untracked `~/.config/dotfiles/ghostty.local.conf`. Ghostty reads it after the tracked config, so its values win:

```
# font-family is a list of fallbacks: the empty value drops the tracked font first
font-family = ""
font-family = JetBrainsMono Nerd Font
font-size = 16

# The tracked italics use another Monaspice face; empty values return them to the new font
font-family-italic = ""
font-family-bold-italic = ""
```

Install the font yourself, then reload the config (`cmd-shift-,`) and open a new window. Neovim in the terminal uses the same font.

### Secrets

Secret values belong in a password manager such as 1Password, not in a repository: not in this one, and not in a private one either. `~/.config/dotfiles/.secrets` is only their local copy on one machine, readable by you alone (`chmod 600`). Fill it by hand, or keep a file of references in your private repo and render it on each machine:

```bash
# secrets.op.env in the private repo: references only, safe to commit
NPM_TOKEN='{{ op://Private/npm/token }}'

# On the machine: the 1Password CLI replaces the references with the values
op inject -i secrets.op.env -o ~/.config/dotfiles/.secrets && chmod 600 ~/.config/dotfiles/.secrets
```

`config.sh` refers to a secret by its variable name only (`CLAUDE_ACCOUNT_<N>_SECRET_ENV`, `DOTFILES_EXPORT`), so it stays free of values.

## Keybindings

**tmux** — prefix `Ctrl-s`

| Keys | Action |
| --- | --- |
| `prefix \|` / `prefix -` | Split side by side / stacked, in the current directory |
| `Ctrl-h/j/k/l` | Move between panes and Neovim splits (no prefix) |
| `prefix H/J/K/L` | Resize the pane (repeatable) |
| `prefix c` / `prefix Tab` | New window / next pane |
| `prefix t` | Fuzzy session and directory picker (sesh) |
| `prefix s` / `prefix b` | Session tree / last session |
| `prefix S` / `prefix R` | Save / restore sessions (resurrect) |
| `prefix k` / `prefix r` | Clear pane and history / reload config |
| `prefix [`, then `v`, `y` | Copy mode: select, copy to the system clipboard (Linux: needs `xclip`) |
| `F12` | Pass all keys to a nested (SSH) tmux; `F12` again to return |

**AeroSpace** — `alt` is Option, either side

| Keys | Action |
| --- | --- |
| `alt-1` … `alt-0` | Switch workspace |
| `alt-shift-1` … `alt-shift-0` | Move window to workspace |
| `alt-ctrl-h/j/k/l` / `alt-shift-h/j/k/l` | Focus / move window |
| `alt-f` / `alt-shift-f` | Fullscreen / toggle floating |
| `alt-ctrl-/` / `alt-ctrl-,` | Tiles / accordion layout |
| `alt-tab` | Previous workspace |
| `alt-r`, then `h/j/k/l` | Resize mode (`esc` to leave) |

**HyprMac** — its stock keys; `hypr` is Caps Lock (double-tap it to toggle Caps Lock)

| Keys | Action |
| --- | --- |
| `hypr-1` … `hypr-0` | Switch workspace |
| `hypr-shift-1` … `hypr-shift-0` | Move window to workspace (`hypr-ctrl-shift-…` follows it) |
| `hypr-arrows` / `hypr-shift-arrows` | Focus / swap window |
| `hypr-ctrl-shift-arrows` | Resize |
| `hypr-ctrl-arrows` | Move window to the monitor on that side |
| `hypr-f` / `hypr-t` / `hypr-shift-t` | Maximize / toggle floating / cycle floating windows |
| `hypr-j` | Flip the split direction |
| `hypr-tab` / `hypr-shift-tab` | Next / previous occupied workspace |
| `hypr-s` / `hypr-shift-s` | Show the scratchpad / send window to it |
| `hypr-w` / `hypr-return` | Close window / open Terminal |
| `hypr-k` / `hypr-o` | Keybind list / workspace overview |
| `hypr-i` | Float or tile rule for the focused window |
| `hypr-r` / `hypr-p` | Retile all / pause tiling |
| `hypr-ctrl-s` / `hypr-ctrl-r` | Save / restore the layout |

**Neovim** — LazyVim defaults, leader `Space`, plus

| Keys | Action |
| --- | --- |
| `Ctrl-h/j/k/l` | Move between splits and tmux panes |
| `<leader>sF` | Grep for a fixed string |
| `<leader>yp` / `<leader>yP` | Copy the file's relative / absolute path |

![Neovim with the file explorer and a shell script](docs/screenshots/nvim.png)

With the `mermaid` module, Mermaid blocks in markdown render inline under their source, styled after [Pele](https://pele.run):

<img src="docs/screenshots/mermaid.png" width="380" alt="Mermaid flowchart rendered inline under its source in Neovim">

Where inline images are not available (Neovide, terminals without the kitty graphics protocol), `<leader>cv` in a markdown buffer renders the block under the cursor and opens it in Quick Look (the default image viewer on Linux).

**Ghostty** — Left Option sends Alt (right Option still types special characters); `cmd-ctrl-f` toggles fullscreen.

## Window Managers

`aerospace` and `hyprmac` are two tiling window managers for the same job: list one of them in `DOTFILES_MODULES`. HyprMac is kept stock: its own keys, gaps and look. The tracked config only adds the apps that float under AeroSpace too.

| | AeroSpace | HyprMac |
| --- | --- | --- |
| Layout | i3-style tree; a rule in the config splits the focused window for each new one | Dwindle, as in Hyprland |
| Modifier | Option | Caps Lock |
| Tracked config | [`tools/aerospace.toml`](tools/aerospace.toml) | [`tools/hyprmac.jq`](tools/hyprmac.jq), a jq program that produces HyprMac's JSON |
| Per-machine additions | `aerospace.local.toml`, appended | `hyprmac.local.json`, merged |
| Applying a change | `alt-shift-c` reloads; re-run `install.sh` when the local file exists | Re-run `install.sh`; HyprMac reloads within two seconds |
| Scripting | `aerospace` CLI | `hyprmac://` links |

**HyprMac's config is generated and read-only.** HyprMac keeps everything in one JSON file and saves its Settings window into it. `install.sh` writes that file read-only and links it as `~/Library/Application Support/HyprMac/config.json`, so the repo stays the source of truth. Settings then shows a read-only notice, and a change made there lasts until the next reload. To keep one, put it into `tools/hyprmac.jq` or `hyprmac.local.json` and re-run `install.sh`. A `config.json` from before the install is kept next to it as `config.json.bak.<timestamp>`. On its first start HyprMac asks for the Accessibility permission.

Personal taste (gaps, colors, the Hypr key, keybinds, pinned apps) goes into the untracked `~/.config/dotfiles/hyprmac.local.json`, which holds plain HyprMac [config keys](https://github.com/zacharytgray/HyprMac/blob/main/docs/keybinds-and-actions.md#config-key-reference). Objects are merged and lists are appended:

```json
{
  "gapSize": 12,
  "windowRules": [{ "bundleID": "com.tinyspeck.slackmacgap", "workspace": 8 }],
  "excludedBundleIDs": ["com.apple.Preview"]
}
```

### Comparing the two (optional)

Listing both modules is the exception, meant for trying the two side by side before you choose. Only one window manager may run at a time, so in this mode, and only in it, `install.sh` adds the `wm` switcher to `~/bin`:

```bash
wm             # which one is running
wm hyprmac     # stop AeroSpace, start HyprMac
wm aerospace   # and back
wm toggle      # switch to the one that is not running
wm off         # stop both
```

- A switch brings the windows of hidden workspaces back on screen, and the other window manager tiles them all on its current workspace. Workspace assignments do not carry over.
- AeroSpace starts at login (`start-at-login` in its config). Keep "Launch at login" off in HyprMac's Settings while you compare, and start it with `wm hyprmac`.
- Once you have chosen, remove the other module from `DOTFILES_MODULES` and re-run `install.sh`: it removes that module's config and the `wm` command. Then uninstall the app (`brew uninstall --cask aerospace` and `brew uninstall borders`, or `brew uninstall --cask hyprmac`).

## Omarchy

The `omarchy` module adds this setup to [Omarchy](https://github.com/omacom/omarchy) and leaves the rest as Omarchy ships it. Its configs stay regular files: `install.sh` adds one marked line to some of them, which loads a file of this repo, and puts links under names that Omarchy does not use.

```bash
DOTFILES_MODULES="omarchy cli mermaid media claude keyboard-ua-ru"
```

After `./install.sh`, open a new terminal, and press `prefix q` in a tmux that was already running.

| Part | Added | Stays Omarchy's |
| --- | --- | --- |
| bash | `config.sh`, PATH, all [commands](#commands), Claude accounts, [local extensions](#local-extensions) | Prompt, history, completion, zoxide |
| tmux | `Ctrl-s` as the only prefix, `Ctrl-h/j/k/l` between panes and Neovim splits, the list of sessions with a waiting agent | All other keys, status bar, theme |
| Neovim | The plugins (without notebooks), options and keys of `editor/nvim`, `NVIM_PLUGINS`, and the extras merged into `lazyvim.json` | LazyVim config, theme |
| git | `~/.gitconfig` with your identity and per-project emails, the global ignore file | All other settings |
| `keyboard-ua-ru` | The UA-RU layout with letters on both Option keys, `Ctrl-Space` to switch, Cyrillic bindings for tmux, Ghostty and Neovim | The other layouts, `Super-I` |

- **Conflicts.** The module replaces `zsh`, `git`, `tmux`, `nvim`, `starship`, `sesh`, `ghostty`, `aerospace` and `hyprmac`. With one of them in the list, `install.sh` stops and names it. On any other system `omarchy` is skipped with a message.
- **Packages** come from `omarchy pkg add`; openvpn for the `vpn` module is left to you.
- **Not tried on a running Omarchy yet.** The module is written for Omarchy 4.6.1 and tested with copies of its stock files.

**After a refresh.** Omarchy's commands that reset configs (`omarchy-refresh-config`, `omarchy-refresh-tmux`, `omarchy-refresh-hyprland`, `omarchy-nvim-refresh`, `omarchy-reinstall-configs`) write the stock files anew, without these additions. `./check.sh` then reports them as `LOST` or `MISSING`, and `./install.sh` puts them back.

Good to know:

- **Ports.** `dev run` and `dev stop` look with `lsof` who holds a port. Omarchy does not include it, and `install.sh` offers to install it.
- **Aliases.** The git aliases of Oh My Zsh (`gst`, `gco`) do not exist in bash. Aliases in `PRETEST`, `PRE_CMD` and `WT_INSTALL` do not expand; use commands or functions there.
- **Git settings.** What `git config --global` or `gh auth setup-git` writes into `~/.gitconfig` is moved to `~/.gitconfig.local` by the next `install.sh` or by `uninstall.sh`, which prints how git loads that file again. Only name and email always come from `config.sh`.
- **LazyVim extras.** One of these extras that you turn off in `:LazyExtras` comes back with the next `install.sh`. Remove it from `NVIM_EXTRAS`, or from `editor/nvim/lazyvim.json` when the repo lists it.
- **Clear screen.** `Ctrl-l` moves to the right pane in tmux; `prefix Ctrl-l` clears the screen.
- **Layout choice.** `install.sh` selects `us,ua_ru` once. If you choose other layouts in Omarchy's menu later, it keeps your choice.
- **Dictation.** With `keyboard-ua-ru`, Omarchy's dictation on right Option starts only after the key is held alone for a moment, because the key also types letters.
- **Per-machine files.** `tmux.local.conf`, `ghostty.local.conf` and `starship.local.toml` are not loaded; change Omarchy's own files instead.

`./uninstall.sh` takes the lines, links and extras out again and restores the layout choice from before, unless you have changed it since. Removing `omarchy` from `DOTFILES_MODULES` and re-running `install.sh` takes them out too.

## Commands

`dotfiles` lists every custom command with its parameters: repo aliases, generated Claude commands, scripts, and your local extensions.

```bash
dotfiles                  # all commands with their parameters
dotfiles dev              # full docs: usage, arguments, details, examples
dotfiles tmux             # only commands whose name or description contains "tmux"
dotfiles -v               # everything, with examples
```

```
Git
  gl [git-log-options]               Compact git log with graph (last 20 commits)
  gs [paths]                         Short git status with branch and tracking info

Claude accounts
  claude-work [claude-args]          Launch Claude Code with the 'work' account

Scripts
  dev <command> [-C <path>] [--json] [args]
                                     Tasks, reviews and worktrees of any repository; its app and tests
```

The docs come from marker comments above each alias or function, read at runtime, so a new local command appears without reinstalling:

| Marker | Meaning |
| --- | --- |
| `# section: <title>` | Group for the following commands |
| `# desc: <text>` | One-line description (required to be listed) |
| `# usage: <args>` | Argument synopsis, without the command name |
| `# arg: <name>  <text>` | One line per argument or option |
| `# detail: <text>` | Extra lines for the full docs |
| `# example: <command>` | One line per example |
| `# help` | The command also handles `-h`/`--help` |
| `# command: <name>` | Ends the block in a script (`~/bin`, local `bin/`) |
| `# module: <name>` | File-level: hide the commands unless the module is enabled |

## Tasks and Worktrees: `dev`

One command for any git repository on the machine, for you and for your agents. It needs no module and no settings.

```bash
dev status                       # what waits for you, goes on, or waits for others, in all projects
dev task 42                      # start an agent on issue 42 in a worktree of its own, or go back to it
dev review 57                    # the same to review somebody else's PR; nothing of it is run
dev open 42                      # show the conversation of a task or review
dev pause 42 57                  # pause background sessions; dev resume lets them go on
dev resume --all                 # after a restart of the machine
dev worktree new feature/login   # a worktree with its branch and tmux session
dev worktree ls --all            # the worktrees of all known repositories, with what is unsaved
dev worktree rm feature/login    # worktree, branch and session; refuses to lose work
dev worktree rm --finished       # every merged task and finished review
dev run app                      # a command of the project, in the current worktree
dev run test -- --watch=false    # the same with arguments of its own
dev stop                         # stop the app and the api of this worktree, and no others
```

`dev help <command>` has the rules, the refusals and the JSON fields of each. `dev wt` is short for `dev worktree`.

- **Which repository.** The one of the current folder, also from inside a worktree. `-C <path>` works as if `dev` had been called in that folder, as with `git -C`. The address of an issue or PR of another repository works when a project of `config.sh` leads to a checkout of it: its `WT_REPO`, or a repository directly in its `DIR`.
- **For agents.** The result goes to stdout (`--json` for all but `dev run <name>`, also for a failure) and every message to stderr. The exit code tells the kind of failure: 1 failed, 2 wrong usage, 3 not found or ambiguous, 4 refused with nothing changed. Without a terminal nothing is asked, no tmux client is switched, and a server that does not answer is given up. The same call twice does no harm.
- **What is open.** `dev status` shows three groups: what waits for you, what is in progress, and whom you wait for. It joins the state that tasks publish (`~/.local/state/agent-forge/tasks/`), the Claude sessions of every account, worktrees and reviews, and your PRs, requested reviews and comments on GitHub. The folder is the filter: a repository, a project, or everything; `--all` shows everything. A comment of a person waits until you answer it, react to it or its thread is resolved; on a PR of others only you can resolve it. GitHub is asked when its last answer is older than five minutes (`--cached` never asks), and a source that fails is named. `--json` is a versioned format for other programs, described in `dev help status`; it holds no text of comments or questions.
- **Tasks.** `dev task` checks with `gh` that the issue is open and that only owners, members and collaborators wrote in it, then starts `AGENT` with `CLAUDE_TASK_PROMPT` in the tmux window `agent`. Your own PR leads to the worktree of its branch. `--lang ru` sets the language of the chat and `--agent claude-work` the account. `dev task --new "add a CSV export"` writes the issue with you first.
- **Reviews.** `dev review` takes one or more PRs, or an issue for all open PRs of others that close or mention it, as one review. The same call opens it again, also when its first PR is merged. The code is there only to be read: nothing is installed or run, git hooks are off, symbolic links are text files, and Claude does not load the PR's project settings.
- **In the background.** With `--background`, or `AGENT_SESSION=background` in `config.sh`, `dev task` and `dev review` start the agent as a [background session](https://code.claude.com/docs/en/agent-view) of Claude Code instead of in tmux, so one terminal is enough for many tasks. The first call starts it and returns. The same call again, or `dev open 42`, shows the conversation; it goes on when you leave it with the left arrow or `Ctrl+Z`. A system notification with the project and the task tells when a turn ends or the agent asks (see [Claude Code](#claude-code)). `dev worktree ls` shows what each session does. After a restart of the machine `dev resume --all` lets those go on that worked, leaves those you had paused, and names those that wait for an answer. After two days without power Claude's list calls them all stopped, so one that you had stopped there by hand before the restart goes on too; `dev pause` is what keeps a session paused.
- **What cannot run there.** An agent other than Claude Code, an account with `ENV`, `SECRET_ENV` or `PRE_CMD` (Claude's background service would not pass them on), and a repository in which you have not started that account once and trusted it. `dev` says so and starts nothing. Nor does it start one when Claude does not answer under one of your accounts, as a session might be there already. It also needs `jq` and `perl`.
- **Outsiders.** An issue or PR that somebody else than an owner, member or collaborator wrote in is refused, as an agent would follow what it reads there. `--any-author` takes it once you have read it.
- **Removing.** `dev worktree rm` refuses uncommitted files, commits that are neither on origin nor in a merged PR, a `.task/` that nothing saves, a background session that starts, works or waits for you, one that `dev` has not started (with `AGENT_SESSION=background`, also when Claude does not answer whether there is one; on a machine without `claude` there is none), and a worktree in which a program runs in another tmux session. `--force` is for you to decide. The worktree's own sessions and servers end with it.
- **Servers.** `dev run app` replaces only the app that it started in the same worktree. If anything else holds the port, it says who and starts nothing. At a prompt the server has the keyboard; `dev stop` ends it from any other window of the same worktree.

In zsh and in Omarchy's bash the Tab key completes commands, options and branches.

## Projects

A `PROJECT_<N>_*` block in `config.sh` gives a repository its own settings for `dev`, which reads them at each call. A repository without one uses the defaults: origin's default branch, `WT_DIR`, the layout `TMUX_SESSION_WINDOWS` and the agent `claude`.

```bash
PROJECT_1_NAME=acme
PROJECT_1_WT_REPO="$HOME/projects/acme"     # the repository these settings are for
PROJECT_1_APP="yarn nx serve web"           # dev run app
PROJECT_1_APP_PORT=3000                     # checked before it starts, and by dev stop
PROJECT_1_API="yarn nx serve api"           # dev run api
PROJECT_1_API_PORT=8080
PROJECT_1_TEST="yarn nx affected -t test"   # dev run test; also _E2E, _STORYBOOK, _INSTALL, _REINSTALL
PROJECT_1_TMUX_WINDOWS="bash:4:tiled agent:1 code:1"
PROJECT_1_AGENT=claude-work                 # what dev task and dev review start (default: claude)
PROJECT_1_AGENT_SESSION=background          # where they start it (default: AGENT_SESSION, else tmux)
```

- **One block for a repository.** When two have the same `WT_REPO`, the first one counts, and `dev` says so. Two with the same `DIR` are an error for the repositories in it.
- **Worktrees.** A new one gets a copy of `WT_ENV_FILES`, runs `WT_INSTALL`, and has a tmux session laid out by `TMUX_WINDOWS`, unless `dev task` or `dev review` starts its agent in the background. It goes next to the repo as `acme-<branch>`, or to `WT_DIR` (for all projects; `PROJECT_1_WT_DIR` for one). `{repo}` in it stands for the path of the repo: `WT_DIR="{repo}.worktrees"` gives `~/projects/acme.worktrees/<branch>`. In a folder without `{repo}`, which several projects may share, they are called `acme-<branch>`. Worktrees from before the setting stay where they are and are still found.
- **Hooks.** Commands of your own that run in the worktree, with `WT_PROJECT`, `WT_BRANCH`, `WT_PATH` and `WT_REPO` set. `WT_AFTER_NEW` runs after a worktree was made and installed (a failure stops before the session), `WT_BEFORE_DONE` before one is removed (a failure stops the removal; without it a worktree with a `.task/` is only removed with `--force`). `PROJECT_1_WT_STOP` runs after `WT_BEFORE_DONE` and stops what still runs from that worktree, such as containers; its failure stops the removal too. It does not run for a review, as it is mostly code of the PR. The first two are for all projects, also for the repositories in a project's `DIR`; a repository of no project has no hooks.
- **Task prompt.** In `CLAUDE_TASK_PROMPT`, `{url}` stands for the issue and `{lang}` for the language. A slash command serves tasks, reviews and tasks in words; any other prompt replaces only the task's.
- **Modifiers.**
  - `PRETEST` runs before app, api, test, storybook, install and reinstall (not e2e) and before `WT_INSTALL` in a new worktree; a failure aborts the command (e.g. a malware scan).
  - `ENV` passes project-only variables.
  - `DIR` + `GIT_EMAIL` sets the git email for every repo under a directory.

[`config.example.sh`](config.example.sh) lists every variable. `tmux-session <dir> [windows-spec]` gives the same tmux layout for any directory.

## Local Extensions

Anything machine-, company- or project-specific belongs in a local extension dir, not in the repo. The default is `~/.config/dotfiles/local/`; `DOTFILES_LOCAL_DIRS` sets the list (include the default to keep it).

| In each dir | Effect |
| --- | --- |
| `*.sh` | Sourced by `.zshrc`: aliases, functions, tool inits (nvm, conda) |
| `bin/` | Added to PATH |
| `nvim/init.lua`, `nvim/plugins/*.lua` | Extra Neovim code and plugin specs |
| `install.sh` (executable) | Run at the end of `install.sh`, e.g. to link `CLAUDE.local.md` files from a private repo |

Settings can call local code. For example, `CLAUDE_ACCOUNT_<N>_PRE_CMD="proxy_start"` runs a local function before that Claude account starts. [`shell/templates/local.sh.tpl`](shell/templates/local.sh.tpl) has annotated examples.

### Private companion repo (optional)

To rebuild a whole laptop, keep your personal layer in a separate private repo that builds on this one. This repo never depends on it, and works the same without it.

```
dotfiles-private/              (your private repo)
  config.sh                    settings, symlinked to ~/.config/dotfiles/config.sh
  starship.local.toml          per-machine additions, symlinked into ~/.config/dotfiles/
  aerospace.local.toml         per-machine AeroSpace rules, symlinked into ~/.config/dotfiles/
  hyprmac.local.json           per-machine HyprMac settings, symlinked into ~/.config/dotfiles/
  tmux.local.conf              per-machine tmux bindings, symlinked into ~/.config/dotfiles/
  ghostty.local.conf           per-machine Ghostty font and settings, symlinked into ~/.config/dotfiles/
  secrets.op.env               password-manager references for .secrets, never the values
  local/                       a local extensions dir: *.sh, bin/, nvim/
  setup.sh                     one-time laptop setup: apps, macOS defaults, links above
  README.md                    the restore steps below, for your own machine
```

1. Clone both repos.
2. Run the private `setup.sh`: it links `config.sh` and the `*.local.*` files, and installs your apps.
3. Have `setup.sh` render `~/.config/dotfiles/.secrets` from your password manager (see [Secrets](#secrets)), or fill the file by hand. The private repo holds references only.
4. Run `./install.sh` here. `config.sh` sets `DOTFILES_LOCAL_DIRS` to the private `local/` dir.

Name the private script `setup.sh` rather than `install.sh`: an executable `install.sh` in a local extensions dir runs on every `install.sh` run here, which suits re-linking but not a one-time setup.

## Claude Code

The `claude` module generates one isolated `claude-<name>` command per account, and plain `claude` runs `CLAUDE_DEFAULT_ACCOUNT`:

```bash
# config.sh — a company proxy, a company login and a personal login
CLAUDE_ACCOUNT_1_NAME=proxy
CLAUDE_ACCOUNT_1_ENV="ANTHROPIC_BASE_URL=http://localhost:8080"
CLAUDE_ACCOUNT_1_SECRET_ENV="ANTHROPIC_AUTH_TOKEN=CLAUDE_PROXY_TOKEN"   # value from .secrets, read at launch
CLAUDE_ACCOUNT_1_PRE_CMD="proxy_start"                                 # local function, runs first
CLAUDE_ACCOUNT_1_LINK_HOME=true                                        # CONFIG_DIR → ~/.claude
CLAUDE_ACCOUNT_2_NAME=work
CLAUDE_ACCOUNT_3_NAME=personal
CLAUDE_DEFAULT_ACCOUNT=personal
```

Each account uses `~/.claude-<name>` unless `CONFIG_DIR` says otherwise; an account with only a `NAME` is a plain login (`/login` on first start). [`shell/templates/claude-account.sh.tpl`](shell/templates/claude-account.sh.tpl) shows the generated code.

`install.sh` also adds [`tools/claude-statusline.sh`](tools/claude-statusline.sh) to each account's `settings.json` (it never replaces a different status line):

```
[Sonnet 5.5 · personal] 📁 myapp | 🌿 feature/auth                ◑ 42% · 5h ○ 12% · 7d ◕ 78%
```

The status line shows the model, account, folder and branch on the left. On the right, pie glyphs show context-window usage and the 5-hour and weekly subscription limits; they turn yellow at 70% and red at 90%. The limits appear only for claude.ai Pro/Max logins.

`install.sh` also registers [`tools/claude-bell.sh`](tools/claude-bell.sh) as a `Stop`, a `StopFailure` and a `Notification` hook in each account's `settings.json`, next to any hooks of your own. The terminal bell then rings when Claude finishes a turn or waits for a permission or an answer. A turn that ends while background work will wake Claude up again stays silent; if Claude is still idle a minute later (a dev server never finishes), the bell rings then. In tmux the bell marks the window, and the status bar lists every session with a marked window in yellow before the clock as `session:window` (`myapp:2`), so from any session you see where an agent waits for you. Visiting that window clears the mark.

A background session has no terminal to ring in. One that `dev` started shows a system notification at the same moments instead, and when an error ends its turn (a limit of the account, for example), on macOS and on Linux (`notify-send`), with the project and the task and nothing of what Claude says. It stays silent while `dev open` or `claude attach` shows the conversation. `CLAUDE_BELL=false` removes the hooks, and with them the notifications.

## Updating

```bash
cd ~/.dotfiles && git pull && ./install.sh && exec zsh   # on Omarchy: exec bash
```

Configs are symlinked, so pulled changes apply at once. Re-running `install.sh` installs the packages of new modules and regenerates the Claude commands. In tmux, `prefix U` updates plugins.

**Neovim plugins** are pinned in [`editor/nvim/lazy-lock.json`](editor/nvim/lazy-lock.json):

| Task | How |
| --- | --- |
| Installed LazyVim version | `:lua print(LazyVim.config.version)` |
| Latest LazyVim release | [github.com/LazyVim/LazyVim/releases](https://github.com/LazyVim/LazyVim/releases) |
| When plugins were last updated | `git log -1 --format=%cs editor/nvim/lazy-lock.json` |
| Check for plugin updates | `:Lazy check` |
| Update, then pin the new versions | `:Lazy update`, then commit `lazy-lock.json` |
| Match the pinned versions (after `git pull`) | `:Lazy restore` |

## Fork and Customize

1. Fork the repo and clone your fork; change the clone URL and badges in this README.
2. Edit the tracked configs directly. They are symlinked, so changes are live and show up in `git diff`.
3. Keep anything personal out of the repo: settings in `config.sh`, tokens in `.secrets`, code in a local extension dir.
4. Add a tool as a module: link it with `link_if` in `lib/install/links.sh`, add its packages to `DEPS` in `lib/install/deps.sh`, check it in `check.sh`, and document it in `config.example.sh` and this README.
5. Before pushing, run the tests: `docker build -f test/Dockerfile -t dotfiles-test . && docker run --rm dotfiles-test` (Linux fresh install), `test/macos-dry-run.sh` (macOS, needs tmux) and `test/omarchy.sh` (the `omarchy` module, on Linux or macOS; the macOS dry run includes it). The checks of `tools/dev` end processes and run only in a container: `docker build -f test/dev.Dockerfile -t dotfiles-dev-test . && docker run --rm --init dotfiles-dev-test`. The rules of `dev status` have quick ones that run anywhere: `test/dev-status.sh`.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| Custom commands are missing | Check that `zsh` is in `DOTFILES_MODULES`, run `./check.sh`, then `exec zsh`. On Omarchy the module is `omarchy`: if `./check.sh` reports `~/.bashrc` as `LOST`, run `./install.sh`, then `exec bash` |
| Icons show as boxes | Use a Nerd Font in your terminal (the `ghostty` module installs Monaspice) |
| tmux plugins or theme missing | Press `prefix I` to install them |
| Neovim errors on Linux | LazyVim needs Neovim 0.11+; Ubuntu's apt package is older. Install Neovim from its releases or Homebrew |
| A `*.local.toml` change has no effect | Re-run `install.sh`; those configs are generated, not linked |
| A `hyprmac.jq` or `hyprmac.local.json` change has no effect | Re-run `install.sh`; `./check.sh` reports a stale HyprMac config |
| A change in HyprMac's Settings is gone | The config is read-only by design; see [Window Managers](#window-managers) |
| Windows jump around or tile twice | AeroSpace and HyprMac are both running; quit one, or run `wm aerospace` / `wm hyprmac` in [comparison mode](#comparing-the-two-optional) |
| UA-RU layout missing from Input Sources | Log out and in, then add it under System Settings → Keyboard → Input Sources |
| Claude status line not shown | Install `jq`, re-run `install.sh`, and restart Claude Code |
| A package is "not in apt" | Install it manually; `install.sh` names each one |
| Mermaid blocks show as code | Run `./check.sh`; mermaid-cli needs its headless Chrome (`install.sh` offers it). On Linux install mermaid-cli with `npm install -g @mermaid-js/mermaid-cli` |
| A `mermaid.json` change has no effect | Diagrams are cached by source; delete `~/.cache/nvim/snacks/image/*chart*` and reopen the file |

## Uninstall

```bash
./uninstall.sh --dry-run   # show what would be removed
./uninstall.sh             # remove after one confirmation (--yes: no prompts)
```

This removes every symlink into the repo, the generated files (`~/.gitconfig`, `~/.aliases.d`, the merged Starship and AeroSpace configs, HyprMac's config link, `~/.local/state/dotfiles`) and the Claude status line and bell hook entries it added, and asks before removing the UA-RU keyboard layout. On Omarchy it also removes what it added to [Omarchy's configs](#omarchy). It offers to restore the `.bak` backups `install.sh` made. Installed packages, Oh My Zsh, TPM, Claude account dirs, `~/.gitconfig.local` and `~/.config/dotfiles` are kept.

## Backups

Before changing anything, `install.sh` snapshots the untracked files into `~/.config/dotfiles/backups/<timestamp>/` (owner-only, newest 5 kept):

- `config.sh`, `.secrets`, `local/` and the per-machine files (`starship.local.toml`, `aerospace.local.toml`, `hyprmac.local.json`, `tmux.local.conf`, `ghostty.local.conf`).
- With the `claude` module: each account's `settings.json`, plus the Claude Desktop configs on macOS.
- On Omarchy, in `omarchy/`: its configs that get a line, `lazyvim.json` and the keyboard layout choice.

To restore, copy the files back and re-run `install.sh`.

## Repository Layout

```
install.sh, check.sh, uninstall.sh   install, verify, remove
config.example.sh, .secrets.example  templates for ~/.config/dotfiles/config.sh and .secrets
lib/dotfiles.sh                      config loading and module helpers (shared)
lib/dev/                             the parts of tools/dev (status, tasks, reviews, worktrees)
lib/omarchy.sh                       include lines, LazyVim extras, git settings and layout choice
                                     on Omarchy
lib/install/*.sh                     install phases: config, backup, deps, omarchy-withdraw,
                                     links, omarchy, gitconfig, generated, claude, keyboard, hooks
shell/                               .zshrc, aliases/ (incl. dotfiles command), templates/
editor/nvim/                         Neovim (LazyVim) config
tmux/                                .tmux.conf + optional includes (Cyrillic, F12 toggle)
terminal/ghostty/                    Ghostty config + optional Cyrillic include
prompt/                              Starship config
git/                                 gitconfig template, global ignore
tools/                               dev, AeroSpace, HyprMac, wm (switches between them), sesh, vpn,
                                     Claude status line and bell hook
omarchy/                             what is loaded into Omarchy's bash, tmux, Neovim and Hyprland,
                                     UA-RU layout for XKB
keyboards/                           UA-RU macOS keyboard layout
test/                                Docker fresh-install test, macOS dry run, Omarchy checks
.github/workflows/ci.yml             CI: ShellCheck, all tests
docs/screenshots/                    images used in this README
```

Design decisions: static configs are symlinked so edits are live; anything personal is generated from untracked settings and references secrets by name; every tool is an opt-in module; one Catppuccin Mocha theme across Ghostty, Neovim and tmux.

## License

[MIT](LICENSE)
