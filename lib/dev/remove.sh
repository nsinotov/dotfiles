# shellcheck shell=bash
# Sourced by tools/dev — remove worktrees, and nothing that would be lost with them

# ----
# dev_unsaved <worktree> — whether it has uncommitted or untracked files.
# Whatever git config hides from a plain status counts, and so does a failing
# status. Without the optional lock it disturbs no git that runs there
dev_unsaved() {
  [ -n "$(GIT_OPTIONAL_LOCKS=0 git -C "$1" status --porcelain --untracked-files=normal \
    --ignore-submodules=none 2>&1)" ]
}

# ----
# dev_on_origin <commit> [<review branch>] — whether origin has the commit now: a
# remote-tracking branch may be left from one that is deleted there. Status 1
# when it has not, 2 when it did not answer
dev_on_origin() {
  local refs sha ref round pull="${2#review-}"
  for round in 1 2; do
    refs="$(git -C "$DEV_MAIN" ls-remote origin 2> /dev/null)" || return 2
    case "$refs" in *"$1"*) return 0 ;; esac
    while read -r sha ref; do
      case "$ref:$refs" in
        ?*:*"$sha"$'\t'"refs/heads/${ref#refs/remotes/origin/}"*) return 0 ;;
      esac
    done <<< "$(git -C "$DEV_MAIN" for-each-ref --contains "$1" --format='%(objectname) %(refname)' refs/remotes/origin)"
    # The commits of a review are the PR's, also when more were pushed since
    if [ "$round" = 2 ] && [ "review-$pull" = "${2:-}" ]; then
      sha="$(awk -v ref="refs/pull/$pull/head" '$2 == ref { print $1 }' <<< "$refs")"
      if [ -n "$sha" ] && git -C "$DEV_MAIN" fetch -q origin "refs/pull/$pull/head" 2> /dev/null &&
        git -C "$DEV_MAIN" merge-base --is-ancestor "$1" "$sha" 2> /dev/null; then
        return 0
      fi
    fi
    [ "$round" = 2 ] || git -C "$DEV_MAIN" fetch -q origin 2> /dev/null || return 2
  done
  return 1
}

# ----
# dev_kept <branch> <commit> — whether the commit is kept somewhere else than
# here: on origin, or in a merged PR; without origin in the local base branch.
# Else status 1 with the reason in DEV_WHY; what cannot be found out is a no
dev_kept() {
  if ! dev_has_origin; then
    DEV_WHY="the repository has no origin, and its base branch is not known"
    dev_base || return 1
    DEV_WHY="commits that are not in $S_BASE, and the repository has no origin"
    git -C "$DEV_MAIN" merge-base --is-ancestor "$2" "refs/heads/$S_BASE" 2> /dev/null
    return
  fi
  dev_on_origin "$2" "$1"
  case $? in
    0) return 0 ;;
    2)
      DEV_WHY="origin did not answer whether it has the commits"
      return 1
      ;;
  esac
  DEV_WHY="commits that are not on origin"
  [ -n "$1" ] || return 1
  if ! command -v gh > /dev/null 2>&1; then
    DEV_WHY="$DEV_WHY, and without gh a merged PR cannot be looked for"
    return 1
  fi
  dev_in_merged_pr "$1" "$2"
  case $? in
    0) return 0 ;;
    1) DEV_WHY="commits that are neither on origin nor in a merged PR" ;;
    *) DEV_WHY="$DEV_WHY, and GitHub did not answer whether a merged PR has them" ;;
  esac
  return 1
}

# ----
# dev_rm_result <status> [<reason>] — the line of one worktree on stdout. The
# statuses: removed, would-remove, kept, refused, not-found, failed
dev_rm_result() {
  if [ "$OPT_json" = true ]; then
    jq -cn --arg name "$DEV_RM_ARG" --arg repo "${DEV_MAIN:-}" --arg branch "${RM_BRANCH:-}" --arg path "${RM_PATH:-}" \
      --arg sessions "${RM_SESSIONS:-}" --arg status "$1" --arg reason "${2:-}" '
      def value: if . == "" then null else . end;
      {name: $name, status: $status, reason: ($reason | value), repo: ($repo | value), branch: ($branch | value),
        path: ($path | value), sessions: ($sessions | split("\n") | map(select(. != "") | sub("^[^:]*:"; "")))}'
  else
    printf '%s\t%s\t%s\n' "$1" "$DEV_RM_ARG" "${2:-${RM_PATH:-}}"
  fi
}

