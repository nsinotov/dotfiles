# shellcheck shell=bash
# ===========================================
# Task commands: the shared part of <project>-task and <project>-task-clean
# ===========================================
# Sourced by zsh and, on Omarchy, by bash, so it is written for both. For each
# project with WT_REPO, install.sh generates thin <project>-task and
# <project>-task-clean commands (docs and --help) that pass the project's
# settings to the functions here. These use _wt_log_red, _wt_log_green,
# <project>-wt-new and <project>-wt-done from the same generated project file.

# ----
# _task_quote <string> — single-quote a string for a command line
_task_quote() {
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# ----
# _task_start <name> <repo> <agent> <prompt> <window> [args...] — <project>-task.
# <agent> starts unless the arguments name a Claude account, claude-<account>.
# <window>: "agent" when the tmux layout has a window agent, "new" when one is
# added, empty without a layout (then it prints the command that starts the agent)
_task_start() {
  local name="$1" project_dir="$2" agent_cmd="$3" task_prompt="$4" window="$5"
  shift 5
  local arg="" account="" account_given=false any_author=false
  local usage="Usage: $name-task <issue> [claude-<account>] [--any-author]"
  while [ $# -gt 0 ]; do
    case "$1" in
      --any-author) any_author=true ;;
      *)
        if [ -z "$arg" ]; then
          arg="$1"
        elif [ "$account_given" = true ]; then
          _wt_log_red "$usage" "Too many arguments"
          return 1
        else
          account="$1"
          account_given=true
        fi
        ;;
    esac
    shift
  done
  local n="${arg##*/issues/}"
  case "$n" in
    '' | *[!0-9]*)
      _wt_log_red "$usage" "<issue> is a number or an issue URL"
      return 1
      ;;
  esac
  if [ "$account_given" = true ]; then
    # It is typed into a shell later, so only a plain command name passes
    case "${account#claude-}" in
      "$account" | '' | *[!A-Za-z0-9_-]*)
        _wt_log_red "$usage" "Not a Claude account: $account" "<account> has only letters, digits, _ and -"
        return 1
        ;;
    esac
    # Any such command counts: a generated account or a function of the user's own
    if ! command -v "$account" > /dev/null 2>&1; then
      _wt_log_red "No command $account in this shell" "Claude accounts: CLAUDE_ACCOUNT_<N>_NAME in config.sh"
      return 1
    fi
    agent_cmd="$account"
  fi
  if ! command -v gh > /dev/null 2>&1; then
    _wt_log_red "$name-task needs gh (GitHub CLI)"
    return 1
  fi
  local info issue_url issue_state author login comment_url authors
  # Only these fields are read, and the login is only printed: title and body
  # never reach the shell
  if ! info="$(builtin cd "$project_dir" && gh api "repos/{owner}/{repo}/issues/$n" \
    --jq '[.html_url, .state, .author_association, .user.login] | join(" ")')"; then
    _wt_log_red "gh could not read issue $n" "Is gh signed in? See: gh auth status"
    return 1
  fi
  read -r issue_url issue_state author login <<< "$info"
  case "$issue_url" in
    */issues/"$n") ;;
    *)
      _wt_log_red "$n is not an issue (a pull request?)"
      return 1
      ;;
  esac
  if [ "$arg" != "$n" ] && [ "$arg" != "$issue_url" ]; then
    _wt_log_red "Not an issue of this project's repo" "expected: $issue_url"
    return 1
  fi
  if [ "$issue_state" != open ]; then
    _wt_log_red "Issue $n is $issue_state"
    return 1
  fi
  case "$author" in
    OWNER | MEMBER | COLLABORATOR) ;;
    *)
      if [ "$any_author" != true ]; then
        _wt_log_red "The author of issue $n is outside the repo" "$login ($author)" "$issue_url" \
          "Read it first; --any-author takes it anyway"
        return 1
      fi
      ;;
  esac
  # The agent reads the comments too, so their authors count as well; only their
  # association, login and link are read, never their text
  if [ "$any_author" != true ]; then
    if ! authors="$(builtin cd "$project_dir" && gh api "repos/{owner}/{repo}/issues/$n/comments" \
      --paginate --jq '.[] | "\(.author_association) \(.user.login) \(.html_url)"')"; then
      _wt_log_red "gh could not read the comments of issue $n" "Is gh signed in? See: gh auth status"
      return 1
    fi
    while read -r author login comment_url; do
      case "$author" in
        '' | OWNER | MEMBER | COLLABORATOR) ;;
        *)
          _wt_log_red "A comment on issue $n is by an author outside the repo" "$login ($author)" \
            "$comment_url" "Read the comments first; --any-author takes it anyway"
          return 1
          ;;
      esac
    done <<< "$authors"
  fi
  local branch="issue-$n" session_name="$name-issue-$n" wt_path pane prompt_file quoted_file tries=0
  wt_path="$(dirname "$project_dir")/$name-$branch"
  if [ -e "$wt_path" ]; then
    _wt_log_red "Issue $n has a worktree already" "$wt_path"
    return 1
  fi
  # wt-new would check out an old branch, and task-clean could take the new task
  # for its merged PR; to redo a task, the old branch is deleted first. Only
  # commands that keep work are offered: branch -d refuses unmerged commits
  local repo_q open_pr
  repo_q="$(_task_quote "$project_dir")"
  if git -C "$project_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    _wt_log_red "Issue $n has a branch already: $branch (local)" \
      "Check it first, its unpushed commits would be lost:" "git -C $repo_q log $branch" \
      "Then delete it (git refuses unmerged commits):" "git -C $repo_q branch -d $branch"
    return 1
  fi
  # Exit 2: origin has no such branch; anything else but 0: origin did not answer
  git -C "$project_dir" ls-remote --exit-code origin "refs/heads/$branch" > /dev/null 2>&1
  case $? in
    2)
      # A remote-tracking branch that origin no longer has (deleted after its
      # merge) is stale: wt-new must not check it out
      if git -C "$project_dir" show-ref --verify --quiet "refs/remotes/origin/$branch" &&
        ! git -C "$project_dir" update-ref -d "refs/remotes/origin/$branch"; then
        _wt_log_red "Cannot remove the stale origin/$branch" "Nothing was created"
        return 1
      fi
      ;;
    0)
      # An open PR of the branch, maybe someone's, would be closed by its deletion
      if ! open_pr="$(builtin cd "$project_dir" && gh pr list --head "$branch" --state open \
        --json url --jq '.[].url')"; then
        _wt_log_red "Issue $n has a branch already: $branch on origin" \
          "gh could not tell whether it has an open PR" "Nothing was created"
      elif [ -n "$open_pr" ]; then
        _wt_log_red "Issue $n has a branch already: $branch on origin" "It has an open PR:" \
          "${open_pr%%$'\n'*}" "Continue the task there, or close that PR first"
      else
        _wt_log_red "Issue $n has a branch already: $branch on origin" \
          "Check it first, it may be someone's work:" \
          "git -C $repo_q fetch origin $branch && git -C $repo_q log FETCH_HEAD" \
          "Then delete it:" "git -C $repo_q push origin --delete $branch"
      fi
      return 1
      ;;
    *)
      _wt_log_red "Cannot ask origin whether $branch exists" "Nothing was created"
      return 1
      ;;
  esac
  task_prompt="${task_prompt//\{url\}/$issue_url}"
  # Its windows may run programs that must not get the agent's keys
  if [ -n "$window" ] && tmux has-session -t "=$session_name" 2> /dev/null; then
    _wt_log_red "Issue $n has a tmux session already" "$session_name"
    return 1
  fi
  if ! "$name-wt-new" "$branch"; then
    _wt_log_red "$name-wt-new failed; the agent was not started"
    return 1
  fi
  if [ -z "$window" ]; then
    printf '\nStart the agent in the worktree:\n  cd %s && %s %s\n' \
      "$(_task_quote "$wt_path")" "$agent_cmd" "$(_task_quote "$task_prompt")"
    return 0
  fi
  if [ "$window" = agent ]; then
    pane="$(tmux list-panes -t "=$session_name:=agent" -F '#{pane_id}' | head -n 1)"
  else
    pane="$(tmux new-window -d -P -F '#{pane_id}' -t "=$session_name:" -n agent -c "$wt_path")"
    _tmux_resurrect_save
  fi
  if [ -z "$pane" ]; then
    _wt_log_red "No tmux window for the agent" "session: $session_name"
    return 1
  fi
  # The prompt goes through a file, so the typed command holds only its path
  prompt_file="$(mktemp)" || return 1
  printf '%s' "$task_prompt" > "$prompt_file"
  quoted_file="$(_task_quote "$prompt_file")"
  # Keys typed before the shell has drawn its prompt may get lost; ten seconds at most
  while [ "$tries" -lt 50 ] && ! tmux capture-pane -p -t "$pane" | grep -q '[^[:space:]]'; do
    sleep 0.2
    tries=$((tries + 1))
  done
  tmux send-keys -t "$pane" -l "$agent_cmd \"\$(cat $quoted_file; rm -f $quoted_file)\""
  tmux send-keys -t "$pane" Enter
  _wt_log_green "Agent started" "issue: $issue_url" "tmux: $session_name, window agent"
}

