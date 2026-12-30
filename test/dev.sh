#!/usr/bin/env bash
# ===========================================
# dev.sh — checks of tools/dev (macOS and Linux)
# ===========================================
# Real git and tmux in a temporary home with a tmux server of its own, and a
# stand-in for gh; no installer, no network. Needs git, tmux, jq,
# lsof and perl. Only in a container (test/dev.Dockerfile) or in CI, as it ends processes.
#
#   test/dev.sh            every part, side by side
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

PARTS="resolve settings new repeat ls rm keeps commits finished review bare run servers"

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
  pids="" failed=0
  for part in "$@"; do
    "$BASH" "$0" "$part" > "$logs/$part" 2>&1 &
    pids="$pids $!"
  done
  for pid in $pids; do
    wait "$pid" || failed=1
    cat "$logs/$1"
    shift
  done
  [ $failed = 0 ] || printf '\033[1;31m✗ a part of test/dev.sh failed\033[0m\n' >&2
  exit $failed
fi

PART="$1"
unset GITHUB_ACTIONS RUNNER_ENVIRONMENT
case " $PARTS " in *" $PART "*) ;; *) echo "No part $PART (parts: $PARTS)" >&2; exit 2 ;; esac

TMP="$(cd "$(mktemp -d)" && pwd -P)" # git compares real paths; macOS's temp dir is behind a link
mkdir "$TMP/t"
export TMUX_TMPDIR="$TMP/t" SHELL=/bin/sh
cleanup() {
  local pid
  for pid in $(jobs -rp); do kill "$pid" 2> /dev/null || true; done
  # By its path, so this can never be the user's server
  tmux -S "$TMP/t/tmux-$(id -u)/default" kill-server 2> /dev/null || true
  rm -rf "$TMP"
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
PROJECT_1_TMUX_WINDOWS="shell:3:tiled agent:1"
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
# merged-<branch>.json for `pr list --state merged`, pr-<n>.json for `pr view`.
# A file $GH_DATA/fail makes it fail
cat > "$TMP/gh/gh" << 'GH'
#!/bin/sh
echo "$PWD: gh $*" >> "$GH_DATA/calls"
[ ! -e "$GH_DATA/fail" ] || { echo 'error connecting to api.github.com' >&2; exit 1; }
file="$GH_DATA/none.json" filter=. what="$1 $2" n="$3"
[ "$what" != "pr view" ] || file="$GH_DATA/pr-$n.json"
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter="$2" ;;
    --head) [ ! -e "$GH_DATA/merged-$2.json" ] || file="$GH_DATA/merged-$2.json" ;;
  esac
  shift
done
[ -e "$file" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
exec jq -r "$filter" "$file"
GH
chmod +x "$TMP/gh/gh"
echo '[]' > "$GH_DATA/none.json"
PATH="$TMP/gh:$HOME/bin:$PATH"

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
  local how
  ok "$ACME" new here
  # One repository by every way to say it, from elsewhere and from inside
  for how in acme core "$ACME" "$ACME.worktrees/here" acme/core https://github.com/acme/core \
    https://github.com/acme/core/pull/12/files git@github.com:acme/core.git https://github.com/acme/core.git/; do
    ok / ls -R "$how"
    is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "-R $how"
  done
  ln -s "$ACME" "$HOME/link"
  mkdir "$ACME/sub"
  for how in "$ACME/sub" "$ACME.worktrees/here" "$HOME/link"; do
    ok "$how" ls
    is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "from $how"
  done
  ok "$HOME/work" ls --repo ./acme/core
  ok "$HOME" ls -R '~/work/acme/core'
  is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "-R ~/..."
  pass "a repository by project, folder, path, worktree, owner/repo and URL"

  ok / ls -R tool --json
  is "$OUT" "[]" "a repository without a block, by its name"
  fails 3 "No known repository is called solo" / ls -R solo
  fails 3 "goes by its path" / ls -R jane/solo
  ok / ls -R "$SOLO"
  ok "$SOLO" ls -R jane/solo # its own folder tells it
  fails 3 "no git repository" "$HOME" ls
  fails 3 "No git repository at" / ls -R "$HOME/free"
  fails 2 "Not a repository" / ls -R https://github.com/
  pass "without a block by name or path; unknown ones are errors"

  # Two on one level are never a guess, and a project's name wins over a folder's
  mkdir "$HOME/lab2"
  printf '%s\n' 'PROJECT_3_NAME=lab2' 'PROJECT_3_DIR="$HOME/lab2"' >> "$CONFIG"
  git clone -q "$TOOL" "$HOME/lab2/tool"
  git clone -q "$TOOL" "$HOME/lab2/acme"
  fails 3 "$HOME/lab2/tool" / ls -R tool
  case "$ERR" in *"$TOOL"*) ;; *) die "the tie does not list both" ;; esac
  is "$OUT" "" "stdout of a tie"
  ok / ls -R acme
  is "$(cut -f 3 <<< "$OUT")" "$ACME.worktrees/here" "the project acme, next to a folder acme"
  git -C "$HOME/lab2/tool" remote set-url origin git@work-host:Jane/Tool.git
  fails 3 "jane/tool fits several repositories" / ls -R jane/tool
  # A main repo that is only a folder of another one, and one that is missing
  mv "$ACME" "$ACME.away"
  fails 3 "Cannot enter the main repo of acme" / rm here -R acme
  git init -q "$HOME/work"
  mkdir "$ACME"
  fails 4 "not the top of a git repository" / rm here -R acme
  [ -d "$ACME.worktrees/here" ] || die "a worktree of a missing main repo was removed"
  pass "ties list the candidates; a missing main repo, or one inside another, stops"

  fails 2 "Unknown command: nosuch" / nosuch
  fails 2 "Unknown option: --nosuch" "$TOOL" ls --nosuch
  fails 2 "Only one --repo" / ls -R tool --repo=tool
  fails 2 "--repo needs a value" / ls -R
  fails 2 "--json takes no value" "$TOOL" ls --json=no
  fails 2 "ls takes no arguments" "$TOOL" ls x
  fails 2 "Give one branch" "$TOOL" new
  fails 2 "Not a branch name" "$TOOL" new "a..b"
  fails 2 "Not a branch name" "$TOOL" new -- "-x"
  for how in "" new ls rm run stop; do
    ok / help $how
    is "${OUT%% dev*}" "Usage:" "help $how"
    [ -z "$ERR" ] || die "help $how writes to stderr"
  done
  ok / rm --force --help
  case "$OUT" in "Usage: dev rm"*) ;; *) die "rm --help is not the help of rm" ;; esac
  pass "wrong usage has its exit code; help"
}

