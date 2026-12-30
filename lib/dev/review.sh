# shellcheck shell=bash
# Sourced by tools/dev — the worktree of a review: somebody else's files, only to be read

# ----
# dev_mark <worktree> Issue|Prs|Told [<value>] — print, or set, what the review of
# a set of PRs keeps in the git config of its own worktree: the issue it started
# from, all PRs that were ever in the set, and those its agent was given. Numbers,
# separated by spaces; nothing is printed for a worktree without it. A value that
# cannot be written (a lock left behind) is said, and stops nothing
dev_mark() {
  if [ $# -gt 2 ]; then
    git -C "$1" config --worktree "dev.review$2" "$3" ||
      dev_say "Cannot record dev.review$2 = $3 in the git config of $1" \
        "Run this command again once git can write there, before you remove finished reviews"
  else
    git -C "$1" config --worktree --get "dev.review$2" 2> /dev/null
  fi
}

# ----
# dev_review_prs <worktree> <branch review-<n>> — the numbers of the PRs under
# review, a line each: those of its mark, or the PR n when it has none. Nothing,
# with status 1, for a mark that does not tell them
dev_review_prs() {
  local prs
  prs="$(dev_mark "$1" Prs)"
  [ -n "$prs$(dev_mark "$1" Issue)" ] || prs="${2#review-}"
  case "$prs" in '' | *[!0-9\ ]*) return 1 ;; esac
  printf '%s\n' "$prs" | tr -s ' ' '\n' | sed '/^$/d'
}

# ----
# dev_review_ended <worktree> <branch> — whether none of its PRs is open any more;
# status 1 when one is, or may be, with the reason in DEV_WHY; status 2, and the
# PR in DEV_WHY, when GitHub did not answer
dev_review_ended() {
  local n state prs open=""
  if ! prs="$(dev_review_prs "$1" "$2")"; then
    DEV_WHY="the PRs of its set are not recorded (dev.reviewPrs)"
    return 1
  fi
  for n in $prs; do
    DEV_WHY="pull request $n"
    state="$(dev_gh pr view "$n" --json state --jq .state)" || return 2
    case "$state" in MERGED | CLOSED) ;; *) open="${open:+$open, }$n" ;; esac
  done
  [ -n "$open" ] || return 0
  DEV_WHY="its PR is open"
  [ -z "$(dev_mark "$1" Prs)" ] || DEV_WHY="open PRs of its set: $open"
  return 1
}

# ----
# dev_marked <issues> <PRs> — find the open review that is marked with one of the
# issues; without issues, the one whose set has one of the PRs. Sets MARK_BRANCH
# and MARK_PATH, empty when there is none. Two are never a guess
dev_marked() {
  local list branch lock path key=Issue value n
  MARK_BRANCH="" MARK_PATH=""
  [ -n "$1" ] || key=Prs
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  while IFS=$'\t' read -r branch lock path; do
    case "$branch" in review-*) ;; *) continue ;; esac
    value=" $(dev_mark "$path" $key) "
    for n in ${1:-$2}; do
      case "$value" in *" $n "*) ;; *) continue ;; esac
      [ -z "$MARK_BRANCH" ] || dev_die 4 "Two open reviews have these PRs" "$MARK_PATH" "$path" \
        "Go on in one of them by its PR: $(dev_command review "${MARK_BRANCH#review-}")" "Nothing was created"
      MARK_BRANCH="$branch" MARK_PATH="$path"
      break
    done
  done <<< "$list"
}

# ----
# dev_forward <branch> <tip> <name of the tip> — a local branch behind the tip
# moves forward to it; one that has gone another way is left to the user
dev_forward() {
  local tip
  tip="$(git -C "$DEV_MAIN" rev-parse -q --verify "refs/heads/$1")"
  [ -n "$tip" ] && [ "$tip" != "$2" ] || return 0
  if git -C "$DEV_MAIN" merge-base --is-ancestor "$tip" "$2"; then
    git -C "$DEV_MAIN" update-ref "refs/heads/$1" "$2" "$tip" ||
      dev_die 1 "Cannot move $1 forward to $3" "Nothing was created"
  elif ! git -C "$DEV_MAIN" merge-base --is-ancestor "$2" "$tip"; then
    dev_die 4 "$1 and $3 have diverged" "It cannot move fast-forward; compare them:" \
      "git -C $(dev_quote "$DEV_MAIN") log --oneline --left-right $1...$3" "Nothing was created"
  fi
}

