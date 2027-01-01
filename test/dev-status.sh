#!/usr/bin/env bash
# ===========================================
# dev-status.sh — checks of the rules of `dev status` (lib/dev/status.jq, status-merge.jq)
# ===========================================
# Recorded data goes through the rules and through those functions that only read files; no
# process is ended and no network is used, so this may run anywhere. Needs jq. What collects
# the data is checked by the part status of test/dev.sh.
#
#   test/dev-status.sh

# shellcheck disable=SC2016  # jq programs

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
BASE="$REPO/test/fixtures/dev-status.json"

pass() { printf '\033[1;32m✓ %s\033[0m\n' "$1"; }
die() {
  printf '\033[1;31m✗ %s\033[0m\n%s\n' "$1" "$(head -n 4 <<< "${OUT:-}")" >&2
  exit 1
}

TMP="$(mktemp -d)"
trap 'rm -r "$TMP"' EXIT

# Shorter names for what a case changes in the recorded data
HELPERS='
  def mine: .github.parts.mine[0];
  def person($l): {login: $l, __typename: "User"};
  def robot: {login: "checker", __typename: "Bot"};
  def note($who; $at): {createdAt: $at, author: $who, reactionGroups: [{viewerHasReacted: false}]};
  def liked: .reactionGroups[0].viewerHasReacted = true;
  def thread($notes): {isResolved: false, resolvedBy: null, comments: {nodes: $notes}};
  def verdict($who; $state; $at): {state: $state, submittedAt: $at, author: $who, reactionGroups: [], comments: {totalCount: 0, nodes: []}};
  def opinions($list): .latestOpinionatedReviews.nodes = $list | .reviews.nodes += $list;
  def checks($state): .commits.nodes[0].commit.statusCheckRollup = {state: $state, contexts: {nodes: [{conclusion: "FAILURE", completedAt: "2027-03-10T09:00:00Z"}]}};
  def unasked: .reviewRequests.nodes = [];
  # a PR of bob for which the review of jane is asked
  def theirs($n): (.github.parts.mine[0] | .number = $n | .url = "https://github.com/acme/core/pull/\($n)" | .title = "PR \($n)" | .author = person("bob")
    | .headRefName = "theirs-\($n)" | .reviewRequests.nodes = [{requestedReviewer: {__typename: "User", login: "jane"}}]
    | .timelineItems.nodes = [{createdAt: "2027-03-08T10:00:00Z", requestedReviewer: {login: "jane"}}]);
  def session($path; $state; $status; $pid): .sessions += [{id: "a1b2", sessionId: "c-\($path)", cwd: $path, kind: "background", name: "a talk", state: $state, status: $status, pid: $pid, startedAt: 1804672800000, account: "work"}];
  def terminal($path; $status): .sessions += [{id: null, sessionId: "t-\($path)", cwd: $path, kind: "interactive", name: "a talk", state: null, status: $status, pid: 7, startedAt: 1804672800000, account: "work"}];
  def record($path; $state): .repos[0].records += [{path: $path, id: "a1b2", conversation: "c", state: $state, account: "work"}];
  def one: "/w/acme/core.worktrees/issue-1"; def two: "/w/acme/core.worktrees/issue-2"; def review: "/w/acme/core.worktrees/review-20";
  def only_pr: .tasks = [];
'
# rules <change of the data> [<format> [<tty> [<color> [<width>]]]] — the answer in OUT
rules() {
  OUT="$(jq "$HELPERS $1" "$BASE" | jq -r --arg format "${2:-json}" --argjson tty "${3:-false}" --argjson color "${4:-false}" --argjson width "${5:-0}" \
    -f "$REPO/lib/dev/status.jq")" || die "the rules failed with: $1"
}
# is <what> <jq filter> <expected> [<argument of jq>...]
is() {
  local got
  got="$(jq -cr "${@:4}" "$2" <<< "$OUT")" || die "$1: no JSON"
  [ "$got" = "$3" ] || die "$1: got '$got' instead of '$3'"
}
# The entry that has a number: <group> <state> <codes of the reasons>
ENTRY='def entry($n): [.entries[] | select(.issue.number == $n or any(.prs[]; .number == $n))] | if length == 1 then .[0] | [.group, .state, (.reasons | map(.code) | join("+"))] | join(" ") else "\(length) entries" end; '
# case_of <change> <number> <expected> — one change, one entry
case_of() {
  rules "$1"
  is "$1" "$ENTRY entry($2)" "$3"
}

# ------------------------------------
# A task and its session
# ------------------------------------
WAITS="waits_for_you waiting"
case_of '.' 1 "$WAITS phase"
case_of 'session(one; "working"; "busy"; 5)' 1 "in_progress working agent_works"
case_of 'terminal(one; "busy")' 1 "in_progress working agent_works"
case_of 'terminal(one + "/sub"; "busy")' 1 "in_progress working agent_works"
case_of 'terminal(one + "0"; "busy")' 1 "$WAITS phase"
case_of 'terminal(one; "idle")' 1 "$WAITS phase"
case_of 'terminal(one; "waiting")' 1 "$WAITS agent_asks+phase"
case_of 'session(one; "blocked"; null; null)' 1 "$WAITS agent_asks+phase"
case_of 'session(one; "failed"; "idle"; 5)' 1 "waits_for_you failed agent_failed+phase"
# One that works decides over one that is idle in the same folder
case_of 'terminal(one; "idle") | session(one; "working"; "busy"; 5)' 1 "in_progress working agent_works"
# What dev has noted decides over the list: a pause, a start without a process
case_of 'session(one; "stopped"; null; null) | record(one; "paused")' 1 "in_progress paused paused+phase"
case_of 'session(one; "blocked"; null; null) | record(one; "paused")' 1 "in_progress paused paused+phase"
case_of 'session(one; "working"; null; null) | record(one; "starting")' 1 "in_progress working agent_works"
is "one entry for a session that is in both" '.entries | length' 3
# Never shown as working: everything without a process
for state in '"working"; null; null' '"stopped"; null; null' '"done"; null; null' '"done"; "idle"; 5' '"working"; "idle"; 5'; do
  case_of ".tasks[0] |= (.phase = \"work\" | .waiting = null) | session(one; $state)" 1 "$WAITS agent_idle"
done
for state in ended gone stopped "done" unstarted; do
  case_of ".tasks[0] |= (.phase = \"work\" | .waiting = null) | record(one; \"$state\")" 1 "$WAITS agent_idle"