part_settings() {
  ok / new a/b -R acme --json
  is "$(json .path)" "$ACME.worktrees/a-b" "path"
  is "$(json '[.project, .session, .install, .created, .from, .branch] | map(tostring) | join(" ")')" \
    "acme acme-a-b ok true origin/main a/b" "the result of a project"
  is "$(hooks)" "installed
after acme|a/b|$ACME.worktrees/a-b|$ACME|$ACME.worktrees/a-b" "the hooks of a project"
  is "$(tmux list-windows -t =acme-a-b -F '#{window_name}:#{window_panes}:#{window_active}' | xargs)" "shell:3:1 agent:1:0" "its windows"
  is "$(tmux list-panes -t =acme-a-b:=shell -F '#{pane_active}' | xargs)" "1 0 0" "its first pane"
  pass "a project's own repository: all its settings"

  : > "$HOME/hooks.log"
  ok "$TOOL" new x --json
  is "$(json '[.path, .project, .session, .install] | join(" ")')" "$TOOL.worktrees/x lab tool-x none" "in a project's folder"
  is "$(hooks)" "after lab|x|$TOOL.worktrees/x|$TOOL|$TOOL.worktrees/x" "the hooks in a project's folder"
  is "$(tmux list-windows -t =tool-x -F '#{window_name}' | xargs)" "one two" "the default windows"
  # The deepest folder wins
  mkdir "$HOME/lab/deep"
  printf '%s\n' 'PROJECT_3_NAME=deep' 'PROJECT_3_DIR="$HOME/lab/deep"' 'PROJECT_3_TMUX_WINDOWS="only:1"' \
    'PROJECT_3_WT_DIR="$HOME/deep wt"' 'PROJECT_3_WT_INSTALL="touch ~/wrong"' 'PROJECT_3_WT_BRANCH=nosuch' >> "$CONFIG"
  repository "$HOME/lab/deep/inner" jane/inner
  ok "$HOME/lab/deep/inner" new y --json
  is "$(json '[.path, .project, .session, .install, .from] | join(" ")')" "$HOME/deep wt/inner-y deep inner-y none origin/main" "the deepest folder"
  is "$(tmux list-windows -t =inner-y -F '#{window_name}' | xargs)" only "the windows of the folder's project"
  [ ! -e "$HOME/wrong" ] || die "the install of another repository ran"
  pass "a repository in a project's folder takes its name, windows and WT_DIR, never its install or base"

  : > "$HOME/hooks.log"
  ok "$SOLO" new z --json
  is "$(json .project)" null "outside every folder"
  is "$(hooks)" "" "the hooks outside every folder"
  case "$ERR" in *"WT_AFTER_NEW was skipped"*) ;; *) die "the skipped hook is not named" ;; esac
  # The same folder in two projects: the hooks could store files under the wrong one
  printf '%s\n' 'PROJECT_4_NAME=lab-b' 'PROJECT_4_DIR="$HOME/lab"' >> "$CONFIG"
  fails 3 "in the folder of several projects: lab lab-b" "$TOOL" new w
  [ ! -e "$TOOL.worktrees/w" ] || die "a repository of two projects got a worktree"
  printf '%s\n' 'PROJECT_5_NAME=acme-api' 'PROJECT_5_WT_REPO="$HOME/work/acme/core"' >> "$CONFIG"
  fails 3 "Several projects of config.sh have this repository: acme acme-api" "$ACME" ls
  ok / ls -R acme-api
  ok / ls -R acme
  pass "no project: no hooks, said; two projects: an error, until one is named"

  # No config at all, and no {repo} in WT_DIR
  rm "$CONFIG"
  ok "$SOLO" new plain
  is "$OUT" "$HOME/free/solo-plain" "the path without any settings"
  ok "$SOLO" rm plain
  gone "$HOME/free/solo-plain" "$SOLO" plain "without any settings"
  pass "without config.sh"
}

