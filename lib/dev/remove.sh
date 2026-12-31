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

# dev_hidden <worktree> — whether it has edits that git was told not to look at, with
# update-index --assume-unchanged or --skip-worktree. A sparse checkout marks files
# that are not there, which is no edit
dev_hidden() {
  local line path
  while IFS= read -r -d '' line; do
    case "$line" in [a-z]' '* | 'S '*) path="${line#? }" ;; *) continue ;; esac
    [ -e "$1/$path" ] || continue
    [ "$(git -C "$1" hash-object -- "$path" 2> /dev/null)" = "$(git -C "$1" rev-parse -q --verify ":$path")" ] || return 0
  done < <(git -C "$1" ls-files -v -z)
  return 1
}

# ----
# dev_files_lost <worktree> <branch> — whether files would be lost with it, with the
# reason in DEV_WHY. git ignores .task/, and only WT_BEFORE_DONE may save it
dev_files_lost() {
  DEV_WHY="uncommitted or untracked files"
  ! dev_unsaved "$1" || return 0
  DEV_WHY="edits that git hides (update-index --assume-unchanged or --skip-worktree)"
  ! dev_hidden "$1" || return 0
  [ -e "$1/.task" ] || return 1
  if [ -z "$S_NAME" ]; then
    DEV_WHY="its .task/, which nothing saves in a repository outside every project's folder"
  elif [ -z "${WT_BEFORE_DONE:-}" ]; then
    DEV_WHY="its .task/, which nothing saves without WT_BEFORE_DONE in config.sh"
  elif [ -z "$2" ]; then
    DEV_WHY="its .task/, which WT_BEFORE_DONE cannot save without a branch (detached, or in the middle of a rebase)"
  else
    return 1
  fi
}

# dev_task_state <worktree> — changes when a file of its .task/ does
dev_task_state() { [ ! -e "$1/.task" ] || find "$1/.task" -type f -exec cksum {} + 2> /dev/null | sort | cksum; }

# ----
# dev_on_origin <commit> [<review branch>] — whether origin has the commit now: a
# remote-tracking branch may be left from one that is deleted there. Status 1
# when it has not, 2 when it did not answer
dev_on_origin() {
  local refs sha ref round pull="${2#review-}"
  for round in 1 2; do
    refs="$(dev_origin ls-remote origin 2> /dev/null)" || return 2
    case "$refs" in *"$1"*) return 0 ;; esac
    while read -r sha ref; do
      case "$ref:$refs" in
        ?*:*"$sha"$'\t'"refs/heads/${ref#refs/remotes/origin/}"*) return 0 ;;
      esac
    done <<< "$(git -C "$DEV_MAIN" for-each-ref --contains "$1" --format='%(objectname) %(refname)' refs/remotes/origin)"
    # The commits of a review are the PR's, also when more were pushed since
    if [ "$round" = 2 ] && [ "review-$pull" = "${2:-}" ]; then
      sha="$(awk -v ref="refs/pull/$pull/head" '$2 == ref { print $1 }' <<< "$refs")"
      if [ -n "$sha" ] && dev_origin fetch -q origin "refs/pull/$pull/head" 2> /dev/null &&
        git -C "$DEV_MAIN" merge-base --is-ancestor "$1" "$sha" 2> /dev/null; then
        return 0
      fi
    fi
    [ "$round" = 2 ] || dev_origin fetch -q origin 2> /dev/null || return 2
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
      --arg sessions "${RM_SESSIONS:-}" --arg others "${RM_OTHERS:-}" --arg status "$1" --arg reason "${2:-}" '
      def value: if . == "" then null else . end;
      def names: split("\n") | map(select(. != "") | sub("^[^:]*:"; "")) | unique;
      {name: $name, status: $status, reason: ($reason | value), repo: ($repo | value), branch: ($branch | value),
        path: ($path | value), sessions: ($sessions | names), others: ($others | names)}'
  else
    printf '%s\t%s\t%s\n' "$1" "$DEV_RM_ARG" "${2:-${RM_PATH:-}}"
  fi
}