done
case_of '.tasks[0] |= (.phase = "work" | .waiting = null)' 1 "$WAITS agent_idle"
# An account that is silent: then it is not known, and that is said
case_of '.tasks[0] |= (.phase = "work" | .waiting = null) | .sources[1] |= (.ok = false | .error = "silent")' 1 "in_progress unknown unknown"
is "a silent account" '[.complete, (.sources[] | select(.ok | not) | .name)] | join(" ")' "false Claude (work)"
case_of '.sources[1] |= (.ok = false | .error = "silent")' 1 "$WAITS phase"
# What its session says is said once
case_of '.tasks[0] |= (.phase = "work" | .waiting = null) | session(one; "blocked"; null; null)' 1 "$WAITS agent_asks"
case_of '.tasks[0] |= (.phase = "work" | .waiting = null) | session(one; "failed"; "idle"; 5)' 1 "waits_for_you failed agent_failed"
# A second one that asks is not hidden by the one that works
case_of 'terminal(one; "waiting") | session(one; "working"; "busy"; 5)' 1 "in_progress working agent_works+agent_asks"
pass "a task is in progress only while its session works, and waits for you otherwise"

rules '.tasks[0].waiting = "waits for your answer: which secret name?"'
is "a question" "$ENTRY entry(1)" "$WAITS question"
case "$OUT" in *"secret name"*) die "the question is in the JSON" ;; esac
rules '.tasks[0].waiting = "waits for your answer: which secret name?"' text false
case "$OUT" in *"secret name"*) die "the question goes into a pipe" ;; *"a question waits for your answer"*) ;; *) die "the question is not mentioned" ;; esac
rules '.tasks[0].waiting = "waits for your answer: which secret name?"' text true
case "$OUT" in *"which secret name?"*) ;; *) die "the question is not at the terminal" ;; esac
rules '.tasks[0] |= (.waiting = "waits for your answer: a; b; c" | .questions = 2)'
is "the number of questions" '.entries[] | select(.issue.number == 1) | [.reasons[0].text, .task.questions] | map(tostring) | join(" ")' "2 questions wait for your answer 2"
pass "the text of a question only at a terminal"

# ------------------------------------
# A task and its PR
# ------------------------------------
case_of '.' 12 "you_wait_for waiting_for_others review"
case_of 'terminal(two; "idle")' 12 "you_wait_for waiting_for_others review"
case_of 'terminal(two; "busy")' 12 "in_progress working agent_works+review"
case_of 'record(two; "paused") | mine.comments.nodes = [note(person("bob"); "2027-03-10T08:00:00Z")]' 12 "$WAITS comment+review"
# GitHub has none, or has not said anything of it yet
LEFT='[.complete, (.sources[] | select(.ok | not) | .error)] | map(tostring) | join(" ")'
case_of '.github.parts.mine = []' 12 "0 entries"
is "an accepted task whose PR has no answer yet" "$LEFT" "false accepted tasks are left out, as the state of their PRs is not known: 1"
case_of '.github.parts.mine = [] | .github.parts.named[.tasks[1].pr] = null' 12 "0 entries"
is "an accepted task whose PR is not known" '[.complete, (.sources[] | select(.ok | not) | .error | contains("pull/12"))] | map(tostring) | join(" ")' "false true"
for state in MERGED CLOSED; do
  case_of ".github.parts.named[mine.url] = (mine | .state = \"$state\") | .github.parts.mine = []" 12 "0 entries"
  is "a PR that is $state" .complete true
done
# A worktree that is gone: an accepted task stays with its PR, an open one is not open
case_of '.tasks[1].exists = false' 12 "you_wait_for waiting_for_others review"
case_of '.tasks[0].exists = false' 1 "0 entries"
case_of '.tasks[0].phase = "dropped" | .tasks[0].open = false' 1 "0 entries"
case_of '.tasks[1].pr = null | .github.parts.mine = []' 2 "$WAITS no_pr"
case_of '.tasks += [.tasks[1] | .worktree = "/old" | .updated = "2027-03-01T00:00:00Z" | .exists = false]' 12 "you_wait_for waiting_for_others review"
is "the newest file of a task" '.entries[] | select(.kind == "task" and .task.accepted) | .task.updated' "2027-03-09T10:00:00Z"
# An open task whose branch has a merged PR
case_of '.github.parts.branches["acme/core issue-1"] = "https://github.com/acme/core/pull/9" | .github.parts.named["https://github.com/acme/core/pull/9"] = (mine | .number = 9 | .url = "https://github.com/acme/core/pull/9" | .state = "MERGED" | .mergedAt = "2027-03-10T09:00:00Z")' 9 "$WAITS never_accepted"
# GitHub writes an address as its owner does, a checkout and a task file in any way
CAPITALS='(.github.parts.mine[], .github.parts.named[]) |= (.url |= sub("acme/core"; "Acme/Core") | (.parent | objects) |= (.url |= sub("acme/core"; "Acme/Core")))'
for file in acme/core ACME/core; do
  case_of "$CAPITALS | .tasks[1].pr = \"https://github.com/$file/pull/12\"" 12 "you_wait_for waiting_for_others review"
  is "one entry with capitals" '[.entries[] | select(.kind != "review")] | length' 2
  is "the epics with capitals" '.entries[] | select(.issue.number == 1) | .epics | map(.number) | join(">")' "3>7"
done
# A repository that was renamed: the address that was asked leads to another one
case_of '.github.parts.named[.tasks[1].pr] = (mine | .url = "https://github.com/acme/kernel/pull/12") | .github.parts.mine = []' 12 "you_wait_for waiting_for_others review"
case_of '.github.parts.named[.tasks[1].pr] = (mine | .url = "https://github.com/acme/kernel/pull/12" | .state = "MERGED") | .github.parts.mine = []' 12 "0 entries"
is "the PR of a renamed repository" .complete true
pass "an accepted task stays until its PR is merged or closed"

