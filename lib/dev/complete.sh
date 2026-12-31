# shellcheck shell=bash
# Sourced by tools/dev — what the Tab key offers (shell/aliases/dev.sh asks)

# dev_complete_branches — those with a worktree, without the main checkout
dev_complete_branches() {
  git -C "$DEV_MAIN" worktree list --porcelain | awk 'main && sub(/^branch refs\/heads\//, ""); $0 == "" { main = 1 }'
}

# ----
# dev complete <words after dev> — the candidates for the last word, one a line.
# Hidden, as only the shells call it. It asks no network, and an error offers nothing.
# -C counts as in tools/dev; the folders for it are offered by the shell itself
dev_cmd_complete() {
  local command="" last="" before="" word i=0 n=0 name
  for word in "$@"; do
    i=$((i + 1))
    if [ "$last" = -C ]; then
      [ "$i" = $# ] || cd -- "$word" 2> /dev/null || return 0
    elif [ "$i" -lt $# ] && [ "$word" != -C ] && [ "$word" != --json ]; then
      # The words of the command: worktree has two
      case "$n:$command" in
        0:) command="$word" n=1 ;;
        1:worktree | 1:wt) command="worktree $word" n=2 ;;
      esac
    fi
    before="$last" last="$word"
  done
  {
    [ "$before" != -C ] || return 0
    case "$last" in
      -*)
        case "$command" in
          task) echo --lang --agent --any-author --new ;;
          review) echo --lang --agent --any-author ;;
          'worktree new') echo --from ;;
          'worktree ls') echo --all ;;
          'worktree rm') echo --finished --force --dry-run --yes ;;
          run | stop) echo --force ;;
          '' | worktree | wt) ;;
          *) return ;;
        esac | tr ' ' '\n'
        printf '%s\n' -C --json --help
        return
        ;;
    esac
    case "$before" in
      --agent)
        echo claude
        i=1
        while name="CLAUDE_ACCOUNT_${i}_NAME" && [ -n "${!name:-}" ]; do
          echo "claude-${!name}"
          i=$((i + 1))
        done
        return
        ;;
      --lang | --new) return ;;
    esac
    case "$command" in
      '') printf '%s\n' task review worktree wt run stop help && return ;;
      worktree | wt) printf '%s\n' new ls rm ;;
      help) if [ "$before" = help ]; then printf '%s\n' task review worktree run stop; else printf '%s\n' new ls rm; fi ;;
      'worktree rm' | run | 'worktree new') dev_repo ;;
      *) return ;;
    esac
    case "$command:$before" in
      'worktree rm':*) dev_complete_branches ;;
      run:*)
        for name in $DEV_RUN_NAMES; do ! dev_run_set "$name" || echo "$name"; done
        ;;
      'worktree new':--from) git -C "$DEV_MAIN" for-each-ref --format='%(refname:short)' refs/heads refs/remotes ;;
    esac
  } 2> /dev/null | awk -v word="$last" 'index($0, word) == 1 && !seen[$0]++' || :
}