# ----
# dev_review_config [<worktree>] — a review has somebody else's files. Its own git
# config keeps two things off there, whoever runs git, also later: git hooks, and
# symbolic links, which could lead the agent out of the folder to files of the
# user (CLAUDE.md -> ~/notes); git writes them as text files with the path, and
# its status stays clean. Without an argument it only makes sure that each
# worktree can have its own config (extensions.worktreeConfig in the repository's
# local config, turned on once). A main repo whose core.bare or core.worktree
# would then apply to every worktree is refused
dev_review_config() {
  local key
  if [ "$(git -C "$DEV_MAIN" config --local --bool extensions.worktreeConfig)" != true ]; then
    if [ "$(git -C "$DEV_MAIN" config --local --bool core.bare)" = true ] ||
      [ -n "$(git -C "$DEV_MAIN" config --local core.worktree)" ]; then
      dev_die 4 "The main repo sets core.bare or core.worktree" "$DEV_MAIN" \
        "A review needs extensions.worktreeConfig, which would apply them to every worktree" "Nothing was created"
    fi
    git -C "$DEV_MAIN" config --local extensions.worktreeConfig true ||
      dev_die 1 "Cannot turn on extensions.worktreeConfig in the main repo" "$DEV_MAIN" "Nothing was created"
  fi
  [ -n "${1:-}" ] || return 0
  for key in core.hooksPath=/dev/null core.symlinks=false; do
    [ "$(git -C "$1" config --worktree "${key%%=*}")" = "${key#*=}" ] ||
      git -C "$1" config --worktree "${key%%=*}" "${key#*=}" ||
      dev_die 1 "Cannot set $key in the review worktree" "$1" "Remove it before you use it"
  done
  dev_review_links "$1"
}

# ----
# dev_review_links <worktree> — links of the PR that are still there, as in a
# review made before they were turned off, become text files. One that was
# changed there would make the worktree dirty: it stays, and is named
dev_review_links() {
  local entry path left=""
  while IFS= read -r -d '' entry; do
    path="${entry#*$'\t'}"
    case "$entry" in 120000*) ;; *) continue ;; esac
    [ -L "$1/$path" ] || continue
    if git -C "$1" diff --quiet HEAD -- ":(literal)$path" && rm "$1/$path" &&
      git -C "$1" checkout-index -q -f -- "$path" && [ ! -L "$1/$path" ]; then
      continue
    fi
    left="$left $path"
  done < <(git -C "$1" ls-files -s -z)
  [ -z "$left" ] || dev_say "Symbolic links that were changed in this review stay links:$left" "worktree: $1" \
    "Through them the agent can reach files outside the folder"
}

# ----
# dev_review_make <PR> <branch> — the worktree DEV_WT of the review, from the PR's
# head, also of a fork: no env files, no install, no WT_AFTER_NEW, no git hook, no
# symbolic link, no upstream. Needs dev_locate. The head is fetched by its hash:
# FETCH_HEAD would be that of any git that fetches there at the same moment
dev_review_make() {
  local head
  head="$(dev_origin ls-remote origin "refs/pull/$1/head" 2> /dev/null)"
  head="${head%%[[:space:]]*}"
  [ -n "$head" ] && dev_origin fetch -q --no-write-fetch-head origin "$head" >&2 ||
    dev_die 1 "Cannot fetch pull request $1 from origin" "Nothing was created"
  dev_forward "$2" "$head" "$head"
  dev_review_config
  # The worktree's own config does not exist yet, so the checkout gets it directly
  if git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$2"; then
    set -- "$DEV_WT" "$2"
  else
    set -- --no-track -b "$2" "$DEV_WT" "$head"
  fi
  git -C "$DEV_MAIN" -c core.hooksPath=/dev/null -c core.symlinks=false worktree add -q "$@" >&2 ||
    dev_die 1 "git could not make the worktree of the review" "$DEV_WT" "Nothing was installed or run"
  dev_review_config "$DEV_WT"
}

# ----
# dev_review_behind <PR> — after a review was opened again: whether the PR has commits
# that its folder has not, in REVIEW_BEHIND. They are only named: the agent may be at
# work there, and its notes speak of the code it has read
dev_review_behind() {
  local head
  REVIEW_BEHIND=false
  head="$(dev_origin ls-remote origin "refs/pull/$1/head" 2> /dev/null)" || return 0
  head="${head%%[[:space:]]*}"
  [ -n "$head" ] && ! git -C "$DEV_WT" merge-base --is-ancestor "$head" HEAD 2> /dev/null || return 0
  REVIEW_BEHIND=true
  dev_say "Pull request $1 has new commits, and this review still has the code of before" "$DEV_WT" \
    "To take them: git -C $(dev_quote "$DEV_WT") fetch origin refs/pull/$1/head && git -C $(dev_quote "$DEV_WT") reset --keep $head"
}
