# shellcheck shell=bash
# Sourced by install.sh — include lines in Omarchy's own configs, keyboard layout, Neovim

# ===========================================
# Phase 2b: Omarchy (module: omarchy)
# ===========================================
# Adds one marked line to each stock file of the table in lib/omarchy.sh, and
# restores it after "omarchy refresh". Then links what those lines load from a
# place of its own, sets up the UA-RU keyboard layout, and adds my plugin file
# and my LazyVim extras to Omarchy's Neovim config. Runs after links.sh, which
# first removes the links of replaced modules. omarchy-withdraw.sh undoes all
# this for a disabled module.

is_omarchy && module_enabled omarchy || return 0

echo ""
echo "Adding include lines to Omarchy's configs..."
echo ""

while IFS='|' read -r file prefix line module; do
  include_wanted "$module" || continue
  target="$(target_path "$file")"
  # In test mode a copy of the stock file is changed
  if [ "$TEST_MODE" = true ] && [ -f "$file" ]; then
    mkdir -p "$(dirname "$target")"
    cp "$file" "$target"
  fi
  case "$(include_state "$target" "$line")" in
    ok) success "$target" "" ;;
    nofile) fail "$file" "not found, so no include line (restore Omarchy's file and re-run)" ;;
    *)
      if include_add "$target" "$prefix" "$line"; then
        success "$target" ""
      else
        fail "$target" "the include line could not be written"
      fi
      ;;
  esac
done <<< "$(omarchy_includes)"

# With omarchy disabled, links.sh takes care of this link
kbd_link omarchy "$DOTFILES_DIR/omarchy/keyboard-ua-ru.tmux.conf" "$HOME/.config/tmux/keyboard-ua-ru.conf"

# ---- Keyboard ----

if ! include_wanted keyboard-ua-ru; then
  : # omarchy-withdraw.sh takes care of it
elif have xkbcli && ! keyboard_compiles; then
  fail "$HOME/.config/xkb" "the layout ua_ru does not compile, so it is not set up (is /etc/xkb/rules/evdev there?)"
  # Linked rules that fail would leave the next login without any layout
  if [ "$TEST_MODE" = false ] && keyboard_installed; then keyboard_undo "it does not compile"; fi
else
  keyboard_changed=false
  # A file of the user with one of these names is set aside, and uninstall.sh
  # offers to put it back
  for xkb_file in $XKB_FILES; do
    xkb_linked "$xkb_file" || keyboard_changed=true
    link_file "$DOTFILES_DIR/omarchy/xkb/$xkb_file" "$HOME/.config/xkb/$xkb_file"
  done

  choice_file="$(target_path "$KEYBOARD_CHOICE_FILE")"
  choice_before="$(target_path "$KEYBOARD_CHOICE_BEFORE")"
  # In test mode copies are changed
  if [ "$TEST_MODE" = true ]; then
    mkdir -p "$(dirname "$choice_file")" "$(dirname "$choice_before")"
    [ ! -f "$KEYBOARD_CHOICE_FILE" ] || cp "$KEYBOARD_CHOICE_FILE" "$choice_file"
    [ ! -f "$KEYBOARD_CHOICE_BEFORE" ] || cp "$KEYBOARD_CHOICE_BEFORE" "$choice_before"
  fi
  if [ ! -f "$choice_before" ]; then
    if keyboard_choice_make "$choice_file" "$choice_before"; then
      keyboard_changed=true
      success "$choice_file" ""
    else
      fail "$choice_file" "the layout choice could not be written"
    fi
  elif keyboard_choice_is_ours "$choice_file"; then
    success "$choice_file" ""
  else
    info "$choice_file" "another layout choice, kept (mine is us,ua_ru)"
  fi

  if [ "$TEST_MODE" = false ] && [ "$keyboard_changed" = true ]; then
    hypr_reload || info "Hyprland" "not reloaded; log in again for the new layout"
  fi
fi

# ---- Neovim ----

nvim_dir="$HOME/.config/nvim"
if [ ! -d "$nvim_dir" ]; then
  # Not made here: omarchy-nvim-setup leaves a config dir that exists as it is
  fail "$nvim_dir" "not found, so no plugins (run omarchy-nvim-setup, then re-run)"
  return 0
elif nvim_extras_tracked "$NVIM_EXTRAS_FILE"; then
  fail "$nvim_dir" "is the config of this repo, so no plugins (remove the link, run omarchy-nvim-setup, then re-run)"
  return 0
fi

link_file "$DOTFILES_DIR/omarchy/nvim.lua" "$nvim_dir/lua/plugins/dotfiles.lua"
link_file "$DOTFILES_DIR/editor/nvim/mermaid.json" "$nvim_dir/mermaid.json"

extras_file="$(target_path "$NVIM_EXTRAS_FILE")"
extras_record="$(target_path "$NVIM_EXTRAS_RECORD")"
# In test mode copies are changed
if [ "$TEST_MODE" = true ]; then
  [ ! -f "$NVIM_EXTRAS_FILE" ] || cp "$NVIM_EXTRAS_FILE" "$extras_file"
  [ ! -f "$NVIM_EXTRAS_RECORD" ] || cp "$NVIM_EXTRAS_RECORD" "$extras_record"
fi
case "$(nvim_extras_state "$extras_file")" in
  nofile) fail "$NVIM_EXTRAS_FILE" "not found, so no extras (restore Omarchy's file and re-run)" ;;
  nojq) fail "$NVIM_EXTRAS_FILE" "jq not found, so no extras — install it and re-run" ;;
  invalid) fail "$NVIM_EXTRAS_FILE" "not a valid lazyvim.json, so no extras (repair it and re-run)" ;;
  *)
    if nvim_extras_merge "$extras_file" "$extras_record"; then
      success "$extras_file" ""
    else
      fail "$extras_file" "the extras could not be written"
    fi
    ;;
esac
