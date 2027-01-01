# shellcheck shell=bash
# Sourced by tools/dev — messages, exit codes, options and the lock

# ----
# dev_say <line>... — a message on stderr: the first line after "dev: ", the
# others below it. stdout is only for the result
dev_say() {
  printf 'dev: %s\n' "$1" >&2
  shift
  [ $# -eq 0 ] || printf '  %s\n' "$@" >&2
}

# ----
# dev_die <exit code> <line>... — say it and stop. Exit codes: 1 failed, 2 wrong
# usage, 3 not found or ambiguous, 4 refused (nothing was changed). Where a
# command goes on with its other arguments, DEV_RESULT adds the line of this one;
# else with --json the error is the result (dev_end prints it)
DEV_RESULT=dev_rm_result
dev_die() {
  local code="$1"
  shift
  dev_say "$@"
  if [ -n "${DEV_RM_ARG:-}" ]; then
    case "$code" in
      3) "$DEV_RESULT" not-found "$1" ;;
      4) "$DEV_RESULT" refused "$1" ;;
      *) "$DEV_RESULT" failed "$1" ;;
    esac
  elif [ -n "$DEV_ERROR" ]; then
    printf '%s\n' "$@" | jq -R -s --argjson code "$code" '
      split("\n") | map(select(. != "")) |
      {error: {code: $code, kind: ["failed", "usage", "not-found", "refused"][$code - 1], message: .[0], details: .[1:]}}' \
      > "$DEV_ERROR" 2> /dev/null ||
      printf '{"error": {"code": %s, "kind": null, "message": "see stderr; jq is needed for more", "details": []}}\n' "$code" > "$DEV_ERROR"
  fi
  exit "$code"
}
dev_usage() { dev_die 2 "$@" "See: dev help${DEV_COMMAND:+ $DEV_COMMAND}"; }

# dev_unlock — give the locks back
dev_unlock() {
  [ ${#DEV_LOCKS[@]} -eq 0 ] || rm -f "${DEV_LOCKS[@]}"
  DEV_LOCKS=()
}

# ----
# dev_end — at the exit of dev, and of a part of it that has a lock of its own: give the
# locks back, drop the prompt that no agent got, and print the error of --json. That
# comes through the file DEV_ERROR, as it may be found where stdout is not that of dev
dev_end() {
  dev_unlock
  [ "$BASH_SUBSHELL" = 0 ] || return 0
  [ -z "${T_PROMPT:-}" ] || rm -rf "$T_PROMPT"
  [ -z "${DEV_BG_CACHE:-}" ] || rm -rf "$DEV_BG_CACHE"
  [ -z "$DEV_ERROR" ] || cat "$DEV_ERROR"
  [ -z "$DEV_ERROR" ] || rm -f "$DEV_ERROR"
}

# ----
# dev_options <flags> <options with a value> [args...] — sort the arguments:
# --dry-run sets OPT_dry_run to true, --from x sets OPT_from, the rest goes to ARGS.
# Every command takes --json. Unknown or repeated options are errors: an agent that
# mistypes one must not get something else
dev_options() {
  local flags=" json $1 " values=" $2 " word name value given=" "
  shift 2
  ARGS=()
  for name in $flags $values; do printf -v "OPT_${name//-/_}" '%s' ""; done
  while [ $# -gt 0 ]; do
    word="$1"
    shift
    case "$word" in
      --)
        ARGS+=("$@")
        break
        ;;
      --?*) ;;
      -?*) dev_usage "Unknown option: $word" ;;
      *)
        ARGS+=("$word")
        continue
        ;;
    esac
    name="${word#--}"
    name="${name%%=*}"
    case "$given" in *" $name "*) dev_usage "Only one --$name" ;; esac
    given="$given$name "
    case "$flags" in
      *" $name "*)
        [ "$word" = "--$name" ] || dev_usage "--$name takes no value"
        printf -v "OPT_${name//-/_}" '%s' true
        continue
        ;;
    esac
    case "$values" in
      *" $name "*) ;;
      *) dev_usage "Unknown option: --$name" ;;
    esac
    if [ "$word" = "--$name" ]; then
      value="${1:-}"
      [ $# -eq 0 ] || shift
    else
      value="${word#*=}"
    fi
    case "$value" in '' | -*) dev_usage "--$name needs a value" ;; esac
    printf -v "OPT_${name//-/_}" '%s' "$value"
  done
  if [ "$OPT_json" = true ] && ! command -v jq > /dev/null 2>&1; then
    dev_die 1 "--json needs jq"
  fi
}

# ----
# dev_real <folder> — its path as git prints it, symlinks resolved, also when
# the folder itself is not there
dev_real() {
  (cd "$1" 2> /dev/null && pwd -P) && return 0
  local up
  if up="$(cd "$(dirname "$1")" 2> /dev/null && pwd -P)"; then
    printf '%s/%s\n' "${up%/}" "$(basename "$1")"
  else
    printf '%s\n' "$1"
  fi
}

