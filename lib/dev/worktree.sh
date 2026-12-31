# shellcheck shell=bash
# Sourced by tools/dev — list worktrees, and make them

# ----
# dev_records — the worktrees of the repository but the main one, as git knows
# them, a line each: the branch (- without one), "locked" or -, and the path,
# tabs between
dev_records() {
  local line wt="" br=- lock=- first=true list
  list="$(git -C "$DEV_MAIN" worktree list --porcelain)" || return 1
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) wt="${line#worktree }" ;;
      "branch refs/heads/"*) br="${line#branch refs/heads/}" ;;
      locked | "locked "*) lock=locked ;;
      '')
        [ "$first" = true ] || printf '%s\t%s\t%s\n' "$br" "$lock" "$wt"
        first=false
        wt="" br=- lock=-
        ;;
    esac
  done <<< "$list"$'\n'
}

# ----
# dev_record branch|path <value> — set REC_BRANCH, REC_LOCK and REC_PATH to the
# worktree on that branch, or at that path; status 1 when there is none
dev_record() {
  local list
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  while IFS=$'\t' read -r REC_BRANCH REC_LOCK REC_PATH; do
    case "$1" in
      branch) [ "$REC_BRANCH" != "$2" ] || return 0 ;;
      path) [ "$REC_PATH" != "$2" ] || return 0 ;;
    esac
  done <<< "$list"
  return 1
}

# dev_is_worktree <folder> — whether git there works on this repository; what is at the
# place of a worktree now may be another one, or files without any
dev_is_worktree() {
  [ -e "$1/.git" ] && [ "$(cd "$1" && cd "$(git rev-parse --git-common-dir 2> /dev/null || echo /)" && pwd -P)" -ef "$DEV_COMMON" ]
}

# ----
# dev_target <branch> — where a new worktree of the branch goes: in WT_DIR, else
# next to the main checkout. With {repo} in it the folder is the repository's
# alone, so the worktree is called <branch>; else <project or folder>-<branch>
dev_target() {
  local dir="$S_WTDIR" name="$S_PREFIX-${1//\//-}"
  case "$dir" in
    '') dir="$(dirname "$DEV_MAIN")" ;;
    *"{repo}"*)
      dir="${dir%%\{repo\}*}$DEV_MAIN${dir#*\{repo\}}"
      name="${1//\//-}"
      ;;
  esac
  [ "$dir" = / ] || dir="$(dev_real "${dir%/}")"
  printf '%s/%s\n' "${dir%/}" "$name"
}

# ----
# dev_hook <branch> <worktree> <command> — run a command of config.sh in the
# worktree, with the names WT_AFTER_NEW, WT_BEFORE_DONE and WT_STOP get. It is
# shell code of the user, so it runs without the strict mode; its output is a message.
# One that begins with a name bash does not know (nvm use && yarn) is a function of
# the user's interactive shell and runs there
dev_hook() {
  local first
  read -r first _ <<< "$3"
  (
    set +u +o pipefail
    cd "$2" || exit 1
    export WT_PROJECT="$S_NAME" WT_BRANCH="$1" WT_PATH="$2" WT_REPO="$S_REPO"
    case "$first" in
      '' | *[!A-Za-z0-9_-]*) ;;
      *) type "$first" > /dev/null 2>&1 || exec "$(dev_shell here)" -ic "$3" < /dev/null ;;
    esac
    eval "$3"
  ) >&2
}

# ----
# dev_install <branch> <worktree> <what a failed PRETEST says> — PRETEST and WT_INSTALL,
# with the outcome in DEV_INSTALL
dev_install() {
  DEV_INSTALL=none
  [ -n "$S_INSTALL" ] || return 0
  # Before the install, whose scripts come from the branch
  [ -z "$S_PRETEST" ] || dev_hook "$1" "$2" "$S_PRETEST" ||
    dev_die 1 "PRETEST failed, so nothing was installed" "worktree: $2" "$3"
  if dev_hook "$1" "$2" "$S_INSTALL"; then
    DEV_INSTALL=ok
    rm -f "$(dev_state install "$1")"
  else
    DEV_INSTALL=failed
    : > "$(dev_state install "$1")"
    dev_say "WT_INSTALL failed; the worktree is there without it" "$2"
  fi
}