# ----
# dev_rm_find <branch|path> — set RM_BRANCH (empty when detached), RM_PATH (empty
# when only the branch is left) and RM_LOCK. Only a worktree git knows, on the
# branch it was asked for, is one to remove: never another one or a plain folder
dev_rm_find() {
  local want="$1" list branch lock path name hits=0 wrong="" at=""
  RM_BRANCH="" RM_PATH="" RM_LOCK=-
  case "$want" in
    /* | . | ./* | .. | ../* | '~/'*)
      case "$want" in '~/'*) want="$HOME${want#\~}" ;; esac
      want="$(dev_real "$want")"
      ! [ "$want" -ef "$DEV_MAIN" ] || dev_die 4 "This is the main checkout, not a worktree" "$DEV_MAIN"
      if ! dev_record path "$want"; then
        [ ! -e "$want" ] || dev_die 4 "This folder is not a worktree of the repository" "$want" "repository: $DEV_MAIN"
        dev_die 3 "The repository has no worktree there" "$want" "repository: $DEV_MAIN"
      fi
      ;;
    *)
      [ "$(git -C "$DEV_MAIN" symbolic-ref -q --short HEAD)" != "$want" ] ||
        dev_die 4 "$want is checked out in the main repo, which is never removed" "$DEV_MAIN"
      if ! dev_record branch "$want"; then
        list="$(dev_records)"
        while IFS=$'\t' read -r branch lock path; do
          [ -n "$path" ] || continue
          name="${path##*/}"
          # The name with dashes, as the folder has it
          if [ "${branch//\//-}" = "$want" ]; then
            hits=$((hits + 1))
            REC_BRANCH="$branch" REC_LOCK="$lock" REC_PATH="$path"
          elif [ "$name" = "${want//\//-}" ] || [ "$name" = "$S_PREFIX-${want//\//-}" ]; then
            case "$name" in
              "${branch//\//-}" | "$S_PREFIX-${branch//\//-}") ;; # named after its own branch
              *) wrong="$branch" at="$path" ;;
            esac
          fi
        done <<< "$list"
        if [ "$hits" -gt 1 ]; then
          dev_die 3 "$want fits several worktrees" "Give the branch with its slashes: dev ls -R $(dev_quote "$DEV_MAIN")"
        elif [ "$hits" -eq 0 ] || git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$want"; then
          [ "$wrong" != - ] || wrong="no branch (detached, or in the middle of a rebase)"
          [ -z "$at" ] || dev_die 4 "This worktree is not on $want" "$at" "it has: $wrong"
          # What is left when a worktree went another way: its branch, its session
          RM_PATH="$(dev_target "$want")"
          [ ! -e "$RM_PATH" ] || dev_die 4 "This folder is not a worktree of the repository" "$RM_PATH" "repository: $DEV_MAIN"
          RM_BRANCH="$want"
          if ! git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$want"; then
            [ -n "$(dev_sessions_in "$RM_PATH")" ] ||
              dev_die 3 "There is no worktree, branch or session $want" "repository: $DEV_MAIN" "See: dev ls -R $(dev_quote "$DEV_MAIN")"
          elif dev_base && [ "$want" = "$S_BASE" ]; then
            dev_die 4 "$want is the base branch of the repository" "$DEV_MAIN"
          fi
          RM_GONE=true
          return
        fi
      fi
      ;;
  esac
  RM_GONE=false RM_BRANCH="$REC_BRANCH" RM_LOCK="$REC_LOCK" RM_PATH="$REC_PATH"
  [ "$RM_BRANCH" != - ] || RM_BRANCH=""
}

