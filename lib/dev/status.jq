# ===========================================
# The rules of `dev status`: what waits for the user, what goes on, whom the user waits for
# ===========================================
# A pure function of what lib/dev/status.sh has collected, so test/dev-status.sh checks it
# with recorded data. Runs on jq 1.6. Arguments:
#   $format   json or text
#   $tty      true at a terminal: the text then holds the questions of agents, which
#             leave neither by --json nor by a pipe, as a session of another account may read it
#   $color    true for colours
#   $width    columns of the terminal, 0 for no limit
#
# Input: {now, scope: {kind: all|project|repository, project, path}, sources: [{name, ok, error}],
#   repos: [{path, project, slugs, worktrees: [{path, branch, prs}], records: [{path, id, conversation, state, account}]}],
#   tasks: [<file of a task> + {exists, questions}], sessions: [<entry of claude agents> + {account}],
#   github: the cache of lib/dev/status-github.sh, or null}

def clean: gsub("[\\p{Cc}\\p{Cf}]+"; " ");
def low: ascii_downcase;
def slug_of_url: (capture("^https://github[.]com/(?<s>[^/]+/[^/]+)/") | .s | low) // null; # as the slugs of a checkout
def within($dir): . == $dir or startswith($dir + "/");
def newest: map(select(. != null)) | max;
def reason($code; $text; $since): {code: $code, text: $text, since: $since};
def names: map(select(. != null)) | unique | join(", ");

