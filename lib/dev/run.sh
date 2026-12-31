# shellcheck shell=bash
# Sourced by tools/dev — the project's own commands, and the ports of its servers

# The names of dev run: each is a setting PROJECT_<N>_<NAME>. Only the first two
# are servers with a port, and only these are stopped by dev stop
DEV_RUN_NAMES="app api test e2e storybook install reinstall"

# dev_run_key <name> — app -> APP
dev_run_key() { printf '%s\n' "$1" | LC_ALL=C tr '[:lower:]' '[:upper:]'; }

# ----
# dev_run_set <name> — set RUN_CMD, RUN_PORTS, RUN_PRE and RUN_ENV from the
# project's settings; status 1 when it has no such command. PRETEST goes before
# whatever runs code of the branch, but not before e2e; ENV is not for installs.
dev_run_set() {
  RUN_CMD="" RUN_PORTS="" RUN_PRE="" RUN_ENV=""
  [ -n "$S_COMMANDS" ] || return 1
  RUN_CMD="$(dev_block "$S_COMMANDS" "$(dev_run_key "$1")")"
  [ -n "$RUN_CMD" ] || return 1
  case "$1" in app | api) RUN_PORTS="$(dev_block "$S_COMMANDS" "$(dev_run_key "$1")_PORT")" ;; esac
  case "$1" in e2e) ;; *) RUN_PRE="$(dev_block "$S_COMMANDS" PRETEST)" ;; esac
  case "$1" in install | reinstall) ;; *) RUN_ENV="$(dev_block "$S_COMMANDS" ENV)" ;; esac
}

# ----
# dev_run_place — set RUN_DIR, the top of the checkout to work in: the worktree of
# the current folder, or the main checkout
dev_run_place() {
  RUN_DIR="$(git rev-parse --show-toplevel)" || dev_die 1 "git cannot read the checkout" "$(pwd)"
  # git's own folder of this checkout: what is noted there goes with the worktree
  RUN_GIT="$(git -C "$RUN_DIR" rev-parse --absolute-git-dir)" || dev_die 1 "git cannot read the checkout" "$RUN_DIR"
}

# dev_run_none — say that the repository has no commands, and how it gets them
dev_run_none() {
  dev_say "This repository has no commands in config.sh" "$DEV_MAIN" \
    "Set them in $CONFIG_FILE, in the project whose PROJECT_<N>_WT_REPO is this folder:" \
    "PROJECT_<N>_APP, _API, _TEST, _E2E, _STORYBOOK, _INSTALL or _REINSTALL"
}

# ----
# dev_run_file <name> — the note about the server of this checkout that dev run
# started last: the first process of its group, as dev_process writes it
dev_run_file() { printf '%s\n' "$RUN_GIT/dev/run-$S_NAME-$1"; }

# dev_lsof <args> — macOS has it in a folder that launchd and cron don't search
dev_lsof() { (PATH="$PATH:/usr/sbin" && exec lsof "$@") 2> /dev/null; }

# dev_folder_of <pid> — the folder a process works in. lsof writes unusual
# characters as \x.., which %b reads
dev_folder_of() { printf '%b\n' "$(dev_lsof -a -p "$1" -d cwd -Fn | sed -n 's/^n//p')"; }

# ----
# What dev may end. A fault here once ended nearly every program of a machine, so
# nothing is found by a walk over the parents and children of processes. There are
# two ways only:
#   dev run starts a server in a process group of its own and notes its first
#   process; dev stop signals that group, once dev_may_end has seen its processes
#   --force signals a listener that was named, itself alone

# dev_ps — a line for each process: pid, parent, group, user, age in seconds.
# Those that have ended and wait for their parent are left out
dev_ps() {
  LC_ALL=C ps -A -o pid= -o ppid= -o pgid= -o uid= -o stat= -o etime= | awk '
    $5 !~ /Z/ {
      n = split($6, t, /[-:]/)
      print $1, $2, $3, $4, t[n] + 60 * t[n - 1] + 3600 * t[n - 2] + 86400 * t[n - 3]
    }'
}