# ----
# dev_rm_loses — whether something would be lost with the worktree or its branch,
# with the reason in DEV_WHY. RM_KEPT is the commit known to be kept elsewhere
dev_rm_loses() {
  local tip
  if [ -d "$RM_PATH" ]; then
    DEV_WHY="uncommitted or untracked files"
    ! dev_unsaved "$RM_PATH" || return 0
    # Inside a project WT_BEFORE_DONE may save them; here nothing does
    DEV_WHY="its .task/, which nothing saves in a repository outside every project's folder"
    [ -n "$S_NAME" ] || [ ! -e "$RM_PATH/.task" ] || return 0
    tip="$(git -C "$RM_PATH" rev-parse -q --verify HEAD)"
  else
    [ -n "$RM_BRANCH" ] || return 1 # detached, and its folder is gone: nothing is left to look at
    tip="$(git -C "$DEV_MAIN" rev-parse -q --verify "refs/heads/$RM_BRANCH")"
  fi
  [ -n "$tip" ] || return 1 # no commit yet, or only a session is left
  [ "$tip" != "$RM_KEPT" ] || return 1
  dev_kept "$RM_BRANCH" "$tip" || return 0
  RM_KEPT="$tip"
  return 1
}

# dev_rm_guard — refuse what would be lost, unless forced
dev_rm_guard() {
  [ "$OPT_force" != true ] && dev_rm_loses || return 0
  dev_die 4 "$DEV_WHY" "worktree: $RM_PATH" "Nothing was removed. Save it, or ask the user: only the user decides to lose it, with --force"
}

