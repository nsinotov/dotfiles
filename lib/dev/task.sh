# shellcheck shell=bash
# Sourced by tools/dev — dev task and dev review: from a number on GitHub to an
# agent that works on it in a worktree and tmux session of its own
#
# T_WAY tells what was asked: task, review, or auto, where only the deprecated
# <project>-task lets the PRs of others decide. T_SET holds the PRs of a review,
# T_ISSUES the issues it started from.

# ----
# dev_is_lang <word> — two or three lower-case letters, optionally with a region of
# two capitals (ru, ua, pt-BR). Only the form is checked, so no list is kept
dev_is_lang() {
  local base="${1%%-*}"
  case "$base" in '' | *[!abcdefghijklmnopqrstuvwxyz]*) return 1 ;; esac
  [ ${#base} -ge 2 ] && [ ${#base} -le 3 ] || return 1
  case "${1#"$base"}" in
    '' | -[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ]) ;;
    *) return 1 ;;
  esac
}

# ----
# dev_command task|review|rm <what> — the command, for messages that offer it; an
# old name goes on in its own words. dev_again adds the options of this call
dev_command() {
  local verb="$1"
  if [ -z "${DEV_OLD:-}" ]; then
    printf 'dev %s %s%s' "$1" "$2" "${OPT_repo:+ -R $(dev_quote "$OPT_repo")}"
    return
  fi
  [ "$verb" = rm ] && printf '%s-wt-done %s' "$DEV_OLD" "$2" || printf '%s-task %s' "$DEV_OLD" "$2"
}
dev_again() {
  local any=""
  [ "$T_ANY" != true ] || any=" --any-author"
  if [ -z "${DEV_OLD:-}" ]; then
    printf '%s%s' "$(dev_command "$1" "$2")" "${T_LANG:+ --lang $T_LANG}${T_AGENT:+ --agent $T_AGENT}$any"
  elif [ "$1" = review ]; then
    printf '%s-task %s --review' "$DEV_OLD" "$2${T_LANG:+ $T_LANG}${T_AGENT:+ $T_AGENT}$any"
  else
    printf '%s-task %s --own' "$DEV_OLD" "$2${T_LANG:+ $T_LANG}${T_AGENT:+ $T_AGENT}$any"
  fi
}

# ----
# dev_ready — what both commands need before they ask GitHub. An address names the
# repository, unless -R does
dev_ready() {
  T_LANG="${OPT_lang:-}" T_AGENT="${OPT_agent:-}" T_ANY="${OPT_any_author:-}"
  T_SET="" T_ISSUES="" T_ISSUE_URLS="" T_UNTOLD="" T_OTHERS="" DEV_START=""
  [ -z "$T_LANG" ] || dev_is_lang "$T_LANG" || dev_usage "Not a language code: $T_LANG" "Two or three letters, maybe with a region: ru, ua, pt-BR"
  OPT_repo="${OPT_repo:-${NUMBERS_REPO:+https://$NUMBERS_REPO}}"
  dev_repo "$OPT_repo"
  dev_agent_set pane
  command -v gh > /dev/null 2>&1 || dev_die 1 "A $DEV_COMMAND needs gh (GitHub CLI)" "Nothing was created"
  dev_has_origin || dev_die 4 "The repository has no origin, so it has no issues or PRs on GitHub" "$DEV_MAIN"
}

# ----
# dev_numbers — set NUMBERS from ARGS, each once, and NUMBERS_REPO to the
# repository their addresses name, empty for plain numbers
dev_numbers() {
  local word
  NUMBERS=() NUMBERS_REPO=""
  for word in ${ARGS[@]+"${ARGS[@]}"}; do
    dev_number "$word"
    [ -n "$NUM" ] || dev_usage "Not the number or address of an issue or PR: $word"
    case " ${NUMBERS[*]-} " in *" $NUM "*) continue ;; esac
    NUMBERS+=("$NUM")
    [ -n "$NUM_REPO" ] || continue
    [ "${NUMBERS_REPO:-$NUM_REPO}" = "$NUM_REPO" ] || dev_usage "The addresses are of two repositories: $NUMBERS_REPO, $NUM_REPO"
    NUMBERS_REPO="$NUM_REPO"
  done
}