# dev_group <note> — the processes in the group of the server that dev run noted;
# none when its first process has ended, as nothing else proves whose a group is, and
# none for a note without the time that process started
dev_group() {
  case "$1" in [1-9]*.*[0-9]*) ;; *) return 0 ;; esac
  [ "$1" = "$(dev_process "${1%%.*}")" ] || return 0
  dev_ps | awk -v group="${1%%.*}" '$3 == group { print $1 }'
}

# dev_may_end <pids> [<first>] — status 1 when one of them is process 0 or 1, this
# dev or one it runs under, another user's, or older than the first of its group
# (by more than the second that two readings of a clock may differ); also when ps
# doesn't even show this dev, as then it proves nothing
dev_may_end() {
  # shellcheck disable=SC2116,SC2086  # one line: awk takes no line break here
  dev_ps | awk -v pids="$(echo $1)" -v first="${2:-}" -v me="$$" -v user="$(id -u)" '
    { up[$1] = $2; uid[$1] = $4; age[$1] = $5 }
    END {
      if (!(me in up)) exit 1
      for (p = me; (p in up) && !(p in above); p = up[p]) above[p] = 1
      n = split(pids, list, " ")
      for (i = 1; i <= n; i++) {
        p = list[i]
        if (p !~ /^[1-9][0-9]*$/ || p == 1 || (p in above)) exit 1
        if ((p in uid) && uid[p] != user) exit 1
        if (first != "" && (p in age) && (first in age) && age[p] > age[first] + 1) exit 1
      }
    }'
}

# ----
# dev_servers <name> <ports> — who runs the server of this checkout, or holds its
# ports. RUN_OWN gets the pids of what dev run started here, RUN_NOTE its note.
# RUN_UNSURE gets them instead when one of them is not to be ended.
# RUN_OTHER gets the other listeners, a line for a message each, RUN_OTHER_PIDS
# their pids. RUN_HIDDEN gets the ports that answer though no listener is seen:
# a container, or a process of another user
dev_servers() {
  local port pid pids dir
  RUN_OWN="" RUN_UNSURE="" RUN_OTHER="" RUN_OTHER_PIDS="" RUN_HIDDEN=""
  RUN_NOTE="$(cat "$(dev_run_file "$1")" 2> /dev/null)"
  RUN_OWN="$(dev_group "$RUN_NOTE" | xargs)"
  if [ -n "$RUN_OWN" ] && ! dev_may_end "$RUN_OWN" "${RUN_NOTE%%.*}"; then
    RUN_UNSURE="$RUN_OWN" RUN_OWN=""
  fi
  for port in $2; do
    pids="$(dev_lsof -nP -t -i "TCP:$port" -sTCP:LISTEN)"
    if [ -z "$pids" ] && { (exec 3<> "/dev/tcp/127.0.0.1/$port") || (exec 3<> "/dev/tcp/::1/$port"); } 2> /dev/null; then
      RUN_HIDDEN="$RUN_HIDDEN $port"
    fi
    for pid in $pids; do
      case " $RUN_OWN $RUN_OTHER_PIDS " in *" $pid "*) continue ;; esac
      dir="$(dev_folder_of "$pid")"
      RUN_OTHER_PIDS="$RUN_OTHER_PIDS $pid"
      RUN_OTHER="${RUN_OTHER:+$RUN_OTHER$'\n'}port $port: $(basename -- "$(ps -o comm= -p "$pid")") (process $pid) in ${dir:-an unknown folder}"
    done
  done
}

# dev_servers_after <name> <ports> — the same after something was ended: a process
# that the server had put in another group may take a moment to follow it
dev_servers_after() {
  local tries=0
  dev_servers "$1" "$2"
  while [ -n "$RUN_OTHER$RUN_HIDDEN" ] && [ "$tries" -lt 10 ]; do
    tries=$((tries + 1))
    sleep 0.2
    dev_servers "$1" "$2"
  done
}