# ----
# dev_rm_one <branch|path> [<commit>] — remove a worktree, its local branch and
# the sessions opened in it. Everything is checked before anything changes, and
# what may be lost once more after WT_BEFORE_DONE. <commit> is known to be kept
# elsewhere. Runs in a subshell, as it exits
dev_rm_one() {
  local cur list branch lock path name failed=""
  DEV_RM_ARG="$1" RM_KEPT="${2:-}"
  RM_SESSIONS="" RM_BRANCH="" RM_PATH=""
  case "$OPT_repo:$1" in
    :/* | :. | :./* | :.. | :../* | ':~/'*)
      path="$1"
      case "$path" in '~/'*) path="$HOME${path#\~}" ;; esac
      # A path tells its repository itself, unless its folder is gone
      if [ -d "$path" ]; then dev_repo "$(dev_real "$path")"; else dev_repo; fi
      ;;
    *) dev_repo "$OPT_repo" ;;
  esac
  dev_rm_find "$1"
  dev_lock "${RM_BRANCH:-detached-${RM_PATH##*/}}"
  dev_rm_find "$1" # another one may have removed it meanwhile

  [ "$RM_LOCK" != locked ] || dev_die 4 "This worktree is locked" "$RM_PATH" \
    "Unlock it first: git -C $(dev_quote "$DEV_MAIN") worktree unlock $(dev_quote "$RM_PATH")"
  # Git remembers a worktree deleted by hand: what is at its place now may be another repository
  if [ "$RM_GONE" = false ] && [ -e "$RM_PATH" ] &&
    ! [ "$(cd "$RM_PATH" && cd "$(git rev-parse --git-common-dir 2> /dev/null || echo /)" && pwd -P)" -ef "$DEV_COMMON" ]; then
    dev_die 4 "This folder is no longer the worktree git knows" "$RM_PATH"
  fi
  list="$(dev_records)"
  while IFS=$'\t' read -r branch lock path; do
    case "$path" in "$RM_PATH"/*) dev_die 4 "Another worktree is inside this one" "$path" "Remove that one first" ;; esac
  done <<< "$list"$'\n'"-	-	$DEV_MAIN"
  case "$(pwd -P)/" in
    "$RM_PATH"/*) dev_die 4 "The current folder is inside this worktree" "$RM_PATH" "From another folder: dev rm $(dev_quote "$1") -R $(dev_quote "$DEV_MAIN")" ;;
  esac
  RM_SESSIONS="$(dev_sessions_in "$RM_PATH")"
  if [ -n "${TMUX:-}" ] && [ -n "$RM_SESSIONS" ]; then
    # tmux finds it by $TMUX_PANE, so it is the one this runs in, not the one somebody looks at
    cur="$(tmux display-message -p '#{session_id}' 2> /dev/null)"
    case $'\n'"$RM_SESSIONS" in
      *$'\n'"$cur:"*) dev_die 4 "This command runs in the tmux session of the worktree" "$RM_PATH" "Run it from another session or terminal" ;;
    esac
  fi
  dev_rm_guard
  if [ "$OPT_dry_run" = true ]; then
    dev_rm_result would-remove
    return 0
  fi

  if [ -d "$RM_PATH" ]; then
    if [ -n "${WT_BEFORE_DONE:-}" ] && [ -z "$S_NAME" ]; then
      dev_say "WT_BEFORE_DONE was skipped: the repository is in no project's folder" "$DEV_MAIN"
    elif [ -n "${WT_BEFORE_DONE:-}" ]; then
      dev_hook "$RM_BRANCH" "$RM_PATH" "$WT_BEFORE_DONE" ||
        dev_die 4 "WT_BEFORE_DONE failed" "worktree: $RM_PATH" "Nothing was removed, and --force does not change that: repair what it names"
      dev_rm_guard # it took a while, and it may have written something
    elif [ -e "$RM_PATH/.task" ]; then
      dev_say "Its .task/ goes too: no WT_BEFORE_DONE saves it" "$RM_PATH"
    fi
    [ -z "$S_STOP" ] || dev_hook "$RM_BRANCH" "$RM_PATH" "$S_STOP" ||
      dev_die 4 "WT_STOP failed" "worktree: $RM_PATH" "Nothing was removed"
  fi

  # The sessions first: what runs in them holds the folder. Looked up again, as a
  # tmux server that restarted during the hooks gives the same ids to others
  RM_SESSIONS="$(dev_sessions_in "$RM_PATH")"
  if [ -n "$RM_SESSIONS" ]; then
    while IFS= read -r name; do tmux kill-session -t "${name%%:*}" || failed="$failed session ${name#*:};"; done <<< "$RM_SESSIONS"
    dev_session_saved
  fi
  if [ -n "$RM_BRANCH" ]; then
    path="$(dev_session_elsewhere "$(dev_session_name "$RM_BRANCH")" "$RM_PATH")"
    [ -z "$path" ] || dev_say "The tmux session $(dev_session_name "$RM_BRANCH") stays: it was opened in" "$path"
  fi
  if [ "$RM_GONE" = false ]; then
    git -C "$DEV_MAIN" worktree remove --force "$RM_PATH" >&2
    # The folder may survive that, when something still writes in it
    [ ! -d "$RM_PATH" ] || rm -rf "$RM_PATH"
    if [ -e "$RM_PATH" ] || dev_record path "$RM_PATH"; then failed="$failed worktree $RM_PATH;"; fi
  fi
  if [ -n "$RM_BRANCH" ] && git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$RM_BRANCH"; then
    if dev_base && [ "$RM_BRANCH" = "$S_BASE" ]; then
      dev_say "The branch $RM_BRANCH stays: it is the base branch of the repository"
    else
      git -C "$DEV_MAIN" branch -q -D "$RM_BRANCH" >&2 || failed="$failed branch $RM_BRANCH;"
    fi
  fi
  [ -z "$failed" ] || dev_die 1 "Not everything could be removed. Left:$failed"
  [ -z "$RM_BRANCH" ] || rm -f "$(dev_state setup "$RM_BRANCH")"
  dev_rm_result removed
}

# dev_rm_all <branch|path>... — each on its own: one that is refused does not stop
# the others. The exit code is the gravest: failed, refused, not found
dev_rm_all() {
  local arg code worst=0
  for arg in "$@"; do
    (dev_rm_one "$arg")
    code=$?
    case "$code:$worst" in
      0:* | 3:4 | [34]:1) ;;
      *) worst=$code ;;
    esac
  done
  return "$worst"
}

# ----
# dev_finished — the worktrees of finished work: a task (issue-<n>) whose commits
# are in a merged PR, and a review (review-<n>) of which no PR is open.
# Only those named as dev names them: others may be there for another reason.
# Sets FINISHED (branches) and KEPT_BY (their commits), and prints the lines of
# the kept ones. Everything is asked before anything is removed, and a GitHub
# that does not answer stops it all
dev_finished() {
  local list branch lock path tip number
  FINISHED=() KEPT_BY=()
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  while IFS=$'\t' read -r branch lock path; do
    number="${branch#issue-}"
    number="${number#review-}"
    case "$branch:$number" in
      *:*[!0-9]* | *:) continue ;;
      "issue-$number:"* | "review-$number:"*) ;;
      *) continue ;;
    esac
    [ "$path" = "$(dev_target "$branch")" ] || [ "${path##*/}" = "$S_PREFIX-$branch" ] || continue
    DEV_RM_ARG="$branch" RM_BRANCH="$branch" RM_PATH="$path" RM_SESSIONS=""
    if [ -d "$path" ] && dev_unsaved "$path"; then
      dev_rm_result kept "uncommitted or untracked files"
      continue
    fi
    tip="$(git -C "$DEV_MAIN" rev-parse "refs/heads/$branch")"
    case "$branch" in
      issue-*)
        dev_in_merged_pr "$branch" "$tip"
        case $? in
          0) ;;
          1)
            dev_rm_result kept "$DEV_WHY"
            continue
            ;;
          *)
            DEV_RM_ARG=""
            dev_die 1 "GitHub did not answer about $branch" "Nothing was removed"
            ;;
        esac
        ;;
      *)
        dev_review_ended "$path" "$branch"
        case $? in
          0) ;;
          1)
            if [ "$(dev_review_prs "$path" "$branch" | wc -l)" -gt 1 ]; then
              dev_rm_result kept "one of its PRs is open"
            else
              dev_rm_result kept "its PR is open"
            fi
            continue
            ;;
          *)
            DEV_RM_ARG=""
            dev_die 1 "GitHub did not answer about the PRs of $branch" "Nothing was removed"
            ;;
        esac
        ;;
    esac
    FINISHED+=("$branch")
    KEPT_BY+=("$tip")
  done <<< "$list"
  DEV_RM_ARG=""
}

