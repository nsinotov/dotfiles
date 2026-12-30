# shellcheck shell=bash
# Sourced by tools/dev — what GitHub knows, through gh. No title, body or comment
# of an issue or PR is ever read into the shell, only numbers, states and names

# ----
# dev_gh <args> — gh in the main checkout, whose origin tells it the repository
dev_gh() { (cd "$DEV_MAIN" && gh "$@" < /dev/null); }

# ----
# dev_in_merged_pr <branch> <commit> — whether the commit is in a merged PR of the
# branch: it is the last one of the PR, or one before it. Else status 1 with the
# reason in DEV_WHY; status 2 when GitHub did not answer
dev_in_merged_pr() {
  local heads number head missing=false unfetched=false
  heads="$(dev_gh pr list --head "$1" --state merged --json number,headRefOid \
    --jq '.[] | "\(.number) \(.headRefOid)"')" || return 2
  DEV_WHY="no merged PR"
  [ -n "$heads" ] || return 1
  while read -r number head; do
    # That commit may exist only on GitHub (made on the PR's page, its branch
    # deleted after a squash merge), but the PR's own ref keeps it
    if ! git -C "$DEV_MAIN" cat-file -e "$head^{commit}" 2> /dev/null &&
      ! git -C "$DEV_MAIN" fetch -q origin "refs/pull/$number/head" < /dev/null; then
      unfetched=true
      continue
    fi
    if [ "$head" = "$2" ] ||
      git -C "$DEV_MAIN" merge-base --is-ancestor "$2" "$head" 2> /dev/null; then
      return 0
    elif ! git -C "$DEV_MAIN" cat-file -e "$head^{commit}" 2> /dev/null; then
      missing=true
    fi
  done <<< "$heads"
  DEV_WHY="commits that are not in its merged PR"
  [ "$missing" = false ] || DEV_WHY="the last commit of its merged PR is not on origin"
  [ "$unfetched" = false ] || DEV_WHY="the last commit of its merged PR could not be fetched from origin"
  return 1
}