# ----
# dev_setup <branch> <worktree> — make a new worktree ready to work in. Its marker
# goes last, so what was interrupted or has failed is done again by the next call.
# A failed install does not stop it: the agent there can see and repair that. It
# leaves a note, by which the next dev worktree new tries it again
dev_setup() {
  local file
  for file in $S_ENV_FILES; do
    [ -f "$S_REPO/$file" ] || continue
    mkdir -p "$(dirname "$2/$file")" && cp "$S_REPO/$file" "$2/$file" ||
      dev_die 1 "Cannot copy $file into the worktree" "$2"
  done
  dev_install "$1" "$2" "The next call tries it again"
  if [ -n "${WT_AFTER_NEW:-}" ]; then
    if [ -z "$S_NAME" ]; then
      dev_say "WT_AFTER_NEW was skipped: the repository is in no project's folder" "$DEV_MAIN"
    else
      dev_hook "$1" "$2" "$WT_AFTER_NEW" ||
        dev_die 1 "WT_AFTER_NEW failed" "worktree: $2" "The next call tries it again"
    fi
  fi
  rm -f "$(dev_state setup "$1")"
}

# dev_not_main <branch> — refuse the branch the main checkout is on
dev_not_main() {
  [ "$(git -C "$DEV_MAIN" symbolic-ref -q --short HEAD)" != "$1" ] ||
    dev_die 4 "$1 is checked out in the main repo" "$DEV_MAIN" "Nothing was created"
}

# ----
# dev_locate <branch> — set DEV_WT to the worktree of the branch, or to the place
# of a new one, DEV_KNOWN to whether it is there, and DEV_SESSION to its tmux
# session, empty without one. Whatever is in the way of a new one is refused
# here, before anything is made. Needs the lock of the branch
dev_locate() {
  local name other
  DEV_KNOWN=false DEV_SESSION=""
  dev_not_main "$1"
  if dev_record branch "$1"; then
    DEV_KNOWN=true
    DEV_WT="$REC_PATH"
    [ -d "$DEV_WT" ] || dev_die 4 "The worktree of $1 is missing" "$DEV_WT" \
      "Let git forget it first: git -C $(dev_quote "$DEV_MAIN") worktree prune"
    dev_is_worktree "$DEV_WT" || dev_die 4 "The folder of $1 is no longer a worktree, as after a removal that was cut off" "$DEV_WT" \
      "Remove what is left of it first: dev worktree rm$DEV_AT $(dev_quote "$1")" "Nothing was created"
  else
    DEV_WT="$(dev_target "$1")"
    [ ! -e "$DEV_WT" ] || dev_die 4 "$DEV_WT exists, but it is not the worktree of $1" "Nothing was created"
  fi
  dev_tmux_on || return 0
  name="$(dev_session_name "$1")"
  DEV_SESSION="$(dev_session_of "$DEV_WT" "$name")"
  if [ "$DEV_KNOWN" = false ] && [ -n "$DEV_SESSION" ]; then
    # Its shells are in a folder that was deleted, and something may still run there
    dev_die 4 "The tmux session $DEV_SESSION is left of a removed worktree of $1" \
      "Close it first: tmux kill-session -t $(dev_quote "=$DEV_SESSION")" "Nothing was created"
  elif [ -z "$DEV_SESSION" ]; then
    other="$(dev_session_elsewhere "$name" "$DEV_WT")"
    [ -z "$other" ] || dev_die 4 "The tmux session $name was opened elsewhere" "$other" "Nothing was created"
  fi
}

