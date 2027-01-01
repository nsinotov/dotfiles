# shellcheck shell=bash
# Sourced by tools/dev — the only place that asks GitHub for dev status
#
# All readers share one file, $STATUS_CACHE, which is replaced in one step:
#   {version, login, at, tried, missing, error, parts: {mine, asked, reviewed, commented, assigned, named, branches}}
# at is the time from which all of it is, null when GitHub has never answered. tried is when it was
# asked last, and missing whether it then left a part without an answer, or an address that is in
# no answer before either: then it is asked again after STATUS_PAUSE, whatever at is. mine to
# assigned are searches over all repositories of the user. named holds the PRs and issues of tasks
# and reviews by the address that was asked for; what it leads to may have another one, as of a
# renamed repository. branches holds the address of the PR of a task that does not name one, which
# is in named too. Both hold addresses in lower case, as the remotes of a checkout give them; only
# a url is as GitHub writes it. null means that GitHub has none, and one that it has never answered
# is not there. Titles, states, names and times are asked for, never the text of an issue, a PR or
# a comment. How an answer and the old cache become the new one, also when a part is missing, is in
# lib/dev/status-merge.jq.
#
# GitHub counts what a question may find, not what it finds: a list inside each thread of each PR
# of a page of 50 costs 50 points, though there are ten threads. So the searches ask for no list
# in a thread or a review, and a second question asks for those by their ids, 100 for a point.

STATUS_CACHE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/dev/github.json"
STATUS_LOCK="${STATUS_CACHE%/*}/lock-github"
STATUS_CACHE_VERSION=4
STATUS_FRESH=300 # seconds until GitHub is asked again
STATUS_PAUSE=60 # seconds without a question after one that was not answered, or not as a whole
STATUS_PATIENCE=10 # seconds to wait for another dev that asks; it mostly needs five

# For jq: sound($version) — whether this is a cache of this version whose parts have their form.
# Any other fault in it is found when the rules fail (dev_cmd_status)
# shellcheck disable=SC2016  # variables of jq
STATUS_SOUND='def sound($version): def time: type == "string" and (try (fromdateiso8601 | true) catch false);
    type == "object" and .version == $version and (.at | . == null or time) and (.tried | time) and (.missing | type == "boolean")
    and all(.parts["mine", "asked", "reviewed", "commented", "assigned"]; . == null or type == "array") and all(.parts["named", "branches"]; type == "object");'

STATUS_ISSUE='fragment issue on Issue { __typename number title url state
  parent { number title url parent { number title url parent { number title url } } } }'
STATUS_LIGHT='fragment light on PullRequest { __typename number title url state isDraft isCrossRepository createdAt mergedAt closedAt headRefName
  author { login __typename }
  timelineItems(last: 100, itemTypes: [REVIEW_REQUESTED_EVENT]) { nodes { ... on ReviewRequestedEvent { createdAt
    requestedReviewer { __typename ... on User { login } ... on Team { slug } } } } }
  closingIssuesReferences(first: 5) { nodes { ...issue } } }'
STATUS_FULL='fragment full on PullRequest { ...light mergeable mergeStateStatus reviewDecision
  reviewRequests(first: 20) { nodes { requestedReviewer { __typename ... on User { login } ... on Bot { login } ... on Team { slug } } } }
  latestOpinionatedReviews(first: 20) { nodes { state submittedAt author { login __typename } } }
  reviews(last: 100) { totalCount nodes { id state submittedAt author { login __typename } reactionGroups { viewerHasReacted } } }
  comments(last: 100) { totalCount nodes { createdAt author { login __typename } reactionGroups { viewerHasReacted } } }
  reviewThreads(last: 100) { totalCount nodes { id isResolved resolvedBy { login } } }
  commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state contexts(first: 50) { nodes { __typename
    ... on CheckRun { conclusion completedAt } ... on StatusContext { state createdAt } } } } } } } }'
STATUS_COMMENTS='fragment some on Node { ... on PullRequestReview { comments(first: 1) { totalCount nodes { replyTo { id } } } }
  ... on PullRequestReviewThread { comments(last: 20) { totalCount nodes { createdAt author { login __typename } reactionGroups { viewerHasReacted } } } } }'