# dev_alive <pid> — still running; one that has ended and waits for its parent is not
dev_alive() { case "$(ps -o stat= -p "$1" 2> /dev/null)" in '' | *Z*) return 1 ;; esac; }

# dev_left <processes as dev_process writes them> — those still running. The start
# time tells each from a later process with the same number
dev_left() {
  local id
  for id in $1; do
    if dev_alive "${id%%.*}" && [ "$id" = "$(dev_process "${id%%.*}")" ]; then printf '%s\n' "$id"; fi
  done
}

# dev_gone <processes> [<group>] — wait until they have ended, and the group is
# empty; status 1 after five seconds
dev_gone() {
  local tries=0
  while [ "$tries" -lt 25 ]; do
    if [ -z "$(dev_left "$1")" ]; then
      [ -n "${2:-}" ] && dev_ps | awk -v group="$2" '$3 == group { hit = 1 } END { exit !hit }' || return 0
    fi
    tries=$((tries + 1))
    sleep 0.2
  done
  return 1
}

# ----
# dev_end_group — end the group of the server that dev_servers found, by force
# after five seconds; status 1 when some of it is left. A group's number is not
# given out again while one of its processes lives, so one of those seen before
# proves that it is still the same group
dev_end_group() {
  local group="${RUN_NOTE%%.*}" pid ids=""
  # To "kill", group 0 is the caller's own and 1 is every process there is
  case "$group" in '' | 0* | 1 | *[!0-9]*) return 1 ;; esac
  for pid in $RUN_OWN; do ids="$ids $(dev_process "$pid")"; done
  kill -s TERM -- "-$group" 2> /dev/null
  ! dev_gone "$ids" "$group" || return 0
  [ -n "$(dev_left "$ids")" ] || return 1
  kill -s KILL -- "-$group" 2> /dev/null
  dev_gone "$ids" "$group"
}

# dev_end_listeners — end each of RUN_OTHER_PIDS, itself alone, by force after five
# seconds; status 1 when one is left
dev_end_listeners() {
  local pid id ids="" code=0
  for pid in $RUN_OTHER_PIDS; do
    if ! dev_may_end "$pid"; then
      dev_say "Process $pid is not ended: this dev runs under it, or it is another user's"
      code=1
      continue
    fi
    ids="$ids $(dev_process "$pid")"
    kill -s TERM "$pid" 2> /dev/null
  done
  dev_gone "$ids" && return "$code"
  for id in $(dev_left "$ids"); do kill -s KILL "${id%%.*}" 2> /dev/null; done
  dev_gone "$ids" && return "$code"
}

# dev_run_unsure <name> — say that the noted server is not touched
dev_run_unsure() {
  dev_say "The server that dev run noted as $1 is not ended: process $RUN_UNSURE" \
    "Among them is one this dev runs under, one of another user, or one older than the server"
}

# dev_run_lock — one dev at a time looks at the servers of a checkout and changes
# them. No branch has a colon in its name
dev_run_lock() { dev_lock "run:${RUN_GIT##*/}"; }