# ----
# dev_rm_find <branch|path> — set RM_BRANCH (empty when detached), RM_PATH (empty
# when only the branch is left) and RM_LOCK. Only a worktree git knows, on the
# branch it was asked for, is one to remove: never another one or a plain folder. A
# path comes as dev_real gives it
dev_rm_find() {
  local want="$1" list branch lock path name hits=0 wrong="" at=""
  RM_BRANCH="" RM_PATH="" RM_LOCK=-
  case "$want" in
    /*)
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
          dev_die 3 "$want fits several worktrees" "Give the branch with its slashes: dev worktree ls$DEV_AT"
        elif [ "$hits" -eq 0 ] || git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$want"; then
          [ "$wrong" != - ] || wrong="no branch (detached, or in the middle of a rebase)"
          [ -z "$at" ] || dev_die 4 "This worktree is not on $want" "$at" "it has: $wrong"
          # What is left when a worktree went another way: its branch, its session
          RM_PATH="$(dev_target "$want")"
          [ ! -e "$RM_PATH" ] || dev_die 4 "This folder is not a worktree of the repository" "$RM_PATH" "repository: $DEV_MAIN"
          RM_BRANCH="$want"
          if ! git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$want"; then
            [ -n "$(dev_sessions_in "$RM_PATH" "$(dev_session_name "$want")")" ] || [ -e "$(dev_state agent "$want")" ] ||
              dev_die 3 "Nothing to clean up: there is no worktree, branch or session $want" "repository: $DEV_MAIN" "See: dev worktree ls$DEV_AT"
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
# dev_rm_tip — set RM_TIP to the last commit of the worktree or branch. git keeps that
# of a detached worktree also when its folder was deleted by hand
dev_rm_tip() {
  if [ -d "$RM_PATH" ] && [ "$RM_BROKEN" = false ]; then
    RM_TIP="$(git -C "$RM_PATH" rev-parse -q --verify HEAD)"
  elif [ -n "$RM_BRANCH" ]; then
    RM_TIP="$(git -C "$DEV_MAIN" rev-parse -q --verify "refs/heads/$RM_BRANCH")"
  else
    RM_TIP="$(git -C "$DEV_MAIN" worktree list --porcelain |
      P="$RM_PATH" awk '$1 == "worktree" { hit = (substr($0, 10) == ENVIRON["P"]) } hit && $1 == "HEAD" { print $2 }')"
  fi
}

# ----
# dev_rm_loses — whether something would be lost with the worktree or its branch,
# with the reason in DEV_WHY. RM_KEPT is the commit known to be kept elsewhere
dev_rm_loses() {
  DEV_WHY="files that cannot be checked: the folder is no longer a worktree, as after a removal that was cut off"
  [ "$RM_BROKEN" = false ] || return 0
  if [ -d "$RM_PATH" ] && dev_files_lost "$RM_PATH" "$RM_BRANCH"; then return 0; fi
  dev_rm_tip
  [ -n "$RM_TIP" ] || return 1 # no commit yet, or only a session is left
  [ "$RM_TIP" != "$RM_KEPT" ] || return 1
  if ! dev_kept "$RM_BRANCH" "$RM_TIP"; then
    [ -n "$RM_BRANCH" ] || DEV_WHY="$DEV_WHY: $RM_TIP"
    return 0
  fi
  RM_KEPT="$RM_TIP"
  return 1
}

# dev_rm_guard — refuse what would be lost, unless forced
dev_rm_guard() {
  [ "$OPT_force" != true ] && dev_rm_loses || return 0
  dev_die 4 "$DEV_WHY" "worktree: $RM_PATH" "Nothing was removed. Save it, or ask the user: only the user decides to lose it, with --force"
}

# ----
# dev_rm_panes — look who is in the worktree in tmux. RM_SESSIONS gets its own sessions,
# which are closed with it, whatever runs in them. RM_OTHERS gets the panes of other
# sessions that are in its folder: they stay, and a program in one is a refusal
dev_rm_panes() {
  local line name runs=""
  RM_SESSIONS="$(dev_sessions_in "$RM_PATH" "${RM_BRANCH:+$(dev_session_name "$RM_BRANCH")}")"
  RM_OTHERS="$(dev_panes_of_others "$RM_PATH" "$RM_SESSIONS")"
  [ -n "$RM_OTHERS" ] || return 0
  while IFS= read -r line; do
    name="$(dev_pane_runs "${line%%:*}")"
    [ -z "$name" ] || runs="$runs, $name in ${line#*:}"
  done <<< "$RM_OTHERS"
  [ -z "$runs" ] || [ "$OPT_force" = true ] ||
    dev_die 4 "Something runs in this folder, in a tmux session that is not the worktree's own: ${runs#, }" "$RM_PATH" \
      "Nothing was removed. End it, or ask the user: only the user decides to go on, with --force"
}

# dev_rm_say_panes <"Closing" or "Would close"> — name the sessions, with what runs in them
dev_rm_say_panes() {
  local line runs pane
  [ -z "$RM_SESSIONS" ] || while IFS= read -r line; do
    runs="$(for pane in $(tmux list-panes -s -t "${line%%:*}:" -F '#{pane_id}' 2> /dev/null); do dev_pane_runs "$pane"; done | sort -u | xargs)"
    dev_say "$1 the tmux session ${line#*:}${runs:+, in which there runs: $runs}"
  done <<< "$RM_SESSIONS"
  [ -z "$RM_OTHERS" ] || dev_say "In this folder too, and staying: tmux session $(cut -d : -f 2- <<< "$RM_OTHERS" | sort -u | xargs)" "$RM_PATH"
}

# ----
# The note of a removal, .git/dev/removing-<branch>, is there from before the folder goes
# until all is gone, so that the same call finishes what was cut off. It permits
# nothing: only the folder that was moved away goes by it, as that one was checked, or
# forced, before. The branch and git's entry are checked by each call anew, so --force
# never covers what came after it.

# dev_rm_note <note> — read it: the folder now, the last commit, the branch, what
# was asked for (RM_ASKED, or --finished), the path. Status 1 when it is not whole
dev_rm_note() {
  NOTE_AWAY="" NOTE_TIP="" NOTE_BRANCH="" NOTE_ASKED="" NOTE_PATH=""
  [ -f "$1" ] || return 1
  { IFS= read -r NOTE_AWAY; IFS= read -r NOTE_TIP; IFS= read -r NOTE_BRANCH; IFS= read -r NOTE_ASKED; IFS= read -r NOTE_PATH; } < "$1"
  [ -n "$NOTE_PATH" ] || return 1
  case "$NOTE_AWAY" in "$NOTE_PATH".removing.?*) ;; *) return 1 ;; esac
}

# dev_rm_noted <note> — whether it is of the removal of RM_ASKED
dev_rm_noted() { dev_rm_note "$1" && case "$RM_ASKED" in "$NOTE_PATH" | "$NOTE_BRANCH" | "$NOTE_ASKED") ;; *) return 1 ;; esac; }

# dev_rm_same — whether the branch in the note is as the removal left it: with the same
# last commit, and in no other worktree
dev_rm_same() {
  [ -n "$NOTE_TIP" ] && [ "$(git -C "$DEV_MAIN" rev-parse -q --verify "refs/heads/$NOTE_BRANCH")" = "$NOTE_TIP" ] || return 1
  ! dev_record branch "$NOTE_BRANCH" || [ "$REC_PATH" = "$NOTE_PATH" ]
}

# dev_rm_there — whether RM_ASKED itself is still there: a worktree at that path, or
# a worktree or branch of exactly that name
dev_rm_there() {
  case "$RM_ASKED" in
    /*) dev_record path "$RM_ASKED" ;;
    *) dev_record branch "$RM_ASKED" || git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$RM_ASKED" ;;
  esac
}

# dev_rm_forget <branch> <path> — drop what .git/dev/ has of a removed worktree, the note last
dev_rm_forget() {
  [ -z "$1" ] || rm -f "$(dev_state setup "$1")" "$(dev_state install "$1")"
  ! dev_bg_find "$1" "$2" || rm -f "$BG_FILE"
  rm -f "$(dev_state removing "${1:-detached-${2##*/}}")"
}