# ----
# status_gh <query> [<cursor>] — one question to GitHub, its pages from the cursor on as a list
status_gh() {
  (
    cd "$HOME" && unset GH_REPO || exit 1
    DEV_TTY=false GH_PROMPT_DISABLED=1 # also at a terminal it gets its time, as nobody sees what it waits for
    export GH_PROMPT_DISABLED
    dev_limit 30 gh api graphql --paginate --slurp -f query="$1" ${2:+-f endCursor="$2"} < /dev/null
  )
}

# status_pages <part> — ask the query <part>.q of STATUS_ASK. All pages that came go to
# <part>.out as one list, and the first line that gh said of a failure to <part>.err
status_pages() {
  local file="$STATUS_ASK/$1" cursor="" next code until=$((SECONDS + 30))
  : > "$file.pages"
  : > "$file.err"
  while :; do
    status_gh "$(cat "$file.q")" "$cursor" > "$file.page" 2> "$file.said"
    code=$?
    cat "$file.page" >> "$file.pages"
    if [ "$code" = 124 ]; then
      # Without a word of dev_limit it was not the time: a Ctrl-C at the terminal has reached it.
      # What dev_limit says holds the query
      grep -q '^dev: no answer within' "$file.said" || : > "$STATUS_ASK/ended"
      echo "no answer within ${DEV_LIMIT:-30} seconds" > "$file.said"
    fi
    [ "$code" = 0 ] || [ -s "$file.err" ] || grep -v '^[[:space:]]*$' "$file.said" | head -n 1 | cut -c 1-200 > "$file.err"
    # gh goes no further after a page with an error, though it may be about a single hit
    next=""
    [ "$code" = 0 ] || next="$(jq -r '.[-1] | select((.errors | length) > 0) | .data.found.pageInfo | select(.hasNextPage) | .endCursor // empty' "$file.page" 2> /dev/null)"
    [ -n "$next" ] && [ "$next" != "$cursor" ] && [ "$SECONDS" -lt "$until" ] || break
    cursor="$next"
  done
  jq -cs 'add' "$file.pages" > "$file.out" 2> /dev/null || echo null > "$file.out"
}

# status_search <fragment> <fragment texts> <search> — the query of a search
status_search() {
  printf 'query($endCursor: String) { viewer { login } found: search(type: ISSUE, first: 50, after: $endCursor, query: "%s is:open archived:false sort:updated-desc") {
    pageInfo { hasNextPage endCursor } nodes { ...%s } } } %s' "$3" "$1" "$2"
}

