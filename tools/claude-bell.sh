#!/bin/sh
# Claude Code hook: ring the terminal bell when Claude needs you, or send a system
# notification from a background session that dev started.
# install.sh registers this script as a Stop, a StopFailure and a Notification hook in
# each Claude account's settings.json (CLAUDE_BELL=false opts out).
# Inside tmux the bell marks the window, and the status bar lists the sessions
# that have a marked window (see tmux/.tmux.conf).
#
# Rings when:
#   - a turn ends and nothing is left that would wake Claude up by itself;
#   - Claude asks for a permission or an answer;
#   - a turn ended silently (background work was running) and Claude is still
#     idle a minute later, e.g. because a dev server never finishes.
# Without jq it cannot tell these apart and rings every time.
#
# A background session has no terminal, so nobody would hear the bell. One that dev
# started (lib/dev/background.sh) sends a notification at the same moments, with the
# project and the task and never what Claude says; not while its conversation is open.
# It also sends one when an error of the API ends the turn (StopFailure), such as a limit
# of the account; in a terminal, where the error is on the screen, nothing rings then.
#
# A hook has no terminal of its own: it returns the sequence, and Claude Code
# writes it to its terminal (https://code.claude.com/docs/en/hooks).

# The note of dev for this session holds its id in the second line and its title in the
# last one. Prints the title; nothing for a session that is not dev's. The time of the
# note tells dev when the session was last seen alive
title() {
  dir="$(cd "${CLAUDE_PROJECT_DIR:-.}" 2> /dev/null && cd "$(git rev-parse --git-common-dir 2> /dev/null)" 2> /dev/null && pwd)" || return 0
  for note in "$dir"/dev/agent-*; do
    [ -f "$note" ] && [ "$(sed -n 2p "$note")" = "$1" ] || continue
    touch -c "$note"
    sed -n '$p' "$note"
    return 0
  done
}

# tell <text> — the notification of a background session of dev
tell() {
  job="${CLAUDE_JOB_DIR##*/}"
  title="$(title "$job")"
  [ -n "$title" ] || return 0
  # Claude does not say in the hook whether somebody looks at the session. One opened
  # from Claude's own list is not seen here
  ! ps -A -o args= | WORDS="attach $job" awk 'index($0, ENVIRON["WORDS"]) { hit = 1 } END { exit !hit }' || return 0
  if [ "$(uname)" = Darwin ]; then
    osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' "$title" "$1"
  else
    notify-send "$title" "$1"
  fi > /dev/null 2>&1
}

ring() {
  if [ -n "${CLAUDE_JOB_DIR:-}" ]; then
    case "${event:-}:${type:-}" in
      StopFailure:*) tell "The agent has stopped with an error" ;;
      Stop:* | *:idle_prompt | *:agent_completed) tell "The agent has ended its turn" ;;
      *) tell "The agent waits for your answer" ;;
    esac
  fi
  printf '%s' '{"terminalSequence":"\u0007"}'
  exit 0
}

# Event, notification type, session and the number of background tasks and
# scheduled wakeups; "-" stands for a missing value
[ -t 0 ] && ring
fields="$(jq -r '[
    .hook_event_name // "-", .notification_type // "-", .session_id // "-",
    ((.background_tasks // []) + (.session_crons // []) | length)
  ] | map(tostring) | join(" ")' 2> /dev/null)" || ring
read -r event type session pending << EOF
$fields
EOF

# The session id becomes a file name
case "$session" in
  *[!A-Za-z0-9_-]*) ring ;;
esac

# One empty file per session whose last turn ended without a bell
silent_dir="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/claude-bell"
silent="$silent_dir/$session"

case "$event:$type" in
  StopFailure:*)
    [ -n "${CLAUDE_JOB_DIR:-}" ] || exit 0
    rm -f "$silent"
    ring
    ;;
  Stop:*)
    if [ "$pending" -gt 0 ]; then
      # Without the note nothing would ring later, so ring now
      mkdir -p "$silent_dir" && : > "$silent" || ring
      # Sessions that were closed while waiting leave their file behind
      find "$silent_dir" -type f -mtime +7 -exec rm -f {} + 2> /dev/null
      exit 0
    fi
    rm -f "$silent"
    ring
    ;;
  Notification:idle_prompt)
    # Sent a minute after every turn; news only when that turn did not ring
    [ -e "$silent" ] || exit 0
    rm -f "$silent"
    ring
    ;;
  Notification:permission_prompt | Notification:elicitation_dialog | \
    Notification:elicitation_url_dialog | Notification:agent_needs_input | \
    Notification:agent_completed | Notification:quota_auto_resume_stale | \
    Notification:quota_auto_resume_disabled | Notification:-)
    ring
    ;;
  Notification:*) exit 0 ;;
esac
ring
