#!/usr/bin/env bash
# ===========================================
# dev.sh — checks of tools/dev (macOS and Linux)
# ===========================================
# Real git and tmux in a temporary home with a tmux server of its own, and a
# stand-in for gh; no installer, no network. Needs git, tmux, jq,
# lsof and perl. Only in a container (test/dev.Dockerfile) or in CI, as it ends processes.
#
#   test/dev.sh            every part, side by side; each is printed when it ends
#   test/dev.sh <part>...  only these; see PARTS

# shellcheck disable=SC2016,SC2088  # code for other shells; "~" in messages is display text

set -euo pipefail

# These tests end processes. A fault in the code under test once ended nearly every
# program of a developer's machine, so they run only in a container, or on a machine
# that GitHub makes for one CI job. No variable of this script gets past this, and
# each part it starts asks again
if [ ! -e /.dockerenv ] && [ "${GITHUB_ACTIONS:-}:${RUNNER_ENVIRONMENT:-}" != true:github-hosted ]; then
  echo "test/dev.sh ends processes, so it runs only in a container:" >&2
  echo "  docker build -f test/dev.Dockerfile -t dotfiles-dev-test . && docker run --rm --init dotfiles-dev-test" >&2
  exit 1
fi

PARTS="resolve settings new repeat ls rm keeps commits finished review task agent sets plain tab words bare run servers keyboard losses panes stops cutoff typed silent json status background refused again pausing restart putaway starting"

# Start from an empty environment: a setting of the real shell must not reach dev
if [ -z "${DEV_TEST_CLEAN:-}" ]; then
  exec env -i DEV_TEST_CLEAN=1 PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" \
    GITHUB_ACTIONS="${GITHUB_ACTIONS:-}" RUNNER_ENVIRONMENT="${RUNNER_ENVIRONMENT:-}" "$BASH" "$0" "$@"
fi

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"

if [ $# -ne 1 ]; then
  [ $# -gt 0 ] || set -- $PARTS
  logs="$(mktemp -d)"
  trap 'rm -rf "$logs"' EXIT
  for part in "$@"; do
    (
      code=0
      "$BASH" "$0" "$part" > "$logs/$part" 2>&1 || code=$?
      echo "$code" > "$logs/$part.new" && mv "$logs/$part.new" "$logs/$part.code"
    ) &
  done
  # Each is printed when it ends. Those that still run are named every minute: when CI
  # gives up, it ends all without a word
  left="$*" failed="" named=0 SECONDS=0
  while [ -n "$left" ]; do
    running=""
    for part in $left; do
      if [ ! -e "$logs/$part.code" ]; then
        running="$running $part"
        continue
      fi
      cat "$logs/$part"
      echo "  $part ended after $SECONDS s"
      [ "$(cat "$logs/$part.code")" = 0 ] || failed="$failed $part"
    done
    left="$running"
    if [ $((SECONDS - named)) -ge 60 ]; then
      named=$SECONDS
      for part in $left; do echo "  $part still runs after $SECONDS s, after: $(grep '✓' "$logs/$part" | tail -n 1)"; done
    fi
    sleep 0.5
  done
  [ -z "$failed" ] || printf '\033[1;31m✗ parts of test/dev.sh that failed:%s\033[0m\n' "$failed" >&2
  [ -z "$failed" ]
  exit
fi

PART="$1"
unset GITHUB_ACTIONS RUNNER_ENVIRONMENT
case " $PARTS " in *" $PART "*) ;; *) echo "No part $PART (parts: $PARTS)" >&2; exit 2 ;; esac

TMP="$(cd "$(mktemp -d)" && pwd -P)" # git compares real paths; macOS's temp dir is behind a link
mkdir "$TMP/t" "$TMP/tmp"
export TMPDIR="$TMP/tmp" TMUX_TMPDIR="$TMP/t" SHELL=/bin/sh
cleanup() {
  local pid
  for pid in $(jobs -rp); do kill "$pid" 2> /dev/null || true; done
  # By its path, so this can never be the user's server
  tmux -S "$TMP/t/tmux-$(id -u)/default" kill-server 2> /dev/null || true
  # A shell of its windows may still write its history while it ends
  rm -rf "$TMP" 2> /dev/null || { sleep 1 && rm -rf "$TMP"; }
}
trap cleanup EXIT

pass() { printf '\033[1;32m✓ %s: %s\033[0m\n' "$PART" "$1"; }
die() {
  printf '\033[1;31m✗ %s: %s\033[0m\n' "$PART" "$1" >&2
  printf -- '--- exit code %s, stdout:\n%s\n--- stderr:\n%s\n' "${CODE:-}" "${OUT:-}" "${ERR:-}" >&2
  exit 1
}

# ------------------------------------
# A home with three kinds of repositories
# ------------------------------------
#   ~/work/acme/core   the project acme (PROJECT_1), all settings, hooks run
#   ~/lab/tool         in the folder of the project lab (PROJECT_2), no block of its own
#   ~/free/solo        in no project's folder

export HOME="$TMP/home" GH_DATA="$TMP/gh-data"
mkdir -p "$HOME/bin" "$HOME/.config/dotfiles" "$HOME/work/acme" "$HOME/lab" "$HOME/free" "$TMP/gh" "$GH_DATA"
ln -s "$REPO/tools/dev" "$HOME/bin/dev"
CONFIG="$HOME/.config/dotfiles/config.sh"
cat > "$HOME/.gitconfig" << GIT
[user]
  name = CI Tester
  email = ci@example.com
[init]
  defaultBranch = main
[url "$TMP/origins/"]
  insteadOf = https://github.com/
[advice]
  detachedHead = false
GIT
cat > "$CONFIG" << 'CONFIG'
PROJECT_1_NAME=acme
PROJECT_1_DIR="$HOME/work"
PROJECT_1_WT_REPO="$HOME/work/acme/core"
PROJECT_1_WT_ENV_FILES=".env conf/local.env"
PROJECT_1_WT_INSTALL='echo "npm noise"; echo installed >> ~/hooks.log; test ! -e ~/install-fails'
PROJECT_1_PRETEST="test ! -e ~/pretest-fails"
PROJECT_1_WT_STOP='echo "stop $WT_BRANCH" >> ~/hooks.log; test ! -e ~/stop-fails'
PROJECT_1_TMUX_WINDOWS="shell:3:main-vertical agent:1"
PROJECT_2_NAME=lab
PROJECT_2_DIR="$HOME/lab"
TMUX_SESSION_WINDOWS="one:1 two:1"
WT_DIR="{repo}.worktrees"
WT_AFTER_NEW='echo "after $WT_PROJECT|$WT_BRANCH|$WT_PATH|$WT_REPO|$PWD" >> ~/hooks.log; test ! -e ~/after-fails'
WT_BEFORE_DONE='echo "before $WT_PROJECT|$WT_BRANCH|$WT_PATH|$WT_REPO|$PWD" >> ~/hooks.log; test ! -e ~/before-writes || echo late > late; test ! -e ~/before-fails'
CONFIG

# repository <folder> <owner/repo> — with an origin that has the branch main
repository() {
  git init -q --bare "$TMP/origins/$2.git"
  git init -q "$1"
  echo "$2" > "$1/README"
  printf '%s\n' .env conf/ node_modules/ .task/ > "$1/.gitignore"
  git -C "$1" add -A
  git -C "$1" commit -q -m init
  git -C "$1" remote add origin "https://github.com/$2.git"
  git -C "$1" push -q origin main
}
repository "$HOME/work/acme/core" Acme/core
repository "$HOME/lab/tool" jane/tool
repository "$HOME/free/solo" jane/solo
ACME="$HOME/work/acme/core" TOOL="$HOME/lab/tool" SOLO="$HOME/free/solo"

# The stand-in for gh answers from $GH_DATA through the real --jq filters:
# issue-<n>.json, comments-<n>.json, reviews-<n>.json and pull-comments-<n>.json for
# `api`, linked-<n>.json for `api graphql`, pr-<n>.json for `pr view`, and
# <state>-<branch>.json for `pr list`. The user is "jane". A file $GH_DATA/fail makes
# every call fail, $GH_DATA/fail-<word> those with that word as an argument
cat > "$TMP/gh/gh" << 'GH'
#!/bin/sh
echo "$PWD${GH_REPO:+ GH_REPO=$GH_REPO}: gh $*" >> "$GH_DATA/calls"
[ ! -e "$GH_DATA/hang" ] || { sleep 97; exit 1; }
[ ! -e "$GH_DATA/fail" ] || { echo 'error connecting to api.github.com' >&2; exit 1; }
for arg; do [ ! -e "$GH_DATA/fail-${arg##*/}" ] || { echo 'error connecting to api.github.com' >&2; exit 1; }; done
file="$GH_DATA/none.json" filter=. head="" state="" strict=false n="${2%/*}"
case "$1 $2" in
  "api user") file="$GH_DATA/user.json" ;;
  "api graphql")
    # dev status: $GH_DATA/status-<part>.json, as gh prints it. Each query is noted
    case "$*" in *"viewer { login }"*)
      printf '%s\n' "$*" >> "$GH_DATA/status-queries"
      case "$*" in
        *"is:pr author:@me"*) n=mine ;; *review-requested:@me*) n=asked ;; *reviewed-by:@me*) n=reviewed ;;
        *commenter:@me*) n=commented ;; *assignee:@me*) n=assigned ;; *"nodes(ids:"*) n=comments ;; *) n=named ;;
      esac
      [ ! -e "$GH_DATA/status-slow" ] || sleep 1
      [ ! -e "$GH_DATA/status-silent" ] || exec sleep 96
      [ ! -e "$GH_DATA/status-ended" ] || kill -TERM $$
      # A page by its cursor. Not ${*##...}, which bash, the sh of macOS, applies to each word by itself
      all="$*"
      case "$all" in *endCursor=*)
        n="$n-${all##*endCursor=}"
        [ -e "$GH_DATA/status-$n.json" ] || { echo "gh: the test has no page $n" >&2; exit 1; } ;;
      esac
      [ ! -e "$GH_DATA/status-fail-$n" ] || { echo "gh: something went wrong" >&2; exit 1; }
      [ -e "$GH_DATA/status-$n.json" ] || { echo '[{"data": {"viewer": {"login": "jane"}, "found": {"pageInfo": {"hasNextPage": false}, "nodes": []}}}]'; exit; }
      cat "$GH_DATA/status-$n.json"
      # As gh does for any error in an answer
      ! grep -q '"errors"' "$GH_DATA/status-$n.json" || { echo "gh: an error of the answer" >&2; exit 1; }
      exit ;;
    esac
    file="$GH_DATA/linked-none.json"
    for arg; do case "$arg" in n=*) [ ! -e "$GH_DATA/linked-${arg#n=}.json" ] || file="$GH_DATA/linked-${arg#n=}.json" ;; esac; done
    ;;
  "api "*/pulls/*/comments) [ ! -e "$GH_DATA/pull-comments-${n##*/}.json" ] || file="$GH_DATA/pull-comments-${n##*/}.json" ;;
  "api "*/reviews) [ ! -e "$GH_DATA/reviews-${n##*/}.json" ] || file="$GH_DATA/reviews-${n##*/}.json" ;;
  "api "*/comments) [ ! -e "$GH_DATA/comments-${n##*/}.json" ] || file="$GH_DATA/comments-${n##*/}.json" ;;
  "api "*) file="$GH_DATA/issue-${2##*/}.json" ;;
  "pr view") file="$GH_DATA/pr-$3.json" ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter="$2" ;;
    --head) head="$2" ;;
    --state) state="$2" ;;
  esac
  shift
done
[ -z "$head" ] || [ ! -e "$GH_DATA/$state-$head.json" ] || file="$GH_DATA/$state-$head.json"
[ -e "$file" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
exec jq -r "$filter" "$file"
GH
chmod +x "$TMP/gh/gh"
echo '[]' > "$GH_DATA/none.json"
echo '{"login": "jane"}' > "$GH_DATA/user.json"
PATH="$TMP/gh:$HOME/bin:$PATH"

# issue <repo> <n> [<login> [<association> [<state>]]] — an open issue by jane, unless
# given; its title is shell code that must never run. pull: the same for a PR, with
# its head on origin and <branch> instead of the state
issue() {
  jq -n --arg url "https://github.com/$1/issues/$2" --arg login "${3:-jane}" --arg assoc "${4:-OWNER}" --arg state "${5:-open}" \
    '{html_url: $url, state: $state, author_association: $assoc, user: {login: $login}, title: "$(touch ~/title-ran)"}' > "$GH_DATA/issue-$2.json"
}
pull() {
  issue "$1" "$2" "${3:-bob}" "${4:-MEMBER}"
  sed -i.bak 's|/issues/|/pull/|' "$GH_DATA/issue-$2.json"
  echo "{\"state\": \"OPEN\", \"headRefName\": \"${5:-feature-$2}\"}" > "$GH_DATA/pr-$2.json"
  local origin
  origin="$(ls -d "$TMP/origins/"*"/${1#*/}.git")"
  git -C "$origin" update-ref "refs/pull/$2/head" "$(git -C "$origin" commit-tree 'main^{tree}' -p main -m "PR $2")"
}
# linked <repo> <issue> <older> <"n closes|mentions login association [state]">... — the PRs GitHub links to it
linked() {
  local repo="$1" n="$2" older="$3" line
  shift 3
  for line; do printf '%s\n' "$line"; done | jq -R -s --arg repo "$repo" --argjson older "$older" '
    [split("\n")[] | select(. != "") | split(" ") | {how: .[1], pr: {number: (.[0] | tonumber), author: {login: .[2]},
      authorAssociation: .[3], state: (.[4] // "OPEN"), url: "https://github.com/\($repo)/pull/\(.[0])"}}]
    | [.[] | select(.how == "closes") | .pr] as $closes | [.[] | {source: .pr}] as $all
    | {data: {repository: {issue: {closedByPullRequestsReferences: {nodes: $closes},
        timelineItems: {filteredCount: (($all | length) + $older), nodes: $all}}}}}' > "$GH_DATA/linked-$n.json"
}
linked none/none none 0

# The agent notes its folder and arguments in ~/agents/<number>, then runs until it is
# ended; with ~/agent-ends it ends at once. claude and claude-work are the same one
mkdir "$HOME/agents"
cat > "$HOME/bin/claude" << 'AGENT'
#!/usr/bin/env perl
use Cwd;
my $file = "$ENV{HOME}/agents/$$";
open(my $out, '>', "$file.new"); print $out join("\n", $0 =~ /([^\/]*)$/, getcwd(), @ARGV), "\n"; close $out;
rename "$file.new", $file;
exit if -e "$ENV{HOME}/agent-ends";
$SIG{INT} = sub { exit }; sleep 300;
AGENT
chmod +x "$HOME/bin/claude"
ln -s claude "$HOME/bin/claude-work"

# merged <branch> <n> <commit> — GitHub has the merged PR n of the branch, which ends with the commit
merged() { printf '[{"number": %s, "headRefOid": "%s"}]\n' "$2" "$3" > "$GH_DATA/merged-$1.json"; }

# run <folder> <args of dev> — dev in that folder, as an agent calls it: no terminal
run() {
  local dir="$1"
  shift
  CODE=0
  (cd "$dir" && dev "$@") > "$TMP/out" 2> "$TMP/err" < /dev/null || CODE=$?
  OUT="$(cat "$TMP/out")" ERR="$(cat "$TMP/err")"
}
# ok <folder> <args>; fails <exit code> <text on stderr> <folder> <args>
ok() {
  run "$@"
  [ "$CODE" = 0 ] || die "dev ${*:2} failed"
}
fails() {
  local code="$1" text="$2"
  shift 2
  run "$@"
  [ "$CODE" = "$code" ] || die "dev ${*:2}: exit code $CODE instead of $code"
  case "$ERR" in *"$text"*) ;; *) die "dev ${*:2} does not say: $text" ;; esac
}
is() { [ "$1" = "$2" ] || die "$3: got '$1' instead of '$2'"; }
json() { printf '%s' "$OUT" | jq -r "$1" 2> /dev/null || die "stdout is not the JSON expected ($1)"; }
# in_lib <code> — the functions of dev, called by themselves
in_lib() {
  CODE=0
  (cd "$ACME" && "$BASH" -c 'source "$0" help > /dev/null; dev_load; dev_environment; dev_repo; '"$1" "$REPO/tools/dev") \
    > "$TMP/out" 2> "$TMP/err" < /dev/null || CODE=$?
  OUT="$(cat "$TMP/out")" ERR="$(cat "$TMP/err")"
  [ "$CODE" = 0 ] || die "$1 failed"
}
session() { tmux has-session -t "=$1" 2> /dev/null; }
branch() { git -C "$1" show-ref --verify --quiet "refs/heads/$2"; }
commit() { git -C "$1" commit -q --allow-empty -m "${2:-work}"; }
hooks() { [ ! -e "$HOME/hooks.log" ] || cat "$HOME/hooks.log"; }
stays() { [ -d "$1" ] && branch "$2" "$3" || die "$4: the worktree or its branch is gone"; }
gone() { [ ! -e "$1" ] && ! branch "$2" "$3" || die "$4: the worktree or its branch is left"; }

# ------------------------------------
# Parts
# ------------------------------------

part_resolve() {
  local how url
  ok "$ACME" worktree new here
  # It is the one of the current folder, or of the one -C names; -C is plain cd
  ln -s "$ACME" "$HOME/link"
  mkdir "$ACME/sub"
  for how in "$ACME/sub" "$ACME.worktrees/here" "$HOME/link"; do
    ok "$how" worktree ls
    is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "from $how"
    ok / worktree ls -C "$how"
    is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "-C $how"
  done
  ok "$HOME/work" -C acme/core wt ls
  is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "-C with a relative path before the command, and dev wt"
  ok "$HOME" -C work worktree ls -C acme/core
  is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "a second -C starts from the first"
  ok "$TOOL" worktree "-C$ACME" ls --json
  is "$(json '.[0].path')" "$ACME.worktrees/here" "-C with its path in one word, between the words"
  ok / worktree ls -C "$TOOL" --json
  is "$OUT" "[]" "another repository"
  CDPATH="$HOME/work" ok "$HOME" worktree ls -C "$SOLO"
  CDPATH="$HOME/work" fails 3 "There is no folder acme" "$HOME" worktree ls -C acme
  fails 3 "There is no folder nosuch" "$ACME" worktree ls -C nosuch
  fails 3 "See: dev worktree ls -C '$ACME'" / worktree rm -C "$ACME" nosuch
  fails 2 "-C needs the path" "$ACME" worktree ls -C
  fails 2 "-C needs the path" "$ACME" worktree ls -C ""
  fails 3 "in no git repository" "$HOME" worktree ls
  case "$ERR" in *"-C <path>"*"dev worktree ls --all"*) ;; *) die "it does not say how to name a repository" ;; esac
  fails 3 "in no git repository" / worktree ls -C "$HOME/free"
  # A name is no path, and nothing looks one up
  fails 3 "There is no folder acme" / worktree ls -C acme
  fails 2 "Unknown option: -R" / worktree ls -R acme
  fails 2 "Unknown option: --repo" / worktree ls --repo acme
  pass "the repository of the current folder, or of the path of -C"

  # An address of another repository finds the one checkout of it that config.sh leads to
  for url in https://github.com/jane/tool/issues/99 http://www.github.com/Jane/Tool/pull/99/files; do
    fails 3 "no issue or PR 99" "$SOLO" task "$url"
  done
  tail -1 "$GH_DATA/calls" | grep -q "^$TOOL: " || die "gh was not asked in the repository of the address"
  fails 3 "this folder is not in that repository" "$ACME" task https://github.com/jane/solo/issues/1
  case "$ERR" in *"-C <path>"*) ;; *) die "it does not say how to name the repository" ;; esac
  fails 3 "is of no/where" / review https://github.com/no/where/pull/1
  # A fork's other remote, and remotes that tell nothing: GitHub then compares the address
  git -C "$SOLO" remote add upstream https://github.com/acme/solo.git
  fails 3 "no issue or PR 98" "$SOLO" task https://github.com/Acme/solo/issues/98
  git -C "$SOLO" remote remove upstream
  git -C "$SOLO" remote set-url origin "$TMP/origins/jane/solo.git"
  fails 3 "no issue or PR 97" "$SOLO" task https://github.com/no/where/issues/97
  tail -1 "$GH_DATA/calls" | grep -q "^$SOLO: " || die "gh was not asked in the current repository"
  mkdir "$HOME/lab2"
  printf '%s\n' 'PROJECT_3_NAME=lab2' 'PROJECT_3_DIR="$HOME/lab2"' >> "$CONFIG"
  git clone -q "$TOOL" "$HOME/lab2/tool"
  git -C "$HOME/lab2/tool" remote set-url origin git@work-host:Jane/Tool.git
  fails 3 "$HOME/lab2/tool" / task https://github.com/jane/tool/issues/99
  case "$ERR" in *"$TOOL"*) ;; *) die "the tie does not list both" ;; esac
  is "$OUT" "" "stdout of a tie"
  # Inside one of them it is that one
  fails 3 "no issue or PR 99" "$HOME/lab2/tool" task https://github.com/jane/tool/issues/99
  tail -1 "$GH_DATA/calls" | grep -q "^$HOME/lab2/tool: " || die "the current one of two checkouts was not taken"
  pass "an address of another repository: one checkout of it, never a guess between two"

  # A main repo that is missing, and one that is only a folder of another one
  mv "$ACME" "$ACME.away"
  fails 3 "There is no folder" / worktree rm here -C "$ACME"
  fails 3 "in no git repository" "$ACME.worktrees/here" worktree rm here
  git init -q "$HOME/work"
  mkdir "$ACME"
  fails 3 "there is no worktree, branch or session here" / worktree rm here -C "$ACME"
  [ -d "$ACME.worktrees/here" ] || die "a worktree of a missing main repo was removed"
  pass "a missing main repo, or one inside another, stops"

  fails 2 "Unknown command: nosuch" / nosuch
  fails 2 "Unknown option: --nosuch" "$TOOL" worktree ls --nosuch
  fails 2 "Only one --from" "$TOOL" worktree new x --from a --from=b
  fails 2 "--from needs a value" "$TOOL" worktree new x --from
  fails 2 "--json takes no value" "$TOOL" worktree ls --json=no
  fails 2 "ls takes no arguments" "$TOOL" worktree ls x
  fails 2 "Give one branch" "$TOOL" worktree new
  fails 2 "Not a branch name" "$TOOL" worktree new "a..b"
  fails 2 "Not a branch name" "$TOOL" worktree new -- "-x"
  # The names of a first version say what they are now, and do nothing
  for how in new ls rm; do
    fails 2 "It is: dev worktree $how" "$ACME" "$how" here
    fails 2 "It is: dev worktree $how" / help "$how"
  done
  fails 2 "There are: dev worktree new, dev worktree ls, dev worktree rm" "$ACME" wt nosuch
  [ -d "$ACME.away.worktrees/here" ] || [ -d "$ACME.worktrees/here" ] || die "an old name removed something"
  ok / worktree
  is "$OUT" "$(dev help worktree)" "dev worktree alone"
  ok / wt rm --help
  is "$OUT" "$(dev help worktree rm)" "the help of dev wt rm"
  for how in "" status task review worktree "worktree new" "wt ls" "worktree rm" run stop; do
    ok / help $how
    is "${OUT%% dev*}" "Usage:" "help $how"
    [ -z "$ERR" ] || die "help $how writes to stderr"
  done
  ok / worktree rm --force --help
  case "$OUT" in "Usage: dev worktree rm "*) ;; *) die "rm --help is not the help of rm" ;; esac
  pass "wrong usage has its exit code; help"
}

part_settings() {
  ok / worktree new a/b -C "$ACME" --json
  is "$(json .path)" "$ACME.worktrees/a-b" "path"
  is "$(json '[.project, .session, .install, .created, .from, .branch] | map(tostring) | join(" ")')" \
    "acme acme-a-b ok true origin/main a/b" "the result of a project"
  is "$(hooks)" "installed
after acme|a/b|$ACME.worktrees/a-b|$ACME|$ACME.worktrees/a-b" "the hooks of a project"
  is "$(tmux list-windows -t =acme-a-b -F '#{window_name}:#{window_panes}:#{window_active}' | xargs)" "shell:3:1 agent:1:0" "its windows"
  is "$(tmux list-panes -t =acme-a-b:=shell -F '#{pane_active}' | xargs)" "1 0 0" "its first pane"
  is "$(tmux list-panes -t =acme-a-b:=shell -F '#{pane_left}' | grep -cx 0)" 1 "the panes on the left in the layout main-vertical"
  pass "a project's own repository: all its settings"

  : > "$HOME/hooks.log"
  ok "$TOOL" worktree new x --json
  is "$(json '[.path, .project, .session, .install] | join(" ")')" "$TOOL.worktrees/x lab tool-x none" "in a project's folder"
  is "$(hooks)" "after lab|x|$TOOL.worktrees/x|$TOOL|$TOOL.worktrees/x" "the hooks in a project's folder"
  is "$(tmux list-windows -t =tool-x -F '#{window_name}' | xargs)" "one two" "the default windows"
  # The deepest folder wins
  mkdir "$HOME/lab/deep"
  printf '%s\n' 'PROJECT_3_NAME=deep' 'PROJECT_3_DIR="$HOME/lab/deep"' 'PROJECT_3_TMUX_WINDOWS="only:1"' \
    'PROJECT_3_WT_DIR="$HOME/deep wt"' 'PROJECT_3_WT_INSTALL="touch ~/wrong"' 'PROJECT_3_WT_BRANCH=nosuch' >> "$CONFIG"
  repository "$HOME/lab/deep/inner" jane/inner
  ok "$HOME/lab/deep/inner" worktree new y --json
  is "$(json '[.path, .project, .session, .install, .from] | join(" ")')" "$HOME/deep wt/inner-y deep inner-y none origin/main" "the deepest folder"
  is "$(tmux list-windows -t =inner-y -F '#{window_name}' | xargs)" only "the windows of the folder's project"
  [ ! -e "$HOME/wrong" ] || die "the install of another repository ran"
  pass "a repository in a project's folder takes its name, windows and WT_DIR, never its install or base"

  : > "$HOME/hooks.log"
  ok "$SOLO" worktree new z --json
  is "$(json .project)" null "outside every folder"
  is "$(hooks)" "" "the hooks outside every folder"
  case "$ERR" in *"WT_AFTER_NEW was skipped"*) ;; *) die "the skipped hook is not named" ;; esac
  # The same folder in two projects: the hooks could store files under the wrong one
  printf '%s\n' 'PROJECT_4_NAME=lab-b' 'PROJECT_4_DIR="$HOME/lab"' >> "$CONFIG"
  fails 3 "in the folder of several projects: lab lab-b" "$TOOL" worktree new w
  [ ! -e "$TOOL.worktrees/w" ] || die "a repository of two projects got a worktree"
  printf '%s\n' 'PROJECT_5_NAME=acme-api' 'PROJECT_5_WT_REPO="$HOME/work/acme/core"' >> "$CONFIG"
  ok "$ACME" worktree new two-blocks --json
  is "$(json .project)" acme "the first of two blocks of one repository"
  case "$ERR" in *"have this repository: acme acme-api"*"first one decides: acme"*) ;; *) die "it does not say which block decides" ;; esac
  pass "no project: no hooks, said; the first block of a repository decides, two with one folder are an error"

  # No config at all, and no {repo} in WT_DIR
  rm "$CONFIG"
  ok "$SOLO" worktree new plain
  is "$OUT" "$HOME/free/solo-plain" "the path without any settings"
  ok "$SOLO" worktree rm plain
  gone "$HOME/free/solo-plain" "$SOLO" plain "without any settings"
  pass "without config.sh"
}

part_new() {
  local tip
  echo secret > "$ACME/.env"
  mkdir "$ACME/conf"
  echo local > "$ACME/conf/local.env"
  ok "$ACME" worktree new one
  is "$OUT" "$ACME.worktrees/one" "stdout is only the path"
  is "$(cat "$ACME.worktrees/one/.env" "$ACME.worktrees/one/conf/local.env" | xargs)" "secret local" "the env files"
  # A local branch, one that only origin has, and another base
  git -C "$ACME" branch local-one
  commit "$ACME" ahead
  tip="$(git -C "$ACME" rev-parse HEAD)"
  git -C "$ACME" push -q origin HEAD:refs/heads/remote-one HEAD:refs/heads/release
  git -C "$ACME" update-ref -d refs/remotes/origin/remote-one
  git -C "$ACME" update-ref -d refs/remotes/origin/release
  ok "$ACME" worktree new local-one --json
  is "$(json .from)" "local-one (local)" "from"
  ok "$ACME" worktree new remote-one
  is "$(git -C "$ACME.worktrees/remote-one" rev-parse HEAD)" "$tip" "the branch on origin"
  is "$(git -C "$ACME.worktrees/remote-one" rev-parse --abbrev-ref '@{upstream}')" origin/remote-one "its upstream"
  ok "$ACME" worktree new from-release --from release
  is "$(git -C "$ACME.worktrees/from-release" rev-parse HEAD)" "$tip" "--from"
  fails 3 "There is no nosuch to start from" "$ACME" worktree new other --from nosuch
  [ ! -e "$ACME.worktrees/other" ] && ! branch "$ACME" other || die "an unknown base left something"
  pass "env files; a local branch, one on origin, a base"

  # origin/HEAD is not set by git init + remote add, so origin is asked
  git -C "$TMP/origins/jane/tool.git" symbolic-ref HEAD refs/heads/trunk
  git -C "$TOOL" push -q origin main:trunk
  ok "$TOOL" worktree new t --json
  is "$(json .from)" origin/trunk "origin's default branch"
  git -C "$SOLO" remote remove origin
  ok "$SOLO" worktree new s --json
  is "$(json .from)" main "without origin"
  case "$ERR" in *"no origin"*) ;; *) die "a missing origin is not named" ;; esac
  pass "the default base, from origin and without one"

  # Refusals leave nothing
  fails 4 "main is checked out in the main repo" "$ACME" worktree new main
  mkdir -p "$ACME.worktrees/taken"
  fails 4 "is not the worktree of taken" "$ACME" worktree new taken
  tmux new-session -d -s acme-foreign -c "$TOOL"
  fails 4 "was opened elsewhere" "$ACME" worktree new foreign
  [ ! -e "$ACME.worktrees/foreign" ] && ! branch "$ACME" foreign && ! branch "$ACME" taken || die "a refusal left something"
  mkdir "$ACME.worktrees/left"
  tmux new-session -d -s acme-left -c "$ACME.worktrees/left"
  rmdir "$ACME.worktrees/left"
  fails 4 "is left of a removed worktree" "$ACME" worktree new left
  git -C "$ACME" worktree add -q "$HOME/lost" -b lost
  rm -rf "$HOME/lost"
  fails 4 "The worktree of lost is missing" "$ACME" worktree new lost
  pass "the main repo's branch, a folder in the way, another's session, a missing worktree"

  touch "$HOME/pretest-fails"
  : > "$HOME/hooks.log"
  fails 1 "PRETEST failed" "$ACME" worktree new gated
  is "$(hooks)" "" "hooks after a failed PRETEST"
  rm "$HOME/pretest-fails"
  touch "$HOME/install-fails" "$HOME/after-fails"
  fails 1 "WT_AFTER_NEW failed" "$ACME" worktree new gated
  case "$ERR" in *"WT_INSTALL failed"*) ;; *) die "a failed install is not named" ;; esac
  ! session acme-gated || die "a session was opened after WT_AFTER_NEW failed"
  rm "$HOME/after-fails"
  ok "$ACME" worktree new gated --json
  is "$(json '[.install, .created, .session] | map(tostring) | join(" ")')" "failed false acme-gated" "a failed install only warns"
  ok "$ACME" worktree ls
  case "$OUT" in *"gated	install-failed"*) ;; *) die "ls does not name the failed install" ;; esac
  issue Acme/core 3
  ok "$ACME" task 3 --json
  is "$(json .install)" failed "the failed install of a new task"
  : > "$HOME/hooks.log"
  ok "$ACME" task 3 --json
  is "$(json .install):$(hooks)" "failed:" "a task again after a failed install, which its agent may be repairing"
  case "$ERR" in *"dev worktree new 'issue-3'"*) ;; *) die "it does not say how to try the install again" ;; esac
  rm "$HOME/install-fails"
  ok "$ACME" worktree new issue-3 --json
  is "$(json .install):$(hooks)" "ok:installed" "dev worktree new after a failed install"
  ok "$ACME" worktree new issue-3 --json
  is "$(json .install)" none "dev worktree new after that"
  # A function that only the user's interactive shell has, as nvm is one
  echo 'use_node() { echo "node for $WT_BRANCH in $PWD" >> ~/hooks.log; [ "$1" = 20 ]; }' > "$HOME/.bashrc"
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="use_node 20 \&\& echo installed >> ~\/hooks.log"/' "$CONFIG"
  : > "$HOME/hooks.log"
  SHELL="$BASH" ok "$ACME" worktree new function --json
  is "$(json .install):$(hooks | head -n 2)" "ok:node for function in $ACME.worktrees/function