part_new() {
  local tip
  echo secret > "$ACME/.env"
  mkdir "$ACME/conf"
  echo local > "$ACME/conf/local.env"
  ok "$ACME" new one
  is "$OUT" "$ACME.worktrees/one" "stdout is only the path"
  is "$(cat "$ACME.worktrees/one/.env" "$ACME.worktrees/one/conf/local.env" | xargs)" "secret local" "the env files"
  # A local branch, one that only origin has, and another base
  git -C "$ACME" branch local-one
  commit "$ACME" ahead
  tip="$(git -C "$ACME" rev-parse HEAD)"
  git -C "$ACME" push -q origin HEAD:refs/heads/remote-one HEAD:refs/heads/release
  git -C "$ACME" update-ref -d refs/remotes/origin/remote-one
  git -C "$ACME" update-ref -d refs/remotes/origin/release
  ok "$ACME" new local-one --json
  is "$(json .from)" "local-one (local)" "from"
  ok "$ACME" new remote-one
  is "$(git -C "$ACME.worktrees/remote-one" rev-parse HEAD)" "$tip" "the branch on origin"
  is "$(git -C "$ACME.worktrees/remote-one" rev-parse --abbrev-ref '@{upstream}')" origin/remote-one "its upstream"
  ok "$ACME" new from-release --from release
  is "$(git -C "$ACME.worktrees/from-release" rev-parse HEAD)" "$tip" "--from"
  fails 3 "There is no nosuch to start from" "$ACME" new other --from nosuch
  [ ! -e "$ACME.worktrees/other" ] && ! branch "$ACME" other || die "an unknown base left something"
  pass "env files; a local branch, one on origin, a base"

  # origin/HEAD is not set by git init + remote add, so origin is asked
  git -C "$TMP/origins/jane/tool.git" symbolic-ref HEAD refs/heads/trunk
  git -C "$TOOL" push -q origin main:trunk
  ok "$TOOL" new t --json
  is "$(json .from)" origin/trunk "origin's default branch"
  git -C "$SOLO" remote remove origin
  ok "$SOLO" new s --json
  is "$(json .from)" main "without origin"
  case "$ERR" in *"no origin"*) ;; *) die "a missing origin is not named" ;; esac
  pass "the default base, from origin and without one"

  # Refusals leave nothing
  fails 4 "main is checked out in the main repo" "$ACME" new main
  mkdir -p "$ACME.worktrees/taken"
  fails 4 "is not the worktree of taken" "$ACME" new taken
  tmux new-session -d -s acme-foreign -c "$TOOL"
  fails 4 "was opened elsewhere" "$ACME" new foreign
  [ ! -e "$ACME.worktrees/foreign" ] && ! branch "$ACME" foreign && ! branch "$ACME" taken || die "a refusal left something"
  mkdir "$ACME.worktrees/left"
  tmux new-session -d -s acme-left -c "$ACME.worktrees/left"
  rmdir "$ACME.worktrees/left"
  fails 4 "is left of a removed worktree" "$ACME" new left
  git -C "$ACME" worktree add -q "$HOME/lost" -b lost
  rm -rf "$HOME/lost"
  fails 4 "The worktree of lost is missing" "$ACME" new lost
  pass "the main repo's branch, a folder in the way, another's session, a missing worktree"

  touch "$HOME/pretest-fails"
  : > "$HOME/hooks.log"
  fails 1 "PRETEST failed" "$ACME" new gated
  is "$(hooks)" "" "hooks after a failed PRETEST"
  rm "$HOME/pretest-fails"
  touch "$HOME/install-fails" "$HOME/after-fails"
  fails 1 "WT_AFTER_NEW failed" "$ACME" new gated
  case "$ERR" in *"WT_INSTALL failed"*) ;; *) die "a failed install is not named" ;; esac
  ! session acme-gated || die "a session was opened after WT_AFTER_NEW failed"
  rm "$HOME/after-fails"
  ok "$ACME" new gated --json
  is "$(json '[.install, .created, .session] | map(tostring) | join(" ")')" "failed false acme-gated" "a failed install only warns"
  pass "PRETEST stops before the install, WT_AFTER_NEW before the session, the install warns"
}

part_repeat() {
  local i pid
  # The same call at the same moment: one worktree, one setup, one session
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="sleep 1; echo installed >> ~\/hooks.log"/' "$CONFIG"
  for i in 1 2 3; do
    (cd "$ACME" && dev new same --json > "$TMP/same.$i" 2> "$TMP/same.$i.err" < /dev/null) &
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
  (cd "$ACME" && exec dev new cut > /dev/null 2>&1 < /dev/null) &
  pid=$!
  for i in $(seq 50); do [ ! -e "$HOME/installing" ] || break; sleep 0.1; done
  [ -e "$HOME/installing" ] || die "the install did not start"
  kill -9 "$pid"
  wait "$pid" 2> /dev/null || true
  [ -L "$ACME/.git/dev/lock-cut" ] || die "the killed call left no lock, so this proves nothing"
  sed -i.bak 's/^PROJECT_1_WT_INSTALL=.*/PROJECT_1_WT_INSTALL="echo installed >> ~\/hooks.log"/' "$CONFIG"
  ok "$ACME" ls --json
  is "$(json '.[] | select(.branch == "cut") | .setup_finished')" false "ls names the unfinished setup"
  ok "$ACME" new cut
  case "$ERR" in *"was not finished"*) ;; *) die "the interrupted setup is not named" ;; esac
  is "$(hooks | cut -d '|' -f 1 | xargs)" "installed after acme" "the setup done again"
  session acme-cut || die "the finished worktree has no session"
  : > "$HOME/hooks.log"
  ok "$ACME" new cut --from release
  is "$(hooks)" "" "the setup of a finished worktree"
  case "$ERR" in *"--from release does nothing"*) ;; *) die "an ignored --from is not named" ;; esac
  # A lost session comes back, one from before the marker counts as set up
  tmux kill-session -t =acme-cut
  ok "$ACME" new cut
  session acme-cut || die "a lost session did not come back"
  git -C "$ACME" worktree add -q "$HOME/by-hand" -b by-hand
  ok "$ACME" new by-hand
  is "$OUT" "$HOME/by-hand" "a worktree made by hand elsewhere"
  is "$(hooks)" "" "the setup of a worktree made by hand"
  pass "an interrupted setup is finished by the next call, a finished one is left alone"
}