# ----
# _task_clean <name> <repo> [args...] — <project>-task-clean
_task_clean() {
  local name="$1" project_dir="$2"
  shift 2
  local dry_run=false yes=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry_run=true ;;
      --yes) yes=true ;;
      *)
        _wt_log_red "Usage: $name-task-clean [--dry-run] [--yes]"
        return 1
        ;;
    esac
    shift
  done
  if ! command -v gh > /dev/null 2>&1; then
    _wt_log_red "$name-task-clean needs gh (GitHub CLI)" "Nothing was removed"
    return 1
  fi
  local list line wt="" main_wt="" prefix="" branch tip heads number head contained missing unfetched current="" answer failed=0
  local tasks=() remove=() kept=()
  if ! list="$(git -C "$project_dir" worktree list --porcelain)"; then
    _wt_log_red "Cannot list the worktrees of the main repo" "$project_dir"
    return 1
  fi
  # Tasks are the worktrees <name>-issue-<n> on their branch issue-<n>; the
  # first entry is the main repo, whose path as git prints it gives the prefix
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt="${line#worktree }"
        if [ -z "$main_wt" ]; then
          main_wt="$wt"
          prefix="$(dirname "$main_wt")/$name-"
        fi
        ;;
      "branch refs/heads/issue-"*)
        branch="${line#branch refs/heads/}"
        case "${branch#issue-}" in
          '' | *[!0-9]*) ;;
          *) [ "$wt" = "$prefix$branch" ] && tasks+=("$branch") ;;
        esac
        ;;
    esac
  done <<< "$list"
  [ -n "${TMUX:-}" ] && current="$(tmux display-message -p '#S')"
  # Everything is checked before anything is removed
  for branch in "${tasks[@]}"; do
    if [ "$current" = "$name-$branch" ]; then
      kept+=("$branch  this command runs in its tmux session")
      continue
    fi
    # Whatever git config hides from a plain status counts, and so does a failing status
    if [ -n "$(git -C "$prefix$branch" status --porcelain --untracked-files=normal \
      --ignore-submodules=none 2>&1)" ]; then
      kept+=("$branch  uncommitted or untracked files")
      continue
    fi
    if ! heads="$(builtin cd "$project_dir" && gh pr list --head "$branch" --state merged \
      --json number,headRefOid --jq '.[] | "\(.number) \(.headRefOid)"')"; then
      _wt_log_red "GitHub did not answer about $branch" "Nothing was removed"
      return 1
    fi
    if [ -z "$heads" ]; then
      kept+=("$branch  no merged PR")
      continue
    fi
    # Merged when the branch ends in the last commit of a merged PR, or before it
    tip="$(git -C "$project_dir" rev-parse "refs/heads/$branch")"
    contained=false
    missing=false
    unfetched=false
    while read -r number head; do
      # That commit may exist only on GitHub (made on the PR's page, its branch
      # deleted after a squash merge), but the PR's own ref keeps it
      if ! git -C "$project_dir" cat-file -e "$head^{commit}" 2> /dev/null &&
        ! git -C "$project_dir" fetch -q origin "refs/pull/$number/head" < /dev/null; then
        unfetched=true
        continue
      fi
      if [ "$head" = "$tip" ] ||
        git -C "$project_dir" merge-base --is-ancestor "$tip" "$head" < /dev/null 2> /dev/null; then
        contained=true
      elif ! git -C "$project_dir" cat-file -e "$head^{commit}" 2> /dev/null; then
        missing=true
      fi
    done <<< "$heads"
    if [ "$contained" = true ]; then
      remove+=("$branch")
    elif [ "$unfetched" = true ]; then
      kept+=("$branch  the last commit of its merged PR could not be fetched from origin")
    elif [ "$missing" = true ]; then
      kept+=("$branch  the last commit of its merged PR is not on origin")
    else
      kept+=("$branch  commits that are not in its merged PR")
    fi
  done
  if [ ${#remove[@]} -gt 0 ]; then
    printf 'Merged, to be removed (worktree, tmux session, local branch):\n'
    printf '  %s\n' "${remove[@]}"
  fi
  if [ ${#kept[@]} -gt 0 ]; then
    printf 'Kept:\n'
    printf '  %s\n' "${kept[@]}"
  fi
  if [ ${#remove[@]} -eq 0 ]; then
    _wt_log_green "No merged task to remove"
    return 0
  fi
  [ "$dry_run" = true ] && return 0
  if [ "$yes" != true ]; then
    printf 'Remove %s merged task(s)? Their .task/ goes too. [y/N] ' "${#remove[@]}"
    read -r answer
    case "$answer" in
      y | Y) ;;
      *)
        printf 'Nothing was removed.\n'
        return 1
        ;;
    esac
  fi
  for branch in "${remove[@]}"; do
    "$name-wt-done" "$branch" || failed=1
  done
  return $failed
}