installed" "an install by a function"
  sed -i.bak 's/use_node 20/use_node 18/' "$CONFIG"
  SHELL="$BASH" ok "$ACME" worktree new function-fails --json
  is "$(json .install)" failed "an install by a function that fails"
  pass "PRETEST stops before the install, WT_AFTER_NEW before the session, the install warns, also as a function"
}

part_repeat() {
  local i pid
  # The same call at the same moment: one worktree, one setup, one session
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="sleep 1; echo installed >> ~\/hooks.log"/' "$CONFIG"
  for i in 1 2 3; do
    (cd "$ACME" && dev worktree new same --json > "$TMP/same.$i" 2> "$TMP/same.$i.err" < /dev/null) &
  done
  for pid in $(jobs -p); do wait "$pid" || die "one of three same calls failed: $(cat "$TMP"/same.*.err)"; done
  is "$(cat "$TMP"/same.? | jq -s -c 'map(.created) | sort')" "[false,false,true]" "who made it"
  is "$(hooks | grep -c installed)" 1 "installs of three same calls"
  is "$(tmux list-sessions -F '#{session_name}')" acme-same "sessions of three same calls"
  is "$(ls "$ACME/.git/dev")" "" "locks and markers left"
  pass "three same calls at once make one worktree, setup and session"

  # Killed in its install: the next call takes over the lock and finishes
  : > "$HOME/hooks.log"
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="touch ~\/installing; sleep 30"/' "$CONFIG"
  (cd "$ACME" && exec dev worktree new cut > /dev/null 2>&1 < /dev/null) &
  pid=$!
  for i in $(seq 300); do [ ! -e "$HOME/installing" ] || break; sleep 0.1; done
  [ -e "$HOME/installing" ] || die "the install did not start"
  kill -9 "$pid"
  wait "$pid" 2> /dev/null || true
  [ -L "$ACME/.git/dev/lock-cut" ] || die "the killed call left no lock, so this proves nothing"
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="echo installed >> ~\/hooks.log"/' "$CONFIG"
  ok "$ACME" worktree ls --json
  is "$(json '.[] | select(.branch == "cut") | .setup_finished')" false "ls names the unfinished setup"
  ok "$ACME" worktree new cut
  case "$ERR" in *"was not finished"*) ;; *) die "the interrupted setup is not named" ;; esac
  is "$(hooks | cut -d '|' -f 1 | xargs)" "installed after acme" "the setup done again"
  session acme-cut || die "the finished worktree has no session"
  : > "$HOME/hooks.log"
  ok "$ACME" worktree new cut --from release
  is "$(hooks)" "" "the setup of a finished worktree"
  case "$ERR" in *"--from release does nothing"*) ;; *) die "an ignored --from is not named" ;; esac
  # A lost session comes back, one from before the marker counts as set up
  tmux kill-session -t =acme-cut
  ok "$ACME" worktree new cut
  session acme-cut || die "a lost session did not come back"
  git -C "$ACME" worktree add -q "$HOME/by-hand" -b by-hand
  ok "$ACME" worktree new by-hand
  is "$OUT" "$HOME/by-hand" "a worktree made by hand elsewhere"
  is "$(hooks)" "" "the setup of a worktree made by hand"
  pass "an interrupted setup is finished by the next call, a finished one is left alone"
}

part_ls() {
  local odd="odd \"q' \$(touch ran) é"
  ok "$ACME" worktree new clean
  ok "$ACME" worktree new work
  commit "$ACME.worktrees/work"
  touch "$ACME.worktrees/work/new-file"
  git -C "$ACME" worktree add -q --detach "$HOME/$odd"
  git -C "$ACME" worktree lock "$HOME/$odd"
  git -C "$ACME" worktree add -q "$HOME/lost" -b lost
  rm -rf "$HOME/lost"
  ok "$ACME" worktree ls
  is "$OUT" "lost	missing	$HOME/lost	-
-	detached,locked	$HOME/$odd	-
clean	clean	$ACME.worktrees/clean	acme-clean
work	uncommitted,unpushed:1	$ACME.worktrees/work	acme-work" "ls" # git sorts by path
  ok "$ACME" worktree ls --json
  is "$(json length)" 4 "ls --json"
  is "$(json '.[1] | [.path, .branch, .locked] | tojson')" "$(jq -nc --arg p "$HOME/$odd" '[$p, null, true]')" "an odd path in JSON"
  [ ! -e "$HOME/ran" ] && [ ! -e "$ACME/ran" ] || die "a name ran as code"
  pass "states, a line each, and JSON with an odd path"

  ok "$TOOL" worktree new other
  printf '%s\n' 'PROJECT_3_NAME=bad-a' 'PROJECT_3_DIR="$HOME/free"' 'PROJECT_4_NAME=bad-b' 'PROJECT_4_DIR="$HOME/free"' >> "$CONFIG"
  run / worktree ls --all --json
  is "$CODE" 1 "ls --all with a repository it cannot list"
  is "$(json 'map(select(.kind == "main") | "\(.repo) \(.settings)") | join(", ")')" "$ACME project acme, $TOOL folder of lab" "ls --all"
  is "$(json 'map(select(.kind != "main")) | length')" 5 "the worktrees of ls --all"
  case "$ERR" in *"$SOLO"*) ;; *) die "ls --all does not name the repository it cannot list" ;; esac
  sed -i.bak /bad-b/d "$CONFIG"
  mkdir "$HOME/free/zzz" # the last one looked at is no repository
  ok / worktree ls --all
  is "$(cat "$GH_DATA/calls" 2> /dev/null)" "" "GitHub was asked by ls"
  pass "every known repository"
}

part_rm() {
  # Worktree, branch and sessions, whoever made them and wherever they are
  ok "$ACME" worktree new feature/a
  tmux new-session -d -s acme-feature-a-2 -c "$TOOL"            # a longer name, elsewhere
  mkdir "$ACME.worktrees/feature-a/conf"
  tmux new-session -d -s mine -c "$ACME.worktrees/feature-a/conf" # another name, inside
  : > "$HOME/hooks.log"
  ok "$TOOL" worktree rm feature/a -C "$ACME" --json
  is "$(json '.[0] | [.status, .branch, .path, (.sessions | sort | join("+"))] | join(" ")')" \
    "removed feature/a $ACME.worktrees/feature-a acme-feature-a+mine" "the result"
  gone "$ACME.worktrees/feature-a" "$ACME" feature/a "rm"
  is "$(tmux list-sessions -F '#{session_name}')" acme-feature-a-2 "the sessions left"
  is "$(hooks)" "before acme|feature/a|$ACME.worktrees/feature-a|$ACME|$ACME.worktrees/feature-a
stop feature/a" "the hooks of rm"
  is "$(ls "$ACME/.git/dev")" "" "locks left"
  for where in "$TOOL" "$SOLO"; do
    git -C "$where" worktree add -q "$HOME/any where" -b topic
    fails 4 "not a worktree of the repository" "$ACME" worktree rm "$HOME/any where"
    ok "$where" worktree rm "$HOME/any where"
    gone "$HOME/any where" "$where" topic "a worktree made by hand"
  done
  git -C "$TOOL" worktree add -q --detach "$HOME/detached"
  fails 4 "it has: no branch" "$TOOL" worktree rm detached
  ok "$TOOL" worktree rm "$HOME/detached"
  [ ! -e "$HOME/detached" ] || die "a detached worktree is left"
  pass "worktree, branch and its sessions, in any repository, by branch or path"

  # The name with dashes; a/b and a-b are told apart
  ok "$TOOL" worktree new a/b
  ok "$TOOL" worktree rm a-b
  gone "$TOOL.worktrees/a-b" "$TOOL" a/b "the name with dashes"
  git -C "$TOOL" worktree add -q "$HOME/x1" -b p/q/r
  git -C "$TOOL" worktree add -q "$HOME/x2" -b p-q/r
  fails 3 "fits several worktrees" "$TOOL" worktree rm p-q-r
  ok "$TOOL" worktree rm p/q/r p-q/r
  is "$(cut -f 1 <<< "$OUT" | xargs)" "removed removed" "two at once"
  # What is left when a part went another way
  ok "$TOOL" worktree new half
  rm -rf "$TOOL.worktrees/half"
  ok "$TOOL" worktree rm half
  gone "$TOOL.worktrees/half" "$TOOL" half "a folder deleted by hand"
  ! session tool-half || die "the session of a missing worktree is left"
  ok "$TOOL" worktree new half
  git -C "$TOOL" worktree remove --force "$TOOL.worktrees/half"
  ok "$TOOL" worktree rm half
  ! branch "$TOOL" half && ! session tool-half || die "a branch or session without its worktree is left"
  fails 3 "there is no worktree, branch or session half" "$TOOL" worktree rm half
  is "$OUT" "not-found	half	Nothing to clean up: there is no worktree, branch or session half" "the line of what is not there"
  pass "names with dashes, and what is left of a worktree"

  # --dry-run changes nothing; one refusal does not stop the others
  ok "$ACME" worktree new one
  ok "$ACME" worktree new two
  : > "$HOME/hooks.log"
  touch "$ACME.worktrees/one/unsaved"
  run "$ACME" worktree rm one two --dry-run
  is "$CODE:$OUT" "4:refused	one	uncommitted or untracked files
would-remove	two	$ACME.worktrees/two" "--dry-run"
  is "$(hooks)" "" "hooks of --dry-run"
  stays "$ACME.worktrees/two" "$ACME" two "--dry-run"
  run "$ACME" worktree rm nosuch one two --json
  is "$CODE:$(json 'map(.status) | join(" ")')" "4:not-found refused removed" "several"
  ok "$ACME" worktree rm one --force
  gone "$ACME.worktrees/one" "$ACME" one "--force"
  # The tmux server restarts during a hook, and gives the id of the worktree's
  # session to somebody else's
  tmux kill-server
  ok "$ACME" worktree new again
  where="$(tmux display-message -p -t =acme-again: '#{session_id}')"
  cat >> "$CONFIG" << 'CONFIG'
PROJECT_1_WT_STOP='tmux kill-server; for n in 1 2 3 4 5 6 7 8 9; do tmux new-session -d -s precious -c ~ && break; sleep 0.2; done'
CONFIG
  ok "$ACME" worktree rm again
  session precious || die "rm closed the session of somebody else"
  is "$(tmux display-message -p -t =precious: '#{session_id}')" "$where" "the id given again, without which this proves nothing"
  fails 2 "Give the branch" "$ACME" worktree rm
  fails 2 "--yes goes with --finished" "$ACME" worktree rm x --yes
  pass "--dry-run, several at once, --force"
}

part_keeps() {
  local wt="$ACME.worktrees/keep" socket
  ok "$ACME" worktree new keep
  echo work > "$wt/unsaved"
  : > "$HOME/hooks.log"
  fails 4 "only the user decides" "$ACME" worktree rm keep
  git -C "$ACME" config status.showUntrackedFiles no # hides it from a plain status
  fails 4 "uncommitted or untracked files" "$ACME" worktree rm keep
  rm "$wt/unsaved"
  is "$(hooks)" "" "hooks of a refused rm"
  # What WT_BEFORE_DONE writes counts too, and its failure stops also --force
  touch "$HOME/before-writes"
  fails 4 "uncommitted or untracked files" "$ACME" worktree rm keep
  rm "$HOME/before-writes" "$wt/late"
  touch "$HOME/before-fails"
  fails 4 "WT_BEFORE_DONE failed" "$ACME" worktree rm keep --force
  if hooks | grep -q '^stop'; then die "WT_STOP ran although WT_BEFORE_DONE failed"; fi
  rm "$HOME/before-fails"
  touch "$HOME/stop-fails"
  fails 4 "WT_STOP failed" "$ACME" worktree rm keep --force
  rm "$HOME/stop-fails"
  stays "$wt" "$ACME" keep "a failing hook"
  session acme-keep || die "a refused rm closed the session"
  pass "unsaved files, also those of WT_BEFORE_DONE; a failing hook, also with --force"

  git -C "$ACME" worktree lock "$wt"
  fails 4 "worktree unlock" "$ACME" worktree rm keep --force
  git -C "$ACME" worktree unlock "$wt"
  fails 4 "current folder is inside" "$wt" worktree rm keep --force
  case "$ERR" in *"cd '$ACME' && dev worktree rm 'keep'"*) ;; *) die "the command for another folder is not named" ;; esac
  # In its session, as told by the pane; the one of the client, which looks at another, does not count
  tmux new-session -d -s looked-at -c "$HOME"
  socket="$(tmux display-message -p -t =looked-at: '#{socket_path},#{pid},#{session_id}' | tr -d '$')"
  export TMUX="$socket" TMUX_PANE
  TMUX_PANE="$(tmux display-message -p -t =acme-keep: '#{pane_id}')"
  fails 4 "runs in the tmux session of the worktree" "$ACME" worktree rm keep --force
  unset TMUX TMUX_PANE
  git -C "$ACME" worktree add -q "$wt/node_modules/inner" -b inner
  fails 4 "Another worktree is inside" "$ACME" worktree rm keep --force
  ok "$ACME" worktree rm inner
  fails 4 "This is the main checkout" "$ACME" worktree rm "$ACME" --force
  fails 4 "checked out in the main repo" "$ACME" worktree rm main --force
  git -C "$ACME" checkout -q -b elsewhere
  fails 4 "is the base branch" "$ACME" worktree rm main --force
  stays "$wt" "$ACME" keep "the refusals"
  pass "locked, the current folder or session, a worktree inside, the main checkout, the base branch"

  # The folder says one branch, git another; plain folders; another repository there
  git -C "$wt" checkout -q -b switched
  fails 4 "it has: switched" "$ACME" worktree rm keep --force
  git -C "$wt" checkout -q --detach
  fails 4 "it has: no branch" "$ACME" worktree rm keep --force
  git -C "$wt" checkout -q keep
  mkdir "$ACME.worktrees/plain" "$HOME/plain"
  fails 4 "not a worktree of the repository" "$ACME" worktree rm plain --force
  fails 4 "not a worktree of the repository" "$TOOL" worktree rm "$HOME/plain" -C "$ACME" --force
  fails 4 "not a worktree of the repository" "$TOOL" worktree rm "$wt" --force
  fails 3 "has no worktree there" "$ACME" worktree rm "$HOME/nothing" --force
  mv "$wt" "$HOME/moved"
  git init -q "$wt"
  fails 4 "no longer the worktree git knows" "$ACME" worktree rm keep --force
  rm -rf "$wt"
  mv "$HOME/moved" "$wt"
  # A branch that begins with the folder's name is not another's
  ok "$ACME" worktree new acme-shop
  fails 3 "there is no worktree, branch or session shop" "$ACME" worktree rm shop
  stays "$wt" "$ACME" keep "the mismatches"
  tmux kill-session -t =acme-keep
  tmux new-session -d -s acme-keep -c "$TOOL"
  ok "$ACME" worktree rm keep
  session acme-keep || die "the session of another repository was closed"
  case "$ERR" in *"acme-keep stays"*) ;; *) die "the session that stays is not named" ;; esac
  pass "another branch, a plain folder, another repository in its place, another's session"

  # .task/ outside every project, where no hook saves it
  ok "$SOLO" worktree new t
  mkdir "$SOLO.worktrees/t/.task"
  fails 4 "its .task/, which nothing saves" "$SOLO" worktree rm t
  ok "$SOLO" worktree rm t --force
  gone "$SOLO.worktrees/t" "$SOLO" t "--force with .task/"
  ok "$ACME" worktree new with-task
  mkdir "$ACME.worktrees/with-task/.task"
  ok "$ACME" worktree rm with-task
  pass "a .task/ that nothing saves"
}

part_commits() {
  local wt="$TOOL.worktrees" tip origin="$TMP/origins/jane/tool.git"
  ok "$TOOL" worktree new w
  commit "$wt/w"
  tip="$(git -C "$wt/w" rev-parse HEAD)"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm w
  # Pushed; then deleted on origin, which the remote-tracking branch does not show
  git -C "$wt/w" push -q origin w
  ok "$TOOL" worktree rm w --dry-run
  git -C "$origin" update-ref -d refs/heads/w
  git -C "$TOOL" show-ref --verify --quiet refs/remotes/origin/w || die "no stale branch, so this proves nothing"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm w
  # A merged PR has it, also a squashed one that got one more commit on GitHub
  git -C "$origin" update-ref refs/pull/7/head "$(git -C "$origin" commit-tree "main^{tree}" -p "$tip" -m more)"
  merged w 7 "$(git -C "$origin" rev-parse refs/pull/7/head)"
  touch "$GH_DATA/fail"
  fails 4 "GitHub did not answer" "$TOOL" worktree rm w
  rm "$GH_DATA/fail"
  ok "$TOOL" worktree rm w --dry-run
  commit "$wt/w" "after the merge"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm w
  # Merged into main by somebody else, which this clone has not fetched yet
  tip="$(git -C "$wt/w" rev-parse HEAD)"
  git -C "$wt/w" push -q origin HEAD:refs/tmp/x
  git -C "$origin" update-ref refs/heads/main "$(git -C "$origin" commit-tree "$tip^{tree}" -p main -p "$tip" -m merge)"
  git -C "$origin" update-ref -d refs/tmp/x
  ok "$TOOL" worktree rm w
  gone "$wt/w" "$TOOL" w "commits merged on origin"
  pass "commits on origin now, not once; in a merged PR; in a base not fetched yet"

  ok "$TOOL" worktree new q
  commit "$wt/q"
  git -C "$TOOL" remote set-url origin https://github.com/no/where.git
  fails 4 "origin did not answer" "$TOOL" worktree rm q
  git -C "$TOOL" remote set-url origin https://github.com/jane/tool.git
  # A review is the PR's own commits, also after more were pushed
  git -C "$origin" update-ref refs/pull/9/head "$(git -C "$origin" commit-tree "main^{tree}" -p main -m nine)"
  git -C "$TOOL" fetch -q origin refs/pull/9/head
  git -C "$TOOL" worktree add -q "$wt/review-9" -b review-9 FETCH_HEAD
  git -C "$origin" update-ref refs/pull/9/head "$(git -C "$origin" commit-tree "main^{tree}" -p refs/pull/9/head -m ten)"
  ok "$TOOL" worktree rm review-9 --dry-run
  commit "$wt/review-9" mine
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm review-9
  # A commit made by WT_BEFORE_DONE while it runs
  ok "$TOOL" worktree new late
  sed -i.bak "s/^WT_BEFORE_DONE=.*/WT_BEFORE_DONE='git commit -q --allow-empty -m late'/" "$CONFIG"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm late
  stays "$wt/late" "$TOOL" late "a commit during the hook"
  # Without a worktree the branch alone counts; without origin the base does
  git -C "$TOOL" branch alone "$(git -C "$TOOL" commit-tree "HEAD^{tree}" -p HEAD -m alone)"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" worktree rm alone
  git -C "$SOLO" remote remove origin
  ok "$SOLO" worktree new s
  commit "$SOLO.worktrees/s"
  fails 4 "not in main, and the repository has no origin" "$SOLO" worktree rm s
  git -C "$SOLO" merge -q s
  ok "$SOLO" worktree rm s
  pass "a silent origin, reviews, a commit during the hook, a branch alone, no origin"
}

part_finished() {
  local wt="$ACME.worktrees" n pane
  for n in 1 2 3 4; do
    ok "$ACME" worktree new "issue-$n"
    commit "$wt/issue-$n"
  done
  merged issue-1 11 "$(git -C "$ACME" rev-parse issue-1)"
  merged issue-3 13 "$(git -C "$ACME" rev-parse issue-3)"
  touch "$wt/issue-3/unsaved"
  merged issue-4 14 "$(git -C "$ACME" rev-parse issue-4)"
  commit "$wt/issue-4" "after the merge"
  git -C "$TMP/origins/Acme/core.git" update-ref refs/pull/14/head main
  for n in 5 6; do
    ok "$ACME" worktree new "review-$n"
    commit "$wt/review-$n" "the PR's commit"
  done
  echo '{"state": "CLOSED"}' > "$GH_DATA/pr-5.json"
  echo '{"state": "OPEN"}' > "$GH_DATA/pr-6.json"
  # Merged, but no task, or not where dev puts one
  ok "$ACME" worktree new feature
  merged feature 20 "$(git -C "$ACME" rev-parse feature)"
  git -C "$ACME" worktree add -q "$HOME/somewhere" -b issue-9
  merged issue-9 19 "$(git -C "$ACME" rev-parse issue-9)"
  local kept="kept	issue-2	no merged PR
kept	issue-3	uncommitted or untracked files
kept	issue-4	commits that are not in its merged PR
kept	review-6	its PR is open"
  ok "$ACME" worktree rm --finished --dry-run
  is "$OUT" "$kept
would-remove	issue-1	$wt/issue-1
would-remove	review-5	$wt/review-5" "--finished --dry-run"
  run / worktree rm --finished -C "$ACME"
  is "$CODE" 4 "--finished without --yes and a terminal"
  case "$OUT$ERR" in *would-remove*"needs --yes"*) ;; *) die "it does not name --yes and what it found" ;; esac
  touch "$GH_DATA/fail"
  fails 1 "GitHub did not answer" "$ACME" worktree rm --finished --yes
  rm "$GH_DATA/fail"
  fails 2 "takes no --force" "$ACME" worktree rm --finished --yes --force
  fails 2 "give no branch" "$ACME" worktree rm --finished issue-1
  stays "$wt/issue-1" "$ACME" issue-1 "--finished that removes nothing"
  pass "what is finished and what is kept, with the reasons; nothing goes without a yes"

  # In a terminal it asks
  answer() {
    rm -f "$HOME/code"
    pane="$(tmux new-session -d -P -F '#{pane_id}' -s asks -c "$ACME" -e "PATH=$PATH" -e "GH_DATA=$GH_DATA" \
      'dev worktree rm --finished; echo $? > ~/code')"
    for n in $(seq 300); do [[ "$(tmux capture-pane -p -t "$pane")" != *'[y/N]'* ]] || break; sleep 0.1; done
    OUT="$(tmux capture-pane -p -J -t "$pane")"
    tmux send-keys -t "$pane" "$1" Enter
    for n in $(seq 300); do [ ! -s "$HOME/code" ] || break; sleep 0.1; done
  }
  answer n
  case "$OUT" in *"their .task/, tmux and background sessions and local branch: "*) ;; *) die "the question does not name all that goes" ;; esac
  is "$(cat "$HOME/code")" 4 "a no"
  stays "$wt/issue-1" "$ACME" issue-1 "a no"
  answer y
  is "$(cat "$HOME/code")" 0 "a yes"
  gone "$wt/issue-1" "$ACME" issue-1 "a merged task"
  gone "$wt/review-5" "$ACME" review-5 "the review of a closed PR"
  for n in issue-2 issue-3 issue-4 review-6 feature; do stays "$wt/$n" "$ACME" "$n" "--finished"; done
  stays "$HOME/somewhere" "$ACME" issue-9 "a worktree not named as a task"
  ok "$ACME" worktree rm --finished --yes --json
  is "$(json 'map(.status) | unique | join(" ")')" kept "nothing left to remove"
  rm "$wt/issue-3/unsaved"
  git -C "$ACME" worktree lock "$wt/issue-3"
  fails 4 "locked" "$ACME" worktree rm --finished --yes
  git -C "$ACME" worktree unlock "$wt/issue-3"
  ok "$ACME" worktree rm --finished --yes
  gone "$wt/issue-3" "$ACME" issue-3 "--yes"
  # Also when only tasks are there to ask about
  ok "$ACME" worktree rm review-6 --force
  touch "$GH_DATA/fail"
  fails 1 "GitHub did not answer about issue-2" "$ACME" worktree rm --finished --yes
  pass "a yes in a terminal, or --yes, removes them and nothing else"
}

part_review() {
  local wt="$ACME.worktrees" origin="$TMP/origins/Acme/core.git" links="CLAUDE.md up dir"
  # A review of several PRs, marked in its worktree's own git config
  ok "$ACME" worktree new review-61
  git -C "$ACME" config extensions.worktreeConfig true
  git -C "$wt/review-61" config --worktree dev.reviewPrs "61 62"
  for n in 61 62; do echo '{"state": "MERGED"}' > "$GH_DATA/pr-$n.json"; done
  echo '{"state": "OPEN"}' > "$GH_DATA/pr-62.json"
  ok "$ACME" worktree ls
  is "$(cut -f 2 <<< "$OUT")" "prs:61+62" "the state of a review of several"
  ok "$ACME" worktree ls --json
  is "$(json '.[0].prs | tojson')" "[61,62]" "the PRs in ls --json"
  ok "$ACME" worktree rm --finished --yes
  is "$OUT" "kept	review-61	open PRs of its set: 62" "a review of which one PR is open"
  echo '{"state": "CLOSED"}' > "$GH_DATA/pr-62.json"
  ok "$ACME" worktree rm --finished --yes
  gone "$wt/review-61" "$ACME" review-61 "a review of which no PR is open"
  pass "a review of several PRs is finished when none is open"

  # The PR has links out of its folder: absolute, by ../ and to a folder. The
  # target is a harmless file of this test
  mkdir "$HOME/mine"
  echo "not for the agent" > "$HOME/mine/note"
  git clone -q "$origin" "$TMP/fork"
  ln -s "$HOME/mine/note" "$TMP/fork/CLAUDE.md"
  ln -s ../../../../mine/note "$TMP/fork/up"
  ln -s "$HOME/mine" "$TMP/fork/dir"
  git -C "$TMP/fork" add -A
  git -C "$TMP/fork" commit -q -m links
  git -C "$TMP/fork" push -q origin HEAD:refs/pull/7/head
  printf '#!/bin/sh\ntouch ~/hook-ran\n' > "$ACME/.git/hooks/post-checkout"
  chmod +x "$ACME/.git/hooks/post-checkout"
  texts() {
    for n in $links; do
      [ -f "$wt/review-7/$n" ] && [ ! -L "$wt/review-7/$n" ] || die "$1: $n is a link"
    done
    is "$(cat "$wt/review-7/CLAUDE.md")" "$HOME/mine/note" "$1: the text of a link"
    is "$(git -C "$wt/review-7" status --porcelain)" "" "$1: git status"
  }
  in_lib 'dev_locate review-7; dev_review_make 7 review-7'
  texts "a new review"
  git -C "$wt/review-7" checkout -q --detach HEAD~1
  git -C "$wt/review-7" checkout -q review-7
  texts "after a checkout by somebody else"
  [ ! -e "$HOME/hook-ran" ] || die "a git hook ran in the review"
  is "$(git -C "$ACME" config core.symlinks || echo unset)" "$(git -C "$TOOL" config core.symlinks || echo unset)" "core.symlinks of the main repo"
  # One from before: its links are live, and become text when they are as the PR has them
  live() {
    git -C "$wt/review-7" config --worktree --unset core.symlinks
    rm "$wt/review-7/CLAUDE.md" "$wt/review-7/up" "$wt/review-7/dir"
    git -C "$wt/review-7" checkout -q -- .
    [ -L "$wt/review-7/CLAUDE.md" ] || die "no live link, so this proves nothing"
  }
  live
  in_lib 'dev_locate review-7; dev_review_config "$DEV_WT"'
  texts "a review from before"
  [ -z "$ERR" ] || die "a clean review gives a message"
  live
  ln -sf "$HOME/mine" "$wt/review-7/up"
  in_lib 'dev_locate review-7; dev_review_config "$DEV_WT"'
  case "$ERR" in *"stay links: up"*) ;; *) die "a changed link is not named" ;; esac
  [ -L "$wt/review-7/up" ] && [ ! -L "$wt/review-7/CLAUDE.md" ] || die "a changed link was replaced, or another one left"
  is "$(cat "$HOME/mine/note")" "not for the agent" "the target of the links"
  pass "links of a PR are text files, now and later; git hooks are off"
}

