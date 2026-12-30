# shellcheck shell=bash
# Sourced by tools/dev — what GitHub knows, through gh. No title, body or comment
# of an issue or PR is ever read into the shell, only numbers, states and names

# ----
# dev_gh <args> — gh in the main checkout, whose origin tells it the repository;
# GH_REPO of the caller would name another one
dev_gh() { (cd "$DEV_MAIN" && unset GH_REPO && dev_limit 60 gh "$@" < /dev/null); }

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
      ! dev_origin fetch -q origin "refs/pull/$number/head" < /dev/null; then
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

# dev_gh_failed <what gh could not do> — stop; what gh printed says why
dev_gh_failed() { dev_die 1 "gh could not $1" "Is gh signed in? See: gh auth status" "Nothing was created"; }

# ----
# dev_me — set DEV_ME to the login gh is signed in with; status 1 when it is unknown
dev_me() {
  [ -n "${DEV_ME:-}" ] || DEV_ME="$(dev_gh api user --jq .login)"
  [ -n "$DEV_ME" ]
}

# ----
# dev_number <word> — set NUM to the number of an issue or PR in the word: 42,
# #42, or its address with any tail (/files, #discussion_r5, ?w=1), whose repo, as
# host/owner/repo in lower case, goes to NUM_REPO. Both stay empty for a word that
# is none; status 1 for an address of GitHub that is not one of those
dev_number() {
  local low
  NUM="" NUM_REPO=""
  # A sentence is no number, whatever it starts with
  case "$1" in *[[:space:]]*) return 0 ;; esac
  low="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  low="${low#http://}"
  low="${low#https://}"
  low="${low#www.}"
  case "$low" in
    */issues/[0-9]* | */pull/[0-9]*)
      NUM_REPO="${low%%/issues/[0-9]*}"
      NUM_REPO="${NUM_REPO%%/pull/[0-9]*}"
      NUM="${low#"$NUM_REPO"/*/}"
      NUM="${NUM%%[/?#]*}"
      ;;
    *) NUM="${low#\#}" ;;
  esac
  case "$NUM" in
    '' | *[!0-9]*) NUM="" NUM_REPO="" ;;
    *) return 0 ;;
  esac
  case "$low" in github.com/*) return 1 ;; esac
}

# dev_outsider <what> <login> <association> <url> — refuse what is by an author
# outside the repository, unless the user has decided to take it
dev_outsider() {
  [ "$T_ANY" != true ] || return 0
  dev_die 4 "$1 is by an author outside the repo" "$2 ($3)" "$4" \
    "An agent would read it as its task. Only the user, who has read it, decides to take it: --any-author"
}

# ----
# dev_authors <what> <api path>... — refuse when a comment or review at one of the
# paths (issues/<n>/comments, pulls/<n>/reviews, pulls/<n>/comments) is by an
# author outside the repo: the agent reads them too. Among reviews and review
# comments an author of GitHub's type Bot does not count (the login does not tell:
# Copilot has no [bot] in it). Only their association, type, login and link are
# read, never their text
dev_authors() {
  local what="$1" api_path kind bots authors author type login url
  shift
  [ "$T_ANY" != true ] || return 0
  for api_path; do
    case "$api_path" in
      */reviews) kind="A review" bots=true ;;
      pulls/*) kind="A review comment" bots=true ;;
      *) kind="A comment" bots=false ;;
    esac
    authors="$(dev_gh api "repos/{owner}/{repo}/$api_path" --paginate \
      --jq '.[] | "\(.author_association) \(.user.type) \(.user.login) \(.html_url)"')" ||
      dev_gh_failed "read the comments and reviews of $what"
    while read -r author type login url; do
      case "$bots:$type:$author" in
        true:Bot:* | *: | *:OWNER | *:MEMBER | *:COLLABORATOR) ;;
        *) dev_outsider "$kind on $what" "$login" "$author" "$url" ;;
      esac
    done <<< "$authors"
  done
}

# ----
# dev_issue <n> [<repo of its address>] — read an issue or PR and set IS_WHAT (its
# name in messages), IS_PULL, IS_URL and IS_LOGIN. Refused: another repo's, a closed
# issue, and an author of it or of a comment from outside. Title and body never
# reach the shell. Issues and pull requests share their numbers
dev_issue() {
  local n="$1" out state author address
  if ! out="$(dev_gh api "repos/{owner}/{repo}/issues/$n" \
    --jq '[.html_url, .state, .author_association, .user.login] | join(" ")' 2>&1)"; then
    printf '%s\n' "$out" >&2
    case "$out" in *"HTTP 404"*) dev_die 3 "This repository has no issue or PR $n" "$DEV_MAIN" "Nothing was created" ;; esac
    dev_gh_failed "read issue $n"
  fi
  # gh may add a notice of its own to the line that was asked for
  read -r IS_URL state author IS_LOGIN <<< "$(printf '%s\n' "$out" | grep '^http' | head -n 1)"
  case "$IS_URL" in
    */issues/"$n") IS_WHAT="Issue $n" IS_PULL=false ;;
    */pull/"$n") IS_WHAT="Pull request $n" IS_PULL=true ;;
    *) dev_die 1 "GitHub gave no issue or pull request $n" "Nothing was created" ;;
  esac
  address="${IS_URL#https://}"
  address="$(printf '%s' "${address%/*/*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  [ -z "${2:-}" ] || [ "$2" = "$address" ] ||
    dev_die 4 "Not an issue or PR of this project's repo" "expected: $IS_URL" "Nothing was created"
  [ "$IS_PULL" = true ] || [ "$state" = open ] || dev_die 4 "Issue $n is $state" "$IS_URL" "Nothing was created"
  case "$author" in
    OWNER | MEMBER | COLLABORATOR) ;;
    *) dev_outsider "$IS_WHAT" "$IS_LOGIN" "$author" "$IS_URL" ;;
  esac
  dev_authors "$IS_WHAT" "issues/$n/comments"
}

# ----
# dev_pull — after dev_issue for a PR: set PR_BRANCH, PR_FORK, whether that branch is in
# a fork, and PR_OWN, whether it is the user's own. One that is merged or closed is refused
dev_pull() {
  local info state n="${IS_URL##*/}"
  info="$(dev_gh pr view "$n" --json state,headRefName,isCrossRepository \
    --jq '[.state, (.isCrossRepository == true | tostring), .headRefName] | join(" ")')" ||
    dev_gh_failed "read pull request $n"
  read -r state PR_FORK PR_BRANCH <<< "$info"
  [ "$state" = OPEN ] ||
    dev_die 4 "$IS_WHAT is $(printf '%s' "$state" | tr '[:upper:]' '[:lower:]')" "$IS_URL" "It is not opened again"
  dev_me || dev_gh_failed "tell who you are"
  PR_OWN=false
  [ "$IS_LOGIN" != "$DEV_ME" ] || PR_OWN=true
}

