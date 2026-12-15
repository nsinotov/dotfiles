# Omarchy fixtures

Stock user files of Omarchy 4.6.1, copied byte for byte. `test/omarchy.sh` copies
them into a temporary home. Don't edit them: to follow a new Omarchy release,
copy the files again and change the versions here.

| File | Source |
| --- | --- |
| `.bashrc` | package `omarchy-settings` 4.6.1-1, installed as `/etc/skel/.bashrc` |
| `.config/tmux/tmux.conf`, `.config/ghostty/config`, `.config/hypr/bindings.lua`, `.config/git/config` | package `omarchy-settings` 4.6.1-1, `/etc/skel/.config/` |
| `.config/nvim/lazyvim.json`, `.config/nvim/lua/config/{options,keymaps,autocmds}.lua` | package `omarchy-nvim` 2026.9.21-8, `/etc/skel/.config/nvim/` |
| `etc-xkb/` | package `omarchy-settings` 4.6.1-1, `/etc/xkb/`; not a user file, the test points libxkbcommon to it |

Omarchy (<https://github.com/omacom/omarchy>) is released under the MIT License,
which both packages declare.