# ----
# dev_run_left <worktree> [end] — before a worktree is removed: the servers dev run has
# started there, which would go on in a folder that is gone and keep their ports. Names
# them, and refuses when one may not be ended; with "end" it ends them, with "keep"
# (dev pause) it only says that they go on
dev_run_left() {
  local file
  [ -d "$1" ] || return 0
  RUN_GIT="$(git -C "$1" rev-parse --absolute-git-dir)" || return 0
  for file in "$RUN_GIT"/dev/run-*; do
    [ -f "$file" ] || continue
    [ "${2:-}" != end ] || dev_run_lock
    RUN_NOTE="$(cat "$file")"
    RUN_OWN="$(dev_group "$RUN_NOTE" | xargs)"
    [ -n "$RUN_OWN" ] || continue
    if [ "${2:-}" = keep ]; then
      dev_say "The ${file##*-} that dev run started there keeps running (process $RUN_OWN). To stop it: dev stop -C $(dev_quote "$1")"
      continue
    fi
    if ! dev_may_end "$RUN_OWN" "${RUN_NOTE%%.*}"; then
      RUN_UNSURE="$RUN_OWN"
      dev_run_unsure "${file##*-}"
      dev_die 4 "The ${file##*-} that dev run started in this worktree still runs" "$1" "Nothing was removed"
    fi
    if [ -z "${2:-}" ]; then
      dev_say "The ${file##*-} that dev run started runs there, and is stopped by a removal (process $RUN_OWN)"
    else
      dev_say "Stopping the ${file##*-} of this worktree (process $RUN_OWN)"
      dev_end_group || dev_die 1 "The ${file##*-} of this worktree could not be stopped" "$1" "Nothing was removed"
    fi
  done
}

# ----
# dev_run_claim <name> — before the start of a server: stop the one that dev run
# started in this checkout, and refuse when somebody else has the port
dev_run_claim() {
  local line lines=() code=4
  dev_run_lock
  dev_servers "$1" "$RUN_PORTS"
  if [ -n "$RUN_UNSURE" ]; then
    dev_run_unsure "$1"
    dev_die 4 "Nothing was started or stopped"
  fi
  if [ -n "$RUN_OWN" ]; then
    dev_say "Stopping what runs as $1 already (process $RUN_OWN)"
    dev_end_group || dev_die 1 "$1 could not be stopped" "Nothing was started"
    code=1 # from here on something was changed
    dev_servers_after "$1" "$RUN_PORTS"
  fi
  [ -z "$RUN_HIDDEN" ] || dev_die $code "Port${RUN_HIDDEN} is taken by a process dev cannot see" \
    "It may be a container or belong to another user" "Nothing was started"
  [ -n "$RUN_OTHER" ] || return 0
  if [ "$OPT_force" != true ]; then
    while IFS= read -r line; do lines+=("$line"); done <<< "$RUN_OTHER"
    dev_die $code "The port of $1 is taken by something that dev run did not start here" "${lines[@]}" \
      "Nothing was started. If you started it, stop it the way you started it;" \
      "else only the user may decide to stop it here: --force"
  fi
  dev_say "Stopping who has the port of $1 (process $(echo $RUN_OTHER_PIDS))"
  dev_end_listeners || dev_die 1 "The port of $1 could not be freed" "Nothing was started"
  dev_servers_after "$1" "$RUN_PORTS"
  [ -z "$RUN_OTHER$RUN_HIDDEN" ] || dev_die 1 "Something took the port of $1 again" "${RUN_OTHER:-port$RUN_HIDDEN}" "Nothing was started"
}

# dev_run_pass <signal> — a signal to this dev goes on to the server's group
dev_run_pass() {
  RUN_SIGNAL="$1"
  [ -z "$RUN_GROUP" ] || kill -s "$1" -- "-$RUN_GROUP" 2> /dev/null
}

# ----
# dev_run_server <name> <args> — start it in a process group of its own, note the
# group under the lock, and wait for its end. At a prompt the user's shell has made
# such a group for this dev already, and given it the terminal: then the server takes
# the place of dev, and has the keyboard. Elsewhere bash makes the group, as it does for
# a background job while job control (set -m) is on; the shell of an agent has it
# off, so without this the group would be that of the agent. A background job
# may not read from the terminal, so that server gets no input
dev_run_server() {
  local file code signal
  file="$(dev_run_file "$1")"
  shift
  mkdir -p "${file%/*}" && : > "$file" || dev_die 1 "Cannot write $file" "Nothing was started"
  if [ "$DEV_TTY" = true ] && [ "$(ps -o pgid= -o tpgid= -p $$ | xargs)" = "$$ $$" ]; then
    dev_process $$ > "$file"
    dev_end
    trap - EXIT
    dev_run_start "$@"
  fi
  RUN_GROUP="" RUN_SIGNAL=""
  # shellcheck disable=SC2064  # the name of the signal is meant now
  for signal in INT TERM HUP; do trap "dev_run_pass $signal" "$signal"; done
  set -m
  (
    trap - EXIT # the lock is not this one's
    set +m      # its own children stay in the group
    dev_run_start "$@"
  ) < /dev/null &
  RUN_GROUP=$!
  set +m
  [ -z "$RUN_SIGNAL" ] || dev_run_pass "$RUN_SIGNAL"
  dev_process "$RUN_GROUP" > "$file" || rm -f "$file" # it has ended already
  dev_end
  trap - EXIT
  # A signal ends the wait, not yet the server
  while :; do
    RUN_SIGNAL=""
    wait "$RUN_GROUP" 2> /dev/null
    code=$?
    [ -n "$RUN_SIGNAL" ] || break
  done
  RUN_GROUP=""
  exit "$code"
}

