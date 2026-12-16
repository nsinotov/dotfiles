# shellcheck shell=bash
# Sourced by install.sh — take my additions out of Omarchy's configs

# ===========================================
# Phase 1b: Omarchy, what is no longer wanted
# ===========================================
# Undoes lib/install/omarchy.sh for a module that was turned off. Runs before
# links.sh, which may move a config of Omarchy's aside and link one of this repo
# in its place: the moved one is then clean, and the repo's is not touched.

# keyboard_undo <reason> — take the keyboard layout out again: the choice, then
# the links. Also for lib/install/omarchy.sh, when the layout does not compile.
keyboard_undo() {
  local file link changed=false
  if keyboard_choice_is_ours "$KEYBOARD_CHOICE_FILE"; then changed=true; fi
  if include_wanted keyboard-ua-ru && [ "$changed" = false ]; then
    : # the saved file stays: by it a later run knows that this choice is the user's
  elif ! keyboard_choice_restore; then
    fail "$KEYBOARD_CHOICE_FILE" "the earlier layout choice could not be restored, the next run tries again"
    # A layout that works stays with its choice; one that does not must go
    include_wanted keyboard-ua-ru || return 0
  fi
  for file in $XKB_FILES_REMOVAL; do
    link="$HOME/.config/xkb/$file"
    xkb_ours "$file" || continue
    if ! rm "$link"; then
      fail "$link" "could not be removed, the next run tries again"
      return 0
    fi
    changed=true
    info "$link" "unlinked ($1)"
  done
  if keyboard_choice_is_ours "$KEYBOARD_CHOICE_FILE"; then
    : # not restored, see above
  elif keyboard_choice_has_ua_ru "$KEYBOARD_CHOICE_FILE"; then
    fail "$KEYBOARD_CHOICE_FILE" "your own choice, kept, but ua_ru is gone: choose again (omarchy setup keyboard)"
  elif [ "$changed" = true ]; then
    info "$KEYBOARD_CHOICE_FILE" "without ua_ru ($1)"
  fi
  if [ "$changed" = true ]; then hypr_reload || info "Hyprland" "not reloaded; log in again"; fi
}

is_omarchy && [ "$TEST_MODE" = false ] || return 0

while IFS='|' read -r file _ _ module; do
  if include_wanted "$module" || ! include_present "$file"; then continue; fi
  if include_remove "$file"; then
    module_enabled omarchy || module=omarchy
    info "$file" "include line removed (module $module disabled)"
  else
    fail "$file" "the include line could not be removed"
  fi
done <<< "$(omarchy_includes)"

if ! include_wanted keyboard-ua-ru && keyboard_installed; then
  module=keyboard-ua-ru
  module_enabled omarchy || module=omarchy
  keyboard_undo "module $module disabled"
fi

module_enabled omarchy && return 0

# link_if removes the link of a disabled module
link_if omarchy "$DOTFILES_DIR/omarchy/nvim.lua" "$HOME/.config/nvim/lua/plugins/dotfiles.lua"
link_if omarchy "$DOTFILES_DIR/editor/nvim/mermaid.json" "$HOME/.config/nvim/mermaid.json"
# The same links from before this repo was moved
for link in "$HOME/.config/nvim/lua/plugins/dotfiles.lua" "$HOME/.config/nvim/mermaid.json" \
  "$HOME/.config/tmux/keyboard-ua-ru.conf"; do
  moved_link "$link" || continue
  rm "$link"
  info "$link" "unlinked (module omarchy disabled)"
done

if [ ! -f "$NVIM_EXTRAS_RECORD" ]; then
  :
elif nvim_extras_tracked "$NVIM_EXTRAS_FILE"; then
  # An earlier removal failed, and links.sh set that config aside. uninstall.sh
  # can restore it, and needs the record then
  info "$NVIM_EXTRAS_RECORD" "kept: my extras are still in Omarchy's config (~/.config/nvim.bak.*)"
elif nvim_extras_remove; then
  info "$NVIM_EXTRAS_FILE" "my extras removed (module omarchy disabled)"
else
  fail "$NVIM_EXTRAS_FILE" "my extras could not be removed (no jq, or not a valid file)"
fi