part_ls() {
  local odd="odd \"q' \$(touch ran) é"
  ok "$ACME" new clean
  ok "$ACME" new work
  commit "$ACME.worktrees/work"
  touch "$ACME.worktrees/work/new-file"
  git -C "$ACME" worktree add -q --detach "$HOME/$odd"
  git -C "$ACME" worktree lock "$HOME/$odd"
  git -C "$ACME" worktree add -q "$HOME/lost" -b lost
  rm -rf "$HOME/lost"
  ok "$ACME" ls
  is "$OUT" "lost	missing	$HOME/lost	-
-	detached,locked	$HOME/$odd	-
clean	clean	$ACME.worktrees/clean	acme-clean
work	uncommitted,unpushed:1	$ACME.worktrees/work	acme-work" "ls" # git sorts by path
  ok "$ACME" ls --json
  is "$(json length)" 4 "ls --json"
  is "$(json '.[1] | [.path, .branch, .locked] | tojson')" "$(jq -nc --arg p "$HOME/$odd" '[$p, null, true]')" "an odd path in JSON"
  [ ! -e "$HOME/ran" ] && [ ! -e "$ACME/ran" ] || die "a name ran as code"
  pass "states, a line each, and JSON with an odd path"

  ok "$TOOL" new other
  printf '%s\n' 'PROJECT_3_NAME=bad-a' 'PROJECT_3_DIR="$HOME/free"' 'PROJECT_4_NAME=bad-b' 'PROJECT_4_DIR="$HOME/free"' >> "$CONFIG"
  run / ls --all --json
  is "$CODE" 1 "ls --all with a repository it cannot list"
  is "$(json 'map(select(.kind == "main") | "\(.repo) \(.settings)") | join(", ")')" "$ACME project acme, $TOOL folder of lab" "ls --all"
  is "$(json 'map(select(.kind != "main")) | length')" 5 "the worktrees of ls --all"
  case "$ERR" in *"$SOLO"*) ;; *) die "ls --all does not name the repository it cannot list" ;; esac
  sed -i.bak /bad-b/d "$CONFIG"
  ok / ls --all
  fails 2 "takes no --repo" / ls --all -R acme
  is "$(cat "$GH_DATA/calls" 2> /dev/null)" "" "GitHub was asked by ls"
  pass "every known repository"
}