case_of 'mine.comments.nodes = [note(person("bob"); "2027-03-10T08:00:00Z")]' 12 "$WAITS comment+review"
is "since" '.entries[] | select(.prs[0].number == 12) | .since' "2027-03-10T08:00:00Z"
case_of 'mine.comments.nodes = [note(person("bob"); "2027-03-10T08:00:00Z") | liked]' 12 "you_wait_for waiting_for_others review"
case_of 'mine.comments.nodes = [note(person("bob"); "2027-03-10T08:00:00Z"), note(person("jane"); "2027-03-10T09:00:00Z")]' 12 "you_wait_for waiting_for_others review"
case_of 'mine.comments.nodes = [note(person("jane"); "2027-03-10T08:00:00Z"), note(person("bob"); "2027-03-10T09:00:00Z")]' 12 "$WAITS comment+review"
case_of 'mine.comments.nodes = [note(robot; "2027-03-10T08:00:00Z")]' 12 "you_wait_for waiting_for_others review"
case_of 'mine.reviews.nodes = [verdict(person("bob"); "COMMENTED"; "2027-03-10T08:00:00Z")]' 12 "$WAITS comment+review"
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z")])]' 12 "$WAITS comment+review"
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z") | liked])]' 12 "you_wait_for waiting_for_others review"
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z")]) | .isResolved = true]' 12 "you_wait_for waiting_for_others review"
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z"), note(person("jane"); "2027-03-10T09:00:00Z")])]' 12 "you_wait_for waiting_for_others review"
# An answer in one thread is none to the other, nor to a comment outside
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z"), note(person("jane"); "2027-03-10T09:00:00Z")]), thread([note(person("bob"); "2027-03-10T08:00:00Z")])]' 12 "$WAITS comment+review"
# A bot that writes after bob does not answer for jane
case_of 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z"), note(robot; "2027-03-10T09:00:00Z")])]' 12 "$WAITS comment+review"
case_of 'mine.reviewThreads.nodes = [thread([note(robot; "2027-03-10T08:00:00Z")])]' 12 "you_wait_for waiting_for_others review"
is "threads of bots are counted" '.entries[] | select(.prs[0].number == 12) | .notes | join(" ")' "1 open thread of bots"
pass "a comment of a person waits until it is answered, resolved or got a reaction; one of a bot does not"

CHANGES='opinions([verdict(person("bob"); "CHANGES_REQUESTED"; "2027-03-10T08:00:00Z")])'
case_of "mine |= ($CHANGES | unasked)" 12 "$WAITS changes_requested"
case_of "mine |= $CHANGES" 12 "you_wait_for waiting_for_others review"
case_of 'mine |= (checks("FAILURE") | unasked)' 12 "waits_for_you failed ci_failed"
is "since when CI fails" '.entries[] | select(.prs[0].number == 12) | .since' "2027-03-10T09:00:00Z"
case_of 'mine |= checks("PENDING")' 12 "you_wait_for waiting_for_others ci+review"
case_of 'mine |= (checks("PENDING") | unasked)' 12 "you_wait_for waiting_for_others ci"
case_of 'mine.mergeable = "CONFLICTING"' 12 "$WAITS conflict+review"
APPROVED='opinions([verdict(person("bob"); "APPROVED"; "2027-03-10T08:00:00Z")]) | unasked | .reviewDecision = "APPROVED"'
case_of "mine |= ($APPROVED | .mergeStateStatus = \"CLEAN\")" 12 "waits_for_you ready ready"
case_of "mine |= ($APPROVED)" 12 "$WAITS approved"
case_of "mine |= ($APPROVED | .reviewDecision = \"REVIEW_REQUIRED\")" 12 "$WAITS ask_again"
case_of 'mine |= (unasked | .reviewDecision = null | .mergeStateStatus = "CLEAN")' 12 "waits_for_you ready ready"
case_of 'mine |= unasked' 12 "$WAITS ask_review"
case_of 'mine |= (unasked | .isDraft = true)' 12 "$WAITS draft"
# An approval is told whatever else decides, and so is what GitHub has not worked out
NOTES='.entries[] | select(.prs[0].number == 12) | .notes | join(" ")'
case_of "mine |= ($APPROVED | checks(\"FAILURE\"))" 12 "waits_for_you failed ci_failed"
is "an approval next to failed CI" "$NOTES" "approved by bob"
case_of "mine |= ($APPROVED | .comments.nodes = [note(person(\"carol\"); \"2027-03-10T08:00:00Z\")])" 12 "$WAITS comment"
is "an approval next to a comment" "$NOTES" "approved by bob"
rules "mine |= ($APPROVED)"
is "an approval is told once" "$NOTES" ""
case_of 'mine |= (unasked | .mergeable = "UNKNOWN" | .mergeStateStatus = "UNKNOWN")' 12 "$WAITS ask_review"
is "a merge state that is not known" "$NOTES" "GitHub does not know yet whether it can be merged"
case_of 'mine.reviewRequests.nodes = [{requestedReviewer: null}]' 12 "you_wait_for waiting_for_others review"
is "a reviewer without a name" '.entries[] | select(.prs[0].number == 12) | .reasons[0].text' "waits for the review of somebody GitHub does not name"
pass "changes, CI, conflicts, approvals and drafts of a PR"

# ------------------------------------
# PRs without a task, and those of others
# ------------------------------------
rules 'only_pr | .repos[0].worktrees = [] | mine.isDraft = true | .github.parts.mine += [mine | .number = 13 | .url = "https://github.com/acme/core/pull/13" | .comments.nodes = [note(person("bob"); "2027-03-10T08:00:00Z")]]'
is "drafts without a task" '[(.entries | map(.prs[0].number) | join(",")), .drafts[0].count, .drafts[0].repository] | map(tostring) | join(" ")' "13 1 acme/core"
case_of 'only_pr' 12 "you_wait_for waiting_for_others review"

