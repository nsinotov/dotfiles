# shellcheck shell=bash
# Sourced by tools/dev — the only place that asks GitHub for dev status
#
# All readers share one file, $STATUS_CACHE, which is replaced in one step:
#   {version, login, at, error, parts: {mine, asked, reviewed, commented, assigned, named, branches}}
# mine to assigned are searches over all repositories of the user. named holds the PRs and
# issues of tasks and reviews by their address, and branches the PR of a task that does not
# name one; null there means that GitHub was asked and has none. When a search fails, its
# part stays as it was and "at" is the time of that one. Titles, states, names and times are
# asked for, never the text of an issue, a PR or a comment.

STATUS_CACHE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/dev/github.json"
STATUS_CACHE_VERSION=1
STATUS_FRESH=300 # seconds until the cache is asked for again

STATUS_ISSUE='fragment issue on Issue { __typename number title url state
  parent { number title url parent { number title url parent { number title url } } } }'
STATUS_LIGHT='fragment light on PullRequest { __typename number title url state isDraft createdAt mergedAt closedAt headRefName
  author { login __typename }
  timelineItems(last: 100, itemTypes: [REVIEW_REQUESTED_EVENT]) { nodes { ... on ReviewRequestedEvent { createdAt
    requestedReviewer { __typename ... on User { login } ... on Team { slug } } } } }
  closingIssuesReferences(first: 5) { nodes { ...issue } } }'
STATUS_FULL='fragment full on PullRequest { ...light mergeable mergeStateStatus reviewDecision
  reviewRequests(first: 20) { nodes { requestedReviewer { __typename ... on User { login } ... on Bot { login } ... on Team { slug } } } }
  latestOpinionatedReviews(first: 20) { nodes { state submittedAt author { login __typename } } }
  reviews(last: 50) { nodes { state submittedAt author { login __typename } reactionGroups { viewerHasReacted }
    comments(first: 1) { totalCount nodes { replyTo { id } } } } }
  comments(last: 50) { nodes { createdAt author { login __typename } reactionGroups { viewerHasReacted } } }
  reviewThreads(last: 100) { totalCount nodes { isResolved resolvedBy { login }
    comments(last: 20) { nodes { createdAt author { login __typename } reactionGroups { viewerHasReacted } } } } }
  commits(last: 1) { nodes { commit { committedDate statusCheckRollup { state contexts(first: 50) { nodes { __typename
    ... on CheckRun { conclusion completedAt } ... on StatusContext { state createdAt } } } } } } } }'

# ----
# status_gh <query> — one question to GitHub, all its pages as a list. Also at a terminal it
# gets its time, as nobody sees what it waits for
status_gh() {
  (
    cd "$HOME" && unset GH_REPO || exit 1
    DEV_TTY=false GH_PROMPT_DISABLED=1
    export GH_PROMPT_DISABLED
    dev_limit 30 gh api graphql --paginate --slurp -f query="$1" < /dev/null
  )
}

# status_search <fragment> <fragment texts> <search> — the query of a search
status_search() {
  printf 'query($endCursor: String) { viewer { login } found: search(type: ISSUE, first: 50, after: $endCursor, query: "%s is:open archived:false sort:updated-desc") {
    pageInfo { hasNextPage endCursor } nodes { ...%s } } } %s' "$3" "$1" "$2"
}

