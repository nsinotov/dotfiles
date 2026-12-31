#!/bin/bash
# ===========================================
# Claude bell — when tools/claude-bell.sh rings and when it stays silent
# ===========================================
# Feeds the hook the JSON Claude Code sends and checks the answer. Uses its own
# HOME, so it touches nothing on the machine. Needs jq and git.
# Run by test/run.sh and test/macos-dry-run.sh, or on its own.

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BELL="$REPO/tools/claude-bell.sh"
HOME="$(mktemp -d)"
export HOME
unset XDG_STATE_HOME CLAUDE_JOB_DIR CLAUDE_PROJECT_DIR SYSTEM JOB DIR
trap 'rm -rf "$HOME"' EXIT

# expect <ring|silent> <what happens> <hook input>
expect() {
  local out got=silent
  out="$(printf '%s' "$3" | "$BELL")" || { echo "FAIL: hook failed: $2" >&2; exit 1; }
  if [ -n "$out" ]; then
    [ "$(printf '%s' "$out" | jq -j '.terminalSequence')" = $'\a' ] ||
      { echo "FAIL: not a bell: $2" >&2; exit 1; }
    got=ring
  fi
  [ "$got" = "$1" ] || { echo "FAIL: expected $1, got $got: $2" >&2; exit 1; }
}

# stop <session> [background_tasks] [session_crons]
stop() {
  printf '{"hook_event_name":"Stop","session_id":"%s","background_tasks":%s,"session_crons":%s}' \
    "$1" "${2:-[]}" "${3:-[]}"
}

# notify <session> <notification_type>
notify() {
  printf '{"hook_event_name":"Notification","session_id":"%s","notification_type":"%s"}' "$1" "$2"
}

# failure <session>
failure() { printf '{"hook_event_name":"StopFailure","session_id":"%s","error":"rate_limit"}' "$1"; }

shell_task='[{"id":"1","type":"shell","status":"running"}]'
agent_task='[{"id":"2","type":"subagent","status":"running"}]'
wakeup='[{"id":"3","schedule":"5 9 * * *","recurring":false}]'

# A finished turn rings once; the idle reminder a minute later adds nothing
expect ring   "turn finished" "$(stop a)"
# The error is on the screen, as before the hook knew of it
expect silent "turn ended by an error of the API" "$(failure a)"
expect silent "idle reminder after a bell" "$(notify a idle_prompt)"

# Background work will wake Claude up by itself
expect silent "paused for a subagent" "$(stop b "$agent_task")"
expect ring   "turn finished after the subagent" "$(stop b)"
expect silent "idle reminder after that bell" "$(notify b idle_prompt)"
expect silent "paused for a scheduled wakeup" "$(stop c '[]' "$wakeup")"

# A dev server never ends: the idle reminder rings instead, and only once
expect silent "turn finished, shell task still running" "$(stop d "$shell_task")"
expect silent "idle reminder of another session" "$(notify a idle_prompt)"
expect ring   "idle reminder after a silent stop" "$(notify d idle_prompt)"
expect silent "second idle reminder" "$(notify d idle_prompt)"

# Notifications: only the ones that need an answer or a look
for type in permission_prompt elicitation_dialog elicitation_url_dialog agent_needs_input \
  agent_completed quota_auto_resume_stale quota_auto_resume_disabled; do
  expect ring "$type" "$(notify e "$type")"
done
for type in auth_success elicitation_complete elicitation_response quota_auto_resume_fired \
  plugin_notification; do
  expect silent "$type" "$(notify e "$type")"
done

# Older Claude Code versions send neither the task lists nor a type
expect ring "stop without task lists" '{"hook_event_name":"Stop","session_id":"f"}'
expect ring "notification without a type" '{"hook_event_name":"Notification","session_id":"f"}'
expect ring "input that is not JSON" 'not json'

# ------------------------------------
# The notification of a background session that dev started
# ------------------------------------
# Stand-ins for the programs that show it, and for ps, which lists who has a session open
mkdir -p "$HOME/bin" "$HOME/repo"
for tool in osascript notify-send; do
  printf '#!/bin/sh\nfor arg; do last="$before" before="$arg"; done\necho "%s|$last|$before" >> "$HOME/told"\n' "$tool" > "$HOME/bin/$tool"
done
printf '#!/bin/sh\necho "$SYSTEM"\n' > "$HOME/bin/uname"
printf '#!/bin/sh\ncat "$HOME/processes"\n' > "$HOME/bin/ps"
chmod +x "$HOME/bin/"*
: > "$HOME/processes"
PATH="$HOME/bin:$PATH"
git init -q "$HOME/repo"
git -C "$HOME/repo" -c user.name=CI -c user.email=ci@example.com commit -q --allow-empty -m init
git -C "$HOME/repo" worktree add -q -b issue-26 "$HOME/wt"
mkdir -p "$HOME/repo/.git/dev" "$HOME/wt/sub" "$HOME/elsewhere"
note="$HOME/repo/.git/dev/agent-issue-26"
printf '%s\n' name-x 1a2b3c4d id - - "$HOME/wt" 26 claude 'acme: issue-26' > "$note"

# told <expected> <what happens> <hook input> — what the notifier got, in a session with
# the variables of a background one
told() {
  local got
  rm -f "$HOME/told"
  printf '%s' "$3" | SYSTEM="${SYSTEM:-Darwin}" CLAUDE_JOB_DIR="/x/jobs/${JOB:-1a2b3c4d}" \
    CLAUDE_PROJECT_DIR="${DIR:-$HOME/wt}" "$BELL" > /dev/null
  got="$(cat "$HOME/told" 2> /dev/null || true)"
  [ "$got" = "$1" ] || { echo "FAIL: expected '$1', got '$got': $2" >&2; exit 1; }
}
ended='osascript|acme: issue-26|The agent has ended its turn'
asks='osascript|acme: issue-26|The agent waits for your answer'
told "$ended" "a turn ended" "$(stop g)"
told "" "the idle reminder after it" "$(notify g idle_prompt)"
touch -t 200102030405 "$note"
told 'osascript|acme: issue-26|The agent has stopped with an error' "an error of the API" "$(failure g)"
[ "$note" -nt "$BELL" ] || { echo "FAIL: the note does not tell that the session was alive" >&2; exit 1; }
told "$asks" "a permission or a question with options" "$(notify g permission_prompt)"
told "" "background work runs" "$(stop h "$agent_task")"
told "$ended" "idle a minute after a silent stop" "$(notify h idle_prompt)"
DIR="$HOME/wt/sub" told "$ended" "from a folder inside" "$(stop g)"
SYSTEM=Linux told "${ended/osascript/notify-send}" "on Linux" "$(stop g)"
JOB=99999999 told "" "a background session that dev did not start" "$(stop g)"
DIR="$HOME/elsewhere" told "" "outside every repository" "$(stop g)"
echo "/usr/bin/claude attach 1a2b3c4d" > "$HOME/processes"
told "" "the conversation is open" "$(stop g)"
echo "/usr/bin/claude attach 55555555" > "$HOME/processes"
told "$ended" "another conversation is open" "$(stop g)"
rm -f "$HOME/told"
expect ring "a turn ended in a terminal" "$(stop g)"
[ ! -e "$HOME/told" ] || { echo "FAIL: a session in a terminal sent a notification" >&2; exit 1; }

echo "claude-bell: all checks passed"