ASKED='.github.parts.asked = [theirs(20) | del(.reviews, .comments, .reviewThreads)] | .repos[0].worktrees = []'
case_of "$ASKED" 20 "$WAITS review_requested"
is "since when it is asked" '.entries[] | select(.prs[0].number == 20) | .since' "2027-03-08T10:00:00Z"
SEEN='.repos[0].worktrees = [] | .github.parts.reviewed = [theirs(20) | unasked'
MINE='thread([note(person("jane"); "2027-03-09T08:00:00Z"), note(person("bob"); "2027-03-09T09:00:00Z")])'
case_of "$SEEN | .reviews.nodes = [verdict(person(\"jane\"); \"COMMENTED\"; \"2027-03-09T08:00:00Z\")]]" 20 "you_wait_for waiting_for_others author"
case_of "$SEEN | .reviewThreads.nodes = [$MINE] | .reviews.nodes = [verdict(person(\"jane\"); \"CHANGES_REQUESTED\"; \"2027-03-09T08:00:00Z\")]]" 20 "$WAITS answer+author"
# The author closes the thread: the fix is still to be looked at. Jane closes it: done
case_of "$SEEN | .reviewThreads.nodes = [$MINE | .isResolved = true | .resolvedBy.login = \"bob\"]]" 20 "$WAITS answer"
case_of "$SEEN | .reviewThreads.nodes = [$MINE | .isResolved = true | .resolvedBy.login = \"jane\"]]" 20 "0 entries"
case_of "$SEEN | .reviewThreads.nodes = [$MINE | .comments.nodes[1] |= liked]]" 20 "0 entries"
case_of "$SEEN | .reviewThreads.nodes = [$MINE] | opinions([verdict(person(\"jane\"); \"APPROVED\"; \"2027-03-09T10:00:00Z\")])]" 20 "0 entries"
# Also when he writes later, until she is asked again
LATER="$SEEN | .comments.nodes = [note(person(\"bob\"); \"2027-03-09T12:00:00Z\")] | opinions([verdict(person(\"jane\"); \"APPROVED\"; \"2027-03-09T10:00:00Z\")])]"
case_of "$LATER" 20 "0 entries"
case_of "$LATER | .github.parts.asked = [theirs(20)]" 20 "$WAITS review_requested"
case_of "${LATER/APPROVED/DISMISSED}" 20 "$WAITS answer+author"
# A reply of jane in another thread is no answer to this one
case_of "$SEEN | .reviewThreads.nodes = [$MINE] | .reviews.nodes = [verdict(person(\"jane\"); \"COMMENTED\"; \"2027-03-09T10:00:00Z\") | .comments = {totalCount: 1, nodes: [{replyTo: {id: \"x\"}}]}]]" 20 "$WAITS answer"
case_of "$SEEN | .comments.nodes = [note(person(\"jane\"); \"2027-03-09T08:00:00Z\"), note(person(\"bob\"); \"2027-03-09T09:00:00Z\")]]" 20 "$WAITS answer+author"
case_of "$SEEN | .comments.nodes = [note(person(\"jane\"); \"2027-03-09T08:00:00Z\"), note(person(\"carol\"); \"2027-03-09T09:00:00Z\")]]" 20 "you_wait_for waiting_for_others author"
pass "PRs of others: a review that is asked for, and answers to your comments"

BOTH='.github.parts.asked = [theirs(20), theirs(21)]'
case_of "$BOTH" 20 "$WAITS review_requested"
is "a review of two PRs is one entry" '[.entries[] | select(.kind == "review") | .prs | length] | join(",")' "2"
case_of "$BOTH | terminal(review; \"busy\")" 21 "in_progress working agent_works+review_requested"
case_of "$BOTH | terminal(review; \"waiting\")" 21 "$WAITS agent_asks+review_requested"
rules '.github.parts.named["https://github.com/acme/core/pull/20"] = (theirs(20) | .state = "MERGED") | .github.parts.named["https://github.com/acme/core/pull/21"] = (theirs(21) | .state = "CLOSED")'
is "a review that is over" '[.entries[] | select(.kind == "review")] | length' 0
# Under the address of its checkout, in lower case, and as GitHub writes it
CAPITAL_REVIEW="$BOTH | .github.parts.asked[].url |= sub(\"acme/core\"; \"Acme/Core\")"
rules "$CAPITAL_REVIEW"
is "a review of two PRs with capitals" '[.entries[] | select(.kind == "review") | .prs | length] | join(",")' 2
rules '.github.parts.named["https://github.com/acme/core/pull/20"] = (theirs(20) | .url |= sub("acme/core"; "Acme/Core") | .state = "MERGED") | .github.parts.named["https://github.com/acme/core/pull/21"] = (theirs(21) | .url |= sub("acme/core"; "Acme/Core") | .state = "MERGED")'
is "a review with capitals that is over" '[.entries[] | select(.kind == "review")] | length' 0
rules '.github = null'
is "a review without GitHub" '.entries[] | select(.kind == "review") | .reasons[0].code' review_idle
pass "a review is found by its worktree"

rules 'only_pr | .github.parts.mine = [] | .repos[0].worktrees = [] | terminal("/w/acme/core"; "busy") | terminal("/w/acme/site"; "idle") | session("/other"; "blocked"; null; null) | session("/other2"; "done"; null; null)'
is "sessions without a task" '.entries | map("\(.kind) \(.state) \(.project)") | join(",")' "session waiting null,session working acme"
pass "a session without a task while it works or asks"

# ------------------------------------
# Levels, filter, assigned issues, the sources
# ------------------------------------
rules '.'
is "the levels" '.entries[0] | [.project, .repository.slug, (.epics | map(.number) | join(">")), .issue.number] | map(tostring) | join(" ")' "acme acme/core 3>7 1"
ELSEWHERE='.github.parts.mine += [(mine | .number = 30 | .url = "https://github.com/acme/site/pull/30"), (mine | .number = 31 | .url = "https://github.com/jane/tool/pull/31"), (mine | .number = 32 | .url = "https://github.com/far/away/pull/32")]
  | .github.parts.assigned = [{url: "https://github.com/acme/core/issues/1"}, {url: "https://github.com/acme/core/issues/50"}, {url: "https://github.com/acme/site/issues/51"}, {url: "https://github.com/jane/tool/issues/52"}, {url: "https://github.com/far/away/issues/53"}]
  | .repos[0].worktrees |= .[:2]'
PRS='[(.entries | map(.prs[0].number // .issue.number) | sort | join(",")), .assigned.count] | map(tostring) | join(" ")'
rules "$ELSEWHERE"
is "everything" "$PRS" "1,12,30,31,32 4"
rules "$ELSEWHERE | .scope = {kind: \"project\", project: \"acme\"}"
is "a project" "$PRS" "1,12,30 2"
rules "$ELSEWHERE | .scope = {kind: \"repository\", path: \"/w/acme/site\"}"
is "a repository" "$PRS" "30 1"
is "the link of a repository" .assigned.url "https://github.com/issues?q=is%3Aissue+is%3Aopen+archived%3Afalse+assignee%3A%40me+repo%3Aacme%2Fsite"
rules "$ELSEWHERE | .github.parts.assigned = [] | .scope = {kind: \"project\", project: \"acme\"}"
is "the link of a project without assigned issues" '[.assigned.count, (.assigned.url | split("+repo")[1:][])] | map(tostring) | join(" ")' "0 %3Aacme%2Fcore %3Aacme%2Fsite"
rules "$ELSEWHERE | .scope = {kind: \"repository\", path: \"/w/acme/site\"}" text
case "$OUT" in *"1 assigned issue without started work: https://"*) ;; *) die "no line for assigned issues" ;; esac
rules '.' text
case "$OUT" in *"assigned issue"*) die "a line for no assigned issues" ;; *"GitHub as of 2 min ago"*) ;; *) die "no age of the data" ;; esac
pass "the levels, the filter, and the line of assigned issues"