# ----
# status_wanted <collected> — what tasks and reviews need to know of GitHub, as
# {urls: [...], branches: [{key, owner, name, branch}]}
status_wanted() {
  jq -c '
    def address: select(. != null and test("^https://github[.]com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/(issues|pull)/[0-9]+$"));
    def repo: select(. != null and test("^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$"));
    (.repos | map({key: .path, value: .slugs[0]}) | from_entries) as $slugs
    | [.tasks[] | select(.phase != "dropped" and (.exists or (.open | not)))
        | .slug = ((.pr // "" | capture("^https://github[.]com/(?<s>[^/]+/[^/]+)/") | .s | ascii_downcase) // $slugs[.repo])] as $tasks
    | {urls: ([$tasks[] | (.pr | address), (select(.exists and (.issue // 0) > 0) | .issue as $n | .slug | repo | "https://github.com/\(.)/issues/\($n)")]
          + [.repos[] | .slugs[0] as $s | .worktrees[].prs[] as $n | $s | repo | "https://github.com/\(.)/pull/\($n)"] | unique),
       branches: ([$tasks[] | select(.exists and .pr == null and (.branch // "") != "") | .branch as $b | .slug | repo
          | {key: "\(.) \($b)", owner: (split("/")[0]), name: (split("/")[1]), branch: $b}] | unique)}' <<< "$1"
}

# status_named <wanted> — the query for these. What was merged stays merged, so it is asked once
status_named() {
  jq -r --arg fragments "$STATUS_ISSUE $STATUS_LIGHT $STATUS_FULL" --slurpfile old "$STATUS_OLD" '
    ($old[0].parts.named // {}) as $known
    | (.urls | map(select($known[.].state != "MERGED" or $known[.].__typename != "PullRequest"))) as $urls
    | [($urls | to_entries[] | "u\(.key): resource(url: \(.value | tojson)) { ...full ...issue }"),
       (.branches | to_entries[] | "b\(.key): repository(owner: \(.value.owner | tojson), name: \(.value.name | tojson)) {
          pullRequests(headRefName: \(.value.branch | tojson), first: 1, orderBy: {field: CREATED_AT, direction: DESC}) { nodes { ...full } } }")]
    | if length == 0 then empty else "query { viewer { login } \(join(" ")) } \($fragments)" end' <<< "$1"
}

# ----
# status_stale <wanted> — whether GitHub has to be asked: there is no cache of this version,
# it is too old or from the future, or a task has come whose PR or issue it does not know
status_stale() {
  [ -s "$STATUS_CACHE" ] || return 0
  [ "$(jq -r --argjson wanted "$1" --argjson version "$STATUS_CACHE_VERSION" --argjson fresh "$STATUS_FRESH" '
    (.parts.named // {}) as $named | (.parts.branches // {}) as $branches
    | .version == $version and (.at | type) == "string" and (now - (.at | fromdateiso8601) | . >= -60 and . < $fresh)
      and all($wanted.urls[]; . as $u | $named | has($u)) and all($wanted.branches[].key; . as $k | $branches | has($k))
    ' "$STATUS_CACHE" 2> /dev/null)" != true ]
}

# ----
# status_refresh <wanted> — ask GitHub and replace the cache. One dev at a time: another one
# waits for it, and then finds the cache fresh. A subshell, which gives its lock back itself.
# Status 1 with the reason on stdout when nothing of GitHub could be had or written
status_refresh() (
  local wanted="$1" dir part pid pids=() full light error tmp
  DEV_ERROR="" # what stops dev_lock is a source that failed, not the result of the call
  DEV_COMMON="${STATUS_CACHE%/*/*}"
  mkdir -p "${STATUS_CACHE%/*}" && dev_lock github 2> /dev/null || { echo "cannot write to ${STATUS_CACHE%/*}"; exit 1; }
  status_stale "$wanted" || exit 0
  command -v gh > /dev/null 2>&1 || { echo "gh is not on the PATH"; exit 1; }
  dir="$(mktemp -d)" || exit 1
  trap 'rm -rf "$dir"; dev_end' EXIT
  STATUS_OLD="$dir/old"
  # Also of an older version, whose parts would not be what they are now
  jq --argjson version "$STATUS_CACHE_VERSION" 'select(.version == $version)' "$STATUS_CACHE" > "$STATUS_OLD" 2> /dev/null || : > "$STATUS_OLD"
  light="$STATUS_ISSUE $STATUS_LIGHT" full="$STATUS_ISSUE $STATUS_LIGHT $STATUS_FULL"
  status_search full "$full" "is:pr author:@me" > "$dir/mine.q"
  status_search light "$light" "is:pr review-requested:@me" > "$dir/asked.q"
  status_search full "$full" "is:pr reviewed-by:@me -author:@me" > "$dir/reviewed.q"
  status_search full "$full" "is:pr commenter:@me -author:@me" > "$dir/commented.q"
  status_search some 'fragment some on Issue { number url }' "is:issue assignee:@me" > "$dir/assigned.q"
  status_named "$wanted" > "$dir/named.q"
  for part in mine asked reviewed commented assigned named; do
    [ -s "$dir/$part.q" ] || continue
    status_gh "$(cat "$dir/$part.q")" > "$dir/$part.out" 2> "$dir/$part.err" &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid"; done
  for part in mine asked reviewed commented assigned named; do
    [ -s "$dir/$part.q" ] || { echo '[]' > "$dir/$part.out" && continue; }
    # gh fails for any error in an answer. A search needs all of its pages without one; of the
    # addresses one may be gone or closed to the user, which says nothing of the others.
    # jq 1.6 takes no input for a yes
    if [ -s "$dir/$part.out" ] && jq -e --arg part "$part" 'type == "array" and length > 0 and all(.[]; .data.viewer.login != null)
        and (.[-1].data.found.pageInfo.hasNextPage != true) and all(.[].errors[]?; $part == "named" and .path != null)' "$dir/$part.out" > /dev/null 2>&1; then
      jq -e 'all(.[].errors[]?; .type == "NOT_FOUND")' "$dir/$part.out" > /dev/null || cat "$dir/$part.err" > "$dir/partly"
      : > "$dir/$part.err"
    else
      echo "$part"
      echo '[]' > "$dir/$part.out"
    fi
  done > "$dir/failed"
  error="$(cat "$dir"/*.err 2> /dev/null | grep -v '^[[:space:]]*$' | head -n 1 | cut -c 1-200)"
  if [ "$(wc -l < "$dir/failed")" -ge "${#pids[@]}" ]; then
    echo "${error:-GitHub did not answer}"
    exit 1
  fi
  tmp="$(mktemp "${STATUS_CACHE%/*}/new-XXXXXX")" || { echo "cannot write to ${STATUS_CACHE%/*}"; exit 1; }
  if jq -n -c --argjson version "$STATUS_CACHE_VERSION" --argjson wanted "$wanted" --arg error "$error" --arg partly "$(head -n 1 "$dir/partly" 2> /dev/null | cut -c 1-200)" --rawfile failed "$dir/failed" \
    --slurpfile old "$STATUS_OLD" --slurpfile mine "$dir/mine.out" --slurpfile asked "$dir/asked.out" --slurpfile reviewed "$dir/reviewed.out" \
    --slurpfile commented "$dir/commented.out" --slurpfile assigned "$dir/assigned.out" --slurpfile named "$dir/named.out" '
    ($failed | split("\n") | map(select(. != ""))) as $failed
    | ($old[0].parts // {}) as $before
    | def part($name; $pages): if $failed | index([$name]) then $before[$name] else [$pages[0][].data.found.nodes[] | select(. != null and . != {})] end;
    ($named[0][0].data // {}) as $got
    | ($wanted.urls | map(select($before.named[.].state != "MERGED" or $before.named[.].__typename != "PullRequest"))) as $urls
    | ([$wanted.branches | to_entries[] | {key: .value.key, value: ($got["b\(.key)"].pullRequests.nodes[0] // null)}]) as $branches
    | (if $failed | index(["named"]) then {named: $before.named, branches: $before.branches}
       else {named: (($wanted.urls | map({key: ., value: $before.named[.]}) | from_entries)
            + ($urls | to_entries | map({key: .value, value: $got["u\(.key)"]}) | from_entries)
            + ($branches | map(select(.value) | {key: .value.url, value: .value}) | from_entries)),
          branches: ($branches | map(.value |= (.url // null)) | from_entries)} end) as $names
    | {version: $version, login: ([$mine, $asked, $reviewed, $commented, $assigned, $named | .[0][0].data.viewer.login | select(. != null)] | first),
       at: (if ($failed | length) > 0 and $old[0].at then $old[0].at else now | floor | todateiso8601 end),
       error: (if ($failed | length) > 0 then "not everything was answered (\($failed | join(", "))): \($error)" elif $partly != "" then "some PRs or issues of tasks were not answered: \($partly)" else null end),
       parts: ({mine: part("mine"; $mine), asked: part("asked"; $asked), reviewed: part("reviewed"; $reviewed),
         commented: part("commented"; $commented), assigned: part("assigned"; $assigned)} + $names)}' > "$tmp" && [ -s "$tmp" ]; then
    mv -f "$tmp" "$STATUS_CACHE" # mktemp has made it readable only by the user
  else
    rm -f "$tmp"
    echo "the answer of GitHub could not be read"
    exit 1
  fi
)