# ----
# dev_linked <issue> — the PRs GitHub links to an issue, a line each, lowest number
# first: <number> closes|mentions <state> <login> <association> <url>; one that
# closes it mostly mentions it too, and then comes with closes first. Before them
# "0 older <n>" when there are more references than the 100 that were read
dev_linked() {
  local out
  out="$(dev_gh api graphql -F owner='{owner}' -F repo='{repo}' \
    -F n="$1" -f query='query($owner: String!, $repo: String!, $n: Int!) {
      repository(owner: $owner, name: $repo) { issue(number: $n) {
        closedByPullRequestsReferences(first: 50, includeClosedPrs: false) { nodes { ...pr } }
        timelineItems(last: 100, itemTypes: [CROSS_REFERENCED_EVENT]) { filteredCount
          nodes { ... on CrossReferencedEvent { source { ...pr } } } } } } }
      fragment pr on PullRequest { number state url authorAssociation author { login } }' \
    --jq 'def pr($how): "\(.number) \($how) \(.state) \(.author.login) \(.authorAssociation) \(.url)";
      .data.repository.issue
      | (.timelineItems | .filteredCount - (.nodes | length) | select(. > 0) | "0 older \(.)"),
        (.closedByPullRequestsReferences.nodes[] | select(.state == "OPEN") | pr("closes")),
        (.timelineItems.nodes[].source | select(.number) | pr("mentions"))')" || return 1
  printf '%s\n' "$out" | LC_ALL=C sort -u | sort -s -n -k 1,1
}