rules '.sources += [{name: "GitHub", ok: false, error: "no network"}]' text
case "$OUT" in *"Waits for you (2)"*"Not complete: GitHub: no network"*) ;; *) die "a failed source is not named in the text" ;; esac
rules '.github = null | .sources[2].ok = false' text
case "$OUT" in *"Export as CSV"*"GitHub was never read"*"Not complete"*) ;; *) die "without GitHub the rest is not shown" ;; esac
# What was not read is named, unless the user has spoken since
# unread <change of a PR> <what was not read, or nothing> [<change of everything>]
unread() {
  rules "$1"
  is "$1" '.sources | map(select(.ok | not) | .error | capture("only the newest (?<what>.*) were read of https://github.com/acme/core/pull/").what) | join(",")' "$2"
  is "complete: $1" .complete "$([ -n "$2" ] && echo false || echo true)"
}
MANY='{totalCount: 101, nodes: [note(person("bob"); "2027-03-10T08:00:00Z"), note(person("jane"); "2027-03-10T09:00:00Z"), note(person("bob"); "2027-03-10T10:00:00Z")]}'
unread 'mine.reviewThreads.totalCount = 101' threads
unread "mine.comments = $MANY" ""
unread "mine.comments = ($MANY | del(.nodes[1]))" comments
unread "mine.comments = ($MANY | .totalCount = 3)" ""
unread 'mine.reviews = {totalCount: 101, nodes: [verdict(person("bob"); "COMMENTED"; "2027-03-10T08:00:00Z")]}' reviews
unread "mine.reviews = {totalCount: 101, nodes: [verdict(person(\"bob\"); \"COMMENTED\"; \"2027-03-10T08:00:00Z\")]} | mine.comments = ($MANY | .totalCount = 3)" ""
unread 'mine.reviewThreads.nodes = [thread([note(robot; "2027-03-10T08:00:00Z")]) | .comments.totalCount = 21]' "comments of a thread"
unread 'mine.reviewThreads.nodes = [thread([note(robot; "2027-03-10T08:00:00Z")]) | .comments.totalCount = 21 | .isResolved = true]' ""
unread 'mine.reviewThreads.nodes = [thread([note(person("bob"); "2027-03-10T08:00:00Z")]) | .comments.totalCount = 21]' ""
unread "$SEEN | .comments = ($MANY | del(.nodes[1]))]" comments
unread "$SEEN | .comments = $MANY]" ""
unread "$SEEN | .reviewThreads.nodes = [thread([note(person(\"bob\"); \"2027-03-10T08:00:00Z\")]) | .comments.totalCount = 21]]" "comments of a thread"
unread "$SEEN | .reviewThreads.nodes = [thread([note(person(\"jane\"); \"2027-03-10T08:00:00Z\")]) | .comments.totalCount = 21]]" ""
unread "$SEEN | .comments = ($MANY | del(.nodes[1])) | opinions([verdict(person(\"jane\"); \"APPROVED\"; \"2027-03-09T10:00:00Z\")])]" ""
rules '{now, scope, sources, repos: [], tasks: [], sessions: [], github: (.github | .parts.mine = [])}' text
case "$OUT" in *"Nothing is open"*) ;; *) die "nothing open" ;; esac
pass "a source that failed is named"

NASTY='.github.parts.named[].title = "a\u001b[31mb\u0007c\u009bd\u202ee"'
rules "${NASTY/= \"/= \"Übergrößen 漢 }"
is "control characters after other letters" '.entries[0].title' "Übergrößen 漢 a [31mb c d e"
rules "$NASTY"
is "control characters in JSON" '.entries[0].title' "a [31mb c d e"
rules '.tasks[0] |= (.phase = "in\u001b[31mterview" | .waiting = "waits") | .repos[0].project = "ac\u0007me" | .tasks[0].title = null'
case "$(jq -r '.. | strings' <<< "$OUT")" in *$'\033'* | *$'\007'*) die "a control character in a phase or a project" ;; *"the in [31mterview waits for you"*) ;; *) die "the phase is not shown" ;; esac
rules "$NASTY" text true true 60
case "$OUT" in *$'\033[33m'*waits*) ;; *) die "no colours" ;; esac
case "$OUT" in *$'\033[31mb'* | *$'\007'*) die "a title reaches the terminal with control characters" ;; esac
rules '.github.parts.named[].title = ("x" * 300)' text true false 60
case "$OUT" in *$'\033'*) die "colours without a wish for them" ;; esac
[ "$(awk 'length($0) > 62' <<< "$OUT" | grep -c x)" = 0 ] || die "a title is wider than the terminal"
# Letters of two columns: 19 of them and the … fit into the 40 columns that are left
rules '.github.parts.named[].title = ("漢" * 300)' text true false 60
case "$OUT" in *" $(printf '漢%.0s' $(seq 19))…"*) ;; *) die "wide letters are not cut at their width" ;; esac
pass "titles do no harm, and are cut to the width"

# ------------------------------------
# The cache: an answer of GitHub and the old one
# ------------------------------------
MERGE='
  def pr($n): {__typename: "PullRequest", number: $n, url: "https://github.com/Acme/Core/pull/\($n)", state: "OPEN", isCrossRepository: false, author: {login: "jane"},
    closingIssuesReferences: {nodes: [issue(1)]}};
  def found($nodes): {data: {viewer: {login: "jane"}, found: {pageInfo: {hasNextPage: false}, nodes: $nodes}}};
  def named($data): .answers.named.pages = [{data: ({viewer: {login: "jane"}} + $data)}];
  def fails($part): .answers[$part] += {pages: null, error: "no answer"};
  def address($n): "https://github.com/acme/core/pull/\($n)";
  def branch: .wanted.branches = [{key: "acme/core b", branch: "b", started: "2027-03-01T00:00:00Z"}];
