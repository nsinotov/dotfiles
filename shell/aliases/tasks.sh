# shellcheck shell=bash
# ===========================================
# The old names of `dev`: <project>-task, -task-clean, -wt-new, -wt-done, -wt-ls
# ===========================================
# Sourced by zsh and, on Omarchy, by bash, so it is written for both. install.sh
# generates these commands for each project with WT_REPO; they only call `dev old`
# (tools/dev, lib/dev/old.sh), which does the same as `dev` with the old words.

# ----
# _dev_old <project> <main repo> <command> [args...] — run an old command. The dev
# of this checkout, as an older install.sh made no link to it
_dev_old() {
  local project="$1" main="$2" command="$3"
  shift 3
  # A removal may take the current folder away, which only the shell itself can leave
  if [ "$command" = wt-done ] && ! builtin cd "$main"; then
    printf 'dev: Cannot enter the main repo\n  %s\n' "$main" >&2
    return 1
  fi
  "$DOTFILES_DIR/tools/dev" old "$project" "$command" "$@"
}

# ----
# _task_start, _task_clean — what the <project>-task and <project>-task-clean of an
# older install.sh call, until it runs again. The agent, the prompts and the tmux
# layout they pass come from config.sh now
_task_start() {
  local project="$1" main="$2"
  shift 7
  _dev_old "$project" "$main" task "$@"
}
_task_clean() {
  local project="$1" main="$2"
  shift 2
  _dev_old "$project" "$main" task-clean "$@"
}
