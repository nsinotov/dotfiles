# shellcheck shell=bash
# Sourced by install.sh — include lines in Omarchy's own configs

# ===========================================
# Phase 2b: Omarchy (module: omarchy)
# ===========================================
# Adds one marked line to each stock file of the table in lib/omarchy.sh, and
# restores it after "omarchy refresh". A disabled module loses its line. Then
# links what those lines load from a place of its own.

is_omarchy || return 0

if module_enabled omarchy; then
  echo ""
  echo "Adding include lines to Omarchy's configs..."
  echo ""
fi

while IFS='|' read -r file prefix line module; do
  if include_wanted "$module"; then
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
  elif [ "$TEST_MODE" = false ] && include_present "$file"; then
    if include_remove "$file"; then
      module_enabled omarchy || module=omarchy
      info "$file" "include line removed (module $module disabled)"
    else
      fail "$file" "the include line could not be removed"
    fi
  fi
done <<< "$(omarchy_includes)"

# Without omarchy, links.sh takes care of this link
if module_enabled omarchy; then
  kbd_link omarchy "$DOTFILES_DIR/omarchy/keyboard-ua-ru.tmux.conf" "$HOME/.config/tmux/keyboard-ua-ru.conf"
fi
