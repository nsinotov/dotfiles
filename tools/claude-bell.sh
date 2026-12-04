#!/bin/sh
# Claude Code hook: ring the terminal bell.
# install.sh registers this script as a Stop and a Notification hook in each
# Claude account's settings.json (CLAUDE_BELL=false opts out), so the bell
# rings when Claude finishes a turn or waits for a permission or an answer.
# Inside tmux the bell marks the window, and the status bar lists the sessions
# that have a marked window (see tmux/.tmux.conf).
#
# A hook has no terminal of its own: it returns the sequence, and Claude Code
# writes it to its terminal (https://code.claude.com/docs/en/hooks).

printf '%s' '{"terminalSequence":"\u0007"}'