'
MERGE="def issue(\$n): {__typename: \"Issue\", number: \$n, url: \"https://github.com/Acme/Core/issues/\(\$n)\", parent: {number: 7}}; $MERGE"
MERGE="$MERGE"'
  def input($old; $time): {version: 4, now: "2027-03-10T\($time):00Z", wanted: {urls: [address(5), address(6)], branches: []}, old: $old,
      answers: (reduce ("asked", "reviewed", "commented", "assigned") as $part ({}; .[$part] = {pages: [found([])], error: ""}) + {mine: {pages: [found([pr(2), pr(3)])], error: ""}})}
    | named({u0: {it: pr(5)}, u1: {it: pr(6)}});
  # threads and reviews as a search has them, and what is asked of them by their ids, of two each time
  def thread($id): {id: $id, isResolved: false, resolvedBy: null};
  def review($id; $state): {id: $id, state: $state, author: {login: "bob"}};
  def says($who): {comments: {totalCount: 1, nodes: [{createdAt: "2027-03-10T10:00:00Z", author: {login: $who}}]}};
  def talks: .answers.mine.pages = [found([pr(2) | .reviewThreads.nodes = [thread("t1"), thread("t2"), thread("t3")] | .reviews.nodes = [review("r1"; "COMMENTED"), review("r2"; "APPROVED")]])];
  def comments($part; $ids; $data; $errors): .answers[$part] = {error: "", ids: $ids, pages: [{data: ({viewer: {login: "jane"}} + $data), errors: $errors}]};
  def told($who): talks | comments("comments1"; [["r1", "t1"], ["t2"]]; {n0: [says($who), says($who)], n1: [says($who)]}; null) | comments("comments2"; [["t3"]]; {n0: [says($who)]}; null);
'
# The old cache is what the merge has made of an answer with the PRs 1 and 2, and 9 for a branch
OLD="$(jq -n "$MERGE"' input(null; "11:00") | told("old") | .answers.mine.pages[0].data.found.nodes |= [pr(1), .[]] | branch
  | .answers.named.pages[0].data.b0 = {pullRequests: {totalCount: 1, nodes: [pr(9)]}}' | jq -c -f "$REPO/lib/dev/status-merge.jq")" || die "no old cache"
# merged <change of the input> <filter> <expected> — that cache, and an answer with 2 and 3
merged() {
  OUT="$(jq -n --argjson old "$OLD" "$MERGE input(\$old; \"12:00\") | $1" | jq -f "$REPO/lib/dev/status-merge.jq")" || die "the merge failed with: $1"
  is "$1" "$2" "$3"
}
# then_merged — the same with what the last one has made
then_merged() {
  local OLD="$OUT"
  merged "$@"
}
SHORT='[(.at | .[11:13]), (.error == null), (.parts.mine | map(.number) | join(",")), (.parts.named | map_values(.state // "none") | [.[]] | join(","))] | map(tostring) | join(" ")'
merged '.' "$SHORT" "12 true 2,3 OPEN,OPEN"
# A search that fails keeps its old answer and the old age; without an old one what came is taken
merged 'fails("mine")' "$SHORT" "11 false 1,2 OPEN,OPEN"
merged '.answers.mine.pages[0].data.found.pageInfo.hasNextPage = true' "$SHORT" "11 false 1,2 OPEN,OPEN"
merged '.old = null | .answers.mine.pages[0].data.found.pageInfo.hasNextPage = true' "$SHORT" "12 false 2,3 OPEN,OPEN"
merged 'fails("named")' "$SHORT" "11 false 2,3 OPEN,OPEN"
# Without any answer all of it stays
ALL_FAIL='reduce (.answers | keys[]) as $part (.; fails($part))'
merged "$ALL_FAIL" "$SHORT" "11 false 1,2 OPEN,OPEN,OPEN"
is "the times when nothing came" '[.tried[11:13], .error, .login] | join(" ")' "12 no answer jane"
is "the parts when nothing came" '.parts == $old.parts' true --argjson old "$OLD"
merged ".old = null | $ALL_FAIL" . '{"version":4,"login":null,"at":null,"tried":"2027-03-10T12:00:00Z","missing":true,"error":"no answer","parts":{"named":{},"branches":{}}}'
then_merged '.' "$SHORT" "12 true 2,3 OPEN,OPEN"
merged 'fails("mine")' '[.at, .tried] | map(.[11:13]) | join(" ")' "11 12"
# One hit that GitHub leaves out takes only itself away, and is named
NULL_HIT='.answers.mine.pages = [(found([pr(2), null]) | .errors = [{message: "left out", path: ["found", "nodes", 1]}]), found([pr(4)])]'
merged "$NULL_HIT" "$SHORT" "12 false 2,4 OPEN,OPEN"
merged "$NULL_HIT | .answers.mine.pages[0].errors[0].type = \"NOT_FOUND\"" "$SHORT" "12 false 2,4 OPEN,OPEN"
is "the reason of a hit that is left out" .error "some of it was left out (mine): left out"
# A part of a hit stays as it was. It had another place in the list
LEFT_OUT='closingIssuesReferences.nodes[0].parent'
MISSING="{type: \"FORBIDDEN\", path: [\"found\", \"nodes\", 0, \"closingIssuesReferences\", \"nodes\", 0, \"parent\"]}"
merged ".answers.mine.pages[0] |= (.data.found.nodes[0].$LEFT_OUT = null | .errors = [$MISSING])" ".parts.mine[0].$LEFT_OUT.number" 7
merged ".old.parts.mine[1].closingIssuesReferences.nodes |= [(issue(8) | .parent.number = 9), .[]] | .answers.mine.pages[0] |= (.data.found.nodes[0].$LEFT_OUT = null | .errors = [$MISSING])" ".parts.mine[0].$LEFT_OUT.number" 7
merged ".answers.mine.pages[0].data.found.nodes[0].$LEFT_OUT = null" ".parts.mine[0].$LEFT_OUT" null
# The same by address: gone is gone, and any other error says nothing
merged 'named({u0: {it: null}, u1: {it: pr(6)}})' "$SHORT" "12 true 2,3 none,OPEN"
GONE='named({u0: null, u1: {it: pr(6)}}) | .answers.named.pages[0].errors = [{type: "NOT_FOUND", message: "why", path: ["u0"]}]'
merged "$GONE" "$SHORT" "12 true 2,3 none,OPEN"
merged "$GONE | .answers.named.pages[0].errors[0].type = \"FORBIDDEN\"" "$SHORT" "12 false 2,3 OPEN,OPEN"
merged "named({u0: {it: (pr(5) | .$LEFT_OUT = null)}, u1: {it: pr(6)}}) | .answers.named.pages[0].errors = [{path: [\"u0\", \"it\", \"closingIssuesReferences\", \"nodes\", 0, \"parent\"]}]" ".parts.named[\"https://github.com/acme/core/pull/5\"].$LEFT_OUT.number" 7
# What was merged was not asked for
merged '.old.parts.named[address(5)].state = "MERGED" | named({u1: {it: pr(6)}})' "$SHORT" "12 true 2,3 MERGED,OPEN"
# There may be nothing to ask by name
merged '.wanted.urls = [] | .answers.named.pages = false' "$SHORT" "12 true 2,3 "
pass "a part of an answer: what came is taken, what is missing stays and is named"