# ----
# dev task <issue|own PR> | dev task --new "<words>"
dev_cmd_task() {
  dev_options "any-author new" "lang agent" "$@"
  [ "$OPT_new" != true ] || { dev_new_issue; return; }
  dev_numbers
  [ ${#NUMBERS[@]} -eq 1 ] || dev_usage "Give the number or address of one issue, or of a PR of yours"
  T_WAY=task
  dev_ready
  dev_start "${NUMBERS[0]}"
}

# ----
# dev review <PR|issue>... — one review, of one PR or of a set
dev_cmd_review() {
  local n
  dev_options "any-author" "lang agent" "$@"
  dev_numbers
  [ ${#NUMBERS[@]} -gt 0 ] || dev_usage "Give the number or address of a PR, of several, or of an issue"
  T_WAY=review
  dev_ready
  if [ ${#NUMBERS[@]} -eq 1 ]; then
    dev_start "${NUMBERS[0]}"
    return
  fi
  for n in "${NUMBERS[@]}"; do
    dev_issue "$n" "$NUMBERS_REPO"
    if [ "$IS_PULL" = true ]; then
      dev_review_take "$n"
    else
      T_ISSUES="${T_ISSUES:+$T_ISSUES }$n" T_ISSUE_URLS="$T_ISSUE_URLS $IS_URL"
    fi
  done
  dev_review_set
}

# ----
# dev_start <n> — after dev_issue's checks: the task or the review of one number
dev_start() {
  local n="$1" branch
  dev_issue "$n" "$NUMBERS_REPO"
  if [ "$IS_PULL" = false ]; then
    branch="issue-$n"
    if [ "$T_WAY" = review ]; then
      T_ISSUES="$n" T_ISSUE_URLS=" $IS_URL"
      dev_review_set
      return
    fi
    dev_not_main "$branch"
    # An open task is opened again before anything else is asked
    if ! dev_record branch "$branch"; then
      if [ "$T_WAY" = auto ]; then
        T_ISSUES="$n" T_ISSUE_URLS=" $IS_URL"
        ! dev_review_set || return 0
        dev_unlock reviews # the install of a task may take long
      else
        dev_others "$n"
      fi
    fi
  else
    dev_pull
    branch="$PR_BRANCH"
    if [ "$PR_OWN" = false ]; then
      [ "$T_WAY" != task ] || dev_die 4 "$IS_WHAT is by $IS_LOGIN" "$IS_URL" "A task is an issue or a PR of yours. To review it: $(dev_review_word "$n")"
      dev_authors "$IS_WHAT" "pulls/$n/reviews" "pulls/$n/comments"
      T_SET="$n"
      dev_open_review "$n" "$IS_WHAT" "$IS_URL" false
      return
    fi
    [ "$T_WAY" != review ] ||
      dev_die 4 "$IS_WHAT is your own" "$IS_URL" "A review is of a PR of somebody else. To go on with yours: $(dev_command task "$n")"
    T_SET="$n"
    # Its name is a name of a worktree, a session and a branch here
    case "$branch" in
      '' | -* | *[!A-Za-z0-9._/-]*) dev_die 4 "The branch of $IS_WHAT has an unusual name" "$branch" "Nothing was created" ;;
    esac
  fi
  dev_open_task "$n" "$branch"
}

# dev_review_word <PR> — how to review a PR: the old name needs no option for one
dev_review_word() { if [ -n "${DEV_OLD:-}" ]; then dev_command task "$1"; else dev_again review "$1"; fi; }

# ----
# dev_review_take <PR> — after dev_issue: put a PR named by its number into the set
dev_review_take() {
  dev_pull
  [ "$PR_OWN" = false ] || dev_die 4 "$IS_WHAT is your own" "$IS_URL" "Leave it out: a review is of the PRs of others"
  dev_authors "$IS_WHAT" "pulls/$1/reviews" "pulls/$1/comments"
  T_SET="${T_SET:+$T_SET }$1"
}

# ----
# dev_others <issue> — name the open PRs of others that GitHub links to the issue
# of a task that starts: somebody may be doing it already
dev_others() {
  local list pr how state login assoc url
  if ! list="$(dev_linked "$1")" || ! dev_me; then
    dev_say "gh could not tell whether open PRs of others are for issue $1"
    return 0
  fi
  while read -r pr how state login assoc url; do
    [ "$state" = OPEN ] && [ "$login" != "$DEV_ME" ] || continue
    case " $T_OTHERS " in *" $url "*) ;; *) T_OTHERS="${T_OTHERS:+$T_OTHERS }$url" ;; esac
  done <<< "$list"
  [ -z "$T_OTHERS" ] || dev_say "Open PRs of others close or mention issue $1: $T_OTHERS" \
    "This is a task of your own. To review them: $(dev_again review "$1")"
}

# ----
# dev_set_add <issue> <its URL> <PRs of an open review> — put the PRs of others that
# GitHub links to the issue into the set T_SET: those that close it; those that only
# mention it (a chain often does) with T_WAY=review, or when the open review has
# them; else they go to SET_MENTIONS. Only those of this repo count, the others go
# to SET_ELSEWHERE. Each counts like a PR given by its number: its author, its
# comments and its reviews are checked
dev_set_add() {
  local n="$1" base="${2%/issues/*}/pull/" marked=" $3 " list pr how state login assoc url
  list="$(dev_linked "$n")" || dev_gh_failed "read the PRs linked to issue $n"
  while read -r pr how state login assoc url; do
    [ -n "$pr" ] || continue
    if [ "$how" = older ]; then
      SET_OLDER="$state"
      continue
    fi
    if [ "$url" != "$base$pr" ]; then
      if [ "$state" = OPEN ] && { [ "$how" = closes ] || [ "$T_WAY" = review ]; }; then
        case " $SET_ELSEWHERE " in *" $url "*) ;; *) SET_ELSEWHERE="${SET_ELSEWHERE:+$SET_ELSEWHERE }$url" ;; esac
      fi
      continue
    fi
    SET_SEEN="$SET_SEEN$pr "
    case " $T_SET " in *" $pr "*) continue ;; esac
    [ "$state" = OPEN ] || continue
    dev_me || dev_gh_failed "tell who you are"
    if [ "$login" = "$DEV_ME" ]; then
      # The user does the issue in it, so its task is their own
      [ "$how" != closes ] || SET_OWN=true
      continue
    fi
    if [ "$how" = mentions ] && [ "$T_WAY" != review ]; then
      case "$marked" in
        *" $pr "*) SET_ISSUE_TOO=true ;;
        *)
          case " $SET_MENTIONS " in *" $url "*) ;; *) SET_MENTIONS="${SET_MENTIONS:+$SET_MENTIONS }$url" ;; esac
          continue
          ;;
      esac
    fi
    case "$assoc" in
      OWNER | MEMBER | COLLABORATOR) ;;
      *) dev_outsider "A PR linked to issue $n" "$login" "$assoc" "$url" ;;
    esac
    dev_authors "pull request $pr" "issues/$pr/comments" "pulls/$pr/reviews" "pulls/$pr/comments"
    T_SET="${T_SET:+$T_SET }$pr"
  done <<< "$list"
}

