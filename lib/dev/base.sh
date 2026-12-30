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
# command goes on with its other arguments, dev_rm_result adds the line of this one
dev_die() {
  local code="$1"
  shift
  dev_say "$@"
  if [ -n "${DEV_RM_ARG:-}" ]; then
    case "$code" in
      3) dev_rm_result not-found "$1" ;;
      4) dev_rm_result refused "$1" ;;
      *) dev_rm_result failed "$1" ;;
    esac
  fi
  exit "$code"
}
dev_usage() {
  if [ -n "${DEV_OLD:-}" ]; then dev_die 2 "$@"; fi
  dev_die 2 "$@" "See: dev help${DEV_COMMAND:+ $DEV_COMMAND}"
}

# ----
# dev_options <flags> <options with a value> [args...] — sort the arguments:
# --dry-run sets OPT_dry_run to true, --from x sets OPT_from, -R is --repo, the
# rest goes to ARGS. Every command takes --repo and --json. Unknown or repeated
# options are errors: an agent that mistypes one must not get something else
dev_options() {
  local flags=" json $1 " values=" repo $2 " word name value given=" "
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
      -R) word=--repo ;;
      -R?*) word="--repo=${word#-R}" ;;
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
# from a later one that got the same number; in UTC, as callers may differ in TZ
dev_process() { printf '%s.%s' "$1" "$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2> /dev/null | LC_ALL=C tr -cs 'A-Za-z0-9' -)"; }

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
  me="$(dev_process $$)"
  while ! ln -s "$me" "$lock" 2> /dev/null; do
    holder="$(readlink "$lock")"
    if [ -n "$holder" ] && [ "$holder" != "$(dev_process "${holder%%.*}")" ]; then
      # Only one process gets the name with the dead one in it, and it looks
      # again: else a slow one could take away the lock of a third
      if ln -s "$me" "$lock.over.$holder" 2> /dev/null; then
        [ "$(readlink "$lock")" != "$holder" ] || rm -f "$lock"
        rm -f "$lock.over.$holder"
        continue
      fi
    fi
    [ "$tries" -ne 5 ] || dev_say "Waiting for another dev that works on $1 (process ${holder%%.*})"
    tries=$((tries + 1))
    [ "$tries" -lt 3000 ] || dev_die 1 "Another dev still works on $1 (process ${holder%%.*})" "Its lock: $lock"
    sleep 0.2
  done
  DEV_LOCKS+=("$lock")
  trap 'rm -f ${DEV_LOCKS[@]+"${DEV_LOCKS[@]}"}' EXIT
}

# dev_unlock <branch> — give one lock back before the end
dev_unlock() {
  local lock held=()
  for lock in "${DEV_LOCKS[@]}"; do
    if [ "$lock" = "$(dev_state lock "$1")" ]; then rm -f "$lock"; else held+=("$lock"); fi
  done
  DEV_LOCKS=(${held[@]+"${held[@]}"})
}