# What has no answer yet is not in the cache, as null says that GitHub has none; then, and when a
# part has failed, GitHub is asked again soon, also when there was no cache before
OPEN='[.missing, (.at | .[11:13]), (.parts.named | has("https://github.com/acme/core/pull/5", "https://github.com/acme/core/pull/7")), (.parts.branches | has("acme/core b", "acme/core c"))] | map(tostring) | join(" ")'
NEW='.wanted.urls += [address(7)] | .wanted.branches = [{key: "acme/core b", branch: "b"}, {key: "acme/core c", branch: "c"}]'
NONE='named({u0: {it: pr(5)}, u1: {it: pr(6)}, u2: null, b0: {pullRequests: {totalCount: 1, nodes: [pr(9)]}}, b1: null})'
merged . '.missing' false
merged "$NEW | $NONE" "$OPEN" "false 12 true true true true"
merged "$NEW | fails(\"named\")" "$OPEN" "true 11 true false true false"
merged ".old = null | $NEW | fails(\"named\")" "$OPEN" "true 12 false false false false"
merged ".old = null | $NEW | $NONE | fails(\"mine\")" "$OPEN" "true 12 true true true true"
merged "$NEW | $NONE | .answers.named.pages[0].errors = [{path: [\"u2\"]}]" "$OPEN" "true 12 true false true true"
merged "$NEW | $NONE | .answers.named.pages[0].errors = [{path: [\"b1\"]}]" "$OPEN" "true 12 true true true false"
merged "$NEW | $NONE | .answers.named.pages[0].errors = [{path: [\"u2\"], type: \"NOT_FOUND\"}]" "$OPEN" "false 12 true true true true"
# GitHub has said before that there is none: that stays, and is no reason to ask soon
merged "$NEW | $NONE"  .missing false
then_merged "$NEW | $NONE | .answers.named.pages[0].errors = [{path: [\"u2\"]}, {path: [\"b1\"]}]" "$OPEN" "false 12 true true true true"
pass "what has no answer yet is known as such, and asked for again soon"

# What threads and reviews say is asked for by their ids, in a second round
SAID='[(.at | .[11:13]), (.error == null), (.parts.mine[] | select(.number == 2) | [.reviews.nodes[], .reviewThreads.nodes[]] | map(.comments.nodes[0].author.login // "none") | join(","))] | map(tostring) | join(" ")'
merged 'told("new")' "$SAID" "12 true new,none,new,new,new"
# A search that asks for neither gets neither: else it would hide them in the rules
is "a hit without threads" '.parts.named[] | has("reviews") or has("reviewThreads")' "false
false"
merged 'told("new") | fails("comments1")' "$SAID" "11 false old,none,old,old,new"
is "the name of the second round" .error "not everything was answered (comments): no answer"
merged 'told("new") | fails("comments1") | fails("comments2")' "$SAID" "11 false old,none,old,old,old"
# One that is left out, by its place in the list, by its list, and without a place; one that is gone
left_out() { merged "told(\"new\") | .answers.comments1.pages[0] |= (.data.n0 = $1 | .errors = [{message: \"left out\"} + $2])" "$SAID" "$3"; }
left_out '[says("new"), null]' '{path: ["n0", 1]}' "12 false new,none,old,new,new"
left_out null '{path: ["n0"]}' "12 false old,none,old,new,new"
left_out null '{}' "12 false old,none,old,new,new"
is "the reason of a thread that is left out" .error "some of it was left out (comments): left out"
left_out '[says("new"), null]' '{path: ["n0", 1], type: "NOT_FOUND"}' "12 true new,none,none,new,new"
left_out '[null, says("new")]' '{path: ["n0", 0, "comments"], type: "FORBIDDEN"}' "12 false old,none,new,new,new"
# No old answer: nothing is made up
merged '.old = null | told("new") | fails("comments1")' "$SAID" "12 false none,none,none,none,new"
# The rules find in it what they need
merged 'told("bob") | .answers.mine.pages[0].data.found.nodes[0].reviewThreads.nodes |= .[1:2]' .error null
rules ".github = $(jq -c . <<< "$OUT")"
is "a comment in a thread" "$ENTRY entry(2)" "$WAITS comment"
pass "the comments of threads come by their ids, or stay as they were"

# of_branch <PRs of the branch> <number of the one that is taken>
of_branch() { merged "branch | named({u0: {it: pr(5)}, u1: {it: pr(6)}, b0: {pullRequests: {totalCount: ($1 | length), nodes: $1}}})" '.parts.branches["acme/core b"] // "none" | split("/") | last' "$2"; }
of_branch '[pr(8)]' 8
of_branch '[]' none
of_branch '[pr(8) | .isCrossRepository = true | .author.login = "eve"]' none
of_branch '[(pr(8) | .isCrossRepository = true | .author.login = "eve"), pr(7)]' 7
of_branch '[pr(8) | .isCrossRepository = true]' 8
of_branch '[pr(8) | .state = "MERGED" | .mergedAt = "2027-02-01T00:00:00Z"]' none
of_branch '[pr(8) | .state = "MERGED" | .mergedAt = "2027-03-02T00:00:00Z"]' 8
of_branch '[pr(8) | .state = "CLOSED" | .closedAt = "2027-02-01T00:00:00Z"]' none
of_branch '[(pr(8) | .state = "CLOSED" | .closedAt = "2027-03-02T00:00:00Z"), pr(7)]' 7
is "found by the address of a task" '.parts.named | has("https://github.com/acme/core/pull/7")' true
FOUND='(.parts.branches["acme/core b"] // "") as $at | "\($at) \(.parts.named[$at].number)"'
# Found with the letters of GitHub, kept with those of a checkout: so it is found again
merged 'branch | named({u0: {it: pr(5)}, u1: {it: pr(6)}, b0: {pullRequests: {totalCount: 1, nodes: [pr(9)]}}})' "$FOUND" "https://github.com/acme/core/pull/9 9"
then_merged 'branch | fails("named")' "$FOUND" "https://github.com/acme/core/pull/9 9"
then_merged "$ALL_FAIL | branch" "$FOUND" "https://github.com/acme/core/pull/9 9"
then_merged 'branch | named({u0: {it: pr(5)}, u1: {it: pr(6)}, b0: null}) | .answers.named.pages[0].errors = [{path: ["b0"]}]' "$FOUND" "https://github.com/acme/core/pull/9 9"
then_merged 'branch | named({u0: {it: pr(5)}, u1: {it: pr(6)}, b0: {pullRequests: {totalCount: 0, nodes: []}}})' "$FOUND" " null"
merged 'branch | named({u0: {it: pr(5)}, u1: {it: pr(6)}, b0: {pullRequests: {totalCount: 6, nodes: [pr(8) | .isCrossRepository = true | .author.login = "eve"]}}})' '.error' "too many PRs have the branch acme/core b, so the one of the task may not be found"
pass "the PR of a branch is not that of a stranger, nor one from before the task"