# ----
# dev_review_set — the review of the PRs T_SET together with those of T_ISSUES.
# An open review of the same issue, or without issues of one of the PRs, is known
# by its mark (dev.review* in its worktree) and is the one to go back to; one of
# a single PR without the mark is only named, as its agent knows no other PR.
# With T_WAY=auto status 1 says that the issue is to be a task: no PR of others
# closes it, and no doubt is left whose it is. Holds the lock "reviews", so that
# two calls at once don't make two reviews of a set
dev_review_set() {
  local n first path what url prs="" urls="" repo_url unseen="" beside=() marked_prs="" told="" issue="${T_ISSUES%% *}"
  SET_SEEN=" " SET_OWN=false SET_MENTIONS="" SET_ELSEWHERE="" SET_OLDER="" SET_ISSUE_TOO=false
  [ "$T_WAY" != review ] || SET_ISSUE_TOO=true
  repo_url="${IS_URL%/*/*}"
  dev_lock reviews
  dev_marked "$T_ISSUES" "$T_SET"
  if [ -n "$MARK_BRANCH" ]; then marked_prs="$(dev_mark "$MARK_PATH" Prs)" told="$(dev_mark "$MARK_PATH" Told)"; fi
  for n in $T_ISSUES; do dev_set_add "$n" "$repo_url/issues/$n" "$marked_prs"; done
  T_SET="$(printf '%s\n' $T_SET | sort -n | xargs)"
  for n in $marked_prs; do
    case "$SET_SEEN" in *" $n "*) ;; *) unseen="${unseen:+$unseen }$n" ;; esac
  done

  [ -z "$SET_ELSEWHERE" ] || dev_say "PRs of other repos are linked to issue $T_ISSUES: $SET_ELSEWHERE" "They are not reviewed here"
  if [ -n "$SET_OLDER" ] && { [ "$T_WAY" = review ] || [ -z "$T_SET" ]; }; then
    dev_say "Issue $issue has $SET_OLDER older references that were not looked at" \
      "A PR among them is not named here; its review starts by its own number"
  fi
  if [ -z "$T_SET" ]; then
    # They may be open, among the references that were not read
    [ -z "$SET_OLDER" ] || [ -z "$unseen" ] ||
      dev_die 4 "Issue $issue has an open review, but no reference to its PRs was read: $unseen" "$MARK_PATH" \
        "To go on there, while PR ${MARK_BRANCH#review-} is open: $(dev_review_word "${MARK_BRANCH#review-}")" \
        "To start a task of your own: $(dev_again task "$issue")" "Nothing was started"
    [ "$T_WAY" != review ] ||
      dev_die 4 "No open PR of somebody else closes or mentions issue $T_ISSUES" "Nothing was created"
  fi
  first="${T_SET%% *}"
  for n in $T_SET; do
    urls="${urls:+$urls }$repo_url/pull/$n"
    case " $told " in *" $n "*) ;; *) T_UNTOLD="${T_UNTOLD:+$T_UNTOLD }$repo_url/pull/$n" ;; esac
    if [ -z "$MARK_BRANCH" ] && dev_record branch "review-$n" && [ -d "$REC_PATH" ]; then
      beside+=("$REC_PATH: go on there with $(dev_command "$([ -n "${DEV_OLD:-}" ] && echo task || echo review)" "$n"), or remove it (with its .task/) by $(dev_command rm "review-$n")")
    fi
  done
  if [ -n "$MARK_BRANCH" ]; then first="${MARK_BRANCH#review-}"; else T_UNTOLD=""; fi

  if [ -n "$T_SET" ]; then
    if [ ${#beside[@]} -gt 0 ] && { [ "$T_WAY" = review ] || [ "$T_SET" != "$first" ]; }; then
      dev_die 4 "One of these PRs has a review of its own, so none starts for all of them: $urls" "${beside[@]}" "Nothing was created"
    fi
    if [ "$T_WAY" = auto ] && [ -n "$MARK_BRANCH" ]; then
      dev_say "Issue $issue has an open review" "A task of your own instead: $(dev_again task "$issue")"
    elif [ "$T_WAY" = auto ]; then
      dev_say "Issue $issue is already being done: $urls" "Only the review starts, no task of your own"
    fi
  elif [ -n "$SET_MENTIONS" ] && [ "$SET_OWN" = false ]; then
    # Without a PR of others that closes it, the user's own PR or local branch tells
    # whose task it is; a mere mention does not. A PR on the task's branch need not
    # name the issue
    prs="$(dev_gh pr list --head "issue-$issue" --state open --json author --jq '.[].author.login')" ||
      dev_gh_failed "tell whether issue-$issue has a PR"
    case $'\n'"$prs"$'\n' in *$'\n'"$DEV_ME"$'\n'*) SET_OWN=true ;; esac
    [ "$SET_OWN" = true ] || git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/issue-$issue" ||
      dev_die 4 "Open PRs of others mention issue $issue, but none closes it: $SET_MENTIONS" \
        "To review them:             $(dev_again review "$issue")" \
        "To start a task of your own: $(dev_again task "$issue")" "Nothing was created"
  fi
  [ -z "$SET_MENTIONS" ] || dev_say "Open PRs of others only mention issue $issue and are left out: $SET_MENTIONS" \
    "To review them too: $(dev_again review "$issue")"
  [ -n "$T_SET" ] || return 1

  what="Issue $T_ISSUES" url="$urls"
  if [ -z "$T_ISSUES" ]; then
    what="Pull requests $T_SET"
  elif [ -z "$MARK_BRANCH" ] && [ "$T_WAY" != review ]; then
    what="Pull request $first"
  fi
  # The issue goes along: PRs that only mention it don't tell the agent what is wanted
  [ "$SET_ISSUE_TOO" = false ] || url="$url$T_ISSUE_URLS"
  dev_open_review "$first" "$what" "$url" true
}