part_rm() {
  # Worktree, branch and sessions, whoever made them and wherever they are
  ok "$ACME" new feature/a
  tmux new-session -d -s acme-feature-a-2 -c "$TOOL"            # a longer name, elsewhere
  mkdir "$ACME.worktrees/feature-a/conf"
  tmux new-session -d -s mine -c "$ACME.worktrees/feature-a/conf" # another name, inside
  : > "$HOME/hooks.log"
  ok "$TOOL" rm feature/a -R acme --json
  is "$(json '.[0] | [.status, .branch, .path, (.sessions | sort | join("+"))] | join(" ")')" \
    "removed feature/a $ACME.worktrees/feature-a acme-feature-a+mine" "the result"
  gone "$ACME.worktrees/feature-a" "$ACME" feature/a "rm"
  is "$(tmux list-sessions -F '#{session_name}')" acme-feature-a-2 "the sessions left"
  is "$(hooks)" "before acme|feature/a|$ACME.worktrees/feature-a|$ACME|$ACME.worktrees/feature-a
stop feature/a" "the hooks of rm"
  is "$(ls "$ACME/.git/dev")" "" "locks left"
  for where in "$TOOL" "$SOLO"; do
    git -C "$where" worktree add -q "$HOME/any where" -b topic
    ok / rm "$HOME/any where"
    gone "$HOME/any where" "$where" topic "a worktree made by hand"
  done
  git -C "$TOOL" worktree add -q --detach "$HOME/detached"
  fails 4 "it has: no branch" "$TOOL" rm detached
  ok "$TOOL" rm "$HOME/detached"
  [ ! -e "$HOME/detached" ] || die "a detached worktree is left"
  pass "worktree, branch and its sessions, in any repository, by branch or path"

  # The name with dashes; a/b and a-b are told apart
  ok "$TOOL" new a/b
  ok "$TOOL" rm a-b
  gone "$TOOL.worktrees/a-b" "$TOOL" a/b "the name with dashes"
  git -C "$TOOL" worktree add -q "$HOME/x1" -b p/q/r
  git -C "$TOOL" worktree add -q "$HOME/x2" -b p-q/r
  fails 3 "fits several worktrees" "$TOOL" rm p-q-r
  ok "$TOOL" rm p/q/r p-q/r
  is "$(cut -f 1 <<< "$OUT" | xargs)" "removed removed" "two at once"
  # What is left when a part went another way
  ok "$TOOL" new half
  rm -rf "$TOOL.worktrees/half"
  ok "$TOOL" rm half
  gone "$TOOL.worktrees/half" "$TOOL" half "a folder deleted by hand"
  ! session tool-half || die "the session of a missing worktree is left"
  ok "$TOOL" new half
  git -C "$TOOL" worktree remove --force "$TOOL.worktrees/half"
  ok "$TOOL" rm half
  ! branch "$TOOL" half && ! session tool-half || die "a branch or session without its worktree is left"
  fails 3 "There is no worktree, branch or session half" "$TOOL" rm half
  is "$OUT" "not-found	half	There is no worktree, branch or session half" "the line of what is not there"
  pass "names with dashes, and what is left of a worktree"

  # --dry-run changes nothing; one refusal does not stop the others
  ok "$ACME" new one
  ok "$ACME" new two
  : > "$HOME/hooks.log"
  touch "$ACME.worktrees/one/unsaved"
  run "$ACME" rm one two --dry-run
  is "$CODE:$OUT" "4:refused	one	uncommitted or untracked files
would-remove	two	$ACME.worktrees/two" "--dry-run"
  is "$(hooks)" "" "hooks of --dry-run"
  stays "$ACME.worktrees/two" "$ACME" two "--dry-run"
  run "$ACME" rm nosuch one two --json
  is "$CODE:$(json 'map(.status) | join(" ")')" "4:not-found refused removed" "several"
  ok "$ACME" rm one --force
  gone "$ACME.worktrees/one" "$ACME" one "--force"
  # The tmux server restarts during a hook, and gives the id of the worktree's
  # session to somebody else's
  tmux kill-server
  ok "$ACME" new again
  where="$(tmux display-message -p -t =acme-again: '#{session_id}')"
  cat >> "$CONFIG" << 'CONFIG'
PROJECT_1_WT_STOP='tmux kill-server; for n in 1 2 3 4 5 6 7 8 9; do tmux new-session -d -s precious -c ~ && break; sleep 0.2; done'
CONFIG
  ok "$ACME" rm again
  session precious || die "rm closed the session of somebody else"
  is "$(tmux display-message -p -t =precious: '#{session_id}')" "$where" "the id given again, without which this proves nothing"
  fails 2 "Give the branch" "$ACME" rm
  fails 2 "--yes goes with --finished" "$ACME" rm x --yes
  pass "--dry-run, several at once, --force"
}

part_keeps() {
  local wt="$ACME.worktrees/keep" socket
  ok "$ACME" new keep
  echo work > "$wt/unsaved"
  : > "$HOME/hooks.log"
  fails 4 "only the user decides" "$ACME" rm keep
  git -C "$ACME" config status.showUntrackedFiles no # hides it from a plain status
  fails 4 "uncommitted or untracked files" "$ACME" rm keep
  rm "$wt/unsaved"
  is "$(hooks)" "" "hooks of a refused rm"
  # What WT_BEFORE_DONE writes counts too, and its failure stops also --force
  touch "$HOME/before-writes"
  fails 4 "uncommitted or untracked files" "$ACME" rm keep
  rm "$HOME/before-writes" "$wt/late"
  touch "$HOME/before-fails"
  fails 4 "WT_BEFORE_DONE failed" "$ACME" rm keep --force
  if hooks | grep -q '^stop'; then die "WT_STOP ran although WT_BEFORE_DONE failed"; fi
  rm "$HOME/before-fails"
  touch "$HOME/stop-fails"
  fails 4 "WT_STOP failed" "$ACME" rm keep --force
  rm "$HOME/stop-fails"
  stays "$wt" "$ACME" keep "a failing hook"
  session acme-keep || die "a refused rm closed the session"
  pass "unsaved files, also those of WT_BEFORE_DONE; a failing hook, also with --force"

  git -C "$ACME" worktree lock "$wt"
  fails 4 "worktree unlock" "$ACME" rm keep --force
  git -C "$ACME" worktree unlock "$wt"
  fails 4 "current folder is inside" "$wt" rm keep --force
  case "$ERR" in *"dev rm 'keep' -R '$ACME'"*) ;; *) die "the command for another folder is not named" ;; esac
  # In its session, as told by the pane; the one of the client, which looks at another, does not count
  tmux new-session -d -s looked-at -c "$HOME"
  socket="$(tmux display-message -p -t =looked-at: '#{socket_path},#{pid},#{session_id}' | tr -d '$')"
  export TMUX="$socket" TMUX_PANE
  TMUX_PANE="$(tmux display-message -p -t =acme-keep: '#{pane_id}')"
  fails 4 "runs in the tmux session of the worktree" "$ACME" rm keep --force
  unset TMUX TMUX_PANE
  git -C "$ACME" worktree add -q "$wt/node_modules/inner" -b inner
  fails 4 "Another worktree is inside" "$ACME" rm keep --force
  ok "$ACME" rm inner
  fails 4 "This is the main checkout" / rm "$ACME" --force
  fails 4 "checked out in the main repo" "$ACME" rm main --force
  git -C "$ACME" checkout -q -b elsewhere
  fails 4 "is the base branch" "$ACME" rm main --force
  stays "$wt" "$ACME" keep "the refusals"
  pass "locked, the current folder or session, a worktree inside, the main checkout, the base branch"

  # The folder says one branch, git another; plain folders; another repository there
  git -C "$wt" checkout -q -b switched
  fails 4 "it has: switched" "$ACME" rm keep --force
  git -C "$wt" checkout -q --detach
  fails 4 "it has: no branch" "$ACME" rm keep --force
  git -C "$wt" checkout -q keep
  mkdir "$ACME.worktrees/plain" "$HOME/plain"
  fails 4 "not a worktree of the repository" "$ACME" rm plain --force
  fails 4 "not a worktree of the repository" "$ACME" rm "$HOME/plain" -R acme --force
  fails 3 "No git repository at" / rm "$HOME/plain" --force
  fails 4 "not a worktree of the repository" "$TOOL" rm "$wt" -R tool --force
  fails 3 "has no worktree there" "$ACME" rm "$HOME/nothing" --force
  mv "$wt" "$HOME/moved"
  git init -q "$wt"
  fails 4 "no longer the worktree git knows" "$ACME" rm keep --force
  rm -rf "$wt"
  mv "$HOME/moved" "$wt"
  # A branch that begins with the folder's name is not another's
  ok "$ACME" new acme-shop
  fails 3 "There is no worktree, branch or session shop" "$ACME" rm shop
  stays "$wt" "$ACME" keep "the mismatches"
  tmux kill-session -t =acme-keep
  tmux new-session -d -s acme-keep -c "$TOOL"
  ok "$ACME" rm keep
  session acme-keep || die "the session of another repository was closed"
  case "$ERR" in *"acme-keep stays"*) ;; *) die "the session that stays is not named" ;; esac
  pass "another branch, a plain folder, another repository in its place, another's session"

  # .task/ outside every project, where no hook saves it
  ok "$SOLO" new t
  mkdir "$SOLO.worktrees/t/.task"
  fails 4 "its .task/, which nothing saves" "$SOLO" rm t
  ok "$SOLO" rm t --force
  gone "$SOLO.worktrees/t" "$SOLO" t "--force with .task/"
  ok "$ACME" new with-task
  mkdir "$ACME.worktrees/with-task/.task"
  ok "$ACME" rm with-task
  pass "a .task/ that nothing saves"
}