# agents — how many ran so far; agent_got — what the last one got, a line each: its name, folder, arguments
agents() { find "$HOME/agents" -type f ! -name '*.new' | wc -l | xargs; }
agent_got() { cat "$HOME/agents/$(ls -t "$HOME/agents" | head -n 1)"; }
# end_agent <session> — end the agent in its window
end_agent() {
  local n
  tmux send-keys -t "=$1:=agent" C-c
  for n in $(seq 300); do
    # /bin/sh is bash on macOS
    case "$(tmux display-message -p -t "=$1:=agent" '#{pane_current_command}')" in sh | bash) return 0 ;; esac
    sleep 0.1
  done
  die "the agent of $1 does not end"
}

part_task() {
  local wt="$TOOL.worktrees" n url=https://github.com/jane/tool/issues
  # From anywhere, by its address, in a repository without a block
  issue jane/tool 42
  linked jane/tool 42 0 "50 closes bob MEMBER" "51 mentions bob MEMBER" "52 closes jane OWNER" "53 closes bob MEMBER MERGED"
  GH_REPO=other/repo ok / task "$url/42#issuecomment-1" --lang ru --json
  is "$(json '[.kind, .branch, .path, .session, .created, .from, .install, .agent, .start] | map(tostring) | join(" ")')" \
    "task issue-42 $wt/issue-42 tool-issue-42 true origin/main none started null" "the result of a new task"
  is "$(json '[.urls, .others] | tojson')" "[[\"$url/42\"],[\"https://github.com/jane/tool/pull/50\",\"https://github.com/jane/tool/pull/51\"]]" "its addresses"
  case "$ERR" in *"dev review 42 "*) ;; *) die "the PRs of others are not named with dev review" ;; esac
  is "$(agent_got | head -n 2 | xargs)" "claude $wt/issue-42" "the agent and its folder"
  case "$(agent_got)" in *"issue $url/42 and"*'code is "ru"'*) ;; *) die "the agent got: $(agent_got)" ;; esac
  [ ! -e "$HOME/title-ran" ] || die "the title of the issue ran as shell code"
  if grep GH_REPO "$GH_DATA/calls"; then die "GH_REPO of the caller reached gh"; fi
  ok "$wt/issue-42" task 42 --json
  is "$(json '[.created, .agent] | map(tostring) | join(" ")')" "false running" "the same task again"
  is "$(agents)" 1 "agents after the second call"
  end_agent tool-issue-42
  ok "$TOOL" task '#42'
  is "$OUT" "$wt/issue-42" "stdout is only the path"
  is "$(agents)" 2 "agents after one has ended"
  tmux kill-session -t =tool-issue-42
  touch "$HOME/agent-ends"
  ok "$TOOL" task 42 --json
  is "$(json .agent)" ended "an agent that ends at once"
  rm "$HOME/agent-ends"
  pass "from an address to its agent; again: the same worktree, no keys to one that runs, a new one for one that ended"

  # The same call three times at once: one worktree and one agent
  rm "$HOME"/agents/*
  issue jane/tool 43
  for n in 1 2 3; do (cd "$TOOL" && dev task 43 --json > "$TMP/same.$n" 2> "$TMP/same.$n.err" < /dev/null) & done
  for n in $(jobs -p); do wait "$n" || die "one of three same calls failed: $(cat "$TMP"/same.*.err)"; done
  is "$(cat "$TMP"/same.? | jq -s -c '[map(.created), map(.agent)] | map(sort)')" '[[false,false,true],["running","running","started"]]' "who made it"
  is "$(agents)" 1 "agents of three same calls"
  is "$(ls "$TOOL/.git/dev")" "" "locks and markers left"
  # A setup that failed is finished before the agent starts
  touch "$HOME/after-fails"
  issue jane/tool 44
  fails 1 "WT_AFTER_NEW failed" "$TOOL" task 44
  is "$(agents)" 1 "agents after a failed setup"
  rm "$HOME/after-fails"
  ok "$TOOL" task 44 --json
  is "$(json .agent)" started "the agent after the setup was finished"
  case "$ERR" in *"was not finished"*) ;; *) die "the unfinished setup is not named" ;; esac
  pass "three same calls at once start one agent; an unfinished setup is finished first"

  # Nothing is made by a refusal, and its exit code tells the kind
  pull jane/tool 60
  pull jane/tool 61 jane OWNER by-hand
  git -C "$TMP/origins/jane/tool.git" branch by-hand main
  echo '{"state": "MERGED", "headRefName": "x"}' > "$GH_DATA/pr-62.json"
  issue jane/tool 62; sed -i.bak 's|/issues/|/pull/|' "$GH_DATA/issue-62.json"
  issue jane/tool 45 jane OWNER closed
  issue jane/tool 46 eve NONE
  issue jane/tool 47
  echo '[{"author_association": "NONE", "user": {"login": "eve", "type": "User"}, "html_url": "https://comment-of-eve"}]' > "$GH_DATA/comments-47.json"
  issue other/tool 48
  issue jane/tool 49
  echo '[{"state": "MERGED", "author": {"login": "jane"}, "url": "https://merged"}]' > "$GH_DATA/all-issue-49.json"
  fails 2 "one issue" "$TOOL" task
  fails 2 "one issue" "$TOOL" task 42 43
  fails 2 "Not the number or address of an issue or PR: words" "$TOOL" task words
  fails 2 "Not the number or address" "$TOOL" task https://github.com/jane/tool/pulls
  fails 2 "Not a language code: RU" "$TOOL" task 42 --lang RU
  fails 2 "Not the name of an agent" "$TOOL" task 42 --agent 'claude;x'
  fails 3 "No command claude-nosuch" "$TOOL" task 49 --agent claude-nosuch
  fails 3 "no issue or PR 99" "$TOOL" task 99
  fails 3 "is of no/where" / task https://github.com/no/where/issues/42
  fails 4 "Issue 45 is closed" "$TOOL" task 45
  fails 4 "Only the user, who has read it, decides to take it: --any-author" "$TOOL" task 46
  fails 4 "https://comment-of-eve" "$TOOL" task 47
  fails 4 "Not an issue or PR of this project's repo" "$TOOL" task https://github.com/jane/tool/issues/48
  fails 4 "The PR of issue-49 is merged" "$TOOL" task 49
  fails 4 "To review it: dev review 60" "$TOOL" task 60
  fails 4 "Pull request 62 is merged" "$TOOL" task 62
  for n in 45 46 47 48 49 60 62; do gone "$wt/issue-$n" "$TOOL" "issue-$n" "a refused task"; done
  gone "$wt/review-60" "$TOOL" review-60 "a review that dev task was asked for"
  ok "$TOOL" task 46 --any-author
  touch "$GH_DATA/fail"
  fails 1 "Is gh signed in?" "$TOOL" task 42
  rm "$GH_DATA/fail"
  # Whether others work on it is good to know, not needed
  issue jane/tool 63
  touch "$GH_DATA/fail-graphql"
  ok "$TOOL" task 63
  case "$ERR" in *"could not tell whether open PRs of others"*) ;; *) die "a silent GitHub is not named" ;; esac
  # An own PR: what outsiders wrote in it counts too; a fork's branch and the base are none of a task
  pull jane/tool 64 jane OWNER with-review
  git -C "$TMP/origins/jane/tool.git" branch with-review main
  echo '[{"author_association": "NONE", "user": {"login": "eve", "type": "User"}, "html_url": "https://review-of-eve"}]' > "$GH_DATA/reviews-64.json"
  fails 4 "https://review-of-eve" "$TOOL" task 64
  mv "$GH_DATA/reviews-64.json" "$GH_DATA/pull-comments-64.json"
  fails 4 "https://review-of-eve" "$TOOL" task 64
  rm "$GH_DATA/pull-comments-64.json"
  echo '{"state": "OPEN", "headRefName": "with-review", "isCrossRepository": true}' > "$GH_DATA/pr-64.json"
  fails 4 "is in a fork, not on origin: with-review" "$TOOL" task 64
  gone "$wt/with-review" "$TOOL" with-review "a refused own PR"
  pull jane/tool 65 jane OWNER main
  git -C "$TOOL" checkout -q -b elsewhere
  fails 4 "the base branch of the repository" "$TOOL" task 65
  git -C "$TOOL" checkout -q main
  # The user's own PR leads to the worktree of its branch
  ok "$TOOL" task https://github.com/jane/tool/pull/61/files --json
  is "$(json '[.branch, (.prs | tojson)] | join(" ")')" "by-hand [61]" "the task of an own PR"
  is "$(git -C "$SOLO" remote remove origin; run "$SOLO" task 1; echo "$CODE")" 4 "a repository without origin"
  pass "each refusal has its exit code and makes nothing"
}

part_agent() {
  local pane n
  # PROJECT_1 without windows: the command that starts the agent, as a shell takes it
  sed -i.bak '/^PROJECT_1_TMUX_WINDOWS=/d' "$CONFIG"
  echo "CLAUDE_TASK_PROMPT='/plan {url}'" >> "$CONFIG"
  issue Acme/core 7
  ok "$ACME" task 7 --lang ru --agent claude-work --json
  is "$(json '[.session, .agent, .install] | map(tostring) | join(" ")')" "null none ok" "a task without windows"
  is "$(json .start)" "cd '$ACME.worktrees/issue-7' && claude-work '/plan https://github.com/Acme/core/issues/7 ru'" "the command that starts its agent"
  touch "$HOME/agent-ends"
  json .start > "$TMP/start"
  sh "$TMP/start"
  is "$(agent_got | xargs)" "claude-work $ACME.worktrees/issue-7 /plan https://github.com/Acme/core/issues/7 ru" "the agent of that command"
  rm "$HOME/agent-ends"
  pass "without tmux the command that starts the agent is given"

  # In a terminal it goes to an open task, from a shell without one never
  issue jane/tool 8
  ok "$TOOL" task 8
  cat > "$TMP/gh/tmux" << TMUX
#!/bin/sh
case "\$1" in switch-client | attach*) echo "\$*" >> "$TMP/moved"; ls "$TOOL/.git/dev" | grep '^lock' >> "$TMP/locks"; exit 0 ;; esac
exec "$(command -v tmux)" "\$@"
TMUX
  chmod +x "$TMP/gh/tmux"
  tmux new-session -d -s user -c "$TOOL"
  TMUX="$(tmux display-message -p -t =user: '#{socket_path},#{pid},0')" ok "$TOOL" task 8
  [ ! -e "$TMP/moved" ] || die "dev task moved the screen of the user from a shell without a terminal"
  # in_window <command> — in a tmux window, which is a terminal; its exit code goes to CODE
  in_window() {
    rm -f "$HOME/code"
    pane="$(tmux new-window -d -P -F '#{pane_id}' -t =user: -c "$TOOL" "PATH='$PATH' GH_DATA='$GH_DATA' SHELL='$BASH'; export PATH GH_DATA SHELL; $1; echo \$? > ~/code; sleep 30")"
    for n in $(seq 300); do [ ! -s "$HOME/code" ] || break; sleep 0.1; done
    CODE="$(cat "$HOME/code")" OUT="$(tmux capture-pane -p -t "$pane")" ERR=""
  }
  in_window 'dev task 8'
  is "$CODE:$(cat "$TMP/moved")" "0:switch-client -t =tool-issue-8" "dev task in a terminal"
  pull jane/tool 4
  ok "$TOOL" review 4
  in_window 'dev review 4'
  is "$CODE:$(tail -n 1 "$TMP/moved")" "0:switch-client -t =tool-review-4" "dev review in a terminal"
  is "$(cat "$TMP/locks")" "" "the locks held while the user is in tmux"
  pass "it goes to the window of an open task in a terminal only, and holds no lock there"

  # A task in words needs somebody to talk to; the words reach the agent as they are
  fails 4 "needs a terminal" "$TOOL" task --new "an export"
  fails 2 "Give the task in words" "$TOOL" task --new
  sed -i.bak '/^CLAUDE_TASK_PROMPT=/d' "$CONFIG"
  rm "$HOME"/agents/*
  touch "$HOME/agent-ends"
  in_window "dev task --new 'R&D \\& {url} \$(touch ~/words-ran)' --agent claude-work"
  is "$(agents)" 1 "agents of a task in words"
  is "$(agent_got | head -n 2 | xargs)" "claude-work $TOOL" "the agent of a task in words"
  case "$(agent_got)" in
    *'my words: R&D \& {url} $(touch ~/words-ran). Write'*"dev task <number> -C '$TOOL'"*"Claude account: claude-work") ;;
    *) die "the agent got: $(agent_got)" ;;
  esac
  [ ! -e "$HOME/words-ran" ] || die "the words ran as shell code"
  is "$(git -C "$TOOL" status --porcelain)" "" "the main repo after a task in words"
  # An account may be a function that only the interactive shell of the user has
  echo 'claude-fn() { claude fn "$@"; }' > "$HOME/.bash_profile"
  tmux set-option -g default-shell "$BASH"
  issue jane/tool 9
  fails 3 "No command claude-gone" "$TOOL" task 9 --agent claude-gone
  ok "$TOOL" task 9 --agent claude-fn
  is "$(agent_got | sed -n 3p)" fn "an agent that is a function"
  pass "a task in words, and an agent that is a function of the user's shell"
}

part_sets() {
  local wt="$ACME.worktrees" n url=https://github.com/Acme/core
  marks() { git -C "$wt/$1" config --worktree --get-regexp '^dev[.]review' | sort | xargs; }
  for n in 60 61 62 63 64 65 70; do pull Acme/core "$n"; done
  ok "$ACME" review 60 --json
  is "$(json '[.kind, .branch, .created, .from, .install, .agent, (.prs | tojson)] | map(tostring) | join(" ")')" \
    "review review-60 true pull request 60 none started [60]" "the review of one PR"
  is "$(git -C "$wt/review-60" rev-parse HEAD)" "$(git -C "$TMP/origins/Acme/core.git" rev-parse refs/pull/60/head)" "its commit"
  is "$(hooks)" "" "what ran in a review"
  is "$(agent_got | sed -n 1,4p | xargs)" "claude $wt/review-60 --setting-sources user" "the settings of its agent"
  is "$(git -C "$wt/review-60" config core.symlinks) $(git -C "$wt/review-60" config core.hooksPath) $(marks review-60)" "false /dev/null " "its git config"
  if git -C "$ACME" rev-parse -q --verify 'review-60@{upstream}' 2> /dev/null; then die "a review has an upstream"; fi
  pull Acme/core 66 jane OWNER
  fails 4 "To go on with yours: dev task 66" "$ACME" review 66
  fails 4 "Leave it out" "$ACME" review 61 66
  fails 2 "Give the number" "$ACME" review
  fails 2 "of two repositories" / review "$url/pull/61" https://github.com/jane/tool/pull/7
  gone "$wt/review-61" "$ACME" review-61 "a refused review"
  # New commits of the PR are named, with the command that takes them
  ok "$ACME" review 60 --json
  is "$(json .behind)" false "a review of the PR's last commit"
  n="$(git -C "$TMP/origins/Acme/core.git" commit-tree 'main^{tree}' -p refs/pull/60/head -m more)"
  git -C "$TMP/origins/Acme/core.git" update-ref refs/pull/60/head "$n"
  ok "$ACME" review 60 --json
  is "$(json .behind)" true "a review of an older commit"
  case "$ERR" in *"has new commits"*) ;; *) die "the new commits are not named" ;; esac
  sh -c "$(sed -n 's/.*To take them: //p' <<< "$ERR")" 2> /dev/null || die "the command that takes them fails"
  is "$(git -C "$wt/review-60" rev-parse HEAD)" "$n" "the commit after that command"
  pass "one PR: only its files, its agent without its settings, its new commits; an own one is refused"

  # Several PRs are one review, whatever the order; it is found again by any of them
  ok / review "$url/pull/62/files" "$url/pull/61" --json
  is "$(json '[.branch, .prs, .urls] | tojson')" "[\"review-61\",[61,62],[\"$url/pull/61\",\"$url/pull/62\"]]" "the review of two PRs"
  is "$(marks review-61)" "dev.reviewprs 61 62 dev.reviewtold 61 62" "its marks"
  ok "$ACME" review 62 63 --json
  is "$(json '[.branch, .created, .agent, .untold] | tojson')" "[\"review-61\",false,\"running\",[\"$url/pull/63\"]]" "a PR that joins"
  is "$(marks review-61)" "dev.reviewprs 61 62 63 dev.reviewtold 61 62" "the marks after it joined"
  end_agent acme-review-61
  ok "$ACME" review 61 62 63
  case "$ERR" in *"New in this review: $url/pull/63"*) ;; *) die "a new agent does not say what is new" ;; esac
  is "$(marks review-61)" "dev.reviewprs 61 62 63 dev.reviewtold 61 62 63" "what the new agent was given"
  fails 4 "review-60: go on there with dev review 60, or remove it (with its .task/) by dev worktree rm review-60" "$ACME" review 60 70
  git -C "$ACME" worktree add -q "$wt/review-70" -b review-70
  git -C "$wt/review-70" config --worktree dev.reviewPrs "70 64"
  fails 4 "Two open reviews have these PRs" "$ACME" review 61 64
  git -C "$ACME" worktree remove --force "$wt/review-70"
  git -C "$ACME" branch -q -D review-70
  # Two calls at once whose sets share a PR: one makes the review, the other joins
  # it. A slow origin holds the first one between its look and its mark
  for n in 71 72 73; do pull Acme/core "$n"; done
  printf '#!/bin/sh\ncase "$*" in *ls-remote*) sleep 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/gh/git"
  chmod +x "$TMP/gh/git"
  (cd "$ACME" && dev review 71 72 --json > "$TMP/same.1" 2> "$TMP/same.1.err" < /dev/null) &
  (cd "$ACME" && dev review 72 73 --json > "$TMP/same.2" 2> "$TMP/same.2.err" < /dev/null) &
  for n in $(jobs -p); do wait "$n" || die "one of two overlapping reviews failed: $(cat "$TMP"/same.*.err)"; done
  is "$(cat "$TMP"/same.? | jq -s -c '[(map(.branch) | unique | length), (map(.created) | sort)]')" "[1,[false,true]]" "two overlapping reviews at once"
  rm "$TMP/gh/git" "$TMP"/same.*
  pass "several PRs are one review, which is found again, grows, and is never mixed with another"

  # An issue stands for the PRs of others that close or mention it
  issue Acme/core 80
  linked Acme/core 80 0 "65 mentions bob MEMBER" "64 closes bob MEMBER" "66 closes jane OWNER" "63 mentions bob MEMBER CLOSED"
  rm "$HOME"/agents/*
  for n in 1 2 3; do (cd "$ACME" && dev review 80 --json > "$TMP/same.$n" 2> "$TMP/same.$n.err" < /dev/null) & done
  for n in $(jobs -p); do wait "$n" || die "one of three same calls failed: $(cat "$TMP"/same.*.err)"; done
  is "$(cat "$TMP"/same.? | jq -s -c '[map(.branch), map(.created), map(.agent)] | map(sort | unique)')" \
    '[["review-64"],[false,true],["running","started"]]' "three same reviews at once"
  is "$(agents)" 1 "agents of three same reviews"
  is "$(marks review-64)" "dev.reviewissue 80 dev.reviewprs 64 65 dev.reviewtold 64 65" "the marks of an issue's review"
  case "$(agent_got)" in *"$url/pull/64 $url/pull/65 $url/issues/80 "*) ;; *) die "the agent got: $(agent_got)" ;; esac
  issue Acme/core 81
  fails 4 "No open PR of somebody else" "$ACME" review 81
  # What would lead an agent astray stops the whole set
  linked Acme/core 81 0 "70 closes bob MEMBER" "60 mentions eve NONE"
  fails 4 "eve (NONE)" "$ACME" review 81
  linked Acme/core 81 0 "70 closes bob MEMBER"
  echo '[{"author_association": "NONE", "user": {"login": "eve", "type": "User"}, "html_url": "https://review-of-eve"}]' > "$GH_DATA/reviews-70.json"
  fails 4 "https://review-of-eve" "$ACME" review 81
  fails 4 "https://review-of-eve" "$ACME" review 70
  gone "$wt/review-70" "$ACME" review-70 "a refused review"
  sed -i.bak 's/"User"/"Bot"/' "$GH_DATA/reviews-70.json"
  ok "$ACME" review 81 --json
  is "$(json .branch)" review-70 "a review of a bot does not count"
  # A mark without its PRs may hide an open one
  echo '{"state": "MERGED"}' > "$GH_DATA/pr-64.json"
  git -C "$wt/review-64" config --worktree --unset dev.reviewPrs
  ok "$ACME" worktree rm --finished --yes
  case "$OUT" in *"kept	review-64	the PRs of its set are not recorded (dev.reviewPrs)"*) ;; *) die "a review with a damaged mark goes" ;; esac
  ok "$ACME" worktree ls
  case "$OUT" in *"review-64	"*prs-unknown*) ;; *) die "ls does not name a damaged mark" ;; esac
  pass "an issue: its PRs are one review, also for three calls at once; outsiders stop it, bots don't"
}

# Every command in a repository that no project knows
part_plain() {
  local wt="$SOLO.worktrees"
  issue jane/solo 5
  pull jane/solo 6
  ok "$SOLO" task 5 --json
  is "$(json '[.project, .branch, .path, .session, .agent] | map(tostring) | join(" ")')" "null issue-5 $wt/issue-5 solo-issue-5 started" "its task"
  ok "$SOLO" review 6 --json
  is "$(json '[.project, .branch, .path, .session, .agent] | map(tostring) | join(" ")')" "null review-6 $wt/review-6 solo-review-6 started" "its review"
  is "$(git -C "$wt/review-6" log -1 --format=%s)" "PR 6" "the commit of its review"
  ok "$SOLO" worktree ls --json
  is "$(json 'map(.branch) | sort | join(" ")')" "issue-5 review-6" "its worktrees"
  # The address of an issue finds it only from inside, as config.sh does not know where it is
  ok "$wt/review-6" task https://github.com/jane/solo/issues/5
  fails 3 "this folder is not in that repository" / task https://github.com/jane/solo/issues/5
  merged issue-5 5 "$(git -C "$SOLO" rev-parse issue-5)"
  echo '{"state": "CLOSED"}' > "$GH_DATA/pr-6.json"
  ok "$SOLO" worktree rm --finished --yes
  gone "$wt/issue-5" "$SOLO" issue-5 "its merged task"
  gone "$wt/review-6" "$SOLO" review-6 "its closed review"
  is "$(hooks)" "" "the hooks of projects"
  ok "$SOLO" run
  case "$OUT:$ERR" in :*PROJECT_*) ;; *) die "dev run does not say how to give it commands" ;; esac
  fails 3 PROJECT_ "$SOLO" run test
  pass "a task, a review, ls, rm --finished; what needs settings says so"
}

part_tab() {
  # offers <candidates> <words> — for the last of the words, in the shell function too
  offers() {
    local want="$1"
    shift
    ok "$ACME" complete "$@"
    is "$(echo "$OUT" | xargs)" "$want" "Tab after dev $*"
    # shellcheck disable=SC2016  # for the shell that runs it
    is "$(cd "$ACME" && DOTFILES_DIR="$REPO" "$BASH" -c 'source "$DOTFILES_DIR/shell/aliases/dev.sh"; COMP_WORDS=(dev "$@") COMP_CWORD=$#; _dev_complete_bash; echo ${COMPREPLY[@]+"${COMPREPLY[@]}"}' _ "$@")" "$want" "Tab in bash after dev $*"
  }
  echo 'CLAUDE_ACCOUNT_1_NAME=work' >> "$CONFIG"
  echo 'PROJECT_1_TEST=true' >> "$CONFIG"
  ok "$ACME" worktree new feature/a
  ok "$TOOL" worktree new other
  offers "status task review open pause resume worktree wt run stop help" ""
  offers "review resume run" r
  offers "worktree wt" w
  offers "new ls rm" worktree ""
  offers "rm" wt r
  offers "feature/a" worktree rm ""
  offers "feature/a" wt rm ""
  offers "other" worktree rm -C "$TOOL" ""
  offers "other" -C "$TOOL" worktree rm ""
  offers "new ls rm" help worktree ""
  offers "status task review open pause resume worktree run stop" help ""
  offers "claude claude-work" task 42 --agent c
  offers "--lang --agent --any-author --new --background --tmux --json --help" task --
  offers "--all" pause --a
  offers "feature/a" open ""
  offers "" pause "" # none has a background session
  mkdir -p "$ACME/.git/dev" && : > "$ACME/.git/dev/agent-feature%a"
  offers "feature/a" resume ""
  offers "-C" task -C
  offers "--finished --force" worktree rm --f
  offers "test" run ""
  offers "main" worktree new x --from m
  offers "" task ""
  offers "" nosuch ""
  offers "" worktree rm -C nosuch ""
  is "$(cd "$TMP" && mkdir -p one/two && cd one && DOTFILES_DIR="$REPO" "$BASH" -c 'source "$DOTFILES_DIR/shell/aliases/dev.sh"; COMP_WORDS=(dev worktree ls -C t) COMP_CWORD=4; _dev_complete_bash; echo "${COMPREPLY[@]}"')" "two" "folders after -C"
  pass "commands, options, folders, branches; nothing where nothing is known"
}

# What a task may be given: numbers and addresses, languages, agents, and words
part_words() {
  local value pane n url=https://github.com/Acme/core
  sed -i.bak '/^PROJECT_1_TMUX_WINDOWS=/d; /^PROJECT_1_WT_INSTALL=/d' "$CONFIG"
  echo "CLAUDE_TASK_PROMPT='Plan {url} {lang}'" >> "$CONFIG"
  ln -s claude "$HOME/bin/claude-dated"
  touch "$HOME/agent-ends"
  issue Acme/core 42
  # starts <agent> <language> <args>... — the command it prints starts that agent in that language
  starts() {
    local agent="$1" lang="$2"
    shift 2
    ok "$ACME" task "$@"
    case "$ERR" in *"cd '$ACME.worktrees/issue-42' && $agent 'Plan $url/issues/42 $lang'"*) ;; *) die "$* does not start $agent in '$lang'" ;; esac
  }
  # refuses <text> <args>... — before gh is asked, or an agent starts
  refuses() {
    local text="$1"
    shift
    : > "$GH_DATA/calls"
    fails 2 "$text" "$ACME" task "$@"
    [ ! -s "$GH_DATA/calls" ] || die "$* went as far as gh"
  }
  starts claude "" 42
  starts claude-work ru 42 --lang ru --agent claude-work
  starts claude-work ua --agent=claude-work 42 --lang=ua
  starts claude pt-BR "$url/issues/42" --lang pt-BR
  starts claude-dated zh --any-author --lang zh 42 --agent claude-dated
  for value in '#42' "$url/issues/42/" "https://www.github.com/acme/Core/issues/42?w=1#issuecomment-1" github.com/acme/core/issues/42; do
    starts claude ru "$value" --lang ru
  done
  : > "$GH_DATA/calls"
  starts claude-work "" 42 --any-author --agent claude-work
  if grep /comments "$GH_DATA/calls"; then die "--any-author has no effect"; fi
  starts claude-work "" 42 --agent claude-work
  grep -q /comments "$GH_DATA/calls" || die "an account turned the check of the comments off"
  for value in RU r russ ru-br ru-B ru-BRA "ru x" "ru;x" 'ru$(x)' $'ru\nx' 42x; do
    refuses "Not a language code" 42 --lang "$value"
  done
  for value in "claude-work x" "claude-work;x" 'claude-$(x)' 'claude-`x`' "claude-'x'" claude-work/x $'claude-work\nx'; do
    refuses "letters, digits, _ and -" 42 --agent="$value"
  done
  # A prompt without {lang} gets the language on a line of its own, and a slash
  # command as its argument
  for value in 'Plan {url}|Plan %s\nChat language: ru' '/plan {url}|/plan %s ru'; do
    echo "CLAUDE_TASK_PROMPT='${value%|*}'" >> "$CONFIG"
    ok "$ACME" task 42 --lang ru
    # shellcheck disable=SC2059  # the format of the table above
    case "$ERR" in *"claude '$(printf "${value#*|}" "$url/issues/42")'"*) ;; *) die "the prompt ${value%|*} does not get the language" ;; esac
  done
  # A second one of a kind creates nothing
  refuses "Only one --agent" 42 --agent claude-work --agent claude-dated
  refuses "Only one --lang" 42 --lang ru --lang ua
  refuses "one issue" 42 "$url/pull/43/files"
  refuses "Unknown option: --own" 42 --own
  for value in "$url/pull/new/x" github.com/acme/core/pulls https://GitHub.com/acme/core/pull/42x -42; do
    refuses "Not the number or address of an issue or PR: $value" -- "$value"
  done
  pass "each form of a number, a language and an agent; a wrong or second one stops before gh"

  # in_window <args of dev> — in a tmux window, which is a terminal
  tmux new-session -d -s user -c "$ACME"
  in_window() {
    local line="" arg
    for arg; do line="$line $(printf %q "$arg")"; done
    rm -f "$HOME/code" "$HOME"/agents/*
    : > "$GH_DATA/calls"
    printf 'export PATH=%q GH_DATA=%q SHELL=%q\n%q%s\necho $? > ~/code\nsleep 30\n' "$PATH" "$GH_DATA" "$BASH" "${DEV:-dev}" "$line" > "$TMP/window.sh"
    pane="$(tmux new-window -d -P -F '#{pane_id}' -t =user: -c "$ACME" "$BASH" "$TMP/window.sh")"
    for n in $(seq 300); do [ ! -s "$HOME/code" ] || break; sleep 0.1; done
    CODE="$(cat "$HOME/code")" OUT="$(tmux capture-pane -p -t "$pane")" ERR=""
    is "$CODE:$(agents)" 0:1 "$* in a terminal"
  }
  # words <words> — reach the agent as they are, as one argument
  words() {
    in_window task --new --agent claude-work -- "$1"
    case "$(agent_got | tail -n +2)" in "$ACME"$'\n'"This is a task in my words: $1. Write a short"*) ;; *) die "$1 gave the agent: $(agent_got)" ;; esac
    [ ! -s "$GH_DATA/calls" ] || die "a task in words went as far as gh"
  }
  sed -i.bak '/^CLAUDE_TASK_PROMPT=/d' "$CONFIG"
  words 'implement CSV $(touch pwned) it'\''s `x` export'
  is "$(agent_got | sed -n '1p;$p' | xargs)" "claude-work Claude account: claude-work" "the account of a task in words"
  words 'export R&D \& {url} {lang}'
  words "add an option --own to 42"
  words "- a dash first"
  words "$url/pull/42 breaks it"
  [ -z "$(find "$HOME" "$ACME" -name pwned)" ] || die "the words ran as shell code"
  is "$(git -C "$ACME" status --porcelain --ignored)" "" "the main repo after a task in words"
  # Before install.sh has made the link of dev, its agent still finds it
  rm "$HOME/bin/dev"
  DEV="$REPO/tools/dev" words "add an export"
  case "$(agent_got)" in *"start it: '$REPO/tools/dev' task <number> -C '$ACME'"*) ;; *) die "the agent got: $(agent_got)" ;; esac
  # A slash command serves them too: the account is one more argument
  echo "CLAUDE_TASK_PROMPT='/flow {url} {lang}'" >> "$CONFIG"
  DEV="$REPO/tools/dev" in_window task --new "add an export" --agent claude-work
  is "$(agent_got | sed -n 3p)" "/flow add an export  claude-work" "the words of a slash command"
  pass "a task in words: unchanged, one argument, nothing made"
}

part_bare() {
  local bare_path=/usr/bin:/bin shell="${BASH}"
  # Only HOME and the shortest PATH, as from launchd or cron. tmux and jq may be
  # in a folder that only Homebrew adds, so config.sh names the place of them
  mkdir "$TMP/tools"
  for n in tmux jq git; do ln -s "$(command -v $n)" "$TMP/tools/$n"; done
  echo "DOTFILES_PATH=\"$TMP/tools\"" >> "$CONFIG"
  echo 'CI_TOKEN=from-secrets' > "$HOME/.config/dotfiles/.secrets"
  printf '%s\n' 'echo "config talks"' 'DOTFILES_EXPORT=CI_TOKEN' "WT_AFTER_NEW='echo \"\$(printenv CI_TOKEN) \${GIT_TERMINAL_PROMPT:-} \${GIT_SSH_COMMAND:-}\" > ~/env.log; read -r line || echo no-input >> ~/env.log'" >> "$CONFIG"
  bare() {
    CODE=0
    env -i HOME="$HOME" PATH="$bare_path" TMUX_TMPDIR="$TMUX_TMPDIR" "$shell" "$HOME/bin/dev" "$@" > "$TMP/out" 2> "$TMP/err" || CODE=$?
    OUT="$(cat "$TMP/out")" ERR="$(cat "$TMP/err")"
  }
  # Programs the caller's PATH names stay the ones that are used; only missing folders are added, behind
  mkdir "$TMP/decoy"
  for n in gh git only-there; do printf '#!/bin/sh\nexit 9\n' > "$TMP/decoy/$n"; done
  chmod +x "$TMP/decoy"/*
  sed -i.bak "s|^DOTFILES_PATH=\"|&$TMP/decoy |" "$CONFIG"
  n="$PATH"
  in_lib 'command -v gh git only-there; echo "$PATH"'
  is "$(head -n 3 <<< "$OUT")" "$(command -v gh git)"$'\n'"$TMP/decoy/only-there" "the programs dev finds"
  case "$(tail -n 1 <<< "$OUT")" in "$n:"*"$TMP/decoy:$TMP/tools"*) ;; *) die "dev changed the order of PATH" ;; esac
  sed -i.bak "s|^DOTFILES_PATH=\"$TMP/decoy |DOTFILES_PATH=\"|" "$CONFIG"
  bare worktree new cron -C "$ACME" --json
  is "$CODE" 0 "dev worktree new from a bare environment"
  is "$(json .session)" acme-cron "its session"
  is "$(cat "$HOME/env.log")" "from-secrets 0 ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=20 -o ServerAliveCountMax=3
no-input" "what a hook gets"
  # The tmux server it started hands its environment to every later session
  for n in GIT_TERMINAL_PROMPT GH_PROMPT_DISABLED GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS_REQUIRE GCM_INTERACTIVE; do
    if tmux show-environment -g "$n" 2> /dev/null; then die "the tmux server got $n"; fi
  done
  [ -n "$(tmux show-environment -g HOME)" ] || die "the environment of the tmux server cannot be read, so this proves nothing"
  bare worktree ls -C "$ACME" --json
  is "$(json length)" 1 "ls from a bare environment"
  bare worktree rm cron -C "$ACME" --json
  is "$CODE:$(json '.[0].status')" "0:removed" "rm from a bare environment"
  case "$OUT$ERR" in *$'\033'*) die "colour without a terminal" ;; esac
  # In a git hook, whose environment names another repository
  GIT_DIR="$TOOL/.git" GIT_WORK_TREE="$TOOL" run "$ACME" worktree new hooked
  is "$OUT" "$ACME.worktrees/hooked" "dev in a git hook of another repository"
  # The caller's tmux client stays where it is
  tmux new-session -d -s caller -c "$HOME"
  export TMUX
  TMUX="$(tmux display-message -p -t =caller: '#{socket_path},#{pid},0')"
  cat > "$TMP/gh/tmux" << TMUX
#!/bin/sh
case "\$1" in switch-client | attach*) touch "$TMP/switched" ;; esac
exec "$TMP/tools/tmux" "\$@"
TMUX
  chmod +x "$TMP/gh/tmux"
  ok "$ACME" worktree new quiet
  [ ! -e "$TMP/switched" ] || die "dev worktree new moved the tmux client"
  pass "from launchd or cron, in a git hook, inside tmux"
}

part_run() {
  local how wt="$ACME.worktrees/w"
  cat >> "$CONFIG" << 'CONFIG'
PROJECT_1_APP="show app"
PROJECT_1_API="show api"
PROJECT_1_TEST='show test "$CI_TOKEN" $MODE'
PROJECT_1_E2E="show e2e"
PROJECT_1_STORYBOOK="show storybook"
PROJECT_1_INSTALL="show install"
PROJECT_1_REINSTALL="show clean && show reinstall"
PROJECT_1_PRETEST="echo pretest >&2; test ! -e ~/pretest-fails"
PROJECT_1_ENV="MODE=ci LEVEL=2"
PROJECT_1_API_PORT=1
CONFIG
  echo 'CI_TOKEN="from secrets"' > "$HOME/.config/dotfiles/.secrets"
  printf '%s\n' '#!/bin/sh' 'printf "<%s>" "$@"' 'echo " $PWD ${LEVEL:-none} ${CI_TOKEN:-unexported}"' \
    'test ! -e "$HOME/code" || exit "$(cat "$HOME/code")"' > "$HOME/bin/show"
  chmod +x "$HOME/bin/show"
  ok "$ACME" worktree new w
  mkdir "$wt/sub" "$ACME/sub"

  ok "$wt" run
  is "$OUT" "$(printf '%s\t%s\t%s\n' app - 'show app' api 1 'show api' test - 'show test "$CI_TOKEN" $MODE' e2e - 'show e2e' \
    storybook - 'show storybook' install - 'show install' reinstall - 'show clean && show reinstall')" "the list"
  ok / run -C "$ACME" --json
  is "$(json '.[1] | [.name, .command, .port, .env, .path] | map(tostring) | join("|")')" "api|show api|1|MODE=ci LEVEL=2|$ACME" "one of the list"
  is "$(json 'map(select(.pretest == null).name) | join(" ")')" e2e "what has no PRETEST"
  is "$(json 'map(select(.env == null).name) | join(" ")')" "install reinstall" "what has no ENV"
  pass "the list of commands"

  # The folder: the top of the worktree one is in, or of the one -C names
  ok "$wt/sub" run app
  is "$OUT" "<app> $wt 2 unexported" "from a worktree"
  ok "$ACME" run app -C "$wt/sub"
  is "$OUT" "<app> $wt 2 unexported" "by the path of a worktree"
  ok "$ACME/sub" run app
  is "$OUT" "<app> $ACME 2 unexported" "from the main checkout"
  ok "$TOOL" run app -C "$ACME"
  is "$OUT" "<app> $ACME 2 unexported" "from another repository"
  ok "$ACME" run test -- --json 'a  b' -C x '$HOME;'
  is "$OUT" "<test><from secrets><--json><a  b><-C><x><\$HOME;> $ACME 2 unexported" "arguments, and a secret that is not exported"
  ok "$ACME" run reinstall -- last
  is "$OUT" "<clean> $ACME none unexported
<reinstall><last> $ACME none unexported" "a command of two"
  pass "the current worktree, else the main checkout; arguments and variables"

  echo 143 > "$HOME/code"
  for how in app test reinstall; do
    run "$ACME" run $how
    is "$CODE" 143 "the exit code of $how"
  done
  rm "$HOME/code"
  touch "$HOME/pretest-fails"
  for how in app api test storybook install reinstall; do
    fails 1 "PRETEST failed, so nothing was started" "$ACME" run $how
    is "$OUT" "" "$how after a failed PRETEST"
  done
  ok "$ACME" run e2e
  is "$OUT" "<e2e> $ACME 2 unexported" "e2e, which has no PRETEST"
  pass "exit codes, and PRETEST before all but e2e"

  fails 2 "Unknown name: build" "$ACME" run build
  fails 2 "Unknown name: app api" "$ACME" run "app api"
  fails 2 "arguments of the command go after --" "$ACME" run app api
  fails 2 "Unknown option: --watch" "$ACME" run test --watch
  fails 2 "Give a name before --" "$ACME" run -- x
  fails 2 "--json is for the list" "$ACME" run app --json
  fails 2 "stop takes no arguments" "$ACME" stop app
  # Without settings nothing is guessed, and a repository in a folder gets no commands of the folder's project
  echo 'PROJECT_2_TEST="show wrong"' >> "$CONFIG"
  echo '{"scripts": {"test": "show wrong"}}' > "$TOOL/package.json"
  for how in "$TOOL" "$SOLO"; do
    ok "$how" run
    is "$OUT" "" "the list of a repository without commands"
    case "$ERR" in *"PROJECT_<N>_WT_REPO"*) ;; *) die "it does not say how to set a command" ;; esac
    ok "$how" run --json
    is "$OUT" "[]" "its list as JSON"
    fails 3 "no commands in config.sh" "$how" run test
    ok "$how" stop --json
    is "$OUT" "[]" "dev stop there"
  done
  printf '%s\n' 'PROJECT_3_NAME=solo' 'PROJECT_3_DIR="$HOME/free/solo"' 'PROJECT_3_TEST="show solo"' >> "$CONFIG"
  ok "$SOLO" run test
  is "$OUT" "<solo> $SOLO none unexported" "a project whose folder is the repository"
  fails 3 "Set PROJECT_3_APP in" "$SOLO" run app
  pass "no settings, or not this one: said, with the way to set it"
}

part_servers() {
  local port api a="$ACME.worktrees/a" b="$ACME.worktrees/b" pid other parent helper dev how n code
  local sibling stranger strangers_child
  command -v lsof > /dev/null || [ -x /usr/sbin/lsof ] || die "this part needs lsof"
  # serve <port> [stubborn|again|asks] — listen there for five minutes at the most, as a
  # slow machine needs more than one for the checks of a server. A stubborn one ignores
  # TERM; "again" hands the port to a new process when it gets one; "asks" calls
  # dev stop --force, as an agent under a web terminal may
  cat > "$HOME/bin/serve" << 'SERVE'
#!/usr/bin/env perl
use IO::Socket::INET;
my $how = $ARGV[1] // '';
$SIG{TERM} = 'IGNORE' if $how eq 'stubborn';
$SIG{TERM} = sub { exit if fork; alarm 300 } if $how eq 'again';
my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => $ARGV[0], ReuseAddr => 1) or die "port $ARGV[0]: $!\n";
if ($ARGV[0] == 0) { print $s->sockport, "\n"; exit }
alarm 300;
system('dev stop --force > ~/asks.out 2>&1; echo $? > ~/asks.code') if $how eq 'asks';
while (1) { my $c = $s->accept; close $c if $c }
SERVE
  # family <port> — a server under a parent, with a helper that has no port
  printf '%s\n' '#!/bin/sh' 'serve "$1" &' 'sleep 300 &' 'echo $! > ~/helper' 'wait' > "$HOME/bin/family"
  # apart <command> — in a process group of its own
  printf '%s\n' '#!/usr/bin/env perl' 'setpgrp(0, 0); exec @ARGV' > "$HOME/bin/apart"
  # leaver <port> — a server that leaves the group of its parent
  printf '%s\n' '#!/bin/sh' 'apart serve "$1" &' 'wait' > "$HOME/bin/leaver"
  # follower <port> — its server has a group of its own too, and ends a moment after it
  cat > "$HOME/bin/follower" << 'FOLLOWER'
#!/bin/sh
apart serve "$1" &
apart sh -c 'while kill -0 "$0" 2> /dev/null; do sleep 0.1; done; sleep 0.5; kill "$1"' $$ $! &
wait
FOLLOWER
  # stopper <port> — dev stop from inside the server
  printf '%s\n' '#!/bin/sh' 'dev stop > ~/stopper.out 2>&1' 'echo $? > ~/stopper.code' 'exec serve "$1"' > "$HOME/bin/stopper"
  chmod +x "$HOME/bin/"*
  port="$(serve 0)" api="$(serve 0)"
  [ "$port" != "$api" ] || api="$(serve 0)"
  api_is() { sed -i.bak "s/^PROJECT_1_API=.*/PROJECT_1_API='$1 $api'/" "$CONFIG"; }
  printf '%s\n' "PROJECT_1_APP='family $port'" "PROJECT_1_APP_PORT=$port" "PROJECT_1_API='serve $api'" "PROJECT_1_API_PORT=$api" >> "$CONFIG"
  ok "$ACME" worktree new a
  ok "$ACME" worktree new b
  listener() { lsof -nP -t -i "TCP:$1" -sTCP:LISTEN 2> /dev/null || true; }
  up() { # <port> [<not this pid>] — wait for a listener
    for n in $(seq 300); do
      pid="$(listener "$1")"
      [ -z "$pid" ] || [ "$pid" = "${2:-}" ] || return 0
      sleep 0.1
    done
    die "nothing listens on port $1: $(cat "$TMP/server" 2> /dev/null)"
  }
  down() { # <pid> <what>
    for n in $(seq 20); do
      kill -0 "$1" 2> /dev/null || return 0
      sleep 0.1
    done
    die "$2 is still there"
  }
  lives() { kill -0 "$1" 2> /dev/null || die "$2 was ended"; }
  bystanders() {
    lives "$sibling" "a sibling"
    lives "$stranger" "an unrelated process"
    lives "$strangers_child" "the child of an unrelated process"
  }
  serve_in() { (cd "$1" && exec serve "${@:2}") > "$TMP/server" 2>&1 & }
  dev_in() { (cd "$1" && exec dev "${@:2}") > "$TMP/server" 2>&1 & }

  # First what would be ended, while nothing is: this part stops here when the list
  # is wrong. Next to the server are a sibling and somebody else with a child
  sleep 300 &
  sibling=$!
  sh -c 'sleep 300 & echo $! > ~/child.new; mv ~/child.new ~/child; wait' &
  stranger=$!
  sleep 3 # so that they are older than the server
  strangers_child="$(cat "$HOME/child")"
  apart family "$port" > "$TMP/server" 2>&1 &
  parent=$!
  up "$port"
  helper="$(cat "$HOME/helper")"
  in_lib "dev_group \"\$(dev_process $parent)\""
  is "$(sort -n <<< "$OUT" | xargs)" "$(printf '%s\n' "$parent" "$pid" "$helper" | sort -n | xargs)" "the processes of a server"
  for how in '""' "$parent.another-time-" "$parent." "\"\$(dev_process $pid)\"" "\"\$(dev_process $sibling)\"" 0. -1.; do
    in_lib "dev_group $how"
    is "$OUT" "" "the group of a note that is no server's ($how)"
  done
  # may <answer> <arguments> [<code before it>]
  may() {
    in_lib "${3:-}
      if dev_may_end $2; then echo yes; else echo no; fi"
    is "$OUT" "$1" "whether dev may end $2 ${3:-}"
  }
  may yes "'$parent $pid $helper' $parent"
  may yes "$sibling"
  for how in 0 1 -1 -$parent '$$' '$PPID' $$; do
    may no "'$parent '\"$how\""
  done
  may no "'$parent $sibling' $parent" # older than the server
  may no "$parent" 'id() { echo 99999; }' # another user's
  may no "$parent" 'ps() { :; }' # nothing is known
  may no 1 'dev_ps() { echo "$$ 0 $$ $(id -u) 5"; echo "1 0 1 $(id -u) 9"; }' # as in docker exec, where 1 is no ancestor
  for how in "" 0 1 -1 01 x; do
    # kill is a stand-in here, so that even a wrong answer signals nobody
    in_lib "kill() { echo \"kill \$*\"; }
      RUN_OWN= RUN_NOTE='$how.x'; dev_end_group || echo refused"
    is "$OUT" refused "the end of group '$how'"
  done
  # All that was seen has ended, and somebody is in the group: it may be another one
  in_lib 'kill() { echo "kill $*"; }; dev_gone() { return 1; }
    RUN_OWN= RUN_NOTE=99999999.x; dev_end_group || echo failed'
  is "$OUT" "kill -s TERM -- -99999999
