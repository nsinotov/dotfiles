#!/bin/sh
# Claude Code hook: ring the terminal bell when Claude needs you.
# install.sh registers this script as a Stop and a Notification hook in each
# Claude account's settings.json (CLAUDE_BELL=false opts out).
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
# A hook has no terminal of its own: it returns the sequence, and Claude Code
# writes it to its terminal (https://code.claude.com/docs/en/hooks).

ring() {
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