part_commits() {
  local wt="$TOOL.worktrees" tip origin="$TMP/origins/jane/tool.git"
  ok "$TOOL" new w
  commit "$wt/w"
  tip="$(git -C "$wt/w" rev-parse HEAD)"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm w
  # Pushed; then deleted on origin, which the remote-tracking branch does not show
  git -C "$wt/w" push -q origin w
  ok "$TOOL" rm w --dry-run
  git -C "$origin" update-ref -d refs/heads/w
  git -C "$TOOL" show-ref --verify --quiet refs/remotes/origin/w || die "no stale branch, so this proves nothing"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm w
  # A merged PR has it, also a squashed one that got one more commit on GitHub
  git -C "$origin" update-ref refs/pull/7/head "$(git -C "$origin" commit-tree "main^{tree}" -p "$tip" -m more)"
  merged w 7 "$(git -C "$origin" rev-parse refs/pull/7/head)"
  touch "$GH_DATA/fail"
  fails 4 "GitHub did not answer" "$TOOL" rm w
  rm "$GH_DATA/fail"
  ok "$TOOL" rm w --dry-run
  commit "$wt/w" "after the merge"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm w
  # Merged into main by somebody else, which this clone has not fetched yet
  tip="$(git -C "$wt/w" rev-parse HEAD)"
  git -C "$wt/w" push -q origin HEAD:refs/tmp/x
  git -C "$origin" update-ref refs/heads/main "$(git -C "$origin" commit-tree "$tip^{tree}" -p main -p "$tip" -m merge)"
  git -C "$origin" update-ref -d refs/tmp/x
  ok "$TOOL" rm w
  gone "$wt/w" "$TOOL" w "commits merged on origin"
  pass "commits on origin now, not once; in a merged PR; in a base not fetched yet"

  ok "$TOOL" new q
  commit "$wt/q"
  git -C "$TOOL" remote set-url origin https://github.com/no/where.git
  fails 4 "origin did not answer" "$TOOL" rm q
  git -C "$TOOL" remote set-url origin https://github.com/jane/tool.git
  # A review is the PR's own commits, also after more were pushed
  git -C "$origin" update-ref refs/pull/9/head "$(git -C "$origin" commit-tree "main^{tree}" -p main -m nine)"
  git -C "$TOOL" fetch -q origin refs/pull/9/head
  git -C "$TOOL" worktree add -q "$wt/review-9" -b review-9 FETCH_HEAD
  git -C "$origin" update-ref refs/pull/9/head "$(git -C "$origin" commit-tree "main^{tree}" -p refs/pull/9/head -m ten)"
  ok "$TOOL" rm review-9 --dry-run
  commit "$wt/review-9" mine
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm review-9
  # A commit made by WT_BEFORE_DONE while it runs
  ok "$TOOL" new late
  sed -i.bak "s/^WT_BEFORE_DONE=.*/WT_BEFORE_DONE='git commit -q --allow-empty -m late'/" "$CONFIG"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm late
  stays "$wt/late" "$TOOL" late "a commit during the hook"
  # Without a worktree the branch alone counts; without origin the base does
  git -C "$TOOL" branch alone "$(git -C "$TOOL" commit-tree "HEAD^{tree}" -p HEAD -m alone)"
  fails 4 "neither on origin nor in a merged PR" "$TOOL" rm alone
  git -C "$SOLO" remote remove origin
  ok "$SOLO" new s
  commit "$SOLO.worktrees/s"
  fails 4 "not in main, and the repository has no origin" "$SOLO" rm s
  git -C "$SOLO" merge -q s
  ok "$SOLO" rm s
  pass "a silent origin, reviews, a commit during the hook, a branch alone, no origin"
}