# ----
# dev_open_review <PR> <what> <urls> <a set> — the worktree review-<PR>, made or opened
# again, and its agent. The mark of a set keeps the PRs before the issue: cut off
# in between, dev rm --finished still keeps the review
dev_open_review() {
  local branch="review-$1" set_all n issues
  dev_lock reviews
  dev_lock "$branch"
  dev_locate "$branch"
  DEV_CREATED=false DEV_FROM="" DEV_INSTALL=none
  if [ "$DEV_KNOWN" = true ]; then
    # One made before reviews had their own git config gets it now
    dev_review_config "$DEV_WT"
  else
    dev_review_make "$1" "$branch"
    DEV_CREATED=true DEV_FROM="pull request $1"
  fi
  if [ "$4" = true ] && { [ "$DEV_CREATED" = true ] || [ -n "$MARK_BRANCH" ]; }; then
    set_all="$(dev_mark "$DEV_WT" Prs)" issues="$(dev_mark "$DEV_WT" Issue)"
    for n in $T_SET; do case " $set_all " in *" $n "*) ;; *) set_all="${set_all:+$set_all }$n" ;; esac; done
    for n in $T_ISSUES; do case " $issues " in *" $n "*) ;; *) issues="${issues:+$issues }$n" ;; esac; done
    dev_mark "$DEV_WT" Prs "$set_all"
    [ -z "$issues" ] || dev_mark "$DEV_WT" Issue "$issues"
  fi
  dev_session_open "$branch"
  dev_prompt review "$3"
  dev_agent_open review "$2" "$3"
  # What a running agent was given stays as it was
  if [ "$DEV_AGENT" != running ] && [ -n "$(dev_mark "$DEV_WT" Prs)$(dev_mark "$DEV_WT" Issue)" ]; then
    dev_mark "$DEV_WT" Told "$T_SET"
  fi
  dev_opened review "$branch" "$3"
}