failed" "a group that is no longer proven"
  in_lib "dev_left '$parent.another-time- $sibling.'; dev_left \"\$(dev_process $parent)\""
  is "${OUT%%.*}:$(wc -l <<< "$OUT" | xargs)" "$parent:1" "what is left, by number and start time"
  lives "$parent" "the server"
  bystanders
  kill "$parent" "$pid" "$helper"
  down "$pid" "the server of this test"
  pass "what would be ended: the group of the server and nobody else"

  # A note without a start time, as of a server that failed at once, is nobody's: its
  # number may lead a group again whose first process has ended
  apart sh -c 'sleep 300 & echo $! > ~/left' &
  other=$!
  wait "$other"
  in_lib "dev_process $other || echo none"
  is "$OUT" none "the start time of a process that has ended"
  in_lib "dev_group $other."
  is "$OUT" "" "the group of a note without a start time"
  lives "$(cat "$HOME/left")" "a process in the group of an old number"
  kill "$(cat "$HOME/left")"
  api_is false
  run "$b" run api
  is "$CODE" 1 "a server that fails at once"
  if grep -qE '[.]$' "$ACME"/.git/worktrees/b/dev/run-*; then die "its note has no start time"; fi
  api_is serve
  # The first process of a server is killed: what is left of its group is named, not ended
  dev_in "$b" run app
  dev=$!
  up "$port"
  other="$(cut -d . -f 1 "$ACME/.git/worktrees/b/dev/run-acme-app")"
  kill -9 "$other"
  wait "$dev" || true
  helper="$(cat "$HOME/helper")"
  ok "$b" stop
  case "$ERR" in *"others are in the group it had: process"*"$helper"*) ;; *) die "what is left of the server is not named" ;; esac
  lives "$helper" "what is left of a server"
  kill "$helper" "$pid"
  down "$pid" "the listener of this test"
  pass "a note without a start time is nobody's; what is left of a killed server is named"

  # What dev run started goes with its parent and its helper; other checkouts leave it alone
  dev_in "$a" run app
  dev=$!
  up "$port"
  other="$pid"
  [ "$(ps -o pgid= -p "$other" | xargs)" != "$(ps -o pgid= -p "$dev" | xargs)" ] || die "the server is in the group of its caller"
  for how in "$b" "$ACME"; do
    ok "$how" stop
    is "$OUT" "$(printf '%s\t%s\t%s\n' app not-running - api not-running -)" "dev stop in another checkout"
    case "$ERR" in *"(process $other) in $a"*) ;; *) die "the holder of the port is not named" ;; esac
    fails 4 "(process $other) in $a" "$how" run app
  done
  is "$(listener "$port")" "$other" "the server of another checkout"
  ok "$b" stop --json
  is "$(json '.[0] | [.status, (.pids | length), (.others | length)] | map(tostring) | join(" ")')" "not-running 0 1" "dev stop --json"
  TZ=XXX-9 ok / stop -C "$a" --json # the time zone of the caller is no matter
  is "$(json '.[0].status')" stopped "dev stop by the path"
  is "$(json '.[0].pids | length')" 3 "the processes of the server"
  down "$other" "the server"
  down "$(cat "$HOME/helper")" "its helper"
  code=0
  wait "$dev" || code=$?
  is "$code" 143 "the exit code of dev run after dev stop"
  bystanders
  ok "$a" stop
  is "$(cut -f 2 <<< "$OUT" | xargs)" "not-running not-running" "dev stop again"
  pass "dev stop ends the server of its own checkout with all its processes, and names those of others"

  # Started by hand in this checkout: named, and by force only the listener goes
  mkdir "$a/$(printf 'd\303\251 x')"
  (cd "$a/$(printf 'd\303\251 x')" && exec family "$port") > "$TMP/server" 2>&1 &
  parent=$!
  up "$port"
  other="$pid" helper="$(cat "$HOME/helper")"
  ok "$a" stop
  is "$(cut -f 2,3 <<< "$OUT" | xargs)" "not-running - not-running -" "dev stop with a server started by hand"
  case "$ERR" in *"(process $other) in $a/$(printf 'd\303\251 x')"*) ;; *) die "the server started by hand is not named" ;; esac
  fails 4 "Nothing was started" "$a" run app
  lives "$other" "a server started by hand"
  ok "$a" stop --force
  is "$(cut -f 2,3 <<< "$OUT" | xargs)" "stopped $other not-running -" "dev stop --force"
  down "$other" "the listener after --force"
  lives "$parent" "the parent of the listener"
  lives "$helper" "the sibling of the listener"
  kill "$parent" "$helper"
  serve_in "$a" "$api" stubborn
  up "$api"
  other="$pid"
  ok "$a" stop --force
  down "$other" "a stubborn listener"
  # The listener is what this dev runs under
  serve_in "$a" "$api" asks
  other=$!
  for n in $(seq 300); do [ ! -s "$HOME/asks.code" ] || break; sleep 0.1; done
  is "$(cat "$HOME/asks.code")" 1 "dev stop --force under the listener"
  grep -q "Process $other is not ended" "$HOME/asks.out" || die "it says: $(cat "$HOME/asks.out")"
  lives "$other" "the listener that dev runs under"
  kill "$other"
  down "$other" "the listener of this test"
  # In another checkout inside this one, another repository, and no repository
  git -C "$ACME" worktree add -q "$ACME/.inner" -b inner
  for how in "$ACME/.inner" "$SOLO" "$TMP"; do
    serve_in "$how" "$api"
    up "$api"
    other="$pid"
    ok "$ACME" stop
    fails 4 "Nothing was started" "$ACME" run api
    is "$(listener "$api")" "$other" "the server in $how"
    ok "$ACME" stop --force
    down "$other" "a server after --force"
  done
  serve_in "$SOLO" "$api"
  up "$api"
  other="$pid"
  dev_in "$ACME" run api --force
  up "$api" "$other"
  down "$other" "the server that dev run --force replaces"
  ok "$ACME" stop
  bystanders
  pass "whoever else has the port is named; --force ends that process alone"

  # A signal to dev goes on to the server, and dev ends with it
  for how in TERM HUP; do
    dev_in "$a" run app
    dev=$!
    up "$port"
    other="$pid"
    kill -s "$how" "$dev"
    down "$other" "the server after $how to dev"
    down "$(cat "$HOME/helper")" "its helper after $how to dev"
    code=0
    wait "$dev" || code=$?
    is "$code" "$((128 + $(kill -l "$how")))" "the exit code of dev run after $how"
  done
  # A server that ignores TERM
  api_is "stubborn"
  printf '%s\n' '#!/bin/sh' 'exec serve "$1" stubborn' > "$HOME/bin/stubborn"
  chmod +x "$HOME/bin/stubborn"
  dev_in "$a" run api
  up "$api"
  other="$pid"
  ok "$a" stop
  down "$other" "a stubborn server"
  api_is serve
  # The same again replaces the first, also at the same moment
  dev_in "$a" run api
  up "$api"
  other="$pid"
  dev_in "$a" run api
  up "$api" "$other"
  down "$other" "the first of two"
  ok "$a" stop
  dev_in "$a" run app
  dev_in "$a" run app
  sleep 3
  up "$port"
  is "$(pgrep -f "bin/family $port" | wc -l | xargs)" 1 "two at the same moment"
  ok "$a" stop
  is "$(pgrep -f "bin/family $port" | wc -l | xargs)" 0 "dev stop after two at the same moment"
  bystanders
  pass "signals, a server that ignores them, and a second dev run"

  # A note whose number went to somebody else, who leads a group too
  apart sleep 300 &
  other=$!
  dev_in "$a" run api
  up "$api"
  ok "$a" stop
  n="$ACME/.git/worktrees/a/dev/run-acme-api"
  [ -s "$n" ] || die "dev run left no note"
  sed "s/^[0-9]*/$other/;s/20[0-9][0-9]/2001/" "$n" > "$n.new"
  mv "$n.new" "$n"
  ok "$a" stop
  lives "$other" "a process that got the number of an old server"
  kill "$other"
  # dev stop from inside the server would end itself
  api_is stopper
  dev_in "$b" run api
  up "$api"
  is "$(cat "$HOME/stopper.code")" 1 "dev stop inside the server"
  grep -q 'is not ended: process' "$HOME/stopper.out" || die "dev stop inside the server says: $(cat "$HOME/stopper.out")"
  ok "$b" stop
  down "$pid" "the server after dev stop from outside"
  # A process that left the server's group is named, not hunted
  api_is leaver
  dev_in "$b" run api
  up "$api"
  other="$pid"
  ok "$b" stop
  is "$(tail -1 <<< "$OUT" | cut -f 2)" stopped "a server of which one process left the group"
  case "$ERR" in *"still there: port $api"*"(process $other)"*) ;; *) die "the process that left the group is not named" ;; esac
  lives "$other" "a process that left the group"
  ok "$b" stop --force
  down "$other" "it, after --force"
  api_is serve
  # One that follows a moment later does not stand in the way of the next
  api_is follower
  dev_in "$b" run api
  up "$api"
  other="$pid"
  dev_in "$b" run api
  up "$api" "$other"
  ok "$b" stop
  is "$(cut -f 2 <<< "$OUT" | xargs):$ERR" "not-running stopped:" "a server that follows its group"
  api_is serve
  # One that comes back as another process
  serve_in "$a" "$api" again
  up "$api"
  run "$a" stop --force
  is "$CODE:$(tail -1 <<< "$OUT" | cut -f 1,2 | xargs)" "1:api failed" "a server that comes back"
  fails 1 "Nothing was started" "$a" run api --force
  kill -9 "$(listener "$api")"
  # A port that answers though lsof sees nobody, as with a container or another user's process
  for n in $(seq 20); do [ -n "$(listener "$api")" ] || break; sleep 0.1; done
  serve_in "$a" "$api"
  up "$api"
  other="$pid"
  printf '#!/bin/sh\nexit 1\n' > "$TMP/gh/lsof"
  chmod +x "$TMP/gh/lsof"
  fails 4 "taken by a process dev cannot see" "$a" run api --force
  ok "$a" stop
  case "$ERR" in *"still taken by a process dev cannot see"*) ;; *) die "a hidden holder of the port is not named" ;; esac
  rm "$TMP/gh/lsof"
  is "$(listener "$api")" "$other" "the hidden server"
  kill "$other"
  bystanders
  pass "an old note, dev stop inside the server, one that leaves, one that comes back, one that cannot be seen"
}

# A server that is started at a prompt gets the keys of that terminal
part_keyboard() {
  local pane shell n
  printf '%s\n' '#!/bin/sh' 'echo $$ > ~/server' 'while read -r line; do echo "$line" >> ~/keys; done' > "$HOME/bin/reader"
  chmod +x "$HOME/bin/reader"
  echo 'PROJECT_1_APP=reader' >> "$CONFIG"
  tmux new-session -d -s user -c "$ACME" "PATH='$PATH' $BASH --norc -i"
  pane="$(tmux display-message -p -t =user: '#{pane_id}')"
  shell="$(tmux display-message -p -t "$pane" '#{pane_pid}')"
  await() { # <file> <what>
    for n in $(seq 300); do [ ! -s "$1" ] || return 0; sleep 0.1; done
    die "$2: $(tmux capture-pane -p -t "$pane")"
  }
  tmux send-keys -t "$pane" 'dev run app' Enter
  await "$HOME/server" "the server did not start at the prompt"
  tmux send-keys -t "$pane" 'r' Enter
  await "$HOME/keys" "the server got no keys"
  is "$(cat "$HOME/keys")" r "what the server got"
  # dev stop ends that group from elsewhere, and only that
  ok "$ACME" stop
  is "$(cut -f 2 <<< "$OUT")" stopped "dev stop of a server with the keyboard"
  kill -0 "$shell" 2> /dev/null || die "dev stop ended the shell the server was started from"
  if kill -0 "$(cat "$HOME/server")" 2> /dev/null; then die "the server is left"; fi
  # The prompt has the terminal again, and so has the next server, which another call replaces
  rm "$HOME/server" "$HOME/keys"
  tmux send-keys -t "$pane" 'dev run app' Enter
  await "$HOME/server" "the prompt is not back"
  n="$(cat "$HOME/server")"
  ok "$ACME" run app
  if kill -0 "$n" 2> /dev/null; then die "a second dev run left the server with the keyboard"; fi
  kill -0 "$shell" 2> /dev/null || die "a second dev run ended the shell"
  # Ctrl-C ends it as it would without dev
  rm "$HOME/server"
  tmux send-keys -t "$pane" 'dev run app' Enter
  await "$HOME/server" "the server did not start again"
  tmux send-keys -t "$pane" C-c
  for n in $(seq 50); do kill -0 "$(cat "$HOME/server")" 2> /dev/null || break; sleep 0.1; done
  if kill -0 "$(cat "$HOME/server")" 2> /dev/null; then die "Ctrl-C does not reach the server"; fi
  pass "keys and Ctrl-C reach it; dev stop and a second dev run end it, not the shell"
}