part_finished() {
  local wt="$ACME.worktrees" n pane
  for n in 1 2 3 4; do
    ok "$ACME" new "issue-$n"
    commit "$wt/issue-$n"
  done
  merged issue-1 11 "$(git -C "$ACME" rev-parse issue-1)"
  merged issue-3 13 "$(git -C "$ACME" rev-parse issue-3)"
  touch "$wt/issue-3/unsaved"
  merged issue-4 14 "$(git -C "$ACME" rev-parse issue-4)"
  commit "$wt/issue-4" "after the merge"
  git -C "$TMP/origins/Acme/core.git" update-ref refs/pull/14/head main
  for n in 5 6; do
    ok "$ACME" new "review-$n"
    commit "$wt/review-$n" "the PR's commit"
  done
  echo '{"state": "CLOSED"}' > "$GH_DATA/pr-5.json"
  echo '{"state": "OPEN"}' > "$GH_DATA/pr-6.json"
  # Merged, but no task, or not where dev puts one
  ok "$ACME" new feature
  merged feature 20 "$(git -C "$ACME" rev-parse feature)"
  git -C "$ACME" worktree add -q "$HOME/somewhere" -b issue-9
  merged issue-9 19 "$(git -C "$ACME" rev-parse issue-9)"
  local kept="kept	issue-2	no merged PR
kept	issue-3	uncommitted or untracked files
kept	issue-4	commits that are not in its merged PR
kept	review-6	its PR is open"
  ok "$ACME" rm --finished --dry-run
  is "$OUT" "$kept
would-remove	issue-1	$wt/issue-1
would-remove	review-5	$wt/review-5" "--finished --dry-run"
  run / rm --finished -R acme
  is "$CODE" 4 "--finished without --yes and a terminal"
  case "$OUT$ERR" in *would-remove*"needs --yes"*) ;; *) die "it does not name --yes and what it found" ;; esac
  touch "$GH_DATA/fail"
  fails 1 "GitHub did not answer" "$ACME" rm --finished --yes
  rm "$GH_DATA/fail"
  fails 2 "takes no --force" "$ACME" rm --finished --yes --force
  fails 2 "give no branch" "$ACME" rm --finished issue-1
  stays "$wt/issue-1" "$ACME" issue-1 "--finished that removes nothing"
  pass "what is finished and what is kept, with the reasons; nothing goes without a yes"

  # In a terminal it asks
  answer() {
    rm -f "$HOME/code"
    pane="$(tmux new-session -d -P -F '#{pane_id}' -s asks -c "$ACME" -e "PATH=$PATH" -e "GH_DATA=$GH_DATA" \
      'dev rm --finished; echo $? > ~/code')"
    for n in $(seq 50); do [[ "$(tmux capture-pane -p -t "$pane")" != *'[y/N]'* ]] || break; sleep 0.1; done
    tmux send-keys -t "$pane" "$1" Enter
    for n in $(seq 100); do [ ! -s "$HOME/code" ] || break; sleep 0.1; done
  }
  answer n
  is "$(cat "$HOME/code")" 4 "a no"
  stays "$wt/issue-1" "$ACME" issue-1 "a no"
  answer y
  is "$(cat "$HOME/code")" 0 "a yes"
  gone "$wt/issue-1" "$ACME" issue-1 "a merged task"
  gone "$wt/review-5" "$ACME" review-5 "the review of a closed PR"
  for n in issue-2 issue-3 issue-4 review-6 feature; do stays "$wt/$n" "$ACME" "$n" "--finished"; done
  stays "$HOME/somewhere" "$ACME" issue-9 "a worktree not named as a task"
  ok "$ACME" rm --finished --yes --json
  is "$(json 'map(.status) | unique | join(" ")')" kept "nothing left to remove"
  rm "$wt/issue-3/unsaved"
  git -C "$ACME" worktree lock "$wt/issue-3"
  fails 4 "locked" "$ACME" rm --finished --yes
  git -C "$ACME" worktree unlock "$wt/issue-3"
  ok "$ACME" rm --finished --yes
  gone "$wt/issue-3" "$ACME" issue-3 "--yes"
  # Also when only tasks are there to ask about
  ok "$ACME" rm review-6 --force
  touch "$GH_DATA/fail"
  fails 1 "GitHub did not answer about issue-2" "$ACME" rm --finished --yes
  pass "a yes in a terminal, or --yes, removes them and nothing else"
}