# ------------------------------------
# What is asked, and when
# ------------------------------------
# github <command of lib/dev/status-github.sh>... — in OUT
github() {
  OUT="$("$BASH" -uc 'source "$1/lib/dev/status-github.sh"; STATUS_CACHE="$2/github.json"; shift 2; "$@"' - "$REPO" "$TMP" "$@")"
}
# ids <change of a PR> <ids that are asked for>
ids() {
  github status_comments <<< "$(jq -n "$MERGE"' false, null, [found([pr(1) | .reviewThreads.nodes = [thread("t1"), (thread("t2") | .isResolved = true | .resolvedBy.login = "bob"), (thread("t3") | .isResolved = true | .resolvedBy.login = "jane")]
    | .reviews.nodes = [review("r1"; "COMMENTED"), review("r2"; "APPROVED")] | '"$1"'])]')"
  is "asked of a PR with $1" '.ids | map(join(",")) | join(" ")' "$2"
}
ids . "r1,t1"
ids '.author.login = "bob"' "r1,t1,t2"
ids '.state = "MERGED"' ""
ids '.reviewThreads.nodes = [range(100; 701) | thread("t\(.)")] | .reviews.nodes = []' "$(
  seq 100 599 | sed 's/^/t/' | xargs -n 100 | tr ' \n' ', ' | sed 's/ $//'
)
$(seq 600 699 | sed 's/^/t/' | xargs | tr ' ' ',') t700"
github status_comments <<< "$(jq -n "$MERGE"' [found([pr(1) | .reviewThreads.nodes = [thread("t1")]])]')"
is "the question" '.query | contains("n0: nodes(ids: [\"t1\"])")' true

# stale <change of the cache> <whether GitHub is asked> [<PR of a task>] — a cache that was read just now
stale() {
  jq -n "$MERGE"' def ago($s): now - $s | floor | todateiso8601; {version: 4, login: "jane", at: ago(0), missing: false, error: null, parts: {named: {(address(5)): null}, branches: {}}} | .tried = .at | '"$1" > "$TMP/github.json"
  github status_stale "{\"urls\": [\"https://github.com/acme/core/pull/${3:-5}\"], \"branches\": []}" && OUT=true || OUT=false
  [ "$OUT" = "$2" ] || die "asked is $OUT, not $2, with the cache $1"
}
stale . false
stale . true 6
stale '.version = 3' true
stale 'del(.missing)' true
stale '.at = ago(299) | .tried = .at' false
stale '.at = ago(301) | .tried = .at' true
stale '.at = ago(-3600) | .tried = .at' true
# It did not answer, or not all of it: a pause, also for a new task; then it is asked again,
# however young the rest is
stale '.missing = true | .at = ago(900) | .tried = ago(50)' false
stale '.missing = true | .at = ago(900) | .tried = ago(50)' false 6
stale '.missing = true | .at = ago(900) | .tried = ago(61)' true
stale '.missing = true | .at = ago(900) | .tried = ago(-3600)' true
stale '.missing = true | .at = null | .tried = ago(50)' false
stale '.missing = true | .at = null | .tried = ago(61)' true
stale '.missing = true | .at = ago(100) | .tried = ago(61)' true
stale '.missing = true | .at = ago(50) | .tried = .at' false 6
stale '.missing = true | .at = ago(61) | .tried = .at' true
pass "GitHub is asked for what the rules need, and not again at once when it did not answer"

# ------------------------------------
# The files of tasks, with letters that are more than a byte
# ------------------------------------
mkdir -p "$TMP/Zustände 漢/agent-forge/tasks" "$TMP/Größe/.task"
echo '{"questions": [{"answered": null}]}' > "$TMP/Größe/.task/task.json"
jq --tab --arg at "$TMP/Größe" '.tasks[0] | .worktree = $at | .title = "Übergröße"' "$BASE" > "$TMP/Zustände 漢/agent-forge/tasks/größe-漢.json"
echo '{' > "$TMP/Zustände 漢/agent-forge/tasks/schön.json"
mkdir "$TMP/collected"
XDG_STATE_HOME="$TMP/Zustände 漢" STATUS_DIR="$TMP/collected" "$BASH" -uc 'source "$1/lib/dev/status.sh"; status_tasks' - "$REPO" || die "the files of tasks cannot be read"
OUT="$(cat "$TMP/collected/tasks")"
is "a task file with such a path" '[.title, .exists, .questions] | map(tostring) | join(" ")' "Übergröße true 1"
OUT="$(cat "$TMP/collected/tasks.source")"
is "a damaged file with such a name" .name "the task schön.json"
pass "a task file is read whatever letters its path has"

# ------------------------------------
# What a checkout has of a project, without a path
# ------------------------------------
# settings <path> — S_NAME of dev_settings, which once never ended
settings() {
  OUT="$(cd / && DEV_ROOT="$REPO" HOME=/nowhere perl -e 'alarm 10; exec @ARGV' "$BASH" -uc '
    source "$DEV_ROOT/lib/dev/base.sh"; source "$DEV_ROOT/lib/dev/config.sh"
    PROJECT_1_NAME=all PROJECT_1_DIR=/ PROJECT_2_NAME=lib PROJECT_2_DIR=/usr/lib
    DEV_MAIN="$1"; dev_settings; echo "${S_NAME:-none}"' - "$1")" || die "dev_settings does not end with '$1'"
}
for check in ":none" "/:all" "/usr:all" "/usr/lib/x:lib" ".:all" "usr/lib:lib"; do
  settings "${check%:*}"
  [ "$OUT" = "${check##*:}" ] || die "the project of '${check%:*}' is '$OUT'"
done
pass "dev_settings ends with any path"