# ----
# status_wanted <collected> — what tasks and reviews need to know of GitHub, as
# {urls: [...], branches: [{key, owner, name, branch, started}]}, addresses in lower case
status_wanted() {
  jq -c '
    def address: select(. != null) | ascii_downcase | select(test("^https://github[.]com/[a-z0-9._-]+/[a-z0-9._-]+/(issues|pull)/[0-9]{1,9}$"));
    def repo: select(. != null and test("^[a-z0-9._-]+/[a-z0-9._-]+$"));
    (.repos | map({key: .path, value: .slugs[0]}) | from_entries) as $slugs
    | [.tasks[] | select(.phase != "dropped" and (.exists or (.open | not)))
        | .slug = ((.pr // "" | ascii_downcase | capture("^https://github[.]com/(?<s>[^/]+/[^/]+)/") | .s) // $slugs[.repo])] as $tasks
    | {urls: ([$tasks[] | (.pr | address), (select(.exists and (.issue // 0) > 0) | .issue as $n | .slug | repo | "https://github.com/\(.)/issues/\($n)" | address)]
          + [.repos[] | .slugs[0] as $s | .worktrees[].prs[] as $n | $s | repo | "https://github.com/\(.)/pull/\($n)" | address] | unique),
       branches: ([$tasks[] | select(.exists and .pr == null and (.branch // "") != "") | .branch as $b | .started as $at | .slug | repo
          | {key: "\(.) \($b)", owner: (split("/")[0]), name: (split("/")[1]), branch: $b, started: $at}] | unique_by(.key))}' <<< "$1"
}

# status_named <wanted> — the query for these. What was merged stays merged, so it is asked
# once. By number, as GitHub finds nothing by an address in lower case or an old one. Of a
# branch more than one PR, as strangers may have one of the same name in their forks
status_named() {
  jq -r --arg fragments "$STATUS_ISSUE $STATUS_LIGHT $STATUS_FULL" --slurpfile old "$STATUS_ASK/old" '
    ($old[0].parts.named // {}) as $known
    | [(.urls | to_entries[] | select($known[.value].state != "MERGED" or $known[.value].__typename != "PullRequest") | (.value | split("/")) as $p
          | "u\(.key): repository(owner: \($p[3] | tojson), name: \($p[4] | tojson)) { it: issueOrPullRequest(number: \($p[6])) { ...full ...issue } }"),
       (.branches | to_entries[] | "b\(.key): repository(owner: \(.value.owner | tojson), name: \(.value.name | tojson)) {
          pullRequests(headRefName: \(.value.branch | tojson), first: 5, orderBy: {field: CREATED_AT, direction: DESC}) { totalCount nodes { ...full } } }")]
    | if length == 0 then empty else "query { viewer { login } \(join(" ")) } \($fragments)" end' <<< "$1"
}

# status_comments — what the rules need of the comments in threads and reviews of the open PRs that
# were found, as a line for each question: {ids, query}. That are the threads which are not
# resolved, and those of others which somebody else has resolved; and the reviews that only
# comment, which speak for themselves only when they have no comment on a line. GitHub takes 100
# ids in a list, and answers 500 in two to three seconds
status_comments() {
  jq -s -c --arg fragment "$STATUS_COMMENTS" '
    ([.[] | arrays | .[].data.viewer.login? | select(. != null)] | first) as $me
    | [.. | objects | select(.__typename == "PullRequest" and .state == "OPEN") | (.author.login == $me) as $mine
        | (.reviews.nodes[]? | select(.state == "COMMENTED")), (.reviewThreads.nodes[]? | select(.isResolved != true or ($mine or .resolvedBy.login == $me | not))) | .id]
    | unique | range(0; length; 500) as $i | .[$i:$i + 500]
    | [range(0; length; 100) as $i | .[$i:$i + 100]]
    | {ids: .,
      query: "query { viewer { login } \(to_entries | map("n\(.key): nodes(ids: \(.value)) { ...some }") | join(" ")) } \($fragment)"}'
}

# ----
# status_stale <wanted> — whether GitHub has to be asked: there is no sound cache, it is too
# old or from the future, or a task has come whose PR or issue it does not know. When something is
# missing only the pause counts
status_stale() {
  [ -s "$STATUS_CACHE" ] || return 0
  [ "$(jq -r --argjson wanted "$1" --argjson version "$STATUS_CACHE_VERSION" --argjson fresh "$STATUS_FRESH" --argjson pause "$STATUS_PAUSE" "$STATUS_SOUND"'
    sound($version) and if .missing then now - (.tried | fromdateiso8601) | . >= 0 and . < $pause
      else (now - (.at | fromdateiso8601) | . >= -60 and . < $fresh)
      and (.parts.named as $named | all($wanted.urls[]; . as $u | $named | has($u)))
      and (.parts.branches as $branches | all($wanted.branches[].key; . as $k | $branches | has($k))) end
    ' "$STATUS_CACHE" 2> /dev/null)" != true ]
}

# status_lock — take the lock of the cache. Another dev that has it asks GitHub: this one waits
# for its answer, but not for long, as there may be none. Status 1 when the other one is still at it
status_lock() {
  local me tries=0
  me="$(dev_process $$)" || status_no "ps does not show this process, so no lock can be taken"
  while ! dev_lock_take "$STATUS_LOCK" "$me"; do
    tries=$((tries + 1))
    [ "$tries" -le $((STATUS_PATIENCE * 5)) ] || return 1
    sleep 0.2
  done
}

# status_release — remove what a refresh of this dev has next to the cache: its file, and its
# lock, also one that it had for the moment of taking over that of a dead process. All of it is
# known by the number of this dev, so it can be called by the refresh and by dev itself, at any
# moment and twice, and takes nothing away from another dev
status_release() {
  local lock
  rm -f "${STATUS_CACHE%/*}/new-$$"
  for lock in "$STATUS_LOCK" "$STATUS_LOCK".over.*; do
    case "$(readlink "$lock")" in "$$".*) rm -f "$lock" ;; esac
  done
}

# ----
# status_refresh <wanted> — ask GitHub and replace the cache, one dev at a time. It runs in the
# background (status_start) and gives back its lock and file when it ends. A signal may come twice,
# from the terminal to the whole group and from status_stop, and cut that short: so status_stop does
# it once more when the refresh has ended. A Ctrl-Z suspends only dev: the refresh ignores it, and so
# does what it starts, else it would keep the lock from every other dev. What GitHub did not
# answer is noted in the cache. Status 1 when that is as it was, with the reason in the file
# STATUS_DIR/reason
status_refresh() {
  local wanted="$1" part light full searches="mine asked reviewed commented assigned named" comments="" count=0 line from=$SECONDS
  STATUS_ASK="$STATUS_DIR/ask" STATUS_NEW="${STATUS_CACHE%/*}/new-$$"
  trap '' TSTP
  trap 'exit 1' TERM HUP # so that it cleans up as after any other end, and not in the middle of a command
  trap status_release EXIT
  mkdir -p "$STATUS_ASK"
  mkdir -p "${STATUS_CACHE%/*}" 2> /dev/null
  [ -w "${STATUS_CACHE%/*}" ] || status_no "cannot write to ${STATUS_CACHE%/*}"
  status_lock || status_no "another dev status still asks it; this is its last answer"
  rm -f "${STATUS_CACHE%/*}"/new-* # of a dev that was killed: only the one with the lock writes there
  status_stale "$wanted" || exit 0
  command -v gh > /dev/null 2>&1 || status_no "gh is not on the PATH"
  jq -c --argjson version "$STATUS_CACHE_VERSION" "$STATUS_SOUND"' select(sound($version))' "$STATUS_CACHE" > "$STATUS_ASK/old" 2> /dev/null || : > "$STATUS_ASK/old"
  light="$STATUS_ISSUE $STATUS_LIGHT" full="$STATUS_ISSUE $STATUS_LIGHT $STATUS_FULL"
  status_search full "$full" "is:pr author:@me" > "$STATUS_ASK/mine.q"
  status_search light "$light" "is:pr review-requested:@me" > "$STATUS_ASK/asked.q"
  status_search full "$full" "is:pr reviewed-by:@me -author:@me" > "$STATUS_ASK/reviewed.q"
  status_search full "$full" "is:pr commenter:@me -author:@me" > "$STATUS_ASK/commented.q"
  status_search some 'fragment some on Issue { number url }' "is:issue assignee:@me" > "$STATUS_ASK/assigned.q"
  status_named "$wanted" > "$STATUS_ASK/named.q"
  for part in $searches; do
    if [ -s "$STATUS_ASK/$part.q" ]; then
      status_pages "$part" &
    else # false: there was nothing to ask
      echo false > "$STATUS_ASK/$part.out"
      : > "$STATUS_ASK/$part.err"
    fi
  done
  wait
  # Thirty seconds for both rounds, but five at least for this one
  DEV_LIMIT="${DEV_LIMIT:-$((SECONDS - from > 25 ? 5 : 30 - SECONDS + from))}"
  while IFS= read -r line; do
    [ -n "$line" ] || continue # there are none
    part="comments$((count += 1))"
    comments="$comments $part"
    jq -r .query <<< "$line" > "$STATUS_ASK/$part.q"
    jq -c .ids <<< "$line" > "$STATUS_ASK/$part.ids"
    status_pages "$part" &
  done <<< "$(for part in $searches; do cat "$STATUS_ASK/$part.out"; done | status_comments)"
  wait
  # That is no failure of GitHub to be noted
  [ ! -e "$STATUS_ASK/ended" ] || status_no "the question was ended by a signal"
  for part in $searches $comments; do
    [ -e "$STATUS_ASK/$part.ids" ] || echo null > "$STATUS_ASK/$part.ids"
    jq -c --arg part "$part" --rawfile error "$STATUS_ASK/$part.err" --slurpfile ids "$STATUS_ASK/$part.ids" \
      '{key: $part, value: {pages: ., error: ($error | rtrimstr("\n")), ids: $ids[0]}}' "$STATUS_ASK/$part.out"
  done > "$STATUS_ASK/answers"
  umask 077 # readable only by the user
  jq -s -c --argjson version "$STATUS_CACHE_VERSION" --argjson wanted "$wanted" --slurpfile old "$STATUS_ASK/old" \
    'from_entries | {version: $version, now: (now | floor | todateiso8601), wanted: $wanted, old: $old[0], answers: .}' "$STATUS_ASK/answers" |
    jq -c -f "$DEV_ROOT/lib/dev/status-merge.jq" > "$STATUS_NEW" && [ -s "$STATUS_NEW" ] || status_no "its answer could not be read"
  mv -f "$STATUS_NEW" "$STATUS_CACHE" || status_no "cannot write to ${STATUS_CACHE%/*}"
}
status_no() {
  printf '%s' "$1" > "$STATUS_DIR/reason"
  exit 1
}