# ----
# dev_make <branch> [<from>] — after dev_locate: the worktree of the branch, ready
# to work in, with its tmux session; one that is there already is finished and
# used. Sets DEV_CREATED, DEV_FROM and DEV_INSTALL. DEV_RETRY=true tries an install
# that failed again; a task does not, as its agent may be at work there
dev_make() {
  local branch="$1" from="${2:-}" marker track=""
  marker="$(dev_state setup "$branch")"
  DEV_CREATED=false DEV_FROM="" DEV_INSTALL=none
  if [ "$DEV_KNOWN" = true ]; then
    [ -z "$from" ] || dev_say "The worktree of $branch is there already, so --from $from does nothing"
    if [ -e "$marker" ]; then
      dev_say "The setup of this worktree was not finished; it is done again" "$DEV_WT"
      dev_setup "$branch" "$DEV_WT"
    elif [ -e "$(dev_state install "$branch")" ]; then
      DEV_INSTALL=failed
      if [ "${DEV_RETRY:-}" = true ]; then
        dev_say "The install of this worktree has failed before; it is tried again" "$DEV_WT"
        dev_install "$branch" "$DEV_WT" "The next call tries it again"
      else
        dev_say "WT_INSTALL has failed in this worktree. To try it again: dev worktree new$DEV_AT $(dev_quote "$branch")" "$DEV_WT"
      fi
    fi
  else
    if dev_has_origin; then
      dev_origin fetch -q origin >&2 || dev_say "origin did not answer; what is known of it here is used"
    fi
    if git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$branch"; then
      DEV_FROM="$branch (local)"
      set -- "$DEV_WT" "$branch"
    elif git -C "$DEV_MAIN" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
      DEV_FROM="origin/$branch"
      set -- "$DEV_WT" -b "$branch" "origin/$branch"
    else
      if [ -z "$from" ]; then
        dev_base || dev_die 3 "The base branch is not known" "Name one: --from <branch>" "Nothing was created"
        from="$S_BASE"
        dev_has_origin || dev_say "The repository has no origin; $branch starts from the local $from"
      fi
      for DEV_FROM in "origin/$from" "$from" ""; do
        git -C "$DEV_MAIN" rev-parse -q --verify "$DEV_FROM^{commit}" > /dev/null && break
      done
      [ -n "$DEV_FROM" ] || dev_die 3 "There is no $from to start from, on origin or here" "Nothing was created"
      # Omarchy keeps git's push.default, which refuses to push a new branch that
      # tracks the base under another name
      ! module_enabled omarchy || track=--no-track
      set -- $track "$DEV_WT" -b "$branch" "$DEV_FROM"
    fi
    mkdir -p "${marker%/*}" && : > "$marker" || dev_die 1 "Cannot write $marker" "Nothing was created"
    git -C "$DEV_MAIN" worktree add "$@" >&2 || {
      rm -f "$marker"
      dev_die 1 "git could not make the worktree of $branch" "$DEV_WT"
    }
    DEV_CREATED=true
    dev_setup "$branch" "$DEV_WT"
  fi
  dev_session_open "$branch"
}

# dev_session_open <branch> — after dev_locate: its tmux session, unless there is
# one or none is wanted, as for an agent in the background. DEV_SESSION_NEW tells whether
# it was made now
dev_session_open() {
  DEV_SESSION_NEW=false
  [ "$DEV_BG" = false ] || return 0
  [ -z "$DEV_SESSION" ] && dev_tmux_on || return 0
  DEV_SESSION="$(dev_session_name "$1")"
  dev_session_make "$DEV_SESSION" "$DEV_WT" || dev_die 1 "tmux could not open the session $DEV_SESSION" "worktree: $DEV_WT"
  DEV_SESSION_NEW=true
}

