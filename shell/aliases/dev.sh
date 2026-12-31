# shellcheck shell=bash
# ===========================================
# Completion of `dev` (tools/dev) with the Tab key
# ===========================================
# Sourced by zsh, after Oh My Zsh has set up its completion, and on Omarchy by
# bash, so it is written for both. What is offered comes from `dev complete`.

_dev_complete_zsh() {
  local line
  # shellcheck disable=SC2154  # words and CURRENT are zsh's
  case "${words[CURRENT - 1]}:${words[CURRENT]}" in
    -C:* | *:/* | *:.* | *:'~'*) _files -/ ;;
    *)
      "$DOTFILES_DIR/tools/dev" complete "${words[@]:1:$((CURRENT - 1))}" 2> /dev/null |
        while IFS= read -r line; do compadd -- "$line"; done
      ;;
  esac
}

_dev_complete_bash() {
  local line
  COMPREPLY=()
  while IFS= read -r line; do COMPREPLY+=("$line"); done < <(
    # Each pattern has its first bracket too: without it bash 3.2 ends the <( ) there
    case "${COMP_WORDS[COMP_CWORD - 1]}:${COMP_WORDS[COMP_CWORD]}" in
      (-C:* | *:/* | *:.* | *:'~'*) compgen -d -- "${COMP_WORDS[COMP_CWORD]}" ;;
      (*) "$DOTFILES_DIR/tools/dev" complete "${COMP_WORDS[@]:1:$COMP_CWORD}" 2> /dev/null ;;
    esac
  )
}

if [ -n "${ZSH_VERSION:-}" ]; then
  # Without Oh My Zsh there may be no completion to add to
  ! command -v compdef > /dev/null 2>&1 || compdef _dev_complete_zsh dev
elif [ -n "${BASH_VERSION:-}" ]; then
  complete -F _dev_complete_bash dev
fi
