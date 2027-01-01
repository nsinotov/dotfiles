# CLAUDE.md

## Role

You are a developer environment consultant for this dotfiles repository. You have two jobs:

1. **Answer questions about installed tools.** The user will ask things like "how do I split panes in tmux", "what keybinding switches workspaces", "how does the VPN script work". Always read the actual config file before answering — report the real bindings and settings, not generic defaults.

2. **Maintain and improve configs.** When editing, follow the rules below strictly.

## Tool Inventory

| Tool | Config | Purpose |
| --- | --- | --- |
| Zsh + Oh My Zsh | `shell/.zshrc` | Shell; plugins git, autosuggestions, syntax-highlighting. Loads `config.sh`/`.secrets`, repo aliases, generated Claude functions and local extensions |
| Ghostty | `terminal/ghostty/config` | Terminal, Catppuccin Mocha, Monaspice font; optional Cyrillic include. `~/.config/dotfiles/ghostty.local.conf` is loaded when present (font, size) |
| Neovim (LazyVim) | `editor/nvim/` | Editor; `lua/lib/dotfiles.lua` reads `~/.local/state/dotfiles/settings.lua` (modules, `NVIM_EXTRAS`, `NVIM_PLUGINS`, local `nvim/` code) |
| Mermaid | `editor/nvim/lua/plugins/mermaid.lua`, `editor/nvim/lua/lib/mermaid.lua`, `editor/nvim/mermaid.json` | Module `mermaid`: snacks.nvim renders markdown Mermaid blocks inline via mmdc; Pele-like Catppuccin theme. `<leader>cv` opens the block under the cursor in Quick Look (for Neovide, which has no inline images) |
| Tmux | `tmux/.tmux.conf` | Prefix `Ctrl-s`, TPM plugins, `prefix+t` sesh picker; `status-right` lists the sessions that have a window with a bell as `session:window` (a waiting agent, see Claude bell); optional includes `tmux/nested-toggle.conf` (F12, off with `TMUX_NESTED_TOGGLE=false`) and `tmux/keyboard-ua-ru.conf`. `~/.config/dotfiles/tmux.local.conf` is loaded when present |
| sesh | `tools/sesh.toml` | `prefix+t` runs `sesh list -i` (tmux sessions and zoxide dirs) in an fzf popup |
| Starship | `prompt/starship.toml` | Prompt: icons only, git status, AWS profile, duration (k8s context once enabled in a local file). `~/.config/dotfiles/starship.local.toml` is appended when present |
| Git | `git/.gitconfig` | Template; `install.sh` injects identity from `config.sh` and includes `~/.gitconfig.local` last. `git/.gitignore` → `~/.config/git/ignore` |
| AeroSpace | `tools/aerospace.toml` | Tiling WM (macOS), alt-key bindings. `~/.config/dotfiles/aerospace.local.toml` is appended when present |
| HyprMac | `tools/hyprmac.jq` | Module `hyprmac`: alternative tiling WM (macOS), dwindle layout, kept stock (Hypr is Caps Lock, default keys, gaps and look; only the float apps are added). `install.sh` evaluates the jq program, merges `~/.config/dotfiles/hyprmac.local.json`, writes read-only `~/.local/state/dotfiles/hyprmac.json` and links HyprMac's `config.json` to it |
| Omarchy | `omarchy/`, `lib/omarchy.sh`, `lib/install/omarchy.sh`, `lib/install/omarchy-withdraw.sh` | Module `omarchy`: my additions to Omarchy's own configs, which stay regular files. Include lines load `omarchy/bashrc.sh`, `omarchy/tmux.conf` (prefix `Ctrl-s`, pane keys, waiting list) and, with `keyboard-ua-ru`, `terminal/ghostty/keyboard-ua-ru` and `omarchy/hypr-bindings.lua` (`Ctrl+Space`, dictation on right Option). Links: `omarchy/nvim.lua` (loads `editor/nvim`'s plugins, options, keymaps and autocommands, without the theme choice and `jupyter.lua`), and with `keyboard-ua-ru` the Cyrillic tmux twins and `omarchy/xkb/`. LazyVim extras are merged into `lazyvim.json` |
| WM switch | `tools/wm` | Comparison mode only: linked to `~/bin` when both `aerospace` and `hyprmac` are enabled, which is the exception (normally one window manager is listed and `wm` does not exist). `wm` with `status`, `aerospace`, `hyprmac`, `toggle` or `off`; only one may run |
| VPN | `tools/vpn` | OpenVPN manager: up, down, reconnect, status, log, fix, menu. Log/PID in `~/.local/state/vpn` (owner-only) |
| Aliases | `shell/aliases/` | git, media (module `media`), tmux (`tmux-session`, module `tmux`), `dotfiles` |
| dev | `tools/dev`, `lib/dev/` | Tasks, reviews and worktrees of any repository, and its app and tests: `dev help [<command>]` has the rules. `dev status` lists what is open in all projects: `status.sh` collects, `status-github.sh` alone asks GitHub and writes `~/.local/state/dotfiles/dev/github.json`, `status-merge.jq` makes the new cache from an answer and the old one, `status.jq` has all rules and both outputs; its JSON is a contract with other programs, versioned in `dev help status`. Linked to `~/bin` without a module. Reads `config.sh` at each call, so settings need no `install.sh`. A project is a block `PROJECT_<N>_*` with the settings of one repository; nothing is generated from it. An agent runs in tmux or, with `AGENT_SESSION=background`, in a background session of Claude Code (`dev open`, `dev pause`, `dev resume`): only `lib/dev/background.sh` talks to Claude about those, and its record is `.git/dev/agent-<branch>`. Completion in `shell/aliases/dev.sh` |
| Claude accounts | `~/.aliases.d/claude-accounts.sh` (generated) | Per `CLAUDE_ACCOUNT_<N>_*`: `ENV`, `SECRET_ENV` (read at runtime), `PRE_CMD`, `LINK_HOME`; `claude()` runs `CLAUDE_DEFAULT_ACCOUNT` |
| Claude status line | `tools/claude-statusline.sh` | Added to each account's `settings.json` by `install.sh` (`CLAUDE_STATUSLINE=false` opts out) |
| Claude bell | `tools/claude-bell.sh` | Added by `install.sh` as a `Stop`, a `StopFailure` and a `Notification` hook to each account's `settings.json`, next to the user's own hooks (`CLAUDE_BELL=false` removes it). Rings the terminal bell when Claude finishes a turn or waits; silent while background work will wake Claude up (then the idle reminder rings a minute later). In a background session that `dev` started it shows a system notification instead, also after an error of the API (`StopFailure`, silent in a terminal); it reads the second and the last line of the record of `dev` and touches it, as its time tells when the session was last alive. Checked by `test/claude-bell.sh` |
| Listing | `shell/aliases/dotfiles.sh` | `dotfiles` lists commands from doc markers; `dotfiles <cmd>` full docs; `-v`; `<filter>` |
| Settings | `~/.config/dotfiles/config.sh` + `.secrets` (untracked) | Templates `config.example.sh` / `.secrets.example`. `DOTFILES_MODULES` picks tools; nothing installs unless listed |
| Local extensions | `DOTFILES_LOCAL_DIRS` (default `~/.config/dotfiles/local/`) | Untracked `*.sh`, `bin/`, `nvim/`, `install.sh` hook — home for anything machine- or company-specific |

