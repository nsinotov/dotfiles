#!/bin/bash
# ===========================================
# Claude bell — when tools/claude-bell.sh rings and when it stays silent
# ===========================================
# Feeds the hook the JSON Claude Code sends and checks the answer. Uses its own
# HOME, so it touches nothing on the machine. Needs jq.
# Run by test/run.sh and test/macos-dry-run.sh, or on its own.

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BELL="$REPO/tools/claude-bell.sh"
HOME="$(mktemp -d)"
export HOME
unset XDG_STATE_HOME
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

shell_task='[{"id":"1","type":"shell","status":"running"}]'
agent_task='[{"id":"2","type":"subagent","status":"running"}]'
wakeup='[{"id":"3","schedule":"5 9 * * *","recurring":false}]'

# A finished turn rings once; the idle reminder a minute later adds nothing
expect ring   "turn finished" "$(stop a)"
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

echo "claude-bell: all checks passed"
