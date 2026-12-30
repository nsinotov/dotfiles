# shellcheck shell=bash
# Sourced by tools/dev — the worktree of a review: somebody else's files, only to
# be read. dev ls and dev rm use dev_review_prs; the rest is for dev review

# ----
# dev_review_prs <worktree> <branch review-<n>> — the numbers of the PRs under
# review, a line each. A review of several has them in the worktree's own git
# config (dev.reviewPrs, spaces between); without that mark it is the PR n
dev_review_prs() {
  local prs
  prs="$(git -C "$1" config --worktree --get dev.reviewPrs 2> /dev/null)"
  case "$prs" in '' | *[!0-9\ ]*) prs="${2#review-}" ;; esac
  printf '%s\n' "$prs" | tr -s ' ' '\n' | sed '/^$/d'
}

# ----
# dev_review_ended <worktree> <branch> — whether none of its PRs is open any more;
# status 1 when one is, 2 when GitHub did not answer
dev_review_ended() {
  local n state
  for n in $(dev_review_prs "$1" "$2"); do
    state="$(dev_gh pr view "$n" --json state --jq .state)" || return 2
    case "$state" in MERGED | CLOSED) ;; *) return 1 ;; esac
  done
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
# symbolic link, no upstream. Needs dev_locate. The head is asked by its name:
# FETCH_HEAD would be that of any git that fetches there at the same moment
dev_review_make() {
  local head
  head="$(git -C "$DEV_MAIN" ls-remote origin "refs/pull/$1/head" 2> /dev/null)"
  head="${head%%[[:space:]]*}"
  [ -n "$head" ] && git -C "$DEV_MAIN" fetch -q origin "refs/pull/$1/head" >&2 &&
    git -C "$DEV_MAIN" cat-file -e "$head^{commit}" ||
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