# ----
# dev_open_task <n> <branch> — the worktree of a task, made or opened again, and its agent
dev_open_task() {
  dev_lock "$2"
  dev_locate "$2"
  [ "$DEV_KNOWN" = true ] || dev_task_back "$1" "$2"
  dev_make "$2"
  dev_prompt task "$IS_URL"
  dev_agent_open task "$IS_WHAT" "$IS_URL"
  dev_opened task "$2" "$IS_URL"
}

# ----
# dev_task_back <n> <branch> — before the worktree of a task is made: it comes back
# from its branch, but not after its PR was merged or closed, and not into the PR
# of someone else. The local branch moves forward to origin's
dev_task_back() {
  local n="$1" branch="$2" prs state author url open_url="" open_author="" ended="" ended_state="" remote tip=""
  prs="$(dev_gh pr list --head "$branch" --state all --json state,author,url \
    --jq '.[] | "\(.state) \(.author.login) \(.url)"')" || dev_gh_failed "tell whether $branch has a PR"
  while read -r state author url; do
    case "$state" in
      OPEN) open_url="$url" open_author="$author" ;;
      MERGED | CLOSED) [ -n "$ended" ] || ended="$url" ended_state="$state" ;;
    esac
  done <<< "$prs"
  if [ -n "$open_url" ]; then
    dev_me || dev_gh_failed "tell who you are"
    [ "$open_author" = "$DEV_ME" ] || dev_die 4 "$branch has an open PR of $open_author" "$open_url" "Nothing was created"
  elif [ -n "$ended" ]; then
    dev_die 4 "The PR of $branch is $(printf '%s' "$ended_state" | tr '[:upper:]' '[:lower:]')" "$ended" \
      "Its task is not opened again; nothing was created"
  fi
  # Exit 2: origin has no such branch; anything else but 0: origin did not answer
  remote="$(git -C "$DEV_MAIN" ls-remote --exit-code origin "refs/heads/$branch" 2> /dev/null)"
  case $? in
    0) tip="${remote%%[[:space:]]*}" ;;
    2)
      [ "$IS_PULL" = false ] || dev_die 4 "The branch $branch of pull request $n is not on origin" "Nothing was created"
      # A remote-tracking branch that origin no longer has (deleted after its merge)
      # is stale: the task must not start from it
      if git -C "$DEV_MAIN" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
        git -C "$DEV_MAIN" update-ref -d "refs/remotes/origin/$branch" ||
          dev_die 1 "Cannot remove the stale origin/$branch" "Nothing was created"
      fi
      ;;
    *) dev_die 1 "Cannot ask origin whether $branch exists" "Nothing was created" ;;
  esac
  if [ -n "$tip" ] && git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$branch" &&
    [ "$(git -C "$DEV_MAIN" rev-parse "refs/heads/$branch")" != "$tip" ]; then
    git -C "$DEV_MAIN" fetch -q origin "refs/heads/$branch" >&2 || dev_die 1 "Cannot fetch $branch from origin" "Nothing was created"
    dev_forward "$branch" "$tip" "origin/$branch"
  fi
}