# What a removal without --force may not lose
part_losses() {
  local wt="$ACME.worktrees" tip
  # A .task/ that WT_BEFORE_DONE cannot save, for whatever reason
  ok "$ACME" worktree new detached
  mkdir "$wt/detached/.task"
  git -C "$wt/detached" checkout -q --detach
  fails 4 "its .task/, which WT_BEFORE_DONE cannot save" "$ACME" worktree rm "$wt/detached"
  fails 4 "its .task/, which WT_BEFORE_DONE cannot save" "$ACME" worktree rm "$wt/detached" --dry-run
  [ -d "$wt/detached/.task" ] || die "the .task/ of a detached worktree is gone"
  ok "$ACME" worktree new issue-1
  mkdir "$wt/issue-1/.task"
  merged issue-1 1 "$(git -C "$ACME" rev-parse issue-1)"
  cp "$CONFIG" "$TMP/config"
  sed -i.bak '/^WT_BEFORE_DONE=/d' "$CONFIG"
  fails 4 "which nothing saves without WT_BEFORE_DONE" "$ACME" worktree rm issue-1
  fails 4 "which nothing saves without WT_BEFORE_DONE" "$ACME" worktree rm issue-1 --dry-run
  ok "$ACME" worktree rm --finished --yes
  case "$OUT" in *"kept	issue-1	its .task/, which nothing saves"*) ;; *) die "--finished takes a .task/ that nothing saves" ;; esac
  # A fault in config.sh, above the hook: nothing goes on with half the settings
  { echo 'if true; then echo "'; cat "$TMP/config"; } > "$CONFIG"
  fails 1 "The settings have an error, so nothing was done" "$ACME" worktree rm issue-1
  case "$ERR" in *"config.sh: line "[0-9]*) ;; *) die "the line of the error is not named" ;; esac
  for n in "worktree ls" "worktree new x" "task 1" "run" "stop"; do fails 1 "The settings have an error" "$ACME" $n; done
  # shellcheck disable=SC2016  # the text of a file
  { cat "$TMP/config"; } > "$CONFIG"
  echo 'CI_TOKEN=(very-secret))' > "$HOME/.config/dotfiles/.secrets"
  fails 1 "The settings have an error" "$ACME" worktree rm issue-1
  case "$ERR" in *very-secret*) die "a line of .secrets is printed" ;; *".secrets: line "[0-9]*) ;; *) die "the line in .secrets is not named" ;; esac
  rm "$HOME/.config/dotfiles/.secrets"
  mv "$CONFIG" "$CONFIG.away"
  ln -s "$HOME/nowhere" "$CONFIG"
  fails 1 "a link to a file that is not there" "$ACME" worktree rm issue-1
  rm "$CONFIG"
  mv "$CONFIG.away" "$CONFIG"
  [ -d "$wt/issue-1/.task" ] || die "a .task/ is gone"
  pass "a .task/ without a hook, detached, in --finished; settings that cannot be read"

  # Written while the hooks run: saved again, or kept
  echo 'PROJECT_1_WT_STOP="echo late > .task/late"' >> "$CONFIG"
  : > "$HOME/hooks.log"
  ok "$ACME" worktree rm issue-1
  is "$(hooks | cut -d ' ' -f 1 | xargs)" "before before" "WT_BEFORE_DONE after .task/ has changed"
  echo 'PROJECT_1_WT_STOP="echo late > late"' >> "$CONFIG"
  ok "$ACME" worktree new stopped
  fails 4 "uncommitted or untracked files" "$ACME" worktree rm stopped
  stays "$wt/stopped" "$ACME" stopped "a file that WT_STOP wrote"
  session acme-stopped || die "the session was closed"
  rm "$wt/stopped/late"
  echo 'PROJECT_1_WT_STOP=""' >> "$CONFIG"
  printf '#!/bin/sh\ntrap "echo late > late; exit" HUP\ntouch ~/waits\nwhile :; do sleep 0.1; done\n' > "$HOME/bin/writer"
  chmod +x "$HOME/bin/writer"
  tmux respawn-pane -k -t =acme-stopped:=agent "cd '$wt/stopped' && exec '$HOME/bin/writer'"
  for n in $(seq 300); do [ ! -e "$HOME/waits" ] || break; sleep 0.1; done
  # The end of the session is not awaited by tmux, so rm of the worktree is held until it came
  printf '#!/bin/sh\n"%s" "$@"; code=$?\ncase "$1" in kill-session) for n in 1 2 3 4 5 6 7 8 9; do [ -e "%s" ] || sleep 0.1; done ;; esac\nexit $code\n' \
    "$(command -v tmux)" "$wt/stopped/late" > "$TMP/gh/tmux"
  chmod +x "$TMP/gh/tmux"
  fails 1 "It came while the worktree was being removed" "$ACME" worktree rm stopped
  rm "$TMP/gh/tmux"
  stays "$wt/stopped" "$ACME" stopped "a file that a program wrote at its end"
  pass "what the hooks and the last program write"

  # Edits git was told not to show
  ok "$TOOL" worktree new hidden
  for n in assume-unchanged skip-worktree; do
    git -C "$TOOL.worktrees/hidden" update-index "--$n" README
    ok "$TOOL" worktree rm hidden --dry-run
    echo edited > "$TOOL.worktrees/hidden/README"
    fails 4 "edits that git hides" "$TOOL" worktree rm hidden
    git -C "$TOOL.worktrees/hidden" update-index "--no-$n" README
    git -C "$TOOL.worktrees/hidden" checkout -q README
  done
  # A file that a sparse checkout left out is no edit
  git -C "$TOOL.worktrees/hidden" update-index --skip-worktree README
  rm "$TOOL.worktrees/hidden/README"
  ok "$TOOL" worktree rm hidden
  # The commit of a detached worktree whose folder was deleted by hand
  git -C "$TOOL" worktree add -q --detach "$HOME/off"
  commit "$HOME/off"
  tip="$(git -C "$HOME/off" rev-parse HEAD)"
  rm -rf "$HOME/off"
  fails 4 "$tip" "$TOOL" worktree rm "$HOME/off"
  ok "$TOOL" worktree rm "$HOME/off" --force
  case "$ERR" in *"branch 'back' $tip"*) ;; *) die "--force does not say how to have the commit back" ;; esac
  git -C "$TOOL" worktree add -q --detach "$HOME/off"
  rm -rf "$HOME/off"
  ok "$TOOL" worktree rm "$HOME/off"
  pass "edits that git hides, and the commit of a detached worktree that is gone"
}

# Which sessions go with a worktree, and names that tmux must not expand
part_panes() {
  local wt="$ACME.worktrees" n
  # The server of tmux starts here, from a worktree that goes: it is not to stay in that folder
  git -C "$ACME" worktree add -q "$HOME/soon-gone" -b soon-gone
  ok "$HOME/soon-gone" worktree new one
  ok "$ACME" worktree rm soon-gone
  # A general session that was opened there and has a window for other work
  tmux new-session -d -s general -c "$wt/one"
  tmux new-window -d -t =general: -c "$TOOL"
  # Panes after its own in the list of tmux
  tmux new-session -d -s zzz -c "$TOOL"
  for n in 1 2 3; do tmux new-window -d -t =zzz: -c "$TOOL"; done
  tmux respawn-pane -k -t =acme-one:=agent 'exec sleep 300'
  sleep 0.3
  ok "$ACME" worktree rm one --dry-run --json
  is "$(json '.[0] | [.sessions, .others] | tojson')" '[["acme-one"],["general"]]' "what goes and what stays"
  case "$ERR" in *"Would close the tmux session acme-one, in which there runs: sleep"*"staying: tmux session general"*) ;; *) die "the sessions are not named" ;; esac
  session acme-one || die "--dry-run closed a session"
  # A program of somebody else in the folder
  tmux respawn-pane -k -t =general:0 "cd '$wt/one' && exec sleep 300"
  sleep 0.3
  fails 4 "not the worktree's own: sleep in general" "$ACME" worktree rm one
  stays "$wt/one" "$ACME" one "a program in another session"
  session acme-one || die "a refused removal closed a session"
  ok "$ACME" worktree rm one --force
  gone "$wt/one" "$ACME" one "--force"
  session general || die "the general session was closed"
  if session acme-one; then die "its own session is left"; fi
  tmux list-panes -s -t =general -F '#{pane_current_command}' | grep -q sleep || die "the program in the general session was ended"
  # An idle shell of another session is only named
  ok "$ACME" worktree new two
  tmux new-window -d -t =general: -c "$wt/two"
  sleep 0.5
  ok "$ACME" worktree rm two --json
  is "$(json '.[0].others | tojson')" '["general"]' "a shell of another session"
  # A script is a program too, though its name is sh
  printf '#!/bin/sh\nread -r line\n' > "$HOME/bin/asker"
  chmod +x "$HOME/bin/asker"
  ok "$ACME" worktree new three
  tmux new-window -d -t =general: -c "$wt/three" /bin/sh "$HOME/bin/asker"
  sleep 0.5
  fails 4 "in general" "$ACME" worktree rm three
  pass "its own sessions go and are named; others stay, and a program in them stops the removal"

  # Names that are formats of tmux: #( ) would run a command
  for n in 'fix#(touch${IFS}PWNED)' 'feat/#Search' 'x#{pid}' 'z"$HOME"'; do
    git -C "$TOOL" branch "$n"
    ok "$TOOL" worktree new "$n" --json
    is "$(json .session)" "$(tmux list-sessions -F '#{session_name}' | grep -x 'tool-.*')" "the session of $n"
    is "$(tmux display-message -p -t "=$(json .session):" '#{pane_current_path}' | sed 's/\\\$/$/g')" "$(json .path)" "the folder of the session of $n"
    sleep 0.3
    ok "$TOOL" worktree rm "$n"
    if tmux list-sessions -F '#{session_name}' | grep -q '^tool-'; then die "the session of $n is left"; fi
    gone "$TOOL.worktrees/$n" "$TOOL" "$n" "$n"
  done
  [ -z "$(find "$TMP" -name 'PWNED*' 2> /dev/null)" ] || die "a branch name ran as a command"
  pass "names with # are names"
}

# What is stopped before a removal
part_stops() {
  local wt="$ACME.worktrees" port pid n
  # WT_STOP is mostly a script of the checkout, and that of a review is the PR's
  pull Acme/core 5
  ok "$ACME" review 5
  ok "$ACME" worktree new review-notes
  : > "$HOME/hooks.log"
  ok "$ACME" worktree rm review-5 review-notes
  is "$(hooks | cut -d ' ' -f 1,2 | cut -d '|' -f 1 | xargs)" "before acme before acme stop review-notes" "the hooks of a review"
  gone "$wt/review-5" "$ACME" review-5 "a review"
  pass "a review runs no WT_STOP"

  printf '%s\n' '#!/usr/bin/env perl' 'use IO::Socket::INET;' \
    'my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1", LocalPort => 0) or die;' \
    'open(my $f, ">", "$ENV{HOME}/port.new"); print $f $s->sockport, " $$\n"; close $f; rename "$ENV{HOME}/port.new", "$ENV{HOME}/port";' \
    'alarm 300; while (1) { my $c = $s->accept }' > "$HOME/bin/server"
  chmod +x "$HOME/bin/server"
  echo 'PROJECT_1_APP=server' >> "$CONFIG"
  ok "$ACME" worktree new app
  (cd "$wt/app" && exec dev run app > /dev/null 2>&1 < /dev/null) &
  for n in $(seq 300); do [ ! -e "$HOME/port" ] || break; sleep 0.1; done
  read -r port pid < "$HOME/port"
  ok "$ACME" worktree rm app --dry-run
  case "$ERR" in *"app that dev run started runs there"*"$pid"*) ;; *) die "--dry-run does not name the server" ;; esac
  kill -0 "$pid" || die "--dry-run ended the server"
  # It is not ended when dev cannot tell that it is its own
  n="$ACME/.git/worktrees/app/dev/run-acme-app"
  ok "$ACME" worktree rm app
  case "$ERR" in *"Stopping the app of this worktree"*"$pid"*) ;; *) die "the server is not named" ;; esac
  if kill -0 "$pid" 2> /dev/null; then die "the server on port $port still runs"; fi
  gone "$wt/app" "$ACME" app "a worktree with a server"
  pass "the server of dev run goes with its worktree"
}