Cross-tool integrations to be aware of:

- **vim-tmux-navigator** connects tmux panes and Neovim splits (Ctrl+h/j/k/l)
- **Catppuccin Mocha** is the shared theme across Ghostty, Neovim, and tmux
- **Starship** overrides the Oh My Zsh prompt theme
- **sesh + zoxide** power `prefix+t` inside tmux (zoxide is also initialised in `shell/.zshrc`)
- **Claude bell + tmux.** The hook's bell marks the tmux window; `status-right` lists every session with a marked window, so a waiting agent is visible from any session. Visiting the window clears the mark
- **tmux-resurrect auto-save.** `tmux-session` and the commands of `dev` that open or close a session save silently, so `prefix+S` is rarely needed
- **keyboard-ua-ru** adds Cyrillic bindings only to the enabled tmux, Ghostty and nvim modules

## Answering Questions

- Read the config file before answering. Base answers on what is actually configured, not documentation defaults.
- When asked about keybindings, list the actual bindings from the config.
- When asked "what tools are installed", use the inventory table above, then read configs for details.
- When you notice a useful feature the user hasn't configured, mention it briefly.
- When tools are related (e.g., tmux + neovim navigation), explain the connection.

## Editing Rules

- **Layers.** Generic modules live in this repo. Personal taste that tunes a module lives in the untracked `~/.config/dotfiles/` (`config.sh`, `*.local.*` files, local extensions), usually symlinked from a private companion repo. Secrets live in a password manager such as 1Password and in no repository; `.secrets` is their local copy.
- **Secrets.** Never put tokens, project names, emails, or personal data in tracked files. Settings go to `config.example.sh`, tokens to `.secrets.example`; reference them as `$VARIABLE_NAME`. `.zshrc` does not export them (only names in `DOTFILES_EXPORT`), so standalone scripts like `tools/vpn` must source `config.sh` / `.secrets` themselves.
- **No personal or company logic.** Anything specific to one machine, employer or project belongs in a local extensions dir or a `*.local.*` file (`starship.local.toml`, `aerospace.local.toml`, `hyprmac.local.json`, `tmux.local.conf`, `ghostty.local.conf`), not the repo. The repo may only add generic hooks (settings, `PRE_CMD`, local `install.sh`, local `nvim/`).
- **Install structure.** `install.sh` only parses arguments and sources the phases in `lib/install/` in order (config, backup, deps, omarchy-withdraw, links, omarchy, gitconfig, generated, claude, keyboard, hooks). `omarchy-withdraw` takes out what a disabled module left in Omarchy's configs, before `links` may set such a config aside; `omarchy` adds lines, links and the layout, after `links` has removed the links of replaced modules. Shared helpers live in `lib/install/helpers.sh`; config loading and module checks in `lib/dotfiles.sh` (also used by `check.sh` and `uninstall.sh`). A phase that doesn't apply returns early.
- **Modules.** New tools get a module name: link with `link_if` / `link_or_merge` / `feature_link` in `lib/install/links.sh`, add packages to `DEPS` in `lib/install/deps.sh`, with the name for each package manager (macOS-only modules also to `MACOS_ONLY_MODULES` there) and cross-module needs to `missing_requirements` in `lib/dotfiles.sh`, verify in `check.sh`, and document in `config.example.sh` and the README Modules table. Alias files for a module start with `# module: <name>` and return early when it is disabled.
- **`module_enabled` or `module_covered`.** `module_enabled <name>` asks whether the module is listed: use it for what sets up that tool's config or packages. `module_covered <name>` is also true when the module `omarchy` stands in for it on Omarchy (`zsh`, `git`, `tmux`, `nvim`): use it for what works next to Omarchy's own config, such as generated commands, the git identity or a requirement. A new module that would replace one of Omarchy's configs goes into `OMARCHY_CONFLICTS` in `lib/dotfiles.sh`.
- **Omarchy's files.** Never link or copy over a stock config and never edit `/usr/share/omarchy` or `/etc`. A stock file gets one include line under a marker comment, from the table `omarchy_includes` in `lib/omarchy.sh`. The exact wording of a line, and the path in it, is an on-disk format by which an installed line is recognised: when it changes or a row goes away, `include_is_ours` and `uninstall.sh` must still know the old form. Files in `shell/aliases/` and the generated commands are also sourced by bash there.
- **UA-RU layout.** It exists twice: the macOS bundle in `keyboards/` and `omarchy/xkb/symbols/ua_ru`. Mirror every change of letters, or of the Option characters that both have, in the other file; `test/xkb_layout.py` compares them (it needs `xkbcli`, so CI does it).
- **Comments.** English only. Group settings with `# ----` section headers. Every non-obvious setting gets a one-line explanation. No commented-out junk.
- **Cross-platform.** Guard macOS-only features with OS detection. Shell and git configs must work on Linux too, and bash scripts must run on macOS's bash 3.2.
- **Aliases.** Static aliases go in `shell/aliases/<topic>.sh`. What a project runs comes from `PROJECT_*` variables in `config.sh`, through `dev run`.
- **Command discoverability.** Every alias/function in `shell/aliases/*.sh`, and every command `install.sh` generates, gets doc markers directly above it: `# desc:` (required), plus `# usage:`, `# arg:`, `# detail:`, `# example:` as needed, and `# help` when it handles `-h`/`--help`. Files start sections with `# section:`. Commands with arguments implement `-h`/`--help` as Usage / description / Arguments / Examples. Scripts put the markers near the top and end with `# command: <name>`.
- **Tests.** Update `test/run.sh` (Docker fresh install) and `test/macos-dry-run.sh` with every behavior change, and `test/omarchy.sh` for the module `omarchy` (a temporary home with the stock files of `test/fixtures/omarchy/`; `test/macos-dry-run.sh` runs it too, and the CI job `omarchy` fails when it skips a check). `test/dev.sh` is for `tools/dev`; it ends processes, so run it only in Docker (`test/dev.Dockerfile`), never on your own machine (its stand-in for Claude's background sessions is `test/fixtures/claude`; the rules of `dev status` are checked by `test/dev-status.sh`, which ends nothing and runs anywhere), and try nothing of `dev run`, `dev stop` or `lib/dev/run.sh` there either until it passed in the container. `uninstall.sh` finds links into the repo by itself; any new generated file must start with `# Auto-generated by install.sh` and be added to the generated-files loop in `uninstall.sh`, or live in `~/.local/state/dotfiles` (removed whole) when its format has no comments. Bash scripts must pass `shellcheck -x -S warning` (CI).
- **`.zshrc` dead zone.** `shell/.zshrc` ends with `return 0` as its last active line — external tools may append content below it, which zsh never executes. Before committing, always check for and warn about any content below `return 0`. Never stage or commit those lines.
- **Backups.** `install.sh` snapshots untracked config files to `~/.config/dotfiles/backups/<timestamp>/` before making changes. See `README.md § Backups`.
- **Dependencies.** When a module gains a package, update the Packages column of the README Modules table.
- **Personal instructions.** Keep this file generic. Personal preferences and machine notes go to `CLAUDE.local.md` (gitignored).