# ----
# dev_run_start <args> — PRETEST, then the command with the arguments after it,
# in this shell, where all of config.sh and .secrets is known. One program takes
# the place of the shell, so that a signal reaches it; bash would keep it waiting
# until the program ends. A line with more in it stays under bash
dev_run_start() {
  local line="$RUN_CMD" take="" code
  cd "$RUN_DIR" || dev_die 1 "Cannot enter $RUN_DIR"
  [ -z "$RUN_ENV" ] || line="env $RUN_ENV $line"
  dev_say "In $RUN_DIR: $RUN_CMD"
  set +u +o pipefail
  if [ -n "$RUN_PRE" ]; then
    eval "$RUN_PRE" || {
      code=$?
      dev_say "PRETEST failed, so nothing was started" "$RUN_PRE"
      exit $code
    }
  fi
  case "$line" in
    *[\;\&\|\(\)\{\}\`$'\n']*) ;;
    *) [ "$(type -t "${line%% *}")" != file ] || take="exec " ;;
  esac
  eval "$take$line \"\$@\""
  exit $?
}

# dev_run_list — a line for each command: name, port, command, tabs between
dev_run_list() {
  local name out=""
  for name in $DEV_RUN_NAMES; do
    dev_run_set "$name" || continue
    if [ "$OPT_json" = true ]; then
      out="$out$(jq -cn --arg name "$name" --arg command "$RUN_CMD" --arg port "$RUN_PORTS" --arg pretest "$RUN_PRE" --arg env "$RUN_ENV" --arg path "$RUN_DIR" '
        def value: if . == "" then null else . end;
        {name: $name, command: $command, port: ($port | value | tonumber? // .), pretest: ($pretest | value), env: ($env | value), path: $path}')"$'\n'
    else
      out="$out$name"$'\t'"${RUN_PORTS:--}"$'\t'"$RUN_CMD"$'\n'
    fi
  done
  [ -n "$out" ] || dev_run_none
  if [ "$OPT_json" = true ]; then printf '%s' "$out" | jq -s .; else printf '%s' "$out"; fi
}

# ----
# dev run [<name> [--force] [-- args]] — its exit code is that of the command
dev_cmd_run() {
  local name opts=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    opts+=("$1")
    shift
  done
  [ $# -eq 0 ] || shift
  dev_options force "" ${opts[@]+"${opts[@]}"}
  name="${ARGS[0]:-}"
  [ ${#ARGS[@]} -le 1 ] || dev_usage "Give one name; arguments of the command go after --"
  case "$name" in '' | app | api | test | e2e | storybook | install | reinstall) ;; *) dev_usage "Unknown name: $name" "The names: $DEV_RUN_NAMES" ;; esac
  if [ -z "$name" ]; then
    [ $# -eq 0 ] || dev_usage "Give a name before --"
  elif [ "$OPT_json" = true ]; then
    dev_usage "--json is for the list, without a name; stdout is that of the command"
  fi
  dev_repo
  dev_run_place
  if [ -z "$name" ]; then
    dev_run_list
    return
  fi
  if ! dev_run_set "$name"; then
    [ -n "$S_COMMANDS" ] || {
      dev_run_none
      exit 3
    }
    dev_die 3 "The project $S_NAME has no $name" "Set PROJECT_${S_COMMANDS}_$(dev_run_key "$name") in $CONFIG_FILE" "dev run lists what there is"
  fi
  case "$name" in
    app | api)
      dev_run_claim "$name"
      dev_run_server "$name" "$@"
      ;;
  esac
  dev_run_start "$@"
}

# dev_run_orphans <name> — name what may be left of a server whose first process has ended
dev_run_orphans() {
  local group="${RUN_NOTE%%.*}" pids
  case "$group" in '' | *[!0-9]*) return 0 ;; esac
  ! dev_alive "$group" || return 0
  pids="$(dev_ps | awk -v group="$group" '$3 == group { print $1 }' | xargs)"
  [ -z "$pids" ] || dev_say "The first process of $1 has ended, and others are in the group it had: process $pids" \
    "dev cannot prove that they belong to it, so they stay. Look at them: ps -p ${pids// /,}"
}

# ----
# dev stop [--force] — a line for app and api each: name, status, processes, tabs
# between. A port that others hold is no failure: nothing of this checkout runs
dev_cmd_stop() {
  local name status pids line code=0 out="" found=false
  dev_options force "" "$@"
  [ ${#ARGS[@]} -eq 0 ] || dev_usage "stop takes no arguments; it stops app and api"
  dev_repo
  dev_run_place
  for name in app api; do
    dev_run_set "$name" || continue
    [ "$found" = true ] || dev_run_lock
    found=true
    dev_servers "$name" "$RUN_PORTS"
    pids="$RUN_OWN" status=not-running
    [ -n "$RUN_OWN$RUN_UNSURE" ] || dev_run_orphans "$name"
    if [ -n "$RUN_OWN" ]; then
      status=stopped
      dev_end_group || status=failed
      dev_servers_after "$name" "$RUN_PORTS"
    fi
    if [ "$OPT_force" = true ] && [ -n "$RUN_OTHER_PIDS" ]; then
      pids="$pids $RUN_OTHER_PIDS"
      [ "$status" = failed ] || status=stopped
      dev_end_listeners || status=failed
      dev_servers_after "$name" "$RUN_PORTS"
      [ -z "$RUN_OTHER" ] || status=failed
    fi
    pids="$(echo $pids)"
    [ "$status" != failed ] || dev_say "$name could not be stopped, or something started it again"
    if [ -n "$RUN_UNSURE" ]; then
      status=failed
      dev_run_unsure "$name"
    fi
    [ "$status" != failed ] || code=1
    if [ -n "$RUN_OTHER" ]; then
      while IFS= read -r line; do dev_say "Not in the group of a server that dev run started here, still there: $line"; done <<< "$RUN_OTHER"
      [ "$OPT_force" = true ] || dev_say "Only the user may decide to stop that from here: --force"
    fi
    [ -z "$RUN_HIDDEN" ] || dev_say "Port$RUN_HIDDEN is still taken by a process dev cannot see" "It may be a container or belong to another user"
    if [ "$OPT_json" = true ]; then
      out="$out$(jq -cn --arg name "$name" --arg status "$status" --arg pids "$pids" --arg others "$RUN_OTHER" --arg path "$RUN_DIR" '
        {name: $name, status: $status, path: $path, pids: ($pids | split(" ") | map(tonumber)), others: ($others | split("\n"))}')"$'\n'
    else
      out="$out$name"$'\t'"$status"$'\t'"${pids:--}"$'\n'
    fi
  done
  [ "$found" = true ] || dev_say "No app and no api of this repository is set in config.sh, so there is nothing to stop" "$DEV_MAIN"
  if [ "$OPT_json" = true ]; then printf '%s' "$out" | jq -s .; else printf '%s' "$out"; fi
  return $code
}