# dev_rm_finished — dev rm --finished: show, ask in a terminal, remove
dev_rm_finished() {
  local i code worst=0 answer dry="$OPT_dry_run"
  command -v gh > /dev/null 2>&1 || dev_die 1 "--finished needs gh (GitHub CLI)" "Nothing was removed"
  dev_repo "$OPT_repo"
  dev_finished
  if [ ${#FINISHED[@]} -eq 0 ]; then
    dev_say "No merged task or finished review to remove"
    return 0
  fi
  if [ "$dry" != true ] && [ "$OPT_yes" != true ]; then
    if [ "$DEV_TTY" = true ]; then
      printf 'Remove these with their .task/, tmux session and local branch: %s? [y/N] ' "${FINISHED[*]}" >&2
      read -r answer
      case "$answer" in
        y | Y) ;;
        *) dev_die 4 "Nothing was removed" ;;
      esac
    else
      OPT_dry_run=true worst=4
    fi
  fi
  OPT_repo="$DEV_MAIN"
  for i in "${!FINISHED[@]}"; do
    (dev_rm_one "${FINISHED[$i]}" "${KEPT_BY[$i]}")
    code=$?
    case "$code:$worst" in
      0:* | [34]:1) ;;
      3:*) worst=4 ;;
      *) worst=$code ;;
    esac
  done
  [ "$OPT_dry_run" = "$dry" ] || dev_say "Nothing was removed: without a terminal it needs --yes"
  return "$worst"
}

# ----
# dev rm <branch|path>... [--force] [--dry-run] | dev rm --finished [--yes] [--dry-run]
dev_cmd_rm() {
  local out code
  dev_options "force dry-run finished yes" "" "$@"
  if [ "$OPT_finished" = true ]; then
    [ ${#ARGS[@]} -eq 0 ] || dev_usage "--finished finds the worktrees itself: give no branch"
    [ "$OPT_force" != true ] || dev_usage "--finished removes only what is saved, so it takes no --force"
    set -- dev_rm_finished
  else
    [ ${#ARGS[@]} -gt 0 ] || dev_usage "Give the branch or the path of a worktree"
    [ "$OPT_yes" != true ] || dev_usage "--yes goes with --finished"
    set -- dev_rm_all "${ARGS[@]}"
  fi
  if [ "$OPT_json" = true ]; then
    out="$("$@")"
    code=$?
    printf '%s\n' "$out" | jq -s .
    return $code
  fi
  "$@"
}