part_review() {
  local wt="$ACME.worktrees" origin="$TMP/origins/Acme/core.git" links="CLAUDE.md up dir"
  # A review of several PRs, marked in its worktree's own git config
  ok "$ACME" new review-61
  git -C "$ACME" config extensions.worktreeConfig true
  git -C "$wt/review-61" config --worktree dev.reviewPrs "61 62"
  for n in 61 62; do echo '{"state": "MERGED"}' > "$GH_DATA/pr-$n.json"; done
  echo '{"state": "OPEN"}' > "$GH_DATA/pr-62.json"
  ok "$ACME" ls
  is "$(cut -f 2 <<< "$OUT")" "prs:61+62" "the state of a review of several"
  ok "$ACME" ls --json
  is "$(json '.[0].prs | tojson')" "[61,62]" "the PRs in ls --json"
  ok "$ACME" rm --finished --yes
  is "$OUT" "kept	review-61	one of its PRs is open" "a review of which one PR is open"
  echo '{"state": "CLOSED"}' > "$GH_DATA/pr-62.json"
  ok "$ACME" rm --finished --yes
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
  bare new cron -R acme --json
  is "$CODE" 0 "dev new from a bare environment"
  is "$(json .session)" acme-cron "its session"
  is "$(cat "$HOME/env.log")" "from-secrets 0 ssh -o BatchMode=yes
no-input" "what a hook gets"
  # The tmux server it started hands its environment to every later session
  for n in GIT_TERMINAL_PROMPT GH_PROMPT_DISABLED GIT_SSH_COMMAND; do
    if tmux show-environment -g "$n" 2> /dev/null; then die "the tmux server got $n"; fi
  done
  [ -n "$(tmux show-environment -g HOME)" ] || die "the environment of the tmux server cannot be read, so this proves nothing"
  bare ls -R acme --json
  is "$(json length)" 1 "ls from a bare environment"
  bare rm cron -R acme --json
  is "$CODE:$(json '.[0].status')" "0:removed" "rm from a bare environment"
  case "$OUT$ERR" in *$'\033'*) die "colour without a terminal" ;; esac
  # In a git hook, whose environment names another repository
  GIT_DIR="$TOOL/.git" GIT_WORK_TREE="$TOOL" run "$ACME" new hooked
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
  ok "$ACME" new quiet
  [ ! -e "$TMP/switched" ] || die "dev new moved the tmux client"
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
  ok "$ACME" new w
  mkdir "$wt/sub" "$ACME/sub"

  ok "$wt" run
  is "$OUT" "$(printf '%s\t%s\t%s\n' app - 'show app' api 1 'show api' test - 'show test "$CI_TOKEN" $MODE' e2e - 'show e2e' \
    storybook - 'show storybook' install - 'show install' reinstall - 'show clean && show reinstall')" "the list"
  ok / run -R acme --json
  is "$(json '.[1] | [.name, .command, .port, .env, .path] | map(tostring) | join("|")')" "api|show api|1|MODE=ci LEVEL=2|$ACME" "one of the list"
  is "$(json 'map(select(.pretest == null).name) | join(" ")')" e2e "what has no PRETEST"
  is "$(json 'map(select(.env == null).name) | join(" ")')" "install reinstall" "what has no ENV"
  pass "the list of commands"

  # The folder: the top of the worktree one is in, or of the one -R names
  ok "$wt/sub" run app
  is "$OUT" "<app> $wt 2 unexported" "from a worktree"
  ok "$wt" run app -R acme
  is "$OUT" "<app> $wt 2 unexported" "from a worktree, by the project's name"
  ok "$ACME" run app --repo "$wt/sub"
  is "$OUT" "<app> $wt 2 unexported" "by the path of a worktree"
  ok "$ACME/sub" run app
  is "$OUT" "<app> $ACME 2 unexported" "from the main checkout"
  ok "$TOOL" run app -R acme
  is "$OUT" "<app> $ACME 2 unexported" "from another repository"
  ok "$ACME" run test -- --json 'a  b' -R x '$HOME;'
  is "$OUT" "<test><from secrets><--json><a  b><-R><x><\$HOME;> $ACME 2 unexported" "arguments, and a secret that is not exported"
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
  # serve <port> [stubborn|again|asks] — listen there for a minute at the most. A
  # stubborn one ignores TERM; "again" hands the port to a new process when it gets
  # one; "asks" calls dev stop --force, as an agent under a web terminal may
  cat > "$HOME/bin/serve" << 'SERVE'
#!/usr/bin/env perl
use IO::Socket::INET;
my $how = $ARGV[1] // '';
$SIG{TERM} = 'IGNORE' if $how eq 'stubborn';
$SIG{TERM} = sub { exit if fork; alarm 60 } if $how eq 'again';
my $s = IO::Socket::INET->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => $ARGV[0], ReuseAddr => 1) or die "port $ARGV[0]: $!\n";
if ($ARGV[0] == 0) { print $s->sockport, "\n"; exit }
alarm 60;
system('dev stop --force > ~/asks.out 2>&1; echo $? > ~/asks.code') if $how eq 'asks';
while (1) { my $c = $s->accept; close $c if $c }
SERVE
  # family <port> — a server under a parent, with a helper that has no port
  printf '%s\n' '#!/bin/sh' 'serve "$1" &' 'sleep 60 &' 'echo $! > ~/helper' 'wait' > "$HOME/bin/family"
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
  ok "$ACME" new a
  ok "$ACME" new b
  listener() { lsof -nP -t -i "TCP:$1" -sTCP:LISTEN 2> /dev/null || true; }
  up() { # <port> [<not this pid>] — wait for a listener
    for n in $(seq 50); do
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
  TZ=XXX-9 ok / stop -R "$a" --json # the time zone of the caller is no matter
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
  for n in $(seq 100); do [ ! -s "$HOME/asks.code" ] || break; sleep 0.1; done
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
  apart sleep 60 &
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

"part_$PART"