# A removal that is cut off
part_cutoff() {
  local wt="$TOOL.worktrees" real n where tip name
  # cut <tool> <pattern of its arguments> — kill dev when it calls the tool with them
  cut_at() {
    real="$(command -v "$1")"
    printf '#!/bin/sh\ncase "$*" in %s) kill -9 $PPID; exit 1 ;; esac\nexec "%s" "$@"\n' "$2" "$real" > "$TMP/gh/$1"
    chmod +x "$TMP/gh/$1"
  }
  # cut_off <where> <args of dev worktree rm> — a removal that is cut off there
  cut_off() {
    local where="$1"
    shift
    cut_at "${where%% *}" "${where#* }"
    run "$TOOL" worktree rm "$@"
    /bin/rm "$TMP/gh/${where%% *}" # not the one it may be itself
    hash -r
    [ "$CODE" != 0 ] || die "the removal was not cut off at $where, so this proves nothing"
  }
  for where in "mkdir *.removing.*" "mv *.removing.*" "rm *.removing.*" "git *worktree\ remove*" "git *branch\ -q\ -D*"; do
    ok "$TOOL" worktree new cut
    cut_off "$where" cut
    # Never a half worktree in its place
    [ ! -e "$wt/cut" ] || [ -e "$wt/cut/.git" ] || die "a folder without its .git is left at $where"
    n="$(ls "$wt")"
    ok "$TOOL" worktree rm cut --dry-run
    is "$(cut -f 1 <<< "$OUT"):$(ls "$wt")" "would-remove:$n" "a dry run after $where"
    ok "$TOOL" worktree rm cut
    is "$(cut -f 1 <<< "$OUT")" removed "the next call after $where"
    gone "$wt/cut" "$TOOL" cut "the next call after $where"
    is "$(ls "$wt")" "" "what is left after $where"
    is "$(find "$TOOL/.git/dev" -name 'removing*')" "" "the note after $where"
    if session tool-cut; then die "its session is left after $where"; fi
  done
  # The name is free for a new one meanwhile
  ok "$TOOL" worktree new cut
  cut_off "rm *.removing.*" cut
  ok "$TOOL" worktree new cut
  ok "$TOOL" worktree rm cut
  gone "$wt/cut" "$TOOL" cut "a new worktree after a cut removal"
  is "$(ls "$wt")" "" "what is left of both"
  # The same call finishes it also by the path, by the name with dashes, and twice cut off
  for where in "mv *.removing.*" "git *worktree\ remove*" "git *branch\ -q\ -D*" "rm *.removing.*"; do
    for name in "$wt/a/b" a-b; do
      git -C "$TOOL" worktree add -q "$wt/a/b" -b a/b
      commit "$wt/a/b"
      cut_off "$where" "$name" --force
      case "$where" in git*) cut_off "git *branch\ -q\ -D*" "$name" --force ;; esac
      ok "$TOOL" worktree rm "$name" --force
      is "$(cut -f 1 <<< "$OUT")" removed "$name after $where"
      gone "$wt/a/b" "$TOOL" a/b "$name after $where"
      is "$(find "$wt" "$TOOL/.git/dev" -name '*removing*')" "" "what is left of $name after $where"
    done
  done
  issue jane/tool 6
  ok "$TOOL" worktree new issue-6
  commit "$wt/issue-6"
  merged issue-6 60 "$(git -C "$wt/issue-6" rev-parse HEAD)"
  cut_off "git *branch\ -q\ -D*" --finished --yes
  branch "$TOOL" issue-6 || die "the branch went before the cut, so this proves nothing"
  ok "$TOOL" worktree rm --finished --yes
  gone "$wt/issue-6" "$TOOL" issue-6 "--finished after a cut"
  is "$(find "$wt" "$TOOL/.git/dev" -name '*removing*')" "" "what is left of --finished"
  pass "the same call finishes it, wherever it was cut"

  # Its --force covers nothing that came later
  for where in "git *branch\ -q\ -D*" "rm *.removing.*"; do
    ok "$TOOL" worktree new cut
    commit "$wt/cut"
    tip="$(git -C "$wt/cut" rev-parse HEAD)"
    cut_off "$where" cut --force
    branch "$TOOL" cut || git -C "$TOOL" branch cut "$tip"
    fails 4 "commits that are neither" "$TOOL" worktree rm cut
    ok "$TOOL" worktree new cut
    fails 4 "commits that are neither" "$TOOL" worktree rm cut
    stays "$wt/cut" "$TOOL" cut "a worktree made after a cut removal, $where"
    ok "$TOOL" worktree rm cut --force
  done
  # By the name with dashes too, a worktree made since is checked, and never called removed while it stays
  ok "$TOOL" worktree new a/b
  cut_off "rm *.removing.*" a-b
  ok "$TOOL" worktree new a/b
  commit "$wt/a-b"
  fails 4 "commits that are neither" "$TOOL" worktree rm a-b
  stays "$wt/a-b" "$TOOL" a/b "a new worktree, asked for with dashes"
  cut_off "rm *.removing.*" a-b --force
  ok "$TOOL" worktree new a/b
  commit "$wt/a-b"
  ok "$TOOL" worktree rm a-b --force
  gone "$wt/a-b" "$TOOL" a/b "a new worktree, asked for with dashes and --force"
  if session tool-a-b; then die "the session of the new worktree is left"; fi
  # By the path, a branch that has gone on stays
  ok "$TOOL" worktree new cut
  cut_off "git *branch\ -q\ -D*" "$wt/cut" --force
  git -C "$TOOL" branch -f cut "$(git -C "$TOOL" commit-tree 'main^{tree}' -p main -m later)"
  ok "$TOOL" worktree rm "$wt/cut" --force
  case "$ERR" in *"The branch cut stays"*) ;; *) die "the branch that stays is not named" ;; esac
  branch "$TOOL" cut || die "a branch that has gone on went with the path of its old worktree"
  git -C "$TOOL" branch -q -D cut
  pass "nothing that came after the cut goes by its --force"

  # A note that is not whole, and one of another branch
  : > "$TOOL/.git/dev/removing-empty"
  fails 3 "Nothing to clean up" "$TOOL" worktree rm nothing
  ok "$TOOL" worktree new a/b
  cut_off "rm *.removing.*" a/b
  fails 3 "Nothing to clean up" "$TOOL" worktree rm a-b
  ok "$TOOL" worktree rm a/b
  rm "$TOOL/.git/dev/removing-empty"
  pass "a note counts only for what it names"

  # As git's own removal leaves it: a folder without .git
  issue jane/tool 5
  ok "$TOOL" task 5
  rm "$wt/issue-5/.git"
  echo mine > "$wt/issue-5/notes"
  rm "$HOME"/agents/*
  for n in "worktree new issue-5" "task 5"; do
    fails 4 "is no longer a worktree" "$TOOL" $n
    case "$ERR" in *"dev worktree rm 'issue-5'"*) ;; *) die "dev $n names no next step" ;; esac
  done
  is "$(agents)" 0 "agents in a folder that is no worktree"
  fails 4 "cannot be checked" "$TOOL" worktree rm issue-5
  [ -e "$wt/issue-5/notes" ] || die "a refused removal deleted a file"
  ok "$TOOL" worktree rm issue-5 --force
  gone "$wt/issue-5" "$TOOL" issue-5 "--force on what git left"
  pass "a folder without .git is refused with the next step, and goes with --force"
}

# Nothing is typed into a shell
part_typed() {
  local pane job n wt="$TOOL.worktrees/issue-8"
  issue jane/tool 8
  ok "$TOOL" task 8
  end_agent tool-issue-8
  pane="$(tmux display-message -p -t =tool-issue-8:=agent '#{pane_id}')"
  sleep 0.5
  tmux send-keys -t "$pane" 'touch ~/left-ran '
  sleep 0.3
  ok "$TOOL" task 8 --json
  is "$(json .agent):$(agents)" started:2 "the agent next to text at the prompt"
  [ ! -e "$HOME/left-ran" ] || die "the text left at the prompt was run"
  is "$(agent_got | sed -n 2p)" "$wt" "the folder of the agent"
  # The shell after an agent is one at its prompt, in the worktree
  end_agent tool-issue-8
  sleep 0.5
  tmux send-keys -t "=tool-issue-8:=agent" 'pwd > ~/where' Enter
  for n in $(seq 300); do [ ! -s "$HOME/where" ] || break; sleep 0.1; done
  is "$(cat "$HOME/where" 2> /dev/null)" "$wt" "the shell after the agent"
  # One with a job behind it is kept, as another window
  tmux send-keys -t "=tool-issue-8:=agent" 'sleep 50 & echo $! > ~/job' Enter
  for n in $(seq 300); do [ ! -s "$HOME/job" ] || break; sleep 0.1; done
  job="$(cat "$HOME/job")"
  ok "$TOOL" task 8 --json
  is "$(json .agent):$(agents)" started:3 "the agent next to a shell with a job"
  kill -0 "$job" 2> /dev/null || die "a job behind the prompt was ended"
  is "$(tmux list-windows -t =tool-issue-8 -F '#{window_name}' | grep agent | sort | xargs)" "agent agent-old" "the windows"
  # A running agent gets nothing, and the prompt of no agent is left behind
  ok "$TOOL" task 8 --json
  is "$(json .agent):$(agents)" running:3 "a running agent"
  issue jane/tool 9
  ok "$TOOL" task 9 --agent true --json
  is "$(json .agent)" ended "an agent that ends at once"
  is "$(find "$TMPDIR" -maxdepth 2 -name prompt | wc -l | xargs)" 0 "prompt files left"
  # A loop of the shell's own commands is no prompt
  pane="$(tmux display-message -p -t =tool-issue-9:=agent '#{pane_id}:#{pane_pid}')"
  tmux send-keys -t "${pane%%:*}" 'while :; do :; done' Enter
  sleep 0.5
  ok "$TOOL" task 9 --agent true --json
  is "$(json .agent)" running "a loop in the window agent"
  is "$(tmux display-message -p -t =tool-issue-9:=agent '#{pane_id}:#{pane_pid}')" "$pane" "the shell with the loop"
  tmux kill-session -t =tool-issue-9
  # looks <answers> — what is made of them, one answer to each look
  looks() {
    printf '%s\n' $1 > "$TMP/looks"
    in_lib 'dev_pane_look() { sed -n 1p "'"$TMP/looks"'"; sed -i.bak 1d "'"$TMP/looks"'"; }; dev_pane_state x'
    printf '%s\n' "$OUT"
  }
  is "$(looks "idle awake idle busy awake idle")" busy "a shell that never sleeps twice in a row"
  is "$(looks "awake idle idle")" idle "a shell that has just woken up"
  pass "text at a prompt is not run, a job is kept, an agent and a loop are left alone"
}

# Without a terminal nothing waits for somebody
part_silent() {
  local port began pid
  # server <what it answers> — one that says 401, or nothing
  printf '%s\n' '#!/usr/bin/env perl' 'use IO::Socket::INET;' '$SIG{PIPE} = "IGNORE";' \
    'my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1", LocalPort => 0) or die;' \
    'open(my $f, ">", "$ENV{HOME}/port.new"); print $f $s->sockport, "\n"; close $f; rename "$ENV{HOME}/port.new", "$ENV{HOME}/port";' \
    'alarm 120; my @open; while (my $c = $s->accept) { push @open, $c; next if $ARGV[0] eq "silent";' \
    'while (my $l = <$c>) { last if $l eq "\r\n" }' \
    'print $c "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"; close pop @open }' > "$HOME/bin/httpd"
  printf '#!/bin/sh\necho "$0 $*" >> ~/asked\necho x\n' > "$HOME/bin/ask"
  chmod +x "$HOME/bin/httpd" "$HOME/bin/ask"
  origin_is() {
    rm -f "$HOME/port"
    httpd "$1" &
    for _ in $(seq 300); do [ ! -s "$HOME/port" ] || break; sleep 0.1; done
    port="$(cat "$HOME/port")"
    git -C "$TOOL" remote set-url origin "http://127.0.0.1:$port/tool.git"
  }
  origin_is refuses
  git -C "$TOOL" config core.askPass "$HOME/bin/ask"
  SSH_ASKPASS="$HOME/bin/ask" GIT_ASKPASS="$HOME/bin/ask" ok "$TOOL" worktree new one --from main
  [ ! -e "$HOME/asked" ] || die "an askpass program ran: $(cat "$HOME/asked")"
  GIT_TERMINAL_PROMPT=0 GIT_ASKPASS="$HOME/bin/ask" git -C "$TOOL" ls-remote origin > /dev/null 2>&1 || true
  [ -e "$HOME/asked" ] || die "git asks nobody here, so this proves nothing"
  pass "no askpass program"

  origin_is silent
  began="$(date +%s)"
  DEV_LIMIT=2 ok "$TOOL" worktree new two --from main
  case "$ERR" in *"no answer within 2 seconds"*) ;; *) die "a silent origin is not named" ;; esac
  [ $(($(date +%s) - began)) -lt 20 ] || die "a silent origin held dev for $(($(date +%s) - began)) seconds"
  if pgrep -f "127.0.0.1:$port" > /dev/null; then die "a git that asks is left"; fi
  in_lib 'dev_limit 1 bash -c "trap \"exit 143\" TERM; sleep 9 & wait"; echo $?; dev_limit 5 bash -c "exit 7"; echo $?'
  is "$OUT" $'124\n7' "the status after the time, and before"
  touch "$GH_DATA/hang"
  git -C "$TOOL" remote set-url origin https://github.com/jane/tool.git
  DEV_LIMIT=1 fails 1 "no answer within 1 seconds" "$TOOL" task 9
  if pgrep -f "^sleep 97" > /dev/null; then die "a gh that hangs is left"; fi
  # A signal to dev reaches what it waits for
  (cd "$TOOL" && exec dev task 9 > /dev/null 2>&1 < /dev/null) &
  for _ in $(seq 300); do ! pgrep -f "^sleep 97" > /dev/null || break; sleep 0.1; done
  pid="$(pgrep -f '^perl .*gh api' | head -n 1)"
  [ -n "$pid" ] || die "dev does not wait for gh here, so this proves nothing"
  kill "$pid"
  sleep 0.5
  if pgrep -f "^sleep 97" > /dev/null; then die "gh is left after a signal"; fi
  pass "a server or a gh that says nothing is given up"
}

# --json has one document on stdout, whatever happens
part_json() {
  # one <exit code> <kind> <folder> <args> — the error document
  one() {
    local code="$1" kind="$2"
    shift 2
    run "$@"
    is "$CODE" "$code" "dev ${*:2}"
    is "$(printf '%s' "$OUT" | jq -s 'length' 2> /dev/null)" 1 "documents of dev ${*:2}"
    is "$(json '.error | [.code, .kind, (.message | length > 0), (.details | type)] | map(tostring) | join(" ")')" "$code $kind true array" "the error of dev ${*:2}"
    [ -n "$ERR" ] || die "dev ${*:2} says nothing on stderr"
  }
  issue jane/tool 45 jane OWNER closed
  one 2 usage "$TOOL" nosuch --json
  one 2 usage "$TOOL" --json rm x
  one 2 usage "$TOOL" worktree ls --json --nosuch
  one 2 usage "$TOOL" worktree rm --json
  one 2 usage "$TOOL" worktree new --json 'a..b'
  one 2 usage "$TOOL" task --json --lang
  one 3 not-found / worktree ls --json
  one 3 not-found "$TOOL" worktree ls -C nosuch --json
  one 3 not-found "$TOOL" task 99 --json
  one 3 not-found / task --json https://github.com/no/where/issues/1
  one 4 refused "$TOOL" task 45 --json
  one 4 refused "$TOOL" review 45 --json
  one 4 refused "$TOOL" worktree new main --json
  ok "$TOOL" worktree new issue-7
  touch "$GH_DATA/fail"
  one 1 failed "$TOOL" task 45 --json
  one 1 failed "$TOOL" worktree rm --finished --yes --json
  rm "$GH_DATA/fail"
  # The lists stay lists, also with a refusal in them; --json after -- is an argument
  ok "$TOOL" worktree new kept
  touch "$TOOL.worktrees/kept/unsaved"
  run "$TOOL" worktree rm kept nosuch --json
  is "$CODE:$(json 'map(.status) | join(" ")')" "4:refused not-found" "a list with refusals"
  is "$(printf '%s' "$OUT" | jq -s length)" 1 "documents of a list"
  echo 'if' >> "$CONFIG"
  one 1 failed "$TOOL" worktree ls --json
  is "$(find "$TMPDIR" -maxdepth 1 -name 'tmp.*' -type f 2> /dev/null | wc -l | xargs)" 0 "files left in the temporary folder"
  pass "an error is a document too"
}

# ------------------------------------
# Background sessions of Claude Code
# ------------------------------------
# claude_background — claude is the stand-in test/fixtures/claude from now on. WORK and
# DEFAULT are what it keeps for two account folders
claude_background() {
  rm "${HOME:?}/bin/claude" "${HOME:?}/bin/claude-work"
  cp "$REPO/test/fixtures/claude" "$HOME/bin/claude"
  # An account as install.sh makes it, a wrapper with options around it, one that changes
  # the account from one day to the next, and two that hide what they start
  cat > "$HOME/.bash_profile" << 'PROFILE'
export PATH="$HOME/bin:$PATH"
claude-work() { printf '\e]0;claude - work\a'; CLAUDE_CONFIG_DIR="$HOME/.claude-work" command claude "$@"; }
claude-env() { touch ~/env-account-ran; CLAUDE_CONFIG_DIR="$HOME/.claude-env" command claude "$@"; }
claude-light() { "$1" --settings '{"a b": 1}' "${@:2}"; }
claude-dated() { if [ -e ~/next-day ]; then claude "$@"; else claude-work "$@"; fi; }
claude-hidden() { CLAUDE_CONFIG_DIR="$HOME/.claude-env" command claude "$@"; }
claude-path() { "$HOME/bin/claude" "$@"; }
claude-around() { claude-env "$@"; }
claude-stuck() { sleep 98; }
other() { touch ~/other-ran; }
PROFILE
  cp "$HOME/.bash_profile" "$HOME/.zshrc"
  SHELL="$(command -v bash)"
  cat >> "$CONFIG" << 'CONFIG'
CLAUDE_ACCOUNT_1_NAME=work
CLAUDE_ACCOUNT_2_NAME=env
CLAUDE_ACCOUNT_2_ENV="A=b"
CONFIG
  WORK="$HOME/claude/.claude-work" DEFAULT="$HOME/claude/default"
  mkdir -p "$WORK" "$DEFAULT"
  : > "$HOME/locks"
}
# by_hand <arguments> — what the user does with claude itself, under the default account
by_hand() { (cd "$HOME" && CLAUDE_CONFIG_DIR="" "$HOME/bin/claude" "$@") > /dev/null; }
# jobs_of <account folder> — the ids of its sessions; one_job: the only one there
jobs_of() { find "$1" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort | xargs; }
one_job() {
  JOB="$(jobs_of "$1")"
  case "$JOB" in '' | *" "*) die "sessions of $1: '$JOB' instead of one" ;; esac
}
# job <branch> — the id in the record of dev
job() { sed -n 2p "$TOOL/.git/dev/agent-$1"; }
runs() { kill -0 "$(cat "$1/pid")" 2> /dev/null; }
# crash <session> [<state>] — its process ends, as at a restart of the machine
crash() {
  kill "$(cat "$1/pid")"
  sleep 0.2
  [ -z "${2:-}" ] || printf '%s' "$2" > "$1/state"
}
told() { cat "$1/told" 2> /dev/null || true; }
# killed <arguments> — dev alone is killed while it starts or wakes a session, and that goes
# on. Claude takes it when the file held is gone
killed() {
  local pid
  touch "$DEFAULT/held"
  : > "$HOME/claude.log"
  (cd "$TOOL" && exec dev "$@" > /dev/null 2>&1 < /dev/null) &
  pid=$!
  for _ in $(seq 300); do ! grep -q -- '|--bg|' "$HOME/claude.log" || break; sleep 0.1; done
  kill -9 "$pid"
  wait "$pid" 2> /dev/null || true
}
# killed_start <n> — the same in the start of a task
killed_start() {
  issue jane/tool "$1"
  killed task "$1" --background
}
# listed_when_waited — that happens when the next dev says that it waits for the start
listed_when_waited() {
  : > "$TMP/err"
  (for _ in $(seq 300); do ! grep -q "is still under way" "$TMP/err" || break; sleep 0.1; done; rm "${DEFAULT:?}/held") &
}
# keeps_terminal — the user's shell is from now on one that takes the terminal and does not
# give it back, as an interactive zsh does that ends with a program
keeps_terminal() {
  mkdir "$HOME/shell"
  printf '%s\n' '#!/usr/bin/env perl' 'use POSIX;' 'setpgid(0, 0);' \
    'if (open(my $t, "+<", "/dev/tty")) { $SIG{TTOU} = "IGNORE"; tcsetpgrp(fileno($t), getpgrp); $SIG{TTOU} = "DEFAULT" }' \
    'exec "bash", @ARGV;' > "$HOME/shell/zsh"
  chmod +x "$HOME/shell/zsh"
  SHELL="$HOME/shell/zsh"
}
# at_terminal <command> — in a tmux window, which is a terminal
at_terminal() {
  local pane n
  rm -f "${HOME:?}/code"
  tmux has-session -t =user 2> /dev/null || tmux new-session -d -s user -c "$TOOL"
  # tmux has its commands ignore the signals of the terminal; at a prompt of a shell nothing does
  pane="$(tmux new-window -d -P -F '#{pane_id}' -t =user: -c "$TOOL" -e "PATH=$PATH" -e "GH_DATA=$GH_DATA" -e "SHELL=$SHELL" \
    perl -e '$SIG{TTIN} = $SIG{TTOU} = "DEFAULT"; exec @ARGV' sh -c "$1; echo \$? > ~/code; sleep 30")"
  for n in $(seq 600); do [ ! -s "$HOME/code" ] || break; sleep 0.1; done
  CODE="$(cat "$HOME/code")" OUT="$(tmux capture-pane -p -t "$pane")" ERR=""
  tmux kill-pane -t "$pane"
}

# The start: what it gets, what is refused, and that it makes no tmux session
part_status() {
  local wt="$TOOL.worktrees" tasks="$HOME/.local/state/agent-forge/tasks" cache="$HOME/.local/state/dotfiles/dev/github.json" old=2020-01-01T00:00:00Z n i
  claude_background
  mkdir -p "$tasks"
  printf '%s\n' 'CLAUDE_ACCOUNT_1_NAME=work' 'CLAUDE_ACCOUNT_2_NAME=spare' >> "$CONFIG"
  mkdir -p "$HOME/.claude-work" "$HOME/.claude-spare"
  # task <n> <phase> <pr> <waiting> — a task of ~/lab/tool as /cactus:task publishes it
  task() {
    mkdir -p "$wt/issue-$1/.task"
    echo '{}' > "$wt/issue-$1/.task/task.json"
    jq -n --arg n "$1" --arg repo "$TOOL" --arg phase "$2" --arg pr "$3" --arg waiting "$4" '
      def value: if . == "" then null else . end;
      {version: 1, project: "tool", repo: $repo, worktree: "\($repo).worktrees/issue-\($n)", branch: "issue-\($n)", issue: ($n | tonumber), title: "$(touch ~/title-ran) \($n)",
        pr: ($pr | value), phase: $phase, risk: null, open: ($phase != "accepted"), waiting: ($waiting | value), started: "2026-01-01T10:00:00Z", updated: "2026-01-01T10:00:00Z"}' > "$tasks/issue-$1.json"
  }
  # found <part> <PR...> — what GitHub answers to a search: [repo, number, draft, login]
  found() {
    local part="$1"
    shift
    printf '%s\n' "$@" | jq -R -s '[split("\n")[] | select(. != "") | split(" ") | {__typename: "PullRequest", number: (.[1] | tonumber), title: "PR \(.[1])",
        url: "https://github.com/\(.[0])/pull/\(.[1])", state: "OPEN", isDraft: (.[2] == "true"), headRefName: "b\(.[1])", author: {login: .[3], __typename: "User"},
        mergeStateStatus: "CLEAN", mergeable: "MERGEABLE"}]
      | [{data: {viewer: {login: "jane"}, found: {pageInfo: {hasNextPage: false}, nodes: .}}}]' > "$GH_DATA/status-$part.json"
  }
  asked() { grep -c '^api graphql' "$GH_DATA/status-queries" 2> /dev/null || :; }
  # aged — the cache as if it had been read long ago
  aged() { jq -c --arg at "$old" '.at = $at | .tried = $at' "$cache" > "$TMP/aged" && mv "$TMP/aged" "$cache"; }
  # minute_later — the cache as if it had been read a minute before
  minute_later() { jq -c 'def before: if . then fromdateiso8601 - 61 | todateiso8601 else . end; .at |= before | .tried |= before' "$cache" > "$TMP/aged" && mv "$TMP/aged" "$cache"; }
  LIST='[.entries[] | "\(.group | .[:2]):\(.issue.number // .prs[0].number // .title):\(.state)"] | sort | join(" ")'

  ok / status
  case "$OUT" in "All projects"*"Nothing is open"*"GitHub as of just now"*) ;; *) die "nothing open is not said" ;; esac
  is "$(ls -l "$cache" | cut -c 1-10)" "-rw-------" "the rights of the cache"
  # No repository is known at all: in one, outside of one, and without config.sh
  mkdir -p "$TMP/empty/.config/dotfiles"
  for n in "$SOLO" /; do
    OUT="$(cd "$n" && HOME="$TMP/empty" DEV_LIMIT=5 perl -e 'alarm 30; exec @ARGV' "$REPO/tools/dev" status --all --json 2> /dev/null)" || die "no known repository, in $n"
    is "$(json '[.complete, (.entries | length), ([.sources[] | select(.ok | not)] | length)] | map(tostring) | join(" ")')" "true 0 0" "no known repository, in $n"
  done
  pass "nothing is open, and no cache before"

  issue jane/tool 1
  issue jane/tool 2
  ok "$TOOL" task 1 --background --agent claude-work
  ok "$TOOL" task 2 --background
  task 1 interview "" "waits for you: the interview"
  task 2 work "" ""
  ok "$TOOL" worktree new issue-3
  task 3 accepted https://github.com/jane/tool/pull/30 ""
  ok "$ACME" worktree new review-40
  found mine "jane/tool 30 false jane" "jane/solo 31 false jane" "acme/core 32 true jane"
  found asked "acme/core 40 false bob"
  jq -n '[{data: {viewer: {login: "jane"}, found: {pageInfo: {hasNextPage: false}, nodes: [{url: "https://github.com/acme/core/issues/5", number: 5}]}}}]' > "$GH_DATA/status-assigned.json"
  rm "$GH_DATA/status-queries"
  ok / status --json
  is "$(json "$LIST")" "in:1:working in:2:working wa:31:ready wa:3:ready wa:40:waiting" "everything"
  is "$(json '[.complete, .version, .drafts[0].count, .assigned.count, (.sources | length)] | map(tostring) | join(" ")')" "true 1 1 1 4" "the rest of the answer"
  is "$(json '.entries[] | select(.issue.number == 1) | [.project, .repository.slug, .session.account] | join(" ")')" "lab jane/tool work" "the levels of a task"
  # Asked side by side, and no text of a comment
  is "$(grep -c '^api graphql' "$GH_DATA/status-queries")" 6 "the requests to GitHub"
  if grep -iE '\bbody|bodyText|diffHunk' "$GH_DATA/status-queries"; then die "GitHub is asked for a text"; fi
  [ ! -e "$HOME/title-ran" ] || die "a title ran as code"
  pass "tasks of two accounts, a review, PRs and assigned issues"

  # The folder is the filter
  n="$(asked)"
  ok "$TOOL" status --json
  is "$(json "$LIST")" "in:1:working in:2:working wa:3:ready" "a repository"
  ok "$wt/issue-1" status --json
  is "$(json '[.scope.kind, .scope.path] | join(" ")')" "repository $TOOL" "a worktree"
  ok / status --json -C "$HOME/work"
  is "$(json "[.scope.project, ($LIST), .assigned.count] | map(tostring) | join(\" \")")" "acme wa:40:waiting 1" "a project"
  ok "$TOOL" status --json --all
  is "$(json .scope.kind)" all "--all in a repository"
  is "$(asked)" "$n" "questions to GitHub with a fresh cache"
  case "$ERR" in *"Asking GitHub"*) die "it says that it asks GitHub" ;; esac
  fails 2 "takes no arguments" / status x
  pass "the folder is the filter, and a fresh cache is enough"

  # Sessions: one that is stopped, paused, in a terminal; nothing is started or stopped
  ok "$TOOL" pause 2
  ok "$TOOL" status --json
  is "$(json '.entries[] | select(.issue.number == 2) | .state')" paused "a paused session"
  : > "$HOME/claude.log"
  for n in "$WORK"/*/; do kill "$(cat "$n/pid")"; done
  ok "$TOOL" status --json
  is "$(json '.entries[] | select(.issue.number == 1) | .group')" waits_for_you "a task whose session has crashed"
  # Its lists are asked side by side, so their lines may be mixed
  grep -q 'agents|' "$HOME/claude.log" || die "claude was not asked"
  if tr '|' '\n' < "$HOME/claude.log" | grep -xE -- 'stop|rm|attach|logs|--bg|--resume'; then die "claude was told more than to list its sessions"; fi
  # Claude may list a process that has ended, and its session as one that works
  ok "$TOOL" worktree new issue-4
  mkdir -p "$DEFAULT/ghost"
  printf '%s' "$wt/issue-4" > "$DEFAULT/ghost/cwd"
  printf working > "$DEFAULT/ghost/state"
  (:) & n=$!
  wait "$n"
  printf '%s' "$n" > "$DEFAULT/ghost/pid"
  printf 0 > "$DEFAULT/ghost/since"
  touch "$DEFAULT/stale"
  ok "$TOOL" status --json
  is "$(json '[.entries[] | select(.kind == "session")] | length')" 0 "a session whose process has ended"
  printf '%s' "$$" > "$DEFAULT/ghost/pid"
  ok "$TOOL" status --json
  is "$(json '[.entries[] | select(.kind == "session") | .state] | join(" ")')" working "a session whose process runs"
  rm -r "$DEFAULT/ghost" "$DEFAULT/stale"
  ok "$TOOL" worktree rm issue-4
  pass "a session that no longer runs is not shown as working"

  # Accounts: names of folders that begin alike, one that is linked to another, and one that
  # only the record of a session knows
  printf '%s\n' 'CLAUDE_ACCOUNT_3_NAME=spar' 'CLAUDE_ACCOUNT_4_NAME=twin' 'CLAUDE_ACCOUNT_5_NAME=' >> "$CONFIG"
  mkdir -p "$HOME/.claude-spar" "$HOME/.claude-old" "$HOME/claude/.claude-old"
  ln -s "$HOME/.claude-work" "$HOME/.claude-twin"
  cp "$TOOL/.git/dev/agent-issue-2" "$TMP/record"
  awk -v dir="$HOME/.claude-old" 'NR == 4 { $0 = dir } 1' "$TMP/record" > "$TOOL/.git/dev/agent-issue-2"
  ACCOUNTS='[.sources[] | select(.name | startswith("Claude")) | "\(.name | .[8:-1])\(if .ok then "" else "!" end)"] | sort | join(" ")'
  ok "$TOOL" status --json
  is "$(json "$ACCOUNTS")" "default spar spare work ~/.claude-old" "the accounts"
  # One that fails is asked once, not again for each of its sessions
  touch "$HOME/claude/.claude-old/broken" "$WORK/broken"
  : > "$HOME/claude.log"
  ok "$TOOL" status --json
  is "$(json "$ACCOUNTS")" "default spar spare work! ~/.claude-old!" "accounts that fail"
  is "$(tr '|' '\n' < "$HOME/claude.log" | grep -c '^agents$')" 5 "questions to five accounts"
  rm "$WORK/broken"
  awk -v dir="$HOME/.claude-twin" 'NR == 4 { $0 = dir } 1' "$TMP/record" > "$TOOL/.git/dev/agent-issue-2"
  : > "$HOME/claude.log"
  ok "$TOOL" status --json
  is "$(json "$ACCOUNTS")" "default spar spare work" "a session under the other name of an account"
  is "$(tr '|' '\n' < "$HOME/claude.log" | grep -c '^agents$')" 4 "questions to four accounts"
  rm "$HOME/claude/.claude-old/broken"
  rmdir "$HOME/.claude-old"
  awk -v dir="$HOME/.claude-old" 'NR == 4 { $0 = dir } 1' "$TMP/record" > "$TOOL/.git/dev/agent-issue-2"
  ok "$TOOL" status --json
  is "$(json "$ACCOUNTS") $(ls -d "$HOME/.claude-old" 2> /dev/null)" "default spar spare work ~/.claude-old! " "an account whose folder is gone"
  cp "$TMP/record" "$TOOL/.git/dev/agent-issue-2"
  rm "$HOME/.claude-twin" && rm -r "$HOME/.claude-spar"
  sed -i.bak '/ACCOUNT_[345]/d' "$CONFIG"
  pass "every account is asked once, and named when it fails"

  # Each source that fails is named, and the rest stays
  touch "$WORK/broken"
  ok "$TOOL" status --json
  is "$(json '[.complete, (.sources[] | select(.ok | not) | .name), (.entries | length)] | map(tostring) | join(" ")')" "false Claude (work) 3" "an account that fails"
  mv "$WORK/broken" "$WORK/silent"
  SECONDS=0
  ok "$TOOL" status
  case "$OUT" in *"Not complete: Claude (work)"*) ;; *) die "an account that is silent is not named" ;; esac
  [ "$SECONDS" -le 8 ] || die "it waited $SECONDS seconds for an account"
  rm "$WORK/silent"
  echo '{"version": 1,' > "$tasks/broken.json"
  ok / status --json
  is "$(json '.sources[] | select(.ok | not) | .name')" "the task broken.json" "a damaged file of a task"
  : > "$tasks/broken.json"
  ok / status --json
  is "$(json .complete)" false "an empty file of a task"
  # One field that is not as it should be: that file is named, the others are shown
  for n in '.issue = "5"' '.title = {}' '.pr = 7' '.waiting = [1]' '.branch = 3' '.open = "yes"' '.updated = "yesterday"' '.updated = "2026-13-41T10:00:00Z"' '.started = 5' '.phase = null' '.worktree = 1'; do
    jq "$n" "$tasks/issue-2.json" > "$tasks/broken.json"
    ok / status --json
    is "$(json '[(.sources[] | select(.ok | not) | .name), ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "the task broken.json 3" "a task with $n"
  done
  rm "$tasks/broken.json"
  printf '%s\n' 'PROJECT_3_NAME=lab-b' 'PROJECT_3_DIR="$HOME/lab"' >> "$CONFIG"
  ok / status --json
  is "$(json '[(.sources[] | select(.ok | not) | .name), (.entries[] | select(.issue.number == 3) | .project)] | map(tostring) | join(" ")')" "the repository $TOOL null" "a repository of two projects"
  ok "$HOME/lab" status --json
  is "$(json '[.scope.kind, ([.sources[] | select(.ok | not) | .name] | sort | join(",")), ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "all the folder $HOME/lab,the repository $TOOL 3" "in a folder of two projects"
  sed -i.bak '/PROJECT_3/d' "$CONFIG"
  # The time does not grow with the files of old tasks
  mkdir "$TMP/count"
  printf '#!/bin/sh\necho >> "%s/jq"\nexec "%s" "$@"\n' "$TMP" "$(command -v jq)" > "$TMP/count/jq"
  chmod +x "$TMP/count/jq"
  PATH="$TMP/count:$PATH" ok / status --cached --json
  n="$(wc -l < "$TMP/jq")"
  for i in $(seq 100); do sed "s/issue-3\b/old-$i/" "$tasks/issue-3.json" > "$tasks/old-$i.json"; done
  : > "$TMP/jq"
  PATH="$TMP/count:$PATH" ok / status --cached --json
  is "$(wc -l < "$TMP/jq")" "$n" "the calls of jq with 100 files more"
  is "$(json '[.entries[] | select(.kind == "task")] | length')" 3 "the tasks with 100 files more"
  rm "$tasks"/old-*.json
  # What goes wrong beside dev is said too, though it is kept back until the list is there
  printf '#!/bin/sh\ncase "$*" in *slugs*) echo "jq: an odd thing" >&2 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$TMP/count/jq"
  PATH="$TMP/count:$PATH" ok "$TOOL" status --cached
  case "$ERR" in *"jq: an odd thing"*) ;; *) die "what a part of dev says on stderr is lost" ;; esac
  pass "an account, a task file or a repository that fails is named"

  # A file whose path has letters of more than a byte
  mv "$tasks/issue-2.json" "$tasks/größe-漢.json"
  ok / status --json
  is "$(json '[.complete, ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "true 3" "a task file with other letters in its name"
  mv "$tasks/größe-漢.json" "$tasks/issue-2.json"
  (export XDG_STATE_HOME="$HOME/Zustände 漢" && mkdir -p "$XDG_STATE_HOME/agent-forge" && cp -R "$tasks" "$XDG_STATE_HOME/agent-forge/" && ok / status --json &&
    is "$(json '[.complete, ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "true 3" "a state folder with other letters") || exit 1
  pass "task files with any letters in their path"

  # No network: the old answer stays, with its age
  aged
  touch "$GH_DATA/fail"
  ok / status
  case "$OUT" in *"PR 31"*"GitHub as of "*" d ago"*"Not complete: GitHub: error connecting"*) ;; *) die "without network the old answer is not shown" ;; esac
  is "$(ls -A "$TMPDIR")" "" "what a refresh that failed leaves behind"
  # The next call does not ask again at once, and still says all of it
  n="$(wc -l < "$GH_DATA/calls")"
  ok / status
  case "$OUT" in *"PR 31"*"GitHub as of "*" d ago"*"Not complete: GitHub: error connecting"*"it is asked again after 60 seconds"*) ;; *) die "a call after one that failed does not say so" ;; esac
  case "$ERR" in *"Asking GitHub"*) die "it says that it asks GitHub again at once" ;; esac
  is "$(wc -l < "$GH_DATA/calls")" "$n" "questions at once after one that failed"
  ok / status --cached --json
  is "$(json '.sources[] | select(.name == "GitHub") | .at')" "$old" "the age of the old answer"
  rm "$cache"
  ok / status --json
  is "$(json '[.complete, .assigned, (.entries[] | select(.issue.number == 1) | .kind)] | map(tostring) | join(" ")')" "false null task" "no network and no cache"
  n="$(wc -l < "$GH_DATA/calls")"
  ok / status
  case "$OUT" in *"GitHub was never read"*"Not complete: GitHub: error connecting"*) ;; *) die "a second call without network and cache" ;; esac
  is "$(wc -l < "$GH_DATA/calls") $(ls -l "$cache" | cut -c 1-10)" "$n -rw-------" "questions again without a cache"
  rm "$GH_DATA/fail"
  echo '{"version": 1, "at"' > "$cache"
  ok / status --cached --json
  is "$(json .complete)" false "a damaged cache"
  ok / status --json
  is "$(json .complete)" true "a damaged cache is replaced"
  # It has its form, but something in it is not what dev has written
  for n in '.parts.mine = 5' '.parts.mine[0].author = 5'; do
    jq "$n" "$cache" > "$TMP/aged" && mv "$TMP/aged" "$cache"
    ok / status --cached --json
    is "$(json '[.complete, ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "false 2" "a cache with $n"
    ok / status --json
    is "$(json '[.complete, ([.entries[] | select(.kind == "task")] | length)] | map(tostring) | join(" ")')" "true 3" "a cache with $n is replaced"
  done
  # One search fails: its old answer stays, and so does the age
  aged
  touch "$GH_DATA/status-fail-mine"
  found asked "acme/core 41 false bob"
  ok / status --json
  is "$(json '[.complete, (.sources[] | select(.name == "GitHub") | .at), ([.entries[].prs[].number] | sort | map(tostring) | join(","))] | map(tostring) | join(" ")')" "false $old 30,31,41" "a search that fails"
  n="$(asked)"
  ok / status --json
  is "$(json '[.complete, (.sources[] | select(.name == "GitHub") | .at, .error)] | map(tostring) | join(" ")')" \
    "false $old not everything was answered (mine): gh: something went wrong; it is asked again after 60 seconds" "a second call after a search that fails"
  is "$(asked)" "$n" "questions at once after a search that fails"
  # After the minute it does, however young the rest of the answer is
  minute_later
  ok / status --json
  [ "$(asked)" -gt "$n" ] || die "a search that fails is not asked again after the minute"
  # The same without a cache before: what came is shown, and the rest is asked for after the minute
  rm "$cache"
  ok / status --json
  is "$(json '[.complete, ([.entries[].prs[].number] | sort | map(tostring) | join(",")), ([.sources[] | select(.name == "GitHub") | .error][0])] | map(tostring) | join(" ")')" \
    "false 41 not everything was answered (mine): gh: something went wrong; it is asked again after 60 seconds" "a search that fails without a cache"
  n="$(asked)"
  ok / status
  is "$(asked)" "$n" "questions at once after a search that fails without a cache"
  rm "$GH_DATA/status-fail-mine"
  minute_later
  ok / status --json
  is "$(json '[.complete, ([.entries[].prs[].number] | sort | map(tostring) | join(","))] | map(tostring) | join(" ")')" "true 30,31,41" "a minute after a search that fails without a cache"
  # A page that is missing is no whole answer either
  cp "$GH_DATA/status-mine.json" "$TMP/mine"
  jq '.[0].data.found.pageInfo.hasNextPage = true | .[0].data.found.nodes = []' "$TMP/mine" > "$GH_DATA/status-mine.json"
  aged
  ok / status --json
  is "$(json '[.complete, ([.entries[].prs[].number] | sort | map(tostring) | join(","))] | map(tostring) | join(" ")')" "false 30,31,41" "a search without its last page"
  # gh stops at a page with an error: the hit that it leaves out is named, the next page is read
  jq '.[0].data.found |= (.pageInfo = {hasNextPage: true, endCursor: "c2"} | .nodes[1] = null) | .[0].errors = [{message: "a hit is left out", path: ["found", "nodes", 1]}]' "$TMP/mine" > "$GH_DATA/status-mine.json"
  found mine-c2 "jane/solo 35 false jane"
  aged
  ok / status --json
  is "$(json '[.complete, ([.entries[].prs[].number] | sort | map(tostring) | join(",")), (.sources[] | select(.name == "GitHub") | .error)] | map(tostring) | join(" ")')" \
    "false 30,35,41 some of it was left out (mine): a hit is left out" "a page with a hit that is left out"
  rm "$GH_DATA/status-mine-c2.json"
  aged
  cp "$TMP/mine" "$GH_DATA/status-mine.json"
  # An address that is gone says nothing of the others, and is not asked for at each call
  echo '[{"data": {"viewer": {"login": "jane"}, "u0": null}, "errors": [{"type": "NOT_FOUND", "path": ["u0"]}]}]' > "$GH_DATA/status-named.json"
  ok / status --json
  is "$(json .complete)" true "an address that is gone"
  n="$(asked)"
  ok / status --json
  is "$(asked)" "$n" "questions after an address that is gone"
  # The comments of a thread are asked for in a second round, by its id
  jq '.[0].data.found.nodes[1].reviewThreads = {totalCount: 1, nodes: [{id: "T_1", isResolved: false}]}' "$TMP/mine" > "$GH_DATA/status-mine.json"
  echo '[{"data": {"viewer": {"login": "jane"}, "n0": [{"comments": {"totalCount": 1, "nodes": [{"createdAt": "2026-01-02T10:00:00Z", "author": {"login": "bob"}}]}}]}}]' > "$GH_DATA/status-comments.json"
  REASON='[.complete, (.entries[] | select(any(.prs[]; .number == 31)) | .reasons[0].code)] | map(tostring) | join(" ")'
  aged
  ok / status --json
  is "$(json "$REASON")" "true comment" "a comment in a thread"
  grep -qF 'n0: nodes(ids: ["T_1"])' "$GH_DATA/status-queries" || die "the thread was not asked for by its id"
  aged
  touch "$GH_DATA/status-fail-comments"
  ok / status --json
  is "$(json "$REASON")" "false comment" "a comment in a thread when the second round fails"
  rm "$GH_DATA/status-fail-comments" "$GH_DATA/status-comments.json"
  aged
  cp "$TMP/mine" "$GH_DATA/status-mine.json"
  # The PR of a branch, whose repository is written with capitals, when GitHub fails twice
  sed 's/"issue": 1/"issue": 0/' "$tasks/issue-1.json" > "$TMP/task" && mv "$tasks/issue-1.json" "$TMP/issue-1" && mv "$TMP/task" "$tasks/issue-1.json"
  jq -n '[{data: {viewer: {login: "jane"}, b0: {pullRequests: {totalCount: 1, nodes: [{__typename: "PullRequest", number: 78, title: "by its branch", url: "https://github.com/Jane/Tool/pull/78", state: "OPEN", author: {login: "jane"}}]}}}}]' > "$GH_DATA/status-named.json"
  # Of issue-1 and issue-2, both without a PR, the first
  ok / status --json
  is "$(json '.entries[] | select(any(.prs[]; .number == 78)) | .kind')" task "the PR of a branch"
  for n in 1 2; do
    aged
    touch "$GH_DATA/status-fail-named"
    ok / status --json
    is "$(json '[.complete, (.entries[] | select(any(.prs[]; .number == 78)) | .kind)] | map(tostring) | join(" ")')" "false task" "the PR of a branch after failure $n"
  done
  rm "$GH_DATA/status-fail-named" "$GH_DATA/status-named.json"
  mv "$TMP/issue-1" "$tasks/issue-1.json"
  aged
  pass "without GitHub, or with a part of it, the old answer stays and is named"

  # A new task is asked for though the cache is fresh; what was merged is asked once
  ok / status --json
  task 3 accepted https://github.com/jane/tool/pull/77 ""
  # Without an answer it stays unknown, which is not that there is none: it is asked for after the minute
  touch "$GH_DATA/status-fail-named"
  ok / status --json
  is "$(json '[.complete, (.sources[] | select(.name == "GitHub") | .error)] | map(tostring) | join(" ")')" \
    "false not everything was answered (named): gh: something went wrong; it is asked again after 60 seconds accepted tasks are left out, as the state of their PRs is not known: 1" "a new PR of a task without an answer"
  rm "$GH_DATA/status-fail-named"
  n="$(asked)"
  ok / status --json
  is "$(asked)" "$n" "questions at once after a new PR of a task without an answer"
  minute_later
  found mine "jane/solo 31 false jane"
  # The fifth address: before it come the PR under review and three issues
  jq -n '[{data: {viewer: {login: "jane"}, u4: {it: {__typename: "PullRequest", url: "https://github.com/jane/tool/pull/77", state: "MERGED"}}}}]' > "$GH_DATA/status-named.json"
  ok / status --json
  [ "$(asked)" -gt "$n" ] || die "a new PR of a task was not asked for"
  is "$(json '[.complete, ([.entries[] | select(.kind == "task") | .issue.number] | sort | map(tostring) | join(","))] | map(tostring) | join(" ")')" "true 1,2" "a task whose PR is merged"
  aged
  : > "$GH_DATA/status-queries"
  ok / status
  if grep -q 'number: 77)' "$GH_DATA/status-queries"; then die "a merged PR was asked for again"; fi
  grep -q 'owner: "jane", name: "tool") { it: issueOrPullRequest(number: 1)' "$GH_DATA/status-queries" || die "the issue of a task was not asked for"

  # Two at once ask once, and nobody reads half a file
  aged
  touch "$GH_DATA/status-slow"
  : > "$GH_DATA/status-queries"
  (cd / && dev status --json > "$TMP/first" 2> /dev/null) &
  n=$!
  ok / status --json
  wait "$n"
  is "$(jq .complete "$TMP/first") $(json .complete)" "true true" "two calls at once"
  is "$(asked)" 6 "questions of two calls at once"
  is "$(ls "$(dirname "$cache")")" github.json "what is left next to the cache"
  rm "$GH_DATA/status-slow"
  pass "a new task, a merged PR, and two calls at once"

  # GitHub is silent: the second call neither waits for long nor asks once more
  aged
  touch "$GH_DATA/status-silent"
  : > "$GH_DATA/status-queries"
  (cd / && DEV_LIMIT=4 dev status --json > "$TMP/first" 2> /dev/null) &
  n=$!
  until [ "$(asked)" = 6 ]; do sleep 0.1; done
  ok / status --json
  wait "$n"
  GITHUB='.sources[] | select(.name == "GitHub") | .error'
  is "$(jq -r "$GITHUB" "$TMP/first")" "no answer within 4 seconds; it is asked again after 60 seconds" "the reason of a call that got no answer"
  is "$(json "$GITHUB") $(json '.entries | length > 0')" "no answer within 4 seconds; it is asked again after 60 seconds true" "a second call after the first got no answer"
  is "$(asked)" 6 "questions of two calls to a silent GitHub"

  aged
  # A question that a signal has ended, as a Ctrl-C does before dev ends itself, is not noted
  rm "$GH_DATA/status-silent"
  touch "$GH_DATA/status-ended"
  n="$(cksum "$cache")"
  ok / status --json
  is "$(json "$GITHUB") $(cksum "$cache")" "the question was ended by a signal $n" "a question that was ended"
  rm "$GH_DATA/status-ended"
  touch "$GH_DATA/status-silent"
  # Ended in the middle, also while another one waits: at once, and nothing is left.
  # A stand-in before gh, jq, mv, rm and ln: the one of the stage in $HELD/stage says so in $HELD/at and
  # waits until $HELD/go is there. From then on rm is slow with what lies next to the cache, so that a
  # second signal finds it at work. In perl, as sh is not the same one on every system
  export HELD="$TMP/held"
  mkdir -p "$HELD/bin"
  cat > "$HELD/bin/gh" << 'HOLD'