# ----
# dev worktree new <branch> [--from <base>] — prints the path of the worktree
dev_cmd_new() {
  dev_options "" from "$@"
  [ ${#ARGS[@]} -eq 1 ] || dev_usage "Give one branch"
  local branch="${ARGS[0]}"
  # Not @{-1}, which git would read as the branch before
  git check-ref-format "refs/heads/$branch" && [ "${branch#-}" = "$branch" ] || dev_usage "Not a branch name: $branch"
  dev_repo
  dev_lock "$branch"
  dev_locate "$branch"
  DEV_RETRY=true
  dev_make "$branch" "$OPT_from"
  if [ "$OPT_json" = true ]; then
    jq -n --arg repo "$DEV_MAIN" --arg project "$S_NAME" --arg branch "$branch" --arg path "$DEV_WT" \
      --arg session "$DEV_SESSION" --argjson created "$DEV_CREATED" --arg from "$DEV_FROM" --arg install "$DEV_INSTALL" '
      def value: if . == "" then null else . end;
      {repo: $repo, project: ($project | value), branch: $branch, path: $path, session: ($session | value),
        created: $created, from: ($from | value), install: $install}'
  else
    [ "$DEV_CREATED" = false ] || dev_say "Made the worktree of $branch from $DEV_FROM${DEV_SESSION:+, tmux session $DEV_SESSION}"
    printf '%s\n' "$DEV_WT"
  fi
}

# ----
# dev_ls_line <kind> <branch> <lock> <path> — one worktree of dev worktree ls. Nothing is
# asked from origin: "unpushed" counts what the last fetch did not see there
dev_ls_line() {
  local kind="$1" branch="$2" path="$4" state="" dirty=null unpushed=null locked=false missing=false setup=true installed=true session prs="" background=null
  [ "$branch" != - ] || branch=""
  session="$(dev_session_of "$path" "$(dev_session_name "$branch")")"
  [ -n "$branch" ] || state="$state,detached"
  if [ "$3" = locked ]; then locked=true state="$state,locked"; fi
  if [ ! -d "$path" ]; then
    missing=true state="$state,missing"
  else
    dirty=false
    if dev_unsaved "$path"; then dirty=true state="$state,uncommitted"; fi
    if dev_has_origin; then
      unpushed="$(git -C "$path" rev-list --count HEAD --not --remotes=origin 2> /dev/null)" || unpushed=null
      case "$unpushed" in 0 | null) ;; *) state="$state,unpushed:$unpushed" ;; esac
    fi
  fi
  case "$branch" in
    review-*[!0-9]* | review-) ;;
    review-*)
      prs="$(dev_review_prs "$path" "$branch" | xargs)"
      case "$prs" in
        *" "*) state="$state,prs:${prs// /+}" ;;
        '') state="$state,prs-unknown" ;;
      esac
      ;;
  esac
  if [ -n "$branch" ] && [ -e "$(dev_state setup "$branch")" ]; then setup=false state="$state,setup-unfinished"; fi
  if [ -n "$branch" ] && [ -e "$(dev_state install "$branch")" ]; then installed=false state="$state,install-failed"; fi
  if [ "$kind" = worktree ] && dev_bg_find "$branch" "$path"; then
    dev_bg_look
    state="$state,agent:$BG_STATE"
    [ "$OPT_json" != true ] || background="$(dev_bg_json)"
  fi
  state="${state#,}"
  if [ "$OPT_json" = true ]; then
    jq -cn --arg repo "$DEV_MAIN" --arg project "$S_NAME" --arg settings "$S_SOURCE" --arg kind "$kind" \
      --arg branch "$branch" --arg path "$path" --arg session "$session" --argjson dirty "$dirty" \
      --argjson unpushed "$unpushed" --argjson locked "$locked" --argjson missing "$missing" --argjson setup "$setup" --argjson installed "$installed" --arg prs "$prs" --argjson background "$background" '
      def value: if . == "" then null else . end;
      {repo: $repo, project: ($project | value), settings: $settings, kind: $kind, branch: ($branch | value),
        path: $path, session: ($session | value), uncommitted: $dirty, unpushed: $unpushed, locked: $locked,
        missing: $missing, setup_finished: $setup, install_failed: ($installed | not), prs: ($prs | split(" ") | map(tonumber)),
        background: $background}'
  else
    [ "$kind" != main ] || printf '%s\t%s\n' "$DEV_MAIN" "($S_SOURCE)"
    printf '%s\t%s\t%s\t%s\n' "${branch:--}" "${state:-clean}" "$path" "${session:--}"
  fi
}

# dev_ls_repo <with the main checkout> — every worktree of the repository
dev_ls_repo() {
  local list branch lock path
  [ "$1" = false ] || dev_ls_line main "$(git -C "$DEV_MAIN" symbolic-ref -q --short HEAD || echo -)" - "$DEV_MAIN"
  list="$(dev_records)" || dev_die 1 "Cannot list the worktrees of the main repo" "$DEV_MAIN"
  [ -n "$list" ] || return 0
  while IFS=$'\t' read -r branch lock path; do dev_ls_line worktree "$branch" "$lock" "$path"; done <<< "$list"
}

# ----
# dev worktree ls [--all] — a line each: branch, state, path, tmux session, tabs between.
# With --all a line with the path of each known repository comes before its own
dev_cmd_ls() {
  local out code=0 dir
  dev_options all "" "$@"
  [ ${#ARGS[@]} -eq 0 ] || dev_usage "ls takes no arguments"
  DEV_BG_CACHE="$(mktemp -d)" DEV_BG_KEEP=true
  if [ "$OPT_all" = true ]; then
    # One that cannot be listed is named and does not hide the others
    out="$(dev_known | {
      while IFS= read -r dir; do (DEV_ERROR="" && cd "$dir" && dev_repo && dev_ls_repo true) || code=1; done
      exit $code
    })" || code=1
  else
    dev_repo
    out="$(dev_ls_repo false)" || exit $?
  fi
  if [ "$OPT_json" = true ]; then
    printf '%s\n' "$out" | jq -s .
  elif [ -n "$out" ]; then
    printf '%s\n' "$out"
  else
    dev_say "No worktrees"
  fi
  return $code
}