# ----
# dev_agent_open task|review <what> <url> — start the agent with PROMPT, and say what
# happened. Without a tmux session it prints the command that starts it
dev_agent_open() {
  local label=Task note="" started="Task started" agent="$DEV_AGENT_CMD"
  if [ "$1" = review ]; then
    label=Review note=" (nothing was installed or run there)" started="Review started; nothing was installed or run"
    # Claude reads only the user's settings there (and the managed ones): the PR's
    # own .claude/settings*.json, its project hooks among them, are the PR's content
    case "${agent%% *}" in claude | claude-*) agent="$agent --setting-sources user" ;; esac
  fi
  [ "$DEV_CREATED" = true ] || started="$label opened again, agent started"
  if [ -z "$DEV_SESSION" ]; then
    DEV_AGENT=none
    DEV_START="cd $(dev_quote "$DEV_WT") && $agent $(dev_quote "$PROMPT")"
    [ "$DEV_CREATED" = true ] || printf '\n%s has its worktree already.' "$2" >&2
    [ -z "$T_UNTOLD" ] || printf '\nNew in this review: %s' "$T_UNTOLD" >&2
    printf '\nStart the agent in the worktree%s:\n  %s\n' "$note" "$DEV_START" >&2
    return 0
  fi
  dev_agent_type "$agent"
  if [ "$DEV_AGENT" = running ]; then
    dev_say "$label opened again" "$2: $3" "tmux: $DEV_SESSION, window agent" "Something runs there already, so it got no keys"
    [ -z "$T_UNTOLD" ] || dev_say "The agent there was not told of: $T_UNTOLD" "Tell it, or end it and run this command again"
    return 0
  fi
  dev_say "$started" "$2: $3" "tmux: $DEV_SESSION, window agent"
  [ -z "$T_UNTOLD" ] || dev_say "New in this review: $T_UNTOLD"
  case "$DEV_AGENT" in
    ended) dev_say "The agent has ended already, or there is no such command: $agent" "See the window agent of the session $DEV_SESSION" ;;
    pending) dev_say "The shell in the window agent has not taken the command within ten seconds" "See the session $DEV_SESSION" ;;
  esac
}