#!/usr/bin/env perl
my ($name) = $0 =~ m{([^/]*)$};
my ($args, $held) = ("@ARGV", $ENV{HELD});
my $beside = $name eq "rm" && $args =~ m{/(new-|lock-github)};
sub note { open(my $file, ">", "$held/$_[0]") or die }
open(my $in, "<", "$held/stage") or die;
chomp(my $wanted = <$in>);
my $stage = $name eq "gh" ? "ask" : $name eq "ln" && $args =~ m{/lock-github$} ? "lock"
  : $name eq "jq" && $args =~ m{/status-merge[.]jq$} ? "merge" : $name eq "mv" && $args =~ m{/github[.]json$} ? "replace"
  : $beside && -e "$held/replaced" ? "clean" : $name eq "rm" && $args =~ m{^-rf \Q$ENV{TMPDIR}\E/} ? "end" : "none";
$ENV{PATH} =~ s{^\Q$held\E/bin:}{};
select(undef, undef, undef, 0.1) if $beside && -e "$held/at";
note("replaced") if $stage eq "replace";
# The lock is there before this one waits
my $code = $stage eq "lock" ? system { "ln" } "ln", @ARGV : 0;
if ($stage eq $wanted && !-e "$held/go") {
  note("at");
  for (1 .. 300) { last if -e "$held/go"; select(undef, undef, undef, 0.1) }
}
exit($code ? 1 : 0) if $stage eq "lock";
exec { $name } $name, @ARGV;
HOLD
  chmod +x "$HELD/bin/gh"
  for n in jq mv rm ln; do ln -s gh "$HELD/bin/$n"; done
  # sleeping <seconds> — how many stand-ins of this part sleep so long. The other parts run beside
  # it and have silent ones too, so no other part may have one that sleeps as long
  sleeping() { ps -A -o args= | grep -cxF "sleep $1" || :; }
  # at <stage> — whether it is there: the six questions sleep, an account is silent, or one of $HELD
  at() {
    case "$1" in
      silent) [ "$(sleeping 96)" = 6 ] ;;
      account) [ "$(sleeping 98.5)" = 1 ] ;;
      *) [ -e "$HELD/at" ] ;;
    esac
  }
  # started <stage> — dev status with an old cache in a group of its own, as at a terminal, in PID,
  # when it has come to that stage. In the home HOME_OF
  HOME_OF="$HOME"
  started() {
    local i
    aged
    rm -f "$HELD/at" "$HELD/go" "$HELD/replaced"
    echo "$1" > "$HELD/stage"
    (cd / && PATH="$HELD/bin:$PATH" HOME="$HOME_OF" exec perl -e 'setpgrp; $SIG{INT} = "DEFAULT"; exec @ARGV' "$REPO/tools/dev" status > "$TMP/first" 2>&1) &
    PID=$!
    for i in $(seq 300); do ! at "$1" || return 0; sleep 0.1; done
    OUT="$(cat "$TMP/first")"
    die "dev status does not come to: $1"
  }
  # ended <signal> <exit code> <stage> [-] — with - as the terminal does it: the signal reaches all
  # that is in its group. SECOND is called before it
  SECOND=:
  ended() {
    local i n left what="$1 ${4:+to the group }at: $3"
    started "$3"
    "$SECOND"
    SECONDS=0 CODE=0
    n="$(cksum "$cache")"
    kill "-$1" -- "${4:-}$PID"
    # Only where the end of it waits for this one: before, it has to be ended and not to go on
    case "$3" in clean | end) sleep 0.1; touch "$HELD/go" ;; esac
    wait "$PID" || CODE=$?
    touch "$HELD/go"
    OUT="$(cat "$TMP/first")"
    is "$CODE" "$2" "the exit code after $what"
    [ "$SECONDS" -le 5 ] || die "it took $SECONDS seconds to end after $what"
    case "$3:$OUT" in *: | *":dev: Asking GitHub" | end:*) ;; *) die "what it says after $what" ;; esac
    is "$(ls -A "$TMPDIR")$(ls -A "$(dirname "$cache")")" github.json "what is left after $what"
    # A signal to the whole group may end dev before the last of the others, but none stays
    for i in $(seq 30); do
      left="$(sleeping 96) $(sleeping 98.5) $(ps -A -o pgid= | grep -cx " *$PID" || :)"
      [ "$left" != "0 0 0" ] || break
      sleep 0.1
    done
    is "$left" "0 0 0" "what still sleeps and what is left of its group after $what"
    is "$(cksum "$cache")" "$n" "the cache after $what"
  }
  second() {
    SECONDS=0
    ok / status --json
    is "$(json "$GITHUB")" "another dev status still asks it; this is its last answer" "a second call while the first waits"
    [ "$SECONDS" -le 20 ] || die "the second call took $SECONDS seconds"
  }
  SECOND=second ended INT 130 silent
  ended TERM 143 silent
  ended INT 130 silent -
  ended HUP 129 silent -
  # The same when a question runs before the perl of dev_limit, which ends it, goes on after its
  # fork, as on a machine with much to do: a signal that comes then counts too
  mkdir "$TMP/late"
  echo 'package Late; *CORE::GLOBAL::fork = sub { my $pid = CORE::fork(); select(undef, undef, undef, 0.7) if $pid; $pid }; 1;' > "$TMP/late/Late.pm"
  PERL5OPT="-I$TMP/late -MLate" ended INT 130 silent
  PERL5OPT="-I$TMP/late -MLate" ended HUP 129 silent -
  rm "$GH_DATA/status-silent"
  echo .5 > "$WORK/silent"
  DEV_LIMIT=20 ended INT 130 account
  DEV_LIMIT=20 ended HUP 129 account -
  rm "$WORK/silent"
  pass "a silent GitHub, a second call, and Ctrl-C"

  # At each step of a refresh, and while dev removes its own files at the end: a signal to the whole
  # group comes twice, as dev passes it on, and the second one must not cut the clean-up short.
  # In a home without a repository, as that is soon at each step
  HOME_OF="$TMP/empty" cache="$TMP/empty/.local/state/dotfiles/dev/github.json"
  for n in lock ask merge replace clean end; do
    for i in "INT 130" "TERM 143" "HUP 129"; do
      ended ${i% *} ${i#* } "$n"
      ended ${i% *} ${i#* } "$n" -
    done
  done
  HOME_OF="$HOME" cache="$HOME/.local/state/dotfiles/dev/github.json"
  pass "a signal at each step of a refresh leaves nothing behind"

  # Killed without a chance to clean up: the next one does it
  started replace
  kill -KILL -- "-$PID"
  wait "$PID" 2> /dev/null || :
  is "$(ls -A "$(dirname "$cache")" | sed 's/new-.*/new/' | xargs)" "github.json lock-github new" "what is left of one that was killed"
  rm -rf "${TMPDIR:?}"/*
  ok / status --json
  is "$(json .complete) $(ls -A "$(dirname "$cache")")" "true github.json" "the refresh after one that was killed"
  # The lock of a dead one that another is just taking over is waited for no longer than any other
  in_lib 'STATUS_PATIENCE=1 n=0; ln -s 1.dead "$STATUS_LOCK"; ln -s 2.other "$STATUS_LOCK.over.1.dead"
    sleep() { [ $((n += 1)) -le 20 ] || exit 1; command sleep "$1"; }
    status_lock || echo "given up after $n"; rm "$STATUS_LOCK" "$STATUS_LOCK.over.1.dead"'
  is "$OUT" "given up after 5" "a lock that is being taken over"

  # Ctrl-Z suspends dev, but not the refresh, which would keep its lock from all others
  for i in ask merge; do
    started "$i"
    kill -TSTP -- "-$PID"
    for n in $(seq 100); do case "$(ps -o state= -p "$PID")" in T*) break ;; esac; sleep 0.1; done
    touch "$HELD/go"
    for n in $(seq 300); do [ -L "$(dirname "$cache")/lock-github" ] || break; sleep 0.1; done # a link to no file
    case "$(ps -o state= -p "$PID")" in T*) ;; *) die "dev is not suspended at: $i" ;; esac
    is "$(ls -A "$(dirname "$cache")")" github.json "what is next to the cache while dev is suspended at: $i"
    ok / status --json
    is "$(json .complete) $ERR" "true " "a call while another one is suspended at: $i"
    kill -CONT -- "-$PID"
    CODE=0
    wait "$PID" || CODE=$?
    OUT="$(cat "$TMP/first")"
    is "$CODE $(ls -A "$TMPDIR")" "0 " "one that was suspended at: $i, and goes on"
    case "$OUT" in *"GitHub as of just now"*) ;; *) die "the list of one that was suspended at: $i" ;; esac
  done
  pass "one that is killed, and one that is suspended"

  # Nowhere to write: still one answer, with what there is
  aged
  chmod 555 "$(dirname "$cache")"
  ok / status --json
  is "$(jq -s length <<< "$OUT") $(json .complete) $(json "$GITHUB")" "1 false cannot write to $(dirname "$cache")" "a cache that cannot be written"
  chmod 755 "$(dirname "$cache")"
  pass "a cache that cannot be written"

  # The machine without them
  rm -f "$HOME/bin/claude"
  ok / status --json
  is "$(json '[.complete, (.sources[] | select(.ok | not) | .name)] | map(tostring) | join(" ")')" "false Claude" "no claude"
  # At a terminal: colours, and the question of an agent
  task 2 work "" "waits for your answer: which one?"
  typed_status() { script -qec "$1" /dev/null < /dev/null; }
  if script --version 2> /dev/null | grep -q util-linux; then
    OUT="$(TERM=xterm typed_status "dev status -C / --cached")"
    case "$OUT" in *$'\033[33m'*"asks: which one?"*) ;; *) die "no colours or no question at a terminal" ;; esac
    OUT="$(NO_COLOR=1 TERM=xterm typed_status "dev status -C / --cached")"
    case "$OUT" in *$'\033['[0-9]*) die "colours with NO_COLOR" ;; *"which one?"*) ;; *) die "no question at a terminal with NO_COLOR" ;; esac
  fi
  echo '{"questions": [{"answered": null}, {"answered": "2026-01-01"}, {"answered": null}]}' > "$wt/issue-2/.task/task.json"
  ok / status --cached --json
  is "$(json '.entries[] | select(.issue.number == 2) | .task.questions')" 2 "the number of questions"
  ok / status --cached
  case "$OUT" in *$'\033'* | *"which one?"*) die "colours or the question in a pipe" ;; esac
  pass "a machine without claude, and the terminal"
}

part_background() {
  local wt="$TOOL.worktrees" url=https://github.com/jane/tool/issues real_path="$PATH" tool n
  claude_background
  for n in 1 2 3 4 5; do issue jane/tool "$n"; done
  # A machine without tmux
  mkdir "$TMP/no-tmux"
  for tool in git jq perl bash sh sed awk grep cat rm mv mkdir mktemp ln readlink dirname basename ps tr cksum env sleep id touch \
    sort head tail xargs find printf cut wc date seq ls uname chmod cp kill rmdir; do
    ! command -v "$tool" > /dev/null || ln -s "$(type -P "$tool")" "$TMP/no-tmux/$tool"
  done
  PATH="$TMP/gh:$HOME/bin:$TMP/no-tmux"
  CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=mine CLAUDE_CONFIG_DIR=/nowhere TMUX=x TMUX_PANE=%1 \
    ok "$TOOL" task 1 --background --lang ru --agent claude-work --json
  PATH="$real_path"
  one_job "$WORK"
  is "$(json '[.branch, .path, .session, .created, .agent, .start, .background.id, .background.state, .background.config_dir] | map(tostring) | join(" ")')" \
    "issue-1 $wt/issue-1 null true started null $JOB working $HOME/.claude-work" "a start in the background"
  is "$(head -n 3 "$WORK/$JOB/args" | xargs)" "--bg --name $(json .background.name)" "the options of the session"
  case "$(cat "$WORK/$JOB/args")" in *"issue $url/1 and"*'code is "ru"'*) ;; *) die "the agent got: $(cat "$WORK/$JOB/args")" ;; esac
  is "$(cat "$WORK/$JOB/cwd")" "$wt/issue-1" "the folder of the session"
  is "$(cat "$WORK/$JOB/noted")" "$(json .background.name)" "the name in the record at the start"
  # Its service would hand these to every later session
  if grep -E '^(TMUX|TMUX_PANE|CLAUDECODE|CLAUDE_CODE_SESSION_ID|GIT_TERMINAL_PROMPT|GH_PROMPT_DISABLED|GIT_SSH_COMMAND|DEV_SHIM[A-Z_]*)=' "$WORK/$JOB/env"; then
    die "the session has variables of the caller"
  fi
  grep -q '^PATH=' "$WORK/$JOB/env" || die "the variables of the session were not noted"
  if grep '^PATH=.*lib/dev/shim' "$WORK/$JOB/env"; then die "the stand-in of dev stays on the PATH"; fi
  is "$(cd "$wt/issue-1" && echo .[!.]* *)" ".git .gitignore README" "files in the worktree"
  pass "it starts without tmux, with the prompt and account of a task, and nothing of the caller"

  # The setting for all, that of a project, and the flag, each over the one before
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  ok "$TOOL" task 2
  one_job "$DEFAULT"
  if session tool-issue-2; then die "a background task has a tmux session"; fi
  ok "$TOOL" worktree new by-hand
  session tool-by-hand || die "dev worktree new made no tmux session"
  echo 'PROJECT_2_AGENT_SESSION=tmux' >> "$CONFIG"
  ok "$TOOL" task 3 --json
  is "$(json '[.session, .background] | map(tostring) | join(" ")')" "tool-issue-3 null" "the setting of the project"
  ok "$TOOL" task 4 --background --json
  is "$(json '[.session, .agent] | map(tostring) | join(" ")')" "null started" "the flag over the setting"
  sed -i.bak 's/^PROJECT_2_AGENT_SESSION=.*/PROJECT_2_AGENT_SESSION=background/' "$CONFIG"
  ok "$TOOL" task 5 --tmux --json
  is "$(json '[.session, .background] | map(tostring) | join(" ")')" "tool-issue-5 null" "the other flag"
  fails 2 "Either --background or --tmux" "$TOOL" task 5 --tmux --background
  sed -i.bak 's/^PROJECT_2_AGENT_SESSION=.*/PROJECT_2_AGENT_SESSION=screen/' "$CONFIG"
  fails 1 "not screen" "$TOOL" task 5
  sed -i.bak '/AGENT_SESSION/d' "$CONFIG"
  pass "a setting for all, one of a project and a flag"

  # The agent of tmux that runs stays there; one that has ended makes room
  ok "$TOOL" task 5 --background --json
  is "$(json '[.session, .agent, .background] | map(tostring) | join(" ")')" "tool-issue-5 running null" "an agent that runs in tmux"
  end_agent tool-issue-5
  ok "$TOOL" task 5 --background --json
  is "$(json '[.session, .agent] | map(tostring) | join(" ")')" "null started" "one that has ended in tmux"
  session tool-issue-5 || die "the empty tmux session is gone"
  pass "an agent in tmux is not doubled"

  # A review reads only the user's settings, at its start and later
  pull jane/tool 60
  ok "$TOOL" review 60 --background --json
  JOB="$(json .background.id)"
  is "$(head -n 3 "$DEFAULT/$JOB/args" | xargs)" "--setting-sources user --bg" "the options of a review"
  by_hand rm "$JOB"
  ok "$TOOL" review 60 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "continued $JOB" "a review that was removed from the list"
  is "$(head -n 4 "$DEFAULT/$JOB/args" | xargs)" "--setting-sources user --resume $JOB-0000-4000-8000-000000000000" "its options then"
  pass "a review keeps --setting-sources user"

  # A Claude that does not return is given up, and the session it has started is found
  issue jane/tool 8
  touch "$DEFAULT/hangs"
  DEV_LIMIT=8 ok "$TOOL" task 8 --background --json
  rm "${DEFAULT:?}/hangs"
  is "$(json .agent)" started "a start that does not return"
  is "$(cat "$DEFAULT"/*/name | grep -c issue-8-)" 1 "sessions of a start that does not return"
  # In a function of the shell, which makes a status of its own of the signal, and before
  # Claude lists it: it may still come, so the record stays and the next call looks for it
  issue jane/tool 81
  touch "$WORK/held"
  n="$(command -v zsh || command -v bash)"
  SHELL="$n" DEV_LIMIT=6 fails 1 "did not list the session" "$TOOL" task 81 --background --agent claude-work
  [ -e "$TOOL/.git/dev/agent-issue-81" ] || die "a start in $n of which nothing is known has no record"
  rm "${WORK:?}/held"
  SHELL="$n" ok "$TOOL" task 81 --background --agent claude-work --json
  is "$(json .agent):$(cat "$WORK"/*/name | grep -c issue-81-)" started:1 "the same call after it"
  pass "a start that does not return"

  # A tmux server that starts inside a session must not take later ones for a part of that
  tmux kill-server
  CLAUDECODE=1 CLAUDE_JOB_DIR="/x/jobs/$JOB" CLAUDE_CONFIG_DIR=/x ok "$TOOL" worktree new helper
  is "$(tmux show-environment -g | grep CLAUDE)" "CLAUDE_CONFIG_DIR=/x" "what tmux has of the session that started it"
  pass "a tmux server that a session has started"
}

# What does not start in the background, and why
part_refused() {
  local wt="$TOOL.worktrees"
  claude_background
  issue jane/tool 6
  mv "$HOME/bin/claude" "$HOME/claude.away"
  fails 1 "Background sessions need claude on the PATH" "$TOOL" task 6 --background
  mv "$HOME/claude.away" "$HOME/bin/claude"
  gone "$wt/issue-6" "$TOOL" issue-6 "a background task without claude"
  # Refusals start nothing
  : > "$HOME/claude.log"
  fails 4 "this agent is another one: other" "$TOOL" task 6 --background --agent other
  [ ! -e "$HOME/other-ran" ] || die "an agent of another kind has run"
  fails 4 "The account env cannot run in the background" "$TOOL" task 6 --background --agent claude-env
  [ ! -e "$HOME/env-account-ran" ] || die "a refused account has run"
  fails 4 "The account env cannot run in the background" "$TOOL" task 6 --background --agent claude-hidden
  touch "$WORK/off"
  fails 4 "has no background sessions, or they are switched off" "$TOOL" task 6 --background --agent claude-work
  rm "${WORK:?}/off"
  gone "$wt/issue-6" "$TOOL" issue-6 "a refused background task"
  grep -q '|agents|' "$HOME/claude.log" || die "the calls of claude were not noted"
  if grep -- '|--bg|' "$HOME/claude.log"; then die "a refused agent has started"; fi
  fails 4 "The account env cannot run in the background" "$TOOL" task 6 --background --agent claude-around
  [ ! -e "$HOME/env-account-ran" ] || die "a refused account has run inside another function"
  touch "$WORK/silent"
  DEV_LIMIT=6 fails 1 "Claude does not answer" "$TOOL" task 6 --background --agent claude-work
  rm "${WORK:?}/silent"
  gone "$wt/issue-6" "$TOOL" issue-6 "a task that a silent Claude refused"
  fails 4 "under which account" "$TOOL" task 6 --background --agent claude-path
  touch "$WORK/untrusted"
  fails 4 "does not trust this folder yet" "$TOOL" task 6 --background --agent claude-work
  stays "$wt/issue-6" "$TOOL" issue-6 "without trust"
  [ ! -e "$TOOL/.git/dev/agent-issue-6" ] || die "a session that did not start has a record"
  rm "${WORK:?}/untrusted"
  mkdir "$WORK/11112222"
  printf '%s' "$wt/issue-6" > "$WORK/11112222/cwd"
  printf blocked > "$WORK/11112222/state"
  printf by-hand > "$WORK/11112222/name"
  fails 4 "which dev has not started: 11112222 by-hand" "$TOOL" task 6 --background --agent claude-work
  # Also where the worktree is still to be made: a session may be left of one before
  printf '%s' "$wt/issue-7" > "$WORK/11112222/cwd"
  issue jane/tool 7
  fails 4 "which dev has not started: 11112222 by-hand" "$TOOL" task 7 --background --agent claude-work
  gone "$wt/issue-7" "$TOOL" issue-7 "a task where a session is left"
  printf '%s' "$wt/issue-6" > "$WORK/11112222/cwd"
  # Under another account too, when it is known
  mkdir "$HOME/.claude-work"
  fails 4 "which dev has not started: 11112222 by-hand" "$TOOL" task 6 --background
  in_lib 'dev_claude() { echo "[{\"cwd\": \"/w/sub\", \"pid\": 7}, {\"cwd\": \"/w2\", \"pid\": 8}]"; }; CLAUDE_ACCOUNT_1_NAME=""; BG_NAME="" BG_JOB=""; dev_bg_others /w; echo "$BG_OTHERS"'
  is "$OUT" "in a terminal, process 7" "a session in a terminal, without a name"
  printf 'done' > "$WORK/11112222/state"
  # What cannot be found out is not "there is none", also under another account
  touch "$WORK/broken"
  fails 1 "not known whether it has a session" "$TOOL" task 6 --background
  case "$ERR" in *"Cannot reach the service"*"Ask it yourself: CLAUDE_CONFIG_DIR='$HOME/.claude-work' command claude agents"*) ;; *) die "the account and its error are not named" ;; esac
  mv "$WORK/broken" "$WORK/silent"
  DEV_LIMIT=6 fails 1 "not known whether it has a session" "$TOOL" task 6 --background
  mv "$WORK/silent" "$WORK/off" # and this one has none
  # shellcheck disable=SC2016
  in_lib 'jq() { [ "$1" != -r ] || return 3; command jq "$@"; }; dev_claude() { echo "[]"; }; BG_NAME="" BG_JOB=""; dev_bg_others /w; echo "${BG_SILENT:+not known}"'
  is "$OUT" "not known" "a list that jq cannot read"
  # jq 1.6 takes none of its keywords as the name of a variable
  if grep -rnE -e '--(arg|argjson) (__loc__|and|as|catch|def|elif|else|end|foreach|if|import|include|label|module|or|reduce|then|try) ' \
    "$REPO/lib/dev" "$REPO/tools"; then die "a name that jq 1.6 does not take"; fi
  touch "$DEFAULT/fails"
  fails 1 "Nothing starts here" "$TOOL" task 6 --background
  case "$ERR" in *"job control"* | *"terminal process group"*) die "the error has what the shell says of itself" ;; esac
  rm "${DEFAULT:?}/fails"
  DEV_LIMIT=6 fails 1 "did not answer in time" "$TOOL" task 6 --background --agent claude-stuck
  ok "$TOOL" task 6 --background
  rm "${WORK:?}/off"
  pass "another agent, an account with variables, a switched-off or silent Claude, no trust, a session of somebody else"
}

# The same call again, and dev open
part_again() {
  local wt="$TOOL.worktrees" n before
  claude_background
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  echo 'PROJECT_2_AGENT="claude-light claude-dated"' >> "$CONFIG"
  issue jane/tool 1
  for n in 1 2 3; do (cd "$TOOL" && dev task 1 --json > "$TMP/same.$n" 2> "$TMP/same.$n.err" < /dev/null) & done
  for n in $(jobs -p); do wait "$n" || die "one of three same calls failed: $(cat "$TMP"/same.*.err)"; done
  is "$(cat "$TMP"/same.? | jq -s -c 'map(.agent) | sort')" '["running","running","started"]' "three same calls"
  one_job "$WORK"
  is "$(sed -n 1,2p "$WORK/$JOB/args")" $'--settings\n{"a b": 1}' "the options of the wrapper"
  # Another account from now on, the setting off, another --agent: the session stays
  touch "$HOME/next-day"
  sed -i.bak '/AGENT_SESSION/d' "$CONFIG"
  ok "$TOOL" task 1 --agent claude-work --tmux --json
  is "$(json '[.agent, .background.id, .session] | map(tostring) | join(" ")')" "running $JOB null" "the same task under other settings"
  case "$ERR" in *"--tmux does nothing"*"--agent claude-work does nothing"*) ;; *) die "what has no effect is not named" ;; esac
  crash "$WORK/$JOB"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "continued $JOB" "it goes on under other settings"
  one_job "$WORK"
  is "$(jobs_of "$DEFAULT")" "" "sessions of the other account"
  pass "a session that is there stays the only one, under its own account"

  # A start that was cut off is found by its name; one that Claude never got starts now
  sed -i.bak '2,3s/.*//' "$TOOL/.git/dev/agent-issue-1"
  rm "$TOOL/.git/dev/agent-issue-1.bak"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "running $JOB" "a start that was cut off after Claude had it"
  is "$(job issue-1)" "$JOB" "its id in the record"
  (cd "$HOME" && CLAUDE_CONFIG_DIR="$HOME/.claude-work" claude rm "$JOB") > /dev/null
  sed -i.bak '2,3s/.*//' "$TOOL/.git/dev/agent-issue-1"
  rm "$TOOL/.git/dev/agent-issue-1.bak"
  ok "$TOOL" task 1 --background --json
  is "$(json .agent)" started "a start that was cut off before Claude had it"
  one_job "$DEFAULT"
  # dev alone is killed, and its start goes on: the next call waits for that, and for the
  # process, which is not there yet when the session is in the list
  echo 6 > "$DEFAULT/late"
  killed_start 9
  listed_when_waited
  ok "$TOOL" task 9 --json
  rm "${DEFAULT:?}/late"
  case "$ERR" in *"is still under way"*) ;; *) die "dev does not say what it waits for" ;; esac
  is "$(json .agent):$(cat "$DEFAULT"/*/name | grep -c issue-9-)" running:1 "sessions after a dev that was killed"
  is "$(told "$DEFAULT/$(job issue-9)")" "" "what a session was told that was just starting"
  ok "$TOOL" worktree rm issue-9 --force
  pass "a start that was cut off is not repeated blindly"

  # Ended, waiting without a process, removed, forgotten
  crash "$DEFAULT/$JOB"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "continued $JOB" "after a crash"
  case "$(told "$DEFAULT/$JOB")" in "Go on where you stopped."*"does not give it."*) ;; *) die "it was told: $(told "$DEFAULT/$JOB")" ;; esac
  runs "$DEFAULT/$JOB" || die "the session does not run"
  crash "$DEFAULT/$JOB" blocked
  : > "$DEFAULT/$JOB/told"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.state] | join(" ")')" "running waiting" "a question whose process has ended"
  is "$(told "$DEFAULT/$JOB")" "" "what the session was told instead of an answer"
  ok "$TOOL" worktree ls
  case "$OUT" in *"issue-1"$'\t'"agent:waiting"$'\t'*) ;; *) die "the list does not show it" ;; esac
  by_hand rm "$JOB"
  ok "$TOOL" worktree ls --json
  is "$(json '.[0].background.state')" gone "one that was removed from the list by hand"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "continued $JOB" "one that was removed from the list by hand, again"
  is "$(sed -n 1,2p "$DEFAULT/$JOB/args")" $'--settings\n{"a b": 1}' "its options then"
  by_hand rm "$JOB"
  rm -r "${HOME:?}/claude/default.conversations"
  fails 3 "The conversation of issue-1 is gone" "$TOOL" resume 1
  is "$(jobs_of "$DEFAULT")" "" "what a lost conversation leaves in the list"
  before="$JOB"
  ok "$TOOL" task 1 --background --json
  case "$ERR" in *"is gone ($before-"*) ;; *) die "the lost conversation is not named" ;; esac
  is "$(json '.agent')" started "a new session after a lost one"
  one_job "$DEFAULT"
  # The new one starts where it is wanted now
  by_hand rm "$JOB"
  rm -r "${HOME:?}/claude/default.conversations"
  ok "$TOOL" task 1 --json
  is "$(json '[.session, .agent, .background] | map(tostring) | join(" ")')" "tool-issue-1 started null" "a new session in tmux after a lost one"
  [ ! -e "$TOOL/.git/dev/agent-issue-1" ] || die "the record of the lost session is left"
  tmux kill-session -t =tool-issue-1
  ok "$TOOL" task 1 --background
  one_job "$DEFAULT"
  pass "one that ended goes on, a question is left, and a new one starts only when nothing is left"

  # /clear in the session gives it another conversation, which goes on, under another id
  # when it was removed from the list
  touch "$DEFAULT/clears"
  at_terminal 'dev open 1'
  rm "${DEFAULT:?}/clears"
  before="$(cat "$DEFAULT/$JOB/session")"
  is "$(sed -n 3p "$TOOL/.git/dev/agent-issue-1")" "$before" "the conversation in the record after /clear"
  by_hand rm "$JOB"
  ok "$TOOL" task 1 --json
  is "$(json '[.agent, .background.id] | join(" ")')" "continued ${before%%-*}" "one that was cleared and removed"
  one_job "$DEFAULT"
  is "$(cat "$DEFAULT/$JOB/session")" "$before" "its conversation"
  is "$(job issue-1)" "$JOB" "its new id in the record"
  # A copy instead of it is removed, and the record still knows the conversation
  by_hand rm "$JOB"
  touch "$DEFAULT/copies"
  fails 1 "the copy was removed" "$TOOL" resume 1
  rm "${DEFAULT:?}/copies"
  is "$(jobs_of "$DEFAULT"):$(sed -n 3p "$TOOL/.git/dev/agent-issue-1")" ":$before" "what a copy leaves"
  ok "$TOOL" resume 1
  is "$(cat "$DEFAULT/$(job issue-1)/session")" "$before" "the conversation after a copy"
  pass "/clear, and an entry under a new id"

  # At a terminal the first call returns, and the next one opens the conversation
  keeps_terminal
  issue jane/tool 2
  at_terminal 'dev task 2 --background'
  is "$CODE" 0 "a first call at a terminal"
  case "$OUT" in *"the screen of"*) die "the first call opened the conversation" ;; *"Task started in the background"*) ;; *) die "the first call says something else" ;; esac
  JOB="$(job issue-2)"
  for n in 'task 2' 'open 2' 'open issue-2' 'open https://github.com/jane/tool/issues/2'; do
    at_terminal "cd '$wt/issue-2' && dev $n"
    case "$CODE:$OUT" in 0:*"the screen of $JOB"*) ;; *) die "dev $n did not open it" ;; esac
    # Its left arrow leads to Claude's list, which reads the settings of the folder
    is "$(cat "$HOME/attached")" "$TOOL" "the folder it is opened from"
    by_hand stop "$JOB" # to be woken by the user's shell, which has the terminal then
  done
  is "$(cat "$HOME/locks")" "" "the locks held while the user is in the session"
  : > "$HOME/claude.log"
  fails 4 "so it needs a terminal" "$TOOL" open 2
  if grep attach "$HOME/claude.log"; then die "it was opened without a terminal"; fi
  pass "the first call returns, a later one and dev open show the conversation, at a terminal only"

  # What is meant by a number
  ok "$TOOL" worktree new review-2
  fails 3 "2 fits several worktrees" "$TOOL" open 2
  fails 3 "There is no worktree of 77" "$TOOL" open 77
  tmux kill-session -t =tool-review-2
  fails 3 "review-2 has no session" "$TOOL" open review-2
  fails 2 "of one task or review" "$TOOL" open 1 2
  pull jane/tool 61 jane OWNER by-hand
  git -C "$TMP/origins/jane/tool.git" branch by-hand main
  ok "$TOOL" task 61 --background
  ok "$TOOL" pause 61 "$wt/issue-1" --json
  is "$(json 'map(.branch + " " + .status) | join(", ")')" "by-hand paused, issue-1 paused" "an own PR by its number, a worktree by its path"
  ok "$TOOL" resume ../tool.worktrees/issue-1 --json
  is "$(json '.[0].branch')" issue-1 "a worktree by a relative path"
  # The PR of a task that was started by its issue
  pull jane/tool 62 jane OWNER issue-1
  ok "$TOOL" pause 62 --json
  is "$(json '.[0].branch')" issue-1 "the PR of an issue"
  # A branch with a slash, as the hint has it, and in the middle of a rebase
  pull jane/tool 63 jane OWNER feature/login
  git -C "$TMP/origins/jane/tool.git" branch feature/login main
  ok "$TOOL" task 63 --background
  case "$ERR" in *"dev open 'feature/login'"*) ;; *) die "the hint names another branch" ;; esac
  git -C "$wt/feature-login" checkout -q --detach
  for n in feature/login feature-login 63; do
    ok "$TOOL" pause "$n" --json
    is "$(json '.[0] | .branch + " " + .status')" "feature/login paused" "$n without a branch"
    ok "$TOOL" resume "$n"
  done
  pass "a number, an address, a branch or a path; two are never a guess"
}

