# shellcheck shell=bash
# Sourced by tools/dev — what the Tab key offers (shell/aliases/dev.sh asks)

# dev_complete_repos — the names -R takes: the projects and the known repositories
dev_complete_repos() {
  local i
  for i in $(dev_blocks); do
    [ -z "$(dev_block "$i" WT_REPO)" ] || dev_block "$i" NAME
  done
  dev_known | sed 's|.*/||'
}

# dev_complete_branches — those with a worktree, without the main checkout
dev_complete_branches() {
  git -C "$DEV_MAIN" worktree list --porcelain | awk 'main && sub(/^branch refs\/heads\//, ""); $0 == "" { main = 1 }'
}

# ----
# dev complete <words after dev> — the candidates for the last word, one a line.
# Hidden, as only the shells call it. It asks no network, and an error offers nothing
dev_cmd_complete() {
  local command="${1:-}" last="" before="" repo="" word i=0 name
  for word in "$@"; do
    i=$((i + 1))
    case "$last" in -R | --repo) [ "$i" = $# ] || repo="$word" ;; esac
    before="$last" last="$word"
  done
  {
    if [ $# -le 1 ]; then
      printf '%s\n' task review new ls rm run stop help
      return
    fi
    case "$before" in
      -R | --repo) dev_complete_repos && return ;;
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
    case "$last" in
      -*)
        case "$command" in
          task) echo --lang --agent --any-author --new ;;
          review) echo --lang --agent --any-author ;;
          new) echo --from ;;
          ls) echo --all ;;
          rm) echo --finished --force --dry-run --yes ;;
          run | stop) echo --force ;;
          *) return ;;
        esac | tr ' ' '\n'
        printf '%s\n' --repo --json --help
        return
        ;;
    esac
    case "$command" in
      help) printf '%s\n' task review new ls rm run stop && return ;;
      rm | run | new) dev_repo "$repo" ;;
      *) return ;;
    esac
    case "$command:$before" in
      rm:*) dev_complete_branches ;;
      run:*)
        for name in $DEV_RUN_NAMES; do ! dev_run_set "$name" || echo "$name"; done
        ;;
      new:--from) git -C "$DEV_MAIN" for-each-ref --format='%(refname:short)' refs/heads refs/remotes ;;
    esac
  } 2> /dev/null | awk -v word="$last" 'index($0, word) == 1 && !seen[$0]++' || :
}