# ----
# dev_rm_rest — delete the folder that a removal of RM_ASKED has moved away and left.
# Status 1 when there was no such removal; else what it noted is in NOTE_*
dev_rm_rest() {
  local note
  for note in "$DEV_COMMON"/dev/removing-*; do
    dev_rm_noted "$note" || continue
    if [ "$OPT_dry_run" = true ]; then
      dev_say "A removal of this worktree was cut off; without --dry-run it is finished first" "$NOTE_PATH" "What is left: $NOTE_AWAY"
      return 0
    fi
    dev_lock "${NOTE_BRANCH:-detached-${NOTE_PATH##*/}}"
    dev_rm_noted "$note" || continue # the one that was at work has finished
    dev_say "A removal of this worktree was cut off; it is finished now" "$NOTE_PATH"
    rm -rf "$NOTE_AWAY"
    [ ! -e "$NOTE_AWAY" ] || dev_die 1 "What is left of the worktree could not be deleted" "$NOTE_AWAY"
    return 0
  done
  return 1
}

# ----
# dev_rm_away — delete the folder of the worktree and git's entry of it. To delete it
# may take long, so it is moved aside first, in one step: whenever this is cut off,
# there is no half worktree in its place, and the note tells the next call what is left.
# Status 1 when some of it is left
dev_rm_away() {
  local note away="" asked="$RM_ASKED"
  note="$(dev_state removing "${RM_BRANCH:-detached-${RM_PATH##*/}}")"
  [ "$OPT_finished" != true ] || asked=--finished
  # What is left of the same branch at another path
  ! dev_rm_note "$note" || rm -rf "$NOTE_AWAY" || return 1
  if [ -e "$RM_PATH" ]; then
    away="$(mktemp -u "$RM_PATH.removing.XXXXXX")" &&
      printf '%s\n' "$away" "$RM_TIP" "$RM_BRANCH" "$asked" "$RM_PATH" > "$note" || return 1
    if ! mkdir "$away" || ! mv "$RM_PATH" "$away/"; then
      rmdir "$away" 2> /dev/null
      [ -e "$away" ] || rm -f "$note"
      return 1
    fi
  fi
  git -C "$DEV_MAIN" worktree remove --force "$RM_PATH" >&2 || return 1
  RM_AWAY="$away"
}

# ----
# dev_rm_one <branch|path> [<commit>] — remove a worktree, its local branch and
# its own sessions. Everything is checked before anything changes, and what may be
# lost again after each step that takes time or lets others write. <commit> is known
# to be kept elsewhere. Runs in a subshell, as it exits
dev_rm_one() {
  local list branch lock path name task failed="" closed=""
  DEV_RM_ARG="$1" RM_ASKED="$1" RM_KEPT="${2:-}"
  RM_SESSIONS="" RM_OTHERS="" RM_BRANCH="" RM_PATH="" RM_TIP="" RM_BROKEN=false RM_AWAY=""
  dev_repo
  case "$1" in
    '~/'*) RM_ASKED="$(dev_real "$HOME${1#\~}")" ;;
    /* | . | ./* | .. | ../*) RM_ASKED="$(dev_real "$1")" ;;
  esac
  if dev_rm_rest && ! dev_rm_there; then
    # Asked for by its path, or by its name with dashes: what is left has the name in the
    # note. By name that is also a worktree made since, with the checks of any other
    if dev_rm_same || { [ "${RM_ASKED#/}" = "$RM_ASKED" ] && dev_record branch "$NOTE_BRANCH"; }; then
      RM_ASKED="$NOTE_BRANCH"
    else
      RM_BRANCH="$NOTE_BRANCH" RM_PATH="$NOTE_PATH"
      if git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$RM_BRANCH"; then
        dev_say "The branch $RM_BRANCH stays: it has changed since, or has another worktree"
        [ "$OPT_dry_run" = true ] || rm -f "$(dev_state removing "$RM_BRANCH")"
      elif [ "$OPT_dry_run" != true ]; then
        dev_rm_forget "$RM_BRANCH" "$RM_PATH"
      fi
      if [ "$OPT_dry_run" = true ]; then dev_rm_result would-remove; else dev_rm_result removed; fi
      return 0
    fi
  fi
  dev_rm_find "$RM_ASKED"
  dev_lock "${RM_BRANCH:-detached-${RM_PATH##*/}}"
  dev_rm_find "$RM_ASKED" # another one may have removed it meanwhile

  [ "$RM_LOCK" != locked ] || dev_die 4 "This worktree is locked" "$RM_PATH" \
    "Unlock it first: git -C $(dev_quote "$DEV_MAIN") worktree unlock $(dev_quote "$RM_PATH")"
  # Git remembers a worktree deleted by hand: what is at its place now may be another repository
  if [ "$RM_GONE" = false ] && [ -e "$RM_PATH" ] && ! dev_is_worktree "$RM_PATH"; then
    [ ! -e "$RM_PATH/.git" ] || dev_die 4 "This folder is no longer the worktree git knows: it has a repository of its own" "$RM_PATH" \
      "Move it somewhere else, then run this command again"
    RM_BROKEN=true
  fi
  list="$(dev_records)"
  while IFS=$'\t' read -r branch lock path; do
    case "$path" in "$RM_PATH"/*) dev_die 4 "Another worktree is inside this one" "$path" "Remove that one first" ;; esac
  done <<< "$list"$'\n'"-	-	$DEV_MAIN"
  case "$DEV_CALLER/" in
    "$RM_PATH"/*) dev_die 4 "The current folder is inside this worktree" "$RM_PATH" \
      "Leave it first: cd $(dev_quote "$DEV_MAIN") && dev worktree rm $(dev_quote "${RM_BRANCH:-$RM_PATH}")" ;;
  esac
  cd "$DEV_MAIN" || dev_die 1 "Cannot enter the main repo" "$DEV_MAIN" # -C may name the worktree itself
  dev_rm_panes
  ! dev_session_own "$RM_SESSIONS" ||
    dev_die 4 "This command runs in the tmux session of the worktree" "$RM_PATH" "Run it from another session or terminal"
  dev_bg_rm check
  dev_rm_guard
  [ "$RM_BROKEN" = true ] || dev_run_left "$RM_PATH"
  if [ "$OPT_dry_run" = true ]; then
    dev_rm_say_panes "Would close"
    dev_rm_result would-remove
    return 0
  fi

  if [ -d "$RM_PATH" ] && [ "$RM_BROKEN" = false ]; then
    task="$(dev_task_state "$RM_PATH")"
    if [ -n "${WT_BEFORE_DONE:-}" ] && [ -z "$S_NAME" ]; then
      dev_say "WT_BEFORE_DONE was skipped: the repository is in no project's folder" "$DEV_MAIN"
    elif [ -n "${WT_BEFORE_DONE:-}" ]; then
      dev_rm_save "Nothing was removed"
      dev_rm_guard # it took a while, and it may have written something
    fi
    # What stops a project is mostly a script of the checkout, and that of a review is the PR's
    case "$RM_BRANCH" in
      review-*[!0-9]* | review-) ;;
      review-*) S_STOP="" ;;
    esac
    if [ -n "$S_STOP" ]; then
      dev_hook "$RM_BRANCH" "$RM_PATH" "$S_STOP" || dev_die 4 "WT_STOP failed" "worktree: $RM_PATH" "Nothing was removed"
      dev_rm_guard
    fi
    dev_run_left "$RM_PATH" end
  fi

  # The sessions first: what runs in them holds the folder. Looked up again, as a
  # tmux server that restarted during the hooks gives the same ids to others
  dev_rm_panes
  dev_rm_say_panes Closing
  dev_bg_rm end
  if [ -n "$RM_SESSIONS" ]; then
    while IFS= read -r name; do tmux kill-session -t "${name%%:*}" || failed="$failed session ${name#*:};"; done <<< "$RM_SESSIONS"
    dev_session_saved
    closed="Its tmux session was closed already"
  fi
  if [ -n "$RM_BRANCH" ]; then
    path="$(dev_session_elsewhere "$(dev_session_name "$RM_BRANCH")" "$RM_PATH")"
    [ -z "$path" ] || dev_say "The tmux session $(dev_session_name "$RM_BRANCH") stays: it was opened in" "$path"
  fi
  # Something may have been written until the last program ended
  if [ "$OPT_force" != true ] && dev_rm_loses; then
    dev_die 1 "$DEV_WHY" "worktree: $RM_PATH" "It came while the worktree was being removed, so that and its branch stay" ${closed:+"$closed"}
  fi
  if [ -d "$RM_PATH" ] && [ "$RM_BROKEN" = false ] && [ -n "$S_NAME" ] && [ -n "${WT_BEFORE_DONE:-}" ] &&
    [ "$(dev_task_state "$RM_PATH")" != "$task" ]; then
    dev_rm_save "The worktree stays" # .task/ has changed since it was saved
  fi
  [ -n "$RM_TIP" ] || dev_rm_tip
  if [ "$RM_GONE" = false ] && ! dev_rm_away; then failed="$failed worktree $RM_PATH;"; fi
  if [ -n "$RM_BRANCH" ] && [ -z "$failed" ] && git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$RM_BRANCH"; then
    if dev_base && [ "$RM_BRANCH" = "$S_BASE" ]; then
      dev_say "The branch $RM_BRANCH stays: it is the base branch of the repository"
    else
      git -C "$DEV_MAIN" branch -q -D "$RM_BRANCH" >&2 || failed="$failed branch $RM_BRANCH;"
    fi
  fi
  if [ -n "$RM_AWAY" ]; then
    rm -rf "$RM_AWAY"
    # The folder may survive that, when something still writes in it
    [ ! -e "$RM_AWAY" ] || failed="$failed folder $RM_AWAY;"
  fi
  [ -z "$failed" ] || dev_die 1 "Not everything could be removed. Left:$failed" "The same command again goes on with it"
  dev_rm_forget "$RM_BRANCH" "$RM_PATH"
  [ "$OPT_force" != true ] || [ -z "$RM_TIP" ] ||
    dev_say "Its last commit was $RM_TIP" "To have it back: git -C $(dev_quote "$DEV_MAIN") branch $(dev_quote "${RM_BRANCH:-back}") $RM_TIP"
  dev_rm_result removed
}

# dev_rm_save <what stays> — run WT_BEFORE_DONE; its failure stops the removal, also with --force
dev_rm_save() {
  dev_hook "$RM_BRANCH" "$RM_PATH" "$WT_BEFORE_DONE" ||
    dev_die 4 "WT_BEFORE_DONE failed" "worktree: $RM_PATH" "$1, and --force does not change that: repair what it names"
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
  local list branch lock path tip number note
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
    if dev_session_own "$(dev_sessions_in "$path" "$(dev_session_name "$branch")")"; then
      dev_rm_result kept "this command runs in its tmux session"
      continue
    fi
    if dev_bg_find "$branch" "$path"; then
      dev_bg_look
      if dev_bg_own; then DEV_WHY="this command runs in its background session"; elif dev_bg_busy; then DEV_WHY="its background session $DEV_WHY"; else DEV_WHY=""; fi
      if [ -n "$DEV_WHY" ]; then
        dev_rm_result kept "$DEV_WHY"
        continue
      fi
    fi
    if [ -d "$path" ] && dev_files_lost "$path" "$branch"; then
      dev_rm_result kept "$DEV_WHY"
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
            dev_rm_result kept "$DEV_WHY"
            continue
            ;;
          *)
            DEV_RM_ARG=""
            dev_die 1 "GitHub did not answer about $DEV_WHY" "review: $branch" "Nothing was removed"
            ;;
        esac
        ;;
    esac
    FINISHED+=("$branch")
    KEPT_BY+=("$tip")
  done <<< "$list"
  # What an earlier --finished has left, when git no longer lists its worktree
  for note in "$DEV_COMMON"/dev/removing-*; do
    dev_rm_note "$note" && [ "$NOTE_ASKED" = --finished ] && ! dev_record path "$NOTE_PATH" || continue
    dev_rm_same || ! git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$NOTE_BRANCH" || continue
    FINISHED+=("$NOTE_BRANCH")
    KEPT_BY+=("")
  done
  DEV_RM_ARG=""
}

# dev_rm_finished — dev worktree rm --finished: show, ask in a terminal, remove
dev_rm_finished() {
  local i code worst=0 answer dry="$OPT_dry_run"
  command -v gh > /dev/null 2>&1 || dev_die 1 "--finished needs gh (GitHub CLI)" "Nothing was removed"
  dev_repo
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
# dev worktree rm <branch|path>... [--force] [--dry-run] | dev worktree rm --finished [--yes] [--dry-run]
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
    [ -s "$DEV_ERROR" ] || printf '%s\n' "$out" | jq -s . # one document: the error or the list
    return $code
  fi
  "$@"
}