# dev pause and resume
part_pausing() {
  local a b c n
  claude_background
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  for n in 1 2 3; do issue jane/tool "$n"; ok "$TOOL" task "$n"; done
  a="$DEFAULT/$(job issue-1)" b="$DEFAULT/$(job issue-2)" c="$DEFAULT/$(job issue-3)"
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 3 "sessions of three tasks"
  ok "$TOOL" pause 1 issue-2 --json
  is "$(json 'map([.name, .status, .background.state] | join(" ")) | join(", ")')" "1 paused paused, issue-2 paused paused" "two at once"
  if runs "$a" || runs "$b"; then die "a paused session runs"; fi
  runs "$c" || die "another session was stopped"
  ok "$TOOL" pause 1
  is "$OUT" $'paused\t1\tit was paused already' "a second pause"
  ok "$TOOL" resume 1
  is "$OUT" $'resumed\t1\t'"$TOOL.worktrees/issue-1" "the line of resume"
  runs "$a" || die "the session does not go on"
  case "$(told "$a")" in *"ask again"*) ;; *) die "it was told: $(told "$a")" ;; esac
  ok "$TOOL" resume 1
  is "$(told "$a" | wc -l | xargs)" 1 "words to a session that runs already"
  # Its process takes a while to end: told to go on before, Claude makes a copy
  echo 1.5 > "$DEFAULT/slow"
  ok "$TOOL" pause 1
  if runs "$a"; then die "dev pause returned while the process still runs"; fi
  ok "$TOOL" resume 1
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 3 "sessions after a quick resume"
  # Stopped by hand, it is out of the list while its process still ends
  echo 8 > "$DEFAULT/slow"
  by_hand stop "$(basename "$a")"
  fails 1 "made a copy of the session" "$TOOL" resume 1
  for _ in $(seq 100); do runs "$a" || break; sleep 0.1; done
  ok "$TOOL" resume 1
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 3 "sessions after one stopped by hand"
  rm "${DEFAULT:?}/slow"
  # A copy that Claude makes all the same is removed, and is an error
  ok "$TOOL" pause 1
  touch "$DEFAULT/copies"
  fails 1 "made a copy of the session" "$TOOL" resume 1
  touch "$DEFAULT/stuck"
  fails 1 "did not remove it again" "$TOOL" resume 1
  case "$ERR" in *"Run the same command again"*) die "a repeat is advised while the copy is there" ;; *"claude rm "*) ;; *) die "the way to remove the copy is not named" ;; esac
  rm "${DEFAULT:?}/stuck" "${DEFAULT:?}/copies"
  by_hand rm "$(printf '%s\n' "$ERR" | sed -n 's/.*claude rm //p')"
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 3 "sessions after a copy"
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-1") | .background.state')" paused "the session after a copy"
  # One that ends again at once is an error, and stays paused
  touch "$DEFAULT/breaks"
  fails 1 "has ended again at once" "$TOOL" resume 1
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-1") | .background.state')" paused "a session that ended again"
  rm "${DEFAULT:?}/breaks"
  pass "pause and resume take several and leave no copy"

  # An error of the API ends the turn; the process stays, and does not try again
  ok "$TOOL" resume 1
  printf failed > "$a/state"
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-1") | .background.state')" failed "a session after an error"
  n="$(cat "$a/pid")"
  : > "$a/told"
  ok "$TOOL" resume 1
  is "$(printf '%s\n' "$OUT" | cut -f 1):$(told "$a" | wc -l | xargs)" resumed:1 "resume after an error"
  runs "$a" && [ "$(cat "$a/pid")" != "$n" ] || die "it does not go on with a new process"
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 3 "sessions after an error"
  # One that has just been woken has no process yet. ls does not wait for that, so it goes by
  # the time at which dev has last seen the session alive, or has started or woken it
  echo 60 > "$DEFAULT/late"
  ok "$TOOL" pause 1
  by_hand --resume "$(cat "$a/session")" --bg go
  touch -t 200102030405 "$TOOL/.git/dev/agent-issue-1"
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-1") | .background.state')" ended "a session without a process that was last seen long ago"
  touch "$TOOL/.git/dev/agent-issue-1"
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-1") | .background.state')" starting "a session whose process is not there yet"
  in_lib 'a="[{\"id\": \"a\", \"state\": \"working\"}, {\"id\": \"b\", \"state\": \"working\"}]" BG_JOB=a
    say() { if dev_bg_young "$1"; then echo may; else echo ended; fi; }
    say "$a"; say "$a"; SECONDS=$((SECONDS + 11)); say "$a"
    BG_JOB=b; say "[{\"id\": \"a\", \"pid\": 7, \"state\": \"working\"}, {\"id\": \"b\", \"state\": \"working\"}]"; BG_JOB=a; say "$a"'
  is "$(xargs <<< "$OUT")" "may may ended ended may" "a new one, again, after ten seconds, another one, and after it had a process"
  # A start and a wake renew the time, and a copy does not
  in_lib 'BG_NAME=b BG_NUMBERS=1 BG_PAUSED=- BG_DIR=- BG_PATH="$PWD" BG_AGENT=claude BG_TITLE="t: b" BG_ID=0a0a0a0a-1 BG_FILE="$HOME/record"
    dev_bg_agent() { echo "backgrounded · $new · x"; }; dev_claude() { :; }
    dev_bg_up() { perl -e "print time - (stat shift)[9] < 1000 ? qq{new\n} : qq{old\n}" "$BG_FILE"; }
    old() { BG_JOB=0a0a0a0a BG_STATE="$1" new="$2"; dev_bg_save; touch -t 200102030405 "$BG_FILE"; }
    old "" 0a0a0a0a; dev_bg_start x; old ended 0a0a0a0a; dev_bg_wake x; old gone 0b0b0b0b; dev_bg_wake x
    old stopped 0c0c0c0c; (dev_bg_wake x 2> /dev/null); unset -f dev_bg_up; perl -e "print +(stat shift)[9] < 1e9 ? qq{old\n} : qq{new\n}" "$BG_FILE"'
  is "$(xargs <<< "$OUT")" "new new new old" "the time of the record after a start, a wake, one that was gone from the list, and a copy"
  # Its process does not show in ten seconds, which pass at once here: it is stopped all the
  # same, as there may be one
  in_lib 'sleep() { SECONDS=$((SECONDS + 4)); }; cd "$HOME/lab/tool"; OPT_json="" OPT_all=""; dev_bg_one pause issue-1'
  is "$(cut -f 1 <<< "$OUT")" paused "a pause of a session that shows no process"
  if runs "$a"; then die "a session that has just been woken goes on"; fi
  rm "${DEFAULT:?}/late"
  pass "a session after an error, and one that is just starting"
}

# dev resume --all, and several where one is refused
part_restart() {
  local a c d e f n
  claude_background
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  for n in 1 2 3 4 5 6; do issue jane/tool "$n"; ok "$TOOL" task "$n"; done
  a="$DEFAULT/$(job issue-1)" c="$DEFAULT/$(job issue-3)"
  d="$DEFAULT/$(job issue-4)" e="$DEFAULT/$(job issue-5)" f="$(job issue-6)"
  ok "$TOOL" pause 1 2
  # Those that never get one have ended: that is waited for once, not for each, nor for each account
  issue acme/core 7
  ok "$ACME" task 7 --agent claude-work
  one_job "$WORK"
  touch "$DEFAULT/unnoticed" "$WORK/unnoticed"
  for n in "$c" "$e" "$DEFAULT/$f" "$WORK/$JOB"; do crash "$n"; done
  ok / resume --all --json
  rm "${DEFAULT:?}/unnoticed"
  is "$(json 'map([.name, .status] | join(" ")) | sort | join(", ")')" \
    "issue-1 paused, issue-2 paused, issue-3 resumed, issue-4 running, issue-5 resumed, issue-6 resumed, issue-7 resumed" "resume --all without processes"
  is "$(printf '%s\n' "$ERR" | grep -c "shows no process")" 1 "how often a process is waited for"
  is "$(jobs_of "$DEFAULT" | wc -w | xargs)" 6 "sessions after that"
  ok "$ACME" worktree rm issue-7 --force
  pass "those that never show a process are waited for once"

  # A restart of the machine: 1 and 2 paused, 3 worked, 4 waits, 5 is done, 6 was stopped by hand
  crash "$c"
  crash "$d" blocked
  crash "$e" 'done'
  by_hand stop "$f"
  ok / resume --all --json
  is "$(json 'map([.name, .status] | join(" ")) | sort | join(", ")')" \
    "issue-1 paused, issue-2 paused, issue-3 resumed, issue-4 waiting, issue-5 done, issue-6 stopped" "resume --all after a restart"
  case "$OUT" in *"it was stopped in Claude's own list: "*) ;; *) die "why it is stopped is not named" ;; esac
  # Off for days, Claude calls stopped what the restart has ended: it goes on when the
  # machine was started after the session was last seen alive. The time of its record is that
  in_lib 'dev_boot() { :; }; cd "$HOME/lab/tool"; OPT_json="" OPT_all=true; dev_bg_one resume issue-6'
  case "$OUT" in stopped*"or by a restart of the machine"*) ;; *) die "without the time of the start both causes are not named" ;; esac
  in_lib 'dev_boot'
  [ "$OUT" -gt 1000000000 ] && [ "$OUT" -le "$(date +%s)" ] || die "the machine was started at '$OUT'"
  touch -t 200102030405 "$TOOL/.git/dev/agent-issue-6" "$TOOL/.git/dev/agent-issue-1"
  ok "$TOOL" resume --all --json
  is "$(json 'map(select(.branch == "issue-6" or .branch == "issue-1") | .status) | sort | join(" ")')" "paused resumed" "resume --all after days without power"
  runs "$DEFAULT/$f" || die "the one that the restart has ended does not go on"
  by_hand stop "$f"
  ok "$TOOL" resume --all --json
  is "$(json '.[] | select(.branch == "issue-6") | .status')" stopped "one stopped by hand since the restart"
  # One that was tried in vain has not been alive: the time of its record stays
  touch -t 200102030405 "$TOOL/.git/dev/agent-issue-6"
  touch "$DEFAULT/copies"
  fails 1 "made a copy of the session" "$TOOL" resume --all
  rm "${DEFAULT:?}/copies"
  ok "$TOOL" resume --all --json
  is "$(json '.[] | select(.branch == "issue-6") | .status')" resumed "resume --all after one that failed"
  by_hand stop "$f"
  ok "$TOOL" resume --all --json
  is "$(json '.[] | select(.branch == "issue-6") | .status')" stopped "one stopped by hand after that"
  runs "$c" || die "the one that worked does not go on"
  is "$(told "$d")" "" "what the waiting one was told"
  # A question without a process is only marked: stopped, it would be lost
  ok "$TOOL" pause 4
  is "$(cat "$d/state")" blocked "a paused question without a process"
  ok "$TOOL" worktree ls --json
  is "$(json '.[] | select(.branch == "issue-4") | .background.state')" paused "its state"
  ok "$TOOL" resume 4
  case "$OUT:$(told "$d")" in "waiting"*:) ;; *) die "a paused question was not left as it is" ;; esac
  ok "$TOOL" resume 6
  runs "$DEFAULT/$f" || die "one stopped by hand does not go on when it is named"
  ok "$TOOL" pause --all
  is "$(printf '%s\n' "$OUT" | cut -f 1 | sort | uniq -c | xargs)" "1 done 5 paused" "pause --all"
  fails 2 "--all takes no names" "$TOOL" pause --all 1
  fails 2 "or --all" "$TOOL" resume
  pass "after a restart --all lets go on what worked, and only that"

  # One that is refused does not stop the others; nor does a Claude that does not answer
  run "$TOOL" pause 99 --json
  is "$CODE:$(json '.[0] | [.status, .branch, .background] | map(tostring) | join(" ")')" "3:not-found null null" "the result for a missing one"
  run "$TOOL" pause 99 1
  is "$CODE:$(printf '%s\n' "$OUT" | cut -f 1 | xargs)" "3:not-found paused" "a missing one"
  ok "$TOOL" resume 1
  CLAUDE_JOB_DIR="/x/jobs/$(basename "$a")" fails 4 "runs in that session" "$TOOL" pause 1
  runs "$a" || die "it has paused itself"
  ok "$TOOL" worktree new plain
  fails 4 "plain has no background session" "$TOOL" pause plain
  touch "$DEFAULT/silent"
  : > "$HOME/claude.log"
  DEV_LIMIT=1 run "$TOOL" pause --all
  is "$CODE:$(printf '%s\n' "$OUT" | cut -f 1 | sort -u):$(printf '%s\n' "$OUT" | wc -l | xargs)" "1:failed:6" "a Claude that does not answer"
  is "$(grep -c '|agents|' "$HOME/claude.log")" 1 "how often a silent Claude is asked"
  DEV_LIMIT=1 ok "$TOOL" worktree ls --json
  is "$(json 'map(.background.state) | unique | map(tostring) | sort | join(" ")')" "null unknown" "the list then"
  pass "each on its own; a Claude that does not answer"
}

# dev worktree rm of a worktree with a background session
part_putaway() {
  local wt="$TOOL.worktrees" n a b
  claude_background
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  for n in 1 2 3 4 5; do issue jane/tool "$n"; ok "$TOOL" task "$n"; done
  a="$DEFAULT/$(job issue-1)"
  : > "$HOME/claude.log"
  fails 4 "Its background session works" "$TOOL" worktree rm issue-1
  printf blocked > "$a/state"
  fails 4 "Its background session waits for you" "$TOOL" worktree rm issue-1
  crash "$a" blocked
  fails 4 "Its background session waits for you" "$TOOL" worktree rm issue-1 --dry-run
  touch "$DEFAULT/silent"
  DEV_LIMIT=1 fails 4 "Claude does not answer, so it is not known whether the background session" "$TOOL" worktree rm issue-1
  rm "${DEFAULT:?}/silent"
  # In the middle of a rebase it has no branch, and is found by its path
  git -C "$wt/issue-2" checkout -q --detach
  fails 4 "Its background session works" "$TOOL" worktree rm "$wt/issue-2"
  git -C "$wt/issue-2" checkout -q issue-2
  stays "$wt/issue-1" "$TOOL" issue-1 "a refused removal"
  grep -q '|agents|' "$HOME/claude.log" || die "the calls of claude were not noted"
  if grep -E '\|(stop|rm)\|' "$HOME/claude.log"; then die "a refused removal has touched a session"; fi
  pass "one that works, waits or cannot be asked is refused"

  # With its folder gone it can be neither opened nor paused
  issue jane/tool 6
  ok "$TOOL" task 6
  rm -rf "${wt:?}/issue-6"
  fails 4 "its folder is gone; to end it: command claude stop $(job issue-6)" "$TOOL" worktree rm issue-6
  case "$ERR" in *"dev open"* | *"dev pause"*) die "what cannot work is advised" ;; esac
  by_hand stop "$(job issue-6)"
  ok "$TOOL" worktree rm issue-6
  [ ! -e "$TOOL/.git/dev/agent-issue-6" ] || die "its record is left"

  # Forced while Claude is silent, the session stays, and so does the record: the next task there finds it
  ok "$TOOL" task 6
  b="$DEFAULT/$(job issue-6)"
  touch "$DEFAULT/silent"
  DEV_LIMIT=2 ok "$TOOL" worktree rm issue-6 --force
  rm "${DEFAULT:?}/silent"
  gone "$wt/issue-6" "$TOOL" issue-6 "a removal forced while Claude is silent"
  fails 4 "is left of a removed worktree and still runs" "$TOOL" task 6
  ok "$TOOL" worktree rm issue-6 --force
  [ ! -e "$b" ] || die "the same removal again does not take the session out of the list"
  [ ! -e "$TOOL/.git/dev/agent-issue-6" ] || die "the record is left after the second removal"
  pass "a folder that is gone, and a Claude that was silent"

  # A machine without claude has no sessions, but where dev has started one that is not known
  ok "$TOOL" worktree new no-claude
  mv "$HOME/bin/claude" "$HOME/claude.away"
  ok "$TOOL" worktree rm no-claude
  is "$(printf '%s\n' "$ERR" | grep -c "claude is not on the PATH, so it is taken to have no session")" 1 "lines about a claude that is missing"
  gone "$wt/no-claude" "$TOOL" no-claude "a worktree without a session of dev, on a machine without claude"
  fails 4 "claude is not on the PATH, so it is not known" "$TOOL" worktree rm issue-5
  stays "$wt/issue-5" "$TOOL" issue-5 "a worktree with a session of dev, on a machine without claude"
  fails 1 "claude is not on the PATH, so it is not known" "$TOOL" pause 5
  mv "$HOME/claude.away" "$HOME/bin/claude"
  pass "a machine without claude"

  # A session that dev has not started
  ok "$TOOL" worktree new by-hand
  (cd "$wt/by-hand" && CLAUDE_CONFIG_DIR="$HOME/.claude-work" "$HOME/bin/claude" --bg hello > /dev/null)
  mkdir "$HOME/.claude-work"
  fails 4 "which dev has not started: $(jobs_of "$WORK")" "$TOOL" worktree rm by-hand
  stays "$wt/by-hand" "$TOOL" by-hand "a worktree with a session of somebody else"
  # What cannot be found out is not "there is none", also next to a session of dev
  touch "$WORK/broken"
  fails 4 "not known whether it has a session" "$TOOL" worktree rm by-hand
  ok "$TOOL" pause 5
  fails 4 "not known whether it has a session" "$TOOL" worktree rm issue-5
  ok "$TOOL" resume 5
  rm "${WORK:?}/broken"
  touch "$DEFAULT/silent"
  ok "$TOOL" worktree new unasked
  DEV_LIMIT=2 fails 4 "not known whether it has a session" "$TOOL" worktree rm unasked
  stays "$wt/unasked" "$TOOL" unasked "a worktree of which a silent Claude says nothing"
  DEV_LIMIT=2 ok "$TOOL" worktree rm unasked --force
  case "$ERR" in *"not known whether another session"*) ;; *) die "a forced removal does not say what is not known" ;; esac
  # Without the setting nobody asks Claude, as before: here a silent one
  : > "$HOME/claude.log"
  sed -i.bak 's/^AGENT_SESSION=.*/AGENT_SESSION=tmux/' "$CONFIG"
  ok "$TOOL" worktree rm by-hand --dry-run
  is "$(cat "$HOME/claude.log")" "" "what a removal without the setting asks Claude"
  rm "${DEFAULT:?}/silent"
  sed -i.bak 's/^AGENT_SESSION=.*/AGENT_SESSION=background/' "$CONFIG"
  ok "$TOOL" worktree rm by-hand --force
  case "$ERR" in *"stays in Claude's list: $(jobs_of "$WORK")"*) ;; *) die "a session that stays is not named" ;; esac
  # Its own agent in tmux is in Claude's list too, and goes with its session as before; one
  # in another terminal does not
  issue jane/tool 7
  ok "$TOOL" task 7 --tmux
  for _ in $(seq 300); do ! grep -qx "$wt/issue-7" "$DEFAULT.terminals"/* 2> /dev/null || break; sleep 0.1; done
  is "$(claude agents --json --all | jq -r --arg dir "$wt/issue-7" '.[] | select(.cwd == $dir) | .kind')" interactive "the agent of tmux in Claude's list"
  ok "$TOOL" worktree rm issue-7 --dry-run
  case "$ERR" in *"Would close the tmux session tool-issue-7"*) ;; *) die "the session of the agent is not named" ;; esac
  (cd "$wt/issue-7" && exec "$HOME/bin/claude" hello > /dev/null 2>&1 < /dev/null) &
  n=$!
  for _ in $(seq 300); do [ ! -e "$DEFAULT.terminals/$n" ] || break; sleep 0.1; done
  fails 4 "which dev has not started: in a terminal, process $n" "$TOOL" worktree rm issue-7
  kill "$n"
  wait "$n" 2> /dev/null || true
  merged issue-7 7 "$(git -C "$TOOL" rev-parse issue-7)"
  ok "$TOOL" worktree rm --finished --yes
  is "$(printf '%s\n' "$OUT" | grep issue-7 | cut -f 1)" removed "rm --finished with an agent in tmux"
  if session tool-issue-7; then die "the tmux session of the agent is left"; fi
  pass "a session that dev has not started, and an agent that it started in tmux"

  ok "$TOOL" pause 1
  ok "$TOOL" worktree rm issue-1 --dry-run
  case "$ERR" in *"Would remove the background session"*) ;; *) die "--dry-run does not name the session" ;; esac
  touch "$wt/issue-1/unsaved"
  fails 4 "uncommitted or untracked files" "$TOOL" worktree rm issue-1
  [ -d "$a" ] || die "the session went before the checks of dev"
  rm "${wt:?}/issue-1/unsaved"
  ok "$TOOL" worktree rm issue-1
  gone "$wt/issue-1" "$TOOL" issue-1 "a paused task"
  [ ! -e "$a" ] || die "the session is still in the list"
  [ ! -e "$TOOL/.git/dev/agent-issue-1" ] || die "the record is left"
  # Finished, with a process that is idle
  a="$DEFAULT/$(job issue-3)"
  printf 'done' > "$a/state"
  n="$(cat "$a/pid")"
  ok "$TOOL" worktree rm issue-3
  [ ! -e "$a" ] || die "the session of a finished task is still in the list"
  if kill -0 "$n" 2> /dev/null; then die "its process still runs"; fi
  ok "$TOOL" worktree rm issue-2 --force
  gone "$wt/issue-2" "$TOOL" issue-2 "a forced removal"
  pass "it goes with the worktree, after the checks of dev, also when forced"

  # Merged, but its session still waits: kept
  for n in 4 5; do merged "issue-$n" "$n" "$(git -C "$TOOL" rev-parse "issue-$n")"; done
  printf blocked > "$DEFAULT/$(job issue-4)/state"
  printf 'done' > "$DEFAULT/$(job issue-5)/state"
  ok "$TOOL" worktree rm --finished --yes
  is "$(printf '%s\n' "$OUT" | cut -f 1,2 | sort | xargs)" "kept issue-4 removed issue-5" "rm --finished"
  case "$OUT" in *"waits for you"*"dev pause"*) ;; *) die "the way for the kept one is not named" ;; esac
  # A worktree that went by git: its session stops the next start only while it runs
  git -C "$TOOL" worktree remove --force "$wt/issue-4"
  fails 4 "is left of a removed worktree and still runs" "$TOOL" task 4
  crash "$DEFAULT/$(job issue-4)"
  ok "$TOOL" task 4 --json
  is "$(json .agent):$(jobs_of "$DEFAULT" | wc -w | xargs)" "started:1" "a task whose worktree went by git"
  pass "rm --finished keeps one that waits; a worktree that went by git"
}

# dev worktree rm of one whose session is just being started or woken
part_starting() {
  local wt="$TOOL.worktrees" b n
  claude_background
  echo 'AGENT_SESSION=background' >> "$CONFIG"
  # Claude lists it before its process is there: that is no session that has ended
  echo 8 > "$DEFAULT/late"
  killed_start 9
  listed_when_waited
  fails 4 "Its background session works" "$TOOL" worktree rm issue-9
  case "$ERR" in *"is still under way"*) ;; *) die "dev does not say what it waits for" ;; esac
  stays "$wt/issue-9" "$TOOL" issue-9 "a removal while its session starts"
  # The same for one that is woken, also with --finished
  b="$DEFAULT/$(job issue-9)"
  merged issue-9 9 "$(git -C "$TOOL" rev-parse issue-9)"
  by_hand stop "$(basename "$b")"
  by_hand --resume "$(cat "$b/session")" --bg go
  ok "$TOOL" worktree rm issue-9 --force --dry-run
  case "$ERR" in *"Would remove the background session"*) ;; *) die "a session that is just woken is not named" ;; esac
  ok "$TOOL" worktree rm --finished --yes
  case "$OUT" in *$'issue-9\tits background session works'*) ;; *) die "a session that is just woken is not kept" ;; esac
  # Woken only after dev has looked, here by what runs before a removal
  by_hand stop "$(basename "$b")"
  echo "WT_BEFORE_DONE='claude --resume $(cat "$b/session") --bg go'" >> "$CONFIG"
  fails 4 "Its background session is just starting" "$TOOL" worktree rm issue-9
  stays "$wt/issue-9" "$TOOL" issue-9 "a removal in which its session is woken"
  sed -i.bak '/^WT_BEFORE_DONE=.claude/d' "$CONFIG"
  # The call that wakes it outlives its dev: it is waited for, also when the list has no session
  by_hand rm "$(basename "$b")"
  killed resume 9
  listed_when_waited
  fails 4 "Its background session works" "$TOOL" worktree rm issue-9
  stays "$wt/issue-9" "$TOOL" issue-9 "a removal while its session is woken"
  rm "${DEFAULT:?}/late"
  # One that never gets a process has ended, and goes
  touch "$DEFAULT/unnoticed"
  crash "$b"
  ok "$TOOL" worktree rm issue-9
  rm "${DEFAULT:?}/unnoticed"
  [ ! -e "$b" ] || die "a session without a process is still in the list"
  # Forced, it is not waited for, and the record leads to it afterwards
  killed_start 10
  ok "$TOOL" worktree rm issue-10 --force
  case "$ERR" in *"is still being started"*) ;; *) die "a session that is still to come is not named" ;; esac
  gone "$wt/issue-10" "$TOOL" issue-10 "a removal forced while its session starts"
  rm "${DEFAULT:?}/held"
  for _ in $(seq 400); do ! grep -q issue-10- "$DEFAULT"/*/name || break; sleep 0.1; done
  b="$DEFAULT/$(basename "$(dirname "$(grep -l issue-10- "$DEFAULT"/*/name)")")"
  ok "$TOOL" worktree rm issue-10 --force
  [ ! -e "$b" ] && [ ! -e "$TOOL/.git/dev/agent-issue-10" ] || die "the session that came later, or its record, is left"
  pass "a start that was cut off and is still under way"

  # The same for one that is woken: it stays in the list, or it would come up again there
  issue jane/tool 11
  ok "$TOOL" task 11
  b="$DEFAULT/$(job issue-11)"
  ok "$TOOL" pause 11
  killed resume 11
  ok "$TOOL" worktree rm issue-11 --force
  case "$ERR" in *"is still being started"*) ;; *) die "a session that is being woken is not named" ;; esac
  gone "$wt/issue-11" "$TOOL" issue-11 "a removal forced while its session is woken"
  [ -d "$b" ] || die "a session that is being woken was taken out of the list"
  in_lib 'cd "$HOME/lab/tool"; dev_repo; dev_bg_look() { BG_STATE=gone; }; dev_bg_forget issue-11 "$DEV_MAIN.worktrees/issue-11"
    dev_bg_look() { BG_STATE=stopped BG_RAW=stopped BG_PID=""; }; dev_bg_read .git/dev/agent-issue-11
    OPT_force="" RM_PATH=/x; (dev_bg_rm_own end) || echo "code $?"'
  is "$OUT" "code 4" "a removal whose session is being woken since the first look"
  case "$ERR" in *"is still being started"*) ;; *) die "why it is refused is not named" ;; esac
  [ -e "$TOOL/.git/dev/agent-issue-11" ] || die "the record of a session that is being woken is gone"
  rm "${DEFAULT:?}/held"
  for _ in $(seq 400); do ! runs "$b" || break; sleep 0.1; done
  runs "$b" || die "the session was not woken"
  # Forced, one that shows no process yet is stopped too, and nothing is left
  echo 60 > "$DEFAULT/late"
  n="$(cat "$b/pid")"
  : > "$HOME/claude.log"
  ok "$TOOL" worktree rm issue-11 --force
  case "$ERR" in *"Removing the background session"*"(starting)"*) ;; *) die "the state of a session without a process is not named" ;; esac
  grep -q "|stop|$(basename "$b")|" "$HOME/claude.log" || die "a session without a process was not stopped"
  if kill -0 "$n" 2> /dev/null; then die "its process still runs"; fi
  [ ! -e "$b" ] && [ ! -e "$TOOL/.git/dev/agent-issue-11" ] || die "the session without a process, or its record, is left"
  pass "one that is being woken, and one that shows no process yet"
}

"part_$PART"