# ------------------------------------
# One pull request
# ------------------------------------
def bot: .author.__typename == "Bot";
def by($me): .author.login == $me;
def reacted: any(.reactionGroups[]?; .viewerHasReacted);
def nodes_of($key): .[$key].nodes // [];
# A review without comments on lines says something as a whole, as a comment of the
# conversation does. One that starts with a reply is only the answer in a thread
def whole: .state == "COMMENTED" and .comments.totalCount == 0;
def only_reply: .state == "COMMENTED" and ((.comments.nodes[0].replyTo // null) != null);
def talk: nodes_of("comments") + (nodes_of("reviews") | map(select(whole) | .createdAt = .submittedAt));
def last_person: map(select(bot | not)) | last;

# The comments of people on the user's own PR that wait for an answer
def unanswered($me):
  (nodes_of("comments") | map(select(by($me)) | .createdAt) | newest) as $mine
  | (nodes_of("reviewThreads") | map(select(.isResolved | not) | nodes_of("comments") | last_person
      | select(. != null and (by($me) or reacted | not))))
    + (talk | map(select((bot or by($me) or reacted | not) and ($mine == null or .createdAt > $mine))));

def bot_threads: nodes_of("reviewThreads") | map(select((.isResolved | not) and (nodes_of("comments") | length > 0 and all(bot)))) | length;

def reviewers: nodes_of("reviewRequests") | map(.requestedReviewer | .login // .slug // "somebody GitHub does not name");
def opinions($state): nodes_of("latestOpinionatedReviews") | map(select(.state == $state and (bot | not)));
# What was not read and may hide something, as GitHub is asked only for the newest. What is older
# than a word of the user ($spoke) is answered or seen
def unread($key): .[$key].totalCount > (nodes_of($key) | length);
def unread_since($key; $time; $spoke): unread($key) and (nodes_of($key)[0] | getpath([$time])) > $spoke; # null comes before any text
def cuts($spoke; hides): [
    (if unread_since("comments"; "createdAt"; $spoke) then "comments" else empty end),
    (if unread_since("reviews"; "submittedAt"; $spoke) then "reviews" else empty end),
    (if unread("reviewThreads") then "threads" else empty end),
    (if any(nodes_of("reviewThreads")[]; unread("comments") and hides) then "comments of a thread" else empty end)];
def checks: nodes_of("commits")[0].commit.statusCheckRollup;
def checks_failed: checks.state | IN("FAILURE", "ERROR");
def checks_run: checks.state | IN("PENDING", "EXPECTED");
def mergeable: .mergeStateStatus | IN("CLEAN", "HAS_HOOKS", "UNSTABLE");
def failed_since: checks.contexts.nodes // []
  | map(select((.conclusion // .state) | IN("FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED"))
    | .completedAt // .createdAt | select(. != null)) | min;

# own($me) — of a PR of the user {waits: why it waits for the user, theirs: for whom the user waits,
# comments: how many wait, notes: what else to say, cuts: what was not read}
def own($me):
  unanswered($me) as $open | reviewers as $asked
  | (opinions("CHANGES_REQUESTED") | map(select(.author.login as $l | $asked | index([$l]) == null))) as $changes
  | opinions("APPROVED") as $yes
  | (.reviewDecision == "APPROVED" or (.reviewDecision == null and ($yes | length) > 0 and ($changes | length) == 0)) as $approved
  | ("approved" + ($yes | map(.author.login) | names | if . == "" then "" else " by \(.)" end)) as $approval
  | ([ (if ($changes | length) > 0 then reason("changes_requested"; "changes requested by \($changes | map(.author.login) | names)"; $changes | map(.submittedAt) | min) else empty end),
      (if ($open | length) > 0 then reason("comment"; "\($open | length) unanswered comment\(if ($open | length) > 1 then "s" else "" end) by \($open | map(.author.login // "ghost") | names)"; $open | map(.createdAt) | min) else empty end),
      (if checks_failed then reason("ci_failed"; "CI failed"; failed_since) else empty end),
      (if .mergeable == "CONFLICTING" then reason("conflict"; "conflicts with its base branch"; null) else empty end) ]) as $blocks
  | (if checks_run then [reason("ci"; "CI runs"; nodes_of("commits")[0].commit.committedDate)] else [] end) as $ci
  | (if ($blocks | length) > 0 or ($ci | length) > 0 then []
     elif .isDraft then [reason("draft"; "a draft, to be marked as ready"; null)]
     elif $approved then
       [reason(if mergeable then "ready" else "approved" end; $approval
         + (if mergeable then ", ready to merge"
            elif .mergeStateStatus == "BEHIND" then ", but behind its base branch"
            elif .mergeStateStatus == "BLOCKED" then ", but GitHub does not allow the merge yet" else "" end);
         $yes | map(.submittedAt) | newest)]
     elif ($asked | length) > 0 then []
     elif mergeable then [reason("ready"; "ready to merge, no review is asked for or required"; null)]
     elif (nodes_of("latestOpinionatedReviews") + nodes_of("reviews") | any((bot or by($me)) | not)) then [reason("ask_again"; "it still needs a review, and nobody is asked"; null)]
     else [reason("ask_review"; "nobody is asked to review it"; null)] end) as $next
  | {waits: ($blocks + $next), comments: (($open | length) + ($changes | length)),
     theirs: ($ci + (if ($asked | length) > 0 and .isDraft != true then [reason("review"; "waits for the review of \($asked | names)";
         nodes_of("timelineItems") | map(.createdAt) | newest)] else [] end)),
     notes: [(if ($approved or ($yes | length) > 0) and ($next | any(.code == "ready" or .code == "approved") | not) then $approval else empty end),
       # GitHub works it out after each change of the base branch, and only when it is asked
       (if .mergeable == "UNKNOWN" or .mergeStateStatus == "UNKNOWN" then "GitHub does not know yet whether it can be merged" else empty end),
       (bot_threads | select(. > 0) | "\(.) open thread\(if . > 1 then "s" else "" end) of bots")],
     cuts: cuts(nodes_of("comments") | map(select(by($me)) | .createdAt) | newest; (.isResolved | not) and (nodes_of("comments") | last_person) == null)};

# others($me) — the same for a PR of somebody else. One that the user has approved is done, until
# a review is asked for again
def others($me):
  (nodes_of("reviews") | map(select(by($me) and (only_reply | not)) | .submittedAt)) as $reviews
  | ([(nodes_of("comments")[] | select(by($me)) | .createdAt), $reviews[]] | newest) as $spoke
  | .author as $author
  | (opinions("APPROVED") | any(by($me))) as $approved
  | (if $approved then [] else [nodes_of("reviewThreads")[] | nodes_of("comments") as $all | select(any($all[]; by($me)))
        | select(.isResolved != true or .resolvedBy.login != $me)
        | ($all | last_person) | select(. != null and (by($me) or reacted | not)) | select(.createdAt > ($spoke // ""))]
     + [talk[] | select($spoke != null and .author.login == $author.login and .createdAt > $spoke and (bot or reacted | not))] end) as $answers
  | {waits: ([ (if .asked then reason("review_requested"; "your review is asked for" + (if .isDraft then ", though it is a draft" else "" end);
            nodes_of("timelineItems") | map(select(.requestedReviewer.login == $me) | .createdAt) | newest) else empty end),
        (if ($answers | length) > 0 then reason("answer"; "\($answers | map(.author.login // "ghost") | names) answered you"; $answers | map(.createdAt) | min) else empty end) ]),
     theirs: (if $approved or ($author.__typename == "Bot") or ($spoke == null) then []
       else [reason("author"; "waits for \($author.login // "ghost")"; $spoke)] end),
     comments: ($answers | length), notes: [], approved: $approved,
     cuts: (if $approved then [] else cuts($spoke; (any(nodes_of("comments")[]; by($me)) | not) and .resolvedBy.login != $me) end)};

# ------------------------------------
# Sessions
# ------------------------------------
# One that dev has not started, in the words of lib/dev/background.sh. A session in a
# terminal or in tmux has no state, only a status
def session_state:
  if .pid == null then
    if .state == "blocked" then "waiting" elif .state == "done" or .state == "stopped" or .state == "failed" then .state else "ended" end
  elif .state == "blocked" or .status == "waiting" then "waiting"
  elif .state == "failed" and .status != "busy" then "failed"
  elif .status == "busy" or (.state == "working" and .status != "idle") then "working"
  elif .status == null and .state == null then "unknown"
  else "idle" end;
def session_rank: {working: 0, starting: 1, waiting: 2, failed: 3, unknown: 4, paused: 5, idle: 6, done: 6}[.state] // 7;
def goes: .state == "working" or .state == "starting";

# ------------------------------------
# The list
# ------------------------------------
. as $in
| ($in.github // {}) as $gh
| ($gh.login // null) as $me
# Each PR once, by its address in lower case, as GitHub writes an address as its owner does and a
# checkout in lower case. That of a renamed repository leads to the new one ($moved). What a
# search has found is newer than what was asked by name
| ($gh.parts // {}) as $parts
| ([$parts.named // {} | to_entries[] | select(.value != null) | {key: (.key | low), value: (.value.url | low)}] | from_entries) as $moved
| def address: if . == null then null else low | $moved[.] // . end;
  ([$parts.named[]? | select(. != null) | {key: (.url | low), value: .}]) as $named
| (reduce (($parts.asked[]? | .asked = true), $parts.reviewed[]?, $parts.commented[]?, $parts.mine[]?) as $p ($named | map(select(.value.__typename == "PullRequest")) | from_entries;
    ($p.url | low) as $u | .[$u] = (.[$u] // {}) + $p + {listed: true})
  | map_values(if .state == "OPEN" then .facts = (if .author.login == $me then own($me) else others($me) end) else . end)) as $prs
| ($named | map(select(.value.__typename == "Issue")) | from_entries) as $issues
| ($in.repos | map(.worktrees[] as $w | {key: $w.path, value: ($w + {repo: .path})}) | from_entries) as $worktrees
| ($in.repos | map(.slugs[] as $s | {key: $s, value: .}) | reverse | from_entries) as $by_slug
| ($in.repos | map({key: .path, value: .}) | from_entries) as $by_path
| ($in.sources | any((.name | startswith("Claude")) and (.ok | not))) as $claude_silent

# What a repository is for an entry, by its folder or else by its address
| def repository($path; $slug):
    ($by_path[$path // ""] // $by_slug[$slug // ""]) as $r
    | {project: ($r.project // null), repository: {slug: ($slug // $r.slugs[0] // null), path: ($r.path // $path)}};
  def issue_url($slug; $n): if $slug == null or ($n // 0) == 0 then null else "https://github.com/\($slug)/issues/\($n)" end;
  def epics: [recurse(.parent // empty)] | .[1:] | reverse | map({number, title: .title, url});
  def issue_out: if . == null then null else {number, title: .title, url} end;
  def pr_out: {number, title: .title, url, draft: (.isDraft // false), state: (.state | low)};

# Sessions, each with the worktree it is in. What dev has noted of its own ones decides
([$in.repos[].records[]]) as $records
| ([ $records[] | {path, id, state, account, kind: "background", title: null} ]
   + [ $in.sessions[] | . as $s
      | select(any($records[]; (.id != "" and .id == $s.id) or (.conversation != "" and .conversation == $s.sessionId)) | not)
      | {path: .cwd, id: (.id // null), state: session_state, account, kind: (.kind // "interactive"), title: .name,
         since: (if .startedAt then (.startedAt / 1000 | floor | todateiso8601) else null end)} ]
   | map(. as $s | .worktree = ([$worktrees | keys[] | select(. as $w | $s.path // "" | within($w))] | max_by(length) // null))) as $sessions
# The one that decides, with the states of the others in the same worktree
| def session_in($path): ($sessions | map(select($path != null and .worktree == $path)) | sort_by(session_rank)
      | if length > 0 then .[0] + {others: map(.state)[1:]} else null end)
    // (if $claude_silent then {state: "unknown"} else {state: "none"} end);
  def session_out: if .state == "none" then null else {state, id: (.id // null), account: (.account // null), kind: (.kind // null)} end;
  def session_waits:
    if .state == "waiting" then [reason("agent_asks"; "the agent asks you"; null)]
    elif any(.others[]?; . == "waiting") then [reason("agent_asks"; "another agent there asks you"; null)]
    elif .state == "failed" then [reason("agent_failed"; "the agent stopped with an error"; null)] else [] end;

# place(session; waits; theirs; work) — the group by the first thing that holds: an agent at work, what
# waits for the user, a pause, what is not known, whom the user waits for
def place($session; $waits; $theirs; $work):
    if $session | goes then {group: "in_progress", state: "working", reasons: ([reason("agent_works"; $work; null)] + $waits + $theirs)}
    elif $session.state == "paused" then {group: "in_progress", state: "paused", reasons: ([reason("paused"; "paused, dev resume lets it go on"; null)] + $waits + $theirs)}
    elif ($waits | length) > 0 then {group: "waits_for_you", reasons: ($waits + $theirs),
      state: (if any($waits[]; .code == "ci_failed" or .code == "agent_failed") then "failed"
        elif $waits[0].code == "ready" then "ready" else "waiting" end)}
    elif ($theirs | length) > 0 then {group: "you_wait_for", state: "waiting_for_others", reasons: $theirs}
    else null end;

# Tasks: one for each PR, the newest file, as a worktree that was moved has several
($in.tasks | map(select(.phase != "dropped") | . + {slug: ((.pr // "" | slug_of_url) // $by_path[.repo].slugs[0] // null)}
    | .pr = (.pr // ((.slug // "") as $s | .branch as $b | $parts.branches["\($s) \($b)"] // null) | address))
  | map(select(.exists or (.open | not) and .pr != null))
  | group_by(.pr // .worktree) | map(max_by([.updated, .exists]))) as $tasks
| ([$tasks[] | . as $t | (if .pr then $prs[.pr] else null end) as $pr
    | session_in(if .exists then .worktree else null end) as $s
    | $issues[issue_url(.slug; .issue) | address // ""] as $issue
    | $pr.facts as $facts
    | ((if .open then
          if $pr.state == "MERGED" then [reason("never_accepted"; "its PR is merged, but the task was never accepted"; $pr.mergedAt)]
          elif $pr.state == "CLOSED" then [reason("never_accepted"; "its PR is closed, but the task is still open"; $pr.closedAt)]
          elif (.waiting // "") | startswith("waits for your answer") then
            [reason("question"; if $tty then "asks: " + (.waiting | sub("^waits for your answer: *"; "")) elif (.questions // 0) > 1 then "\(.questions) questions wait for your answer" else "a question waits for your answer" end; .updated)]
          elif .waiting and ($s | goes | not) then [reason("phase"; "the \(.phase) waits for you"; .updated)]
          elif ($s.state | IN("unknown", "paused", "waiting", "failed")) or ($s | goes) then [] # said by its session
          else [reason("agent_idle"; if $s.state == "idle" or $s.state == "done" then "the agent has ended its turn" else "no agent works on it" end; .updated)] end
        elif .pr == null then [reason("no_pr"; "accepted, but it has no PR yet"; .updated)]
        else [] end)) as $own
    | (if .open | not then
         if .pr != null and ($pr == null) then {unseen: true, prs_url: .pr}
         elif $pr != null and $pr.state != "OPEN" then {over: true}
         else place($s | if .state == "paused" then {state: "none"} else . end; ($s | session_waits) + $own + ($facts.waits // []); $facts.theirs // []; "the agent works") end
       else place($s; ($s | session_waits) + $own + ($facts.waits // [] | map(select(.code != "draft"))); $facts.theirs // []; "the agent works, in the phase \(.phase)")
         // {group: "in_progress", state: "unknown", reasons: [reason("unknown"; "what its agent does is not known"; null)]} end) as $place
    | select($place != null) | $place + repository(.repo; .slug)
      + {kind: "task", title: ($pr.title // $issue.title // .title),
         issue: ((if $issue then $issue else (if (.issue // 0) > 0 then {number: .issue, title, url: issue_url($t.slug; .issue)} else $pr.closingIssuesReferences.nodes[0] end) end) | issue_out),
         epics: (($issue // $pr.closingIssuesReferences.nodes[0] // {}) | epics),
         prs: (if $pr and $pr.url then [$pr | pr_out] else [] end), notes: ($facts.notes // []),
         task: {phase, accepted: (.open | not), questions: (.questions // null), updated}, worktree: (if .exists then .worktree else null end), session: ($s | session_out)}]) as $task_entries
| ($task_entries | map(select(.over or .unseen | not))) as $of_tasks
| ($task_entries | map(select(.unseen) | .prs_url)) as $unseen
# GitHub has said that there is none; of the others it has not said anything yet
| ($unseen | map(select(. as $url | $parts.named // {} | has($url)))) as $none

# Reviews, by their worktree review-<n>; those whose PRs are all closed are over
| ([$in.repos[] | . as $r | .worktrees[] | .path as $path | select(.branch // "" | test("^review-[0-9]+$"))
    | session_in(.path) as $s
    | ([.prs[] | "https://github.com/\($r.slugs[0])/pull/\(.)" | address]) as $urls
    | ([$urls[] | $prs[.] | select(. != null)]) as $known
    | ($known | map(select(.state == "OPEN"))) as $open
    | select(($open | length) > 0 or ($known | length) < ($urls | length) or ($urls | length) == 0)
    | ($open | map(.facts)) as $facts
    | ([$facts[].waits[]] | group_by(.code) | map(min_by(.since // "9"))) as $waits
    | any($facts[]; .approved) as $approved
    | (($s | session_waits) + $waits) as $all
    | ([$facts[].theirs[]] | group_by(.code) | map(max_by(.since))) as $theirs
    | place($s; if ($all | length) == 0 and ($theirs | length) == 0 and ($approved | not) and $s.state != "unknown"
          then [reason("review_idle"; if $s.state == "idle" or $s.state == "done" then "the agent has ended its turn" else "no agent works on the review" end; null)] else $all end;
        $theirs; "the agent reviews")
      // (if $s.state == "unknown" and ($approved | not) then {group: "in_progress", state: "unknown", reasons: [reason("unknown"; "what its agent does is not known"; null)]} else empty end)
    | . + repository($r.path; $r.slugs[0])
      + {kind: "review", title: (($open[0].title // "review \($urls | map(split("/") | last) | join(", "))")),
         issue: ($open[0].closingIssuesReferences.nodes[0] | issue_out), epics: ($open[0].closingIssuesReferences.nodes[0] // {} | epics),
         prs: ($open | map(pr_out)), notes: (if ($waits | length) > 0 and ($s.state == "idle" or $s.state == "done") then ["its agent has ended its turn"] else [] end), task: null, worktree: $path, session: ($s | session_out), urls: $urls}]) as $of_reviews

# The other PRs; a session in the worktree of its branch belongs to it
| ([$of_tasks[], $of_reviews[] | (.prs[].url | low), (.urls // [])[]]) as $taken
| ([$prs[] | select(.state == "OPEN" and .listed) | select(.url | low as $u | $taken | index([$u]) == null)
    | (.url | slug_of_url) as $slug | .headRefName as $branch | (.author.login == $me) as $mine
    | ([$by_slug[$slug].worktrees[]? | select($mine and .branch == $branch) | .path] | first) as $wt
    | (if $wt then session_in($wt) else {state: "none"} end) as $s
    | .facts as $facts
    | place($s | if .state == "unknown" or .state == "paused" then {state: "none"} else . end; ($s | session_waits) + $facts.waits; $facts.theirs; "the agent works") as $place
    | select($place != null)
    | $place + repository(null; $slug)
      + {kind: (if $mine then "pr" else "review" end), title: .title, issue: (.closingIssuesReferences.nodes[0] | issue_out),
         epics: (.closingIssuesReferences.nodes[0] // {} | epics), prs: [pr_out], notes: $facts.notes, task: null, worktree: $wt, session: ($s | session_out),
         quiet: ($mine and .isDraft and $facts.comments == 0 and ($s.state | IN("working", "starting", "waiting", "failed") | not))}]) as $of_prs

# A session of nothing above is listed while it works or asks
| ([$of_tasks[], $of_reviews[], $of_prs[] | .worktree | select(. != null)]) as $shown
| ([$sessions[] | select(.state | IN("working", "starting", "waiting")) | select(.worktree == null or (.worktree as $w | $shown | index([$w]) == null))
    | . as $s | (if .worktree then $worktrees[.worktree].repo
        else ([$in.repos[].path | select(. as $r | $s.path // "" | within($r))] | max_by(length)) end) as $repo
    | place($s; $s | session_waits; []; "the agent works") + repository($repo; null)
      + {kind: "session", title: (.title // ($s.path // "" | split("/") | last)), issue: null, epics: [], prs: [], notes: [], task: null,
         worktree: .worktree, session: session_out}
    | if .repository.path == null and .repository.slug == null then .repository = null else . end]) as $of_sessions

| def in_scope:
    if $in.scope.kind == "all" then true
    elif $in.scope.kind == "project" then .project == $in.scope.project
    else .repository.path == $in.scope.path
      or (.repository.slug as $s | $s != null and ($by_path[$in.scope.path].slugs // [] | index([$s]) != null)) end;
  def order: {waits_for_you: 0, in_progress: 1, you_wait_for: 2}[.group];
  def kind_order: {task: 0, pr: 1, review: 2, session: 3}[.kind];

([$of_tasks[], $of_reviews[], $of_prs[], $of_sessions[]] | map(select(in_scope)
    | .since = .reasons[0].since
    | .reasons |= map({code, text, since}))) as $all
| ($all | map(select(.quiet | not) | del(.quiet, .urls)) | sort_by([order, kind_order, .since // "9", .title])) as $entries
| ($all | map(select(.quiet)) | group_by(.repository.slug)
    | map({project: .[0].project, repository: .[0].repository.slug, count: length,
        url: "https://github.com/\(.[0].repository.slug)/pulls?q=is%3Apr+is%3Aopen+author%3A%40me+draft%3Atrue"})) as $drafts
| ([$all[] | .issue.url // empty] + [$prs[] | select(.state == "OPEN" and .author.login == $me) | .closingIssuesReferences.nodes[]?.url] | map(low)) as $started
| (if $parts.assigned == null then null else
    ([$parts.assigned[] | (.url | slug_of_url) as $slug | {url} + repository(null; $slug) | select(in_scope) | select(.url | low as $u | $started | index([$u]) == null)]) as $left
    | {count: ($left | length),
       url: ("https://github.com/issues?q=is%3Aissue+is%3Aopen+archived%3Afalse+assignee%3A%40me"
         + (if $in.scope.kind == "all" then "" else
             ([$left[].repository.slug] | if length > 0 then . else [$in.repos[] | select({project, repository: {path, slug: null}} | in_scope) | .slugs[0] // empty] end
             | unique | map("+repo%3A" + (. | @uri)) | join("")) end))} end) as $assigned

| ($in.sources
    + (if ($none | length) > 0 then [{name: "GitHub", ok: false, error: "accepted tasks are left out, as GitHub does not show their PRs: \($none | join(", "))"}] else [] end)
    + (if ($unseen - $none | length) > 0 then [{name: "GitHub", ok: false, error: "accepted tasks are left out, as the state of their PRs is not known: \($unseen - $none | length)"}] else [] end)
    + [$prs[] | select(.facts.cuts // [] | length > 0) | {name: "GitHub", ok: false, error: "only the newest \(.facts.cuts | join(" and ")) were read of \(.url)"}]
    | map({name, ok, error: (.error // null), at: (.at // null)})) as $sources
| {version: 1, at: $in.now, scope: {kind: $in.scope.kind, project: ($in.scope.project // null), path: ($in.scope.path // null)},
   complete: all($sources[]; .ok), sources: $sources, entries: $entries, drafts: $drafts, assigned: $assigned}
# Whoever wrote a text, a terminal must not take a part of it for an order
| walk(if type == "string" then clean else . end)

# ------------------------------------
# Text
# ------------------------------------
| if $format == "json" then . else
  def ago: if . == null then "" else (($in.now | fromdateiso8601) - fromdateiso8601) as $s
      | if $s < 60 then "just now" elif $s < 3600 then "\($s / 60 | floor) min" elif $s < 172800 then "\($s / 3600 | floor) h" else "\($s / 86400 | floor) d" end end;
  def paint($c): if $color then "\u001b[\($c)m\(.)\u001b[0m" else . end;
  # Chinese, Japanese and Korean letters and emoji take two columns; in doubt two
  def columns: if (. >= 4352 and . <= 4447) or (. >= 8986 and . <= 9215) or (. >= 9728 and . <= 10175) or (. >= 11035 and . <= 11093) or (. >= 11904 and . <= 42191)
      or (. >= 43360 and . <= 43391) or (. >= 44032 and . <= 55203) or (. >= 63744 and . <= 64255) or (. >= 65072 and . <= 65135) or (. >= 65281 and . <= 65376)
      or (. >= 65504 and . <= 65510) or (. >= 126976 and . <= 262143) then 2 else 1 end;
  def cut($n): if $width > 0 and length * 2 > $n then explode as $all | [foreach $all[] as $one (0; . + ($one | columns))] as $ends
      | if $ends[-1] > $n then ($all[:($ends | map(select(. < $n)) | length)] | implode) + "…" else . end else . end;
  def pad($n): . + (" " * ([$n - length, 0] | max) // "");
  def word: {waiting: ["waits", "33"], working: ["works", "34"], paused: ["paused", "90"], unknown: ["unknown", "90"],
      waiting_for_others: ["you wait", "90"], failed: ["failed", "31"], ready: ["ready", "32"]}[.];
  def number: [(.issue.number // empty | "#\(.)"), (.prs | map("PR \(.number)") | join("+") | select(. != ""))] | join(" ");
  def place_name: [.project, (.repository.slug // (.repository.path // "" | split("/") | last))] | map(select(. != null and . != "")) | join(" / ") | if . == "" then "elsewhere" else . end;
  def line($in_epic):
    (if $in_epic then "      " else "    " end) as $pad | (.state | word) as $w
    | ($w[0] | pad(8)) as $shown | (number | if . == "" then "" else . + "  " end) as $n
    | ((.reasons | map(.text + (.since | ago | if . == "" then "" elif . == "just now" then ", \(.)" else ", \(.) ago" end))) + .notes | join("; ")) as $why
    | "\($pad)\($shown | paint($w[1]))  \($n)\(.title | cut($width - ($pad | length) - 10 - ($n | length)))",
      "\($pad)          \($why | cut($width - ($pad | length) - 10) | paint("2"))";
  def section($group; $title):
    map(select(.group == $group)) | select(length > 0)
    | "", ("\($title) (\(length))" | paint("1")),
      (reduce .[] as $e ([]; ($e | place_name) as $p | (map(.name) | index([$p])) as $i
          | if $i == null then . + [{name: $p, entries: [$e]}] else .[$i].entries += [$e] end)
       | .[] | "  " + .name,
         (.entries | reduce .[] as $e ([]; ($e.epics | last.url // null) as $p | (map(.epic) | index([$p])) as $i
             | if $i == null then . + [{epic: $p, entries: [$e]}] else .[$i].entries += [$e] end)
          | .[] | (if .epic then "    epic \(.entries[0].epics | map("#\(.number) \(.title)") | join(" > "))" | cut($width) else empty end),
            (.epic as $e | .entries[] | line($e != null))));
  [ (if .scope.kind == "project" then "Project \(.scope.project)" elif .scope.kind == "repository" then "Repository \(.scope.path)" else "All projects" end),
    (if (.entries | length) == 0 then "", "Nothing is open" else empty end),
    (.entries | section("waits_for_you"; "Waits for you"), section("in_progress"; "In progress"), section("you_wait_for"; "You wait for")),
    (if (.drafts | length) > 0 then "", (.drafts[] | "\(.count) draft\(if .count > 1 then "s" else "" end) in \(.repository)") else empty end),
    (if (.assigned.count // 0) > 0 then "", "\(.assigned.count) assigned issue\(if .assigned.count > 1 then "s" else "" end) without started work: \(.assigned.url)" else empty end),
    "", ($in.github | if . == null then "GitHub was never read" else "GitHub as of \(.at | ago | if . == "just now" then . else . + " ago" end)" end | paint("2")),
    (.sources[] | select(.ok | not) | "Not complete: \(.name): \(.error)" | paint("31"))
  ] | .[] end