# ----
# dev_opened task|review <branch> <urls> — the result on stdout, then the session on
# the screen when it was open before. An old name prints only messages
dev_opened() {
  if [ "${OPT_json:-}" = true ]; then
    jq -n --arg repo "$DEV_MAIN" --arg project "$S_NAME" --arg kind "$1" --arg branch "$2" --arg path "$DEV_WT" \
      --arg session "$DEV_SESSION" --argjson created "$DEV_CREATED" --arg from "$DEV_FROM" --arg install "$DEV_INSTALL" \
      --arg agent "$DEV_AGENT" --arg start "$DEV_START" --arg urls "$3" --arg prs "$T_SET" --arg untold "$T_UNTOLD" --arg others "$T_OTHERS" '
      def value: if . == "" then null else . end;
      def words: split(" ") | map(select(. != ""));
      {repo: $repo, project: ($project | value), kind: $kind, urls: ($urls | words), prs: ($prs | words | map(tonumber)),
        branch: $branch, path: $path, session: ($session | value), created: $created, from: ($from | value), install: $install,
        agent: $agent, start: ($start | value), untold: ($untold | words), others: ($others | words)}'
  elif [ -z "${DEV_OLD:-}" ]; then
    printf '%s\n' "$DEV_WT"
  fi
  [ -z "$DEV_SESSION" ] || [ "$DEV_CREATED" = true ] || dev_go
}

# ----
# dev_words <words> — a task in words: the agent talks about its issue here, in the
# main repo, creates it after the user's yes, and starts its task by the number.
# The words are one argument, never shell code
dev_words() {
  local shell
  shell="$(dev_shell here)"
  dev_prompt words "$1"
  dev_say "The agent writes the issue first, here" "Nothing is made in the main repo; after your yes it creates the issue and starts its task"
  cd "$DEV_MAIN" || dev_die 1 "Cannot enter the main repo" "$DEV_MAIN"
  exec "$shell" -ic 'eval "$1 \"\$2\""' _ "$DEV_AGENT_CMD" "$PROMPT"
}

# dev_new_issue — dev task --new "<words>"
dev_new_issue() {
  [ ${#ARGS[@]} -gt 0 ] || dev_usage "Give the task in words"
  [ "$OPT_any_author$OPT_json" = "" ] || dev_usage "--new takes no --any-author and no --json"
  [ "$DEV_TTY" = true ] && [ -t 1 ] ||
    dev_die 4 "--new talks with the user, so it needs a terminal" "Write the issue yourself: gh issue create; then: dev task <number>"
  T_LANG="$OPT_lang" T_AGENT="$OPT_agent" T_ANY=""
  [ -z "$T_LANG" ] || dev_is_lang "$T_LANG" || dev_usage "Not a language code: $T_LANG" "Two or three letters, maybe with a region: ru, ua, pt-BR"
  dev_repo "$OPT_repo"
  dev_agent_set here
  dev_words "${ARGS[*]}"
}