# dev_path_given <word> — the path that a word names, for commands that take a branch
# too: one that is neither absolute nor starts with ~, . or .. is no path, and stays
dev_path_given() {
  case "$1" in
    '~/'*) dev_real "$HOME${1#\~}" ;;
    /* | . | ./* | .. | ../*) dev_real "$1" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# ----
# dev_quote <string> — single-quoted for a command line in a message
dev_quote() {
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# ----
# dev_state <kind> <branch> — the file in the repository's .git/dev/ that belongs
# to a branch: the lock, or the marker of an unfinished setup. No file name
# holds a slash, so it becomes a % there
dev_state() { printf '%s\n' "$DEV_COMMON/dev/$1-${2//\//%}"; }

# dev_process <pid> — the pid with the time it started, which tells a process
# from a later one that got the same number; in UTC, as callers may differ in TZ.
# Nothing, with status 1, when there is no such process: a number without its time
# would be equal to that of any other process that has ended
dev_process() {
  local start
  start="$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2> /dev/null | LC_ALL=C tr -cs 'A-Za-z0-9' -)"
  case "$start" in *[0-9]*) printf '%s.%s' "$1" "$start" ;; *) return 1 ;; esac
}

# ----
# dev_lock <branch> — one dev at a time works on a branch of a repository: two
# calls at the same moment would make two worktrees, or give one agent two
# prompts. The other one waits, ten minutes at most. The lock is a link whose
# target names its process, made in one step; that of a dead process is taken over.
# A call may hold several, and asking for one it has does nothing
DEV_LOCKS=()
dev_lock() {
  local me holder tries=0 lock
  lock="$(dev_state lock "$1")"
  for holder in ${DEV_LOCKS[@]+"${DEV_LOCKS[@]}"}; do [ "$holder" != "$lock" ] || return 0; done
  mkdir -p "${lock%/*}" 2> /dev/null
  [ -w "${lock%/*}" ] || dev_die 1 "Cannot write to ${lock%/*}"
  me="$(dev_process $$)" || dev_die 1 "ps does not show this process, so no lock can be taken"
  while ! dev_lock_take "$lock" "$me"; do
    [ "$tries" -ne 5 ] || dev_say "Waiting for another dev that works on $1 (process ${DEV_HOLDER%%.*})"
    tries=$((tries + 1))
    [ "$tries" -lt 3000 ] || dev_die 1 "Another dev still works on $1 (process ${DEV_HOLDER%%.*})" "Its lock: $lock"
    sleep 0.2
  done
  DEV_LOCKS+=("$lock")
  trap dev_end EXIT # a subshell has no trap of its own yet
}

# dev_lock_take <lock> <me> — try once. Status 1 when another dev has it: DEV_HOLDER
dev_lock_take() {
  ! ln -s "$2" "$1" 2> /dev/null || return 0
  DEV_HOLDER="$(readlink "$1")"
  [ -n "$DEV_HOLDER" ] && [ "$DEV_HOLDER" != "$(dev_process "${DEV_HOLDER%%.*}")" ] || return 1
  # Only one process gets the name with the dead one in it, and it looks
  # again: else a slow one could take away the lock of a third
  ln -s "$2" "$1.over.$DEV_HOLDER" 2> /dev/null || return 1
  [ "$(readlink "$1")" != "$DEV_HOLDER" ] || rm -f "$1"
  rm -f "$1.over.$DEV_HOLDER"
  ln -s "$2" "$1" 2> /dev/null
}

# ----
# dev_limit <seconds> <command> — run a command that asks a server. Without a terminal
# nobody is there to end one that gets no answer, so after the time it is ended, with
# what it started: perl puts it in a session of its own, without a terminal it could take
# or wait for, and signals that group only while the command is its child. Status 124 when
# the time was over, whatever the command made of the signal. DEV_LIMIT sets other seconds.
# A signal counts from before the command is there: perl holds them back and takes them only
# while it waits (sigsuspend), as one that ended perl alone would leave the command running
dev_limit() {
  local seconds="${DEV_LIMIT:-$1}"
  shift
  if [ "$DEV_TTY" = true ] || ! command -v perl > /dev/null 2>&1; then
    "$@"
    return
  fi
  PERL_BADLANG=0 perl -MPOSIX=:signal_h,:sys_wait_h,setsid -e '
    my ($limit, $late, $got, $before) = (shift, 0, 0, POSIX::SigSet->new);
    sigprocmask(SIG_BLOCK, POSIX::SigSet->new(SIGTERM, SIGINT, SIGHUP, SIGALRM, SIGCHLD), $before);
    my $pid = fork;
    defined $pid or exit 1;
    if (!$pid) { setsid; sigprocmask(SIG_SETMASK, $before); exec { $ARGV[0] } @ARGV; exit 127 }
    $SIG{ALRM} = sub {
      print STDERR "dev: no answer within $limit seconds: ", substr("@ARGV", 0, 200), "\n" if !$late;
      kill($late++ ? "KILL" : "TERM", -$pid);
      alarm 2;
    };
    # Its group is there a moment after it
    $SIG{$_} = sub { kill("TERM", -$pid) || kill("TERM", $pid) } for qw(TERM INT HUP);
    $SIG{CHLD} = sub {}; # only to end the wait
    alarm $limit;
    sigsuspend(POSIX::SigSet->new) while !($got = waitpid($pid, WNOHANG));
    exit 1 if $got < 0;
    exit($late || $? & 127 ? 124 : $? >> 8)' "$seconds" "$@"
}
