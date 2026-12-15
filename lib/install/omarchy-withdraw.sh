# shellcheck shell=bash
# Sourced by install.sh — take my additions out of Omarchy's configs

# ===========================================
# Phase 1b: Omarchy, what is no longer wanted
# ===========================================
# Undoes lib/install/omarchy.sh for a module that was turned off. Runs before
# links.sh, which may move a config of Omarchy's aside and link one of this repo
# in its place: the moved one is then clean, and the repo's is not touched.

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

module_enabled omarchy && return 0

# link_if removes the link of a disabled module
link_if omarchy "$DOTFILES_DIR/omarchy/nvim.lua" "$HOME/.config/nvim/lua/plugins/dotfiles.lua"
link_if omarchy "$DOTFILES_DIR/editor/nvim/mermaid.json" "$HOME/.config/nvim/mermaid.json"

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
