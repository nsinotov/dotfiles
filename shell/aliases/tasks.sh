# shellcheck shell=bash
# ===========================================
# Task commands: the shared part of <project>-task and <project>-task-clean
# ===========================================
# Sourced by zsh and, on Omarchy, by bash, so it is written for both. For each
# project with WT_REPO, install.sh generates thin <project>-task and
# <project>-task-clean commands (docs and --help) that pass the project's
# settings to the functions here. These use _wt_log_red, _wt_log_green,
# <project>-wt-new and <project>-wt-done from the same generated project file.

# ----
# _task_quote <string> — single-quote a string for a command line
_task_quote() {
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# ----
# _task_is_lang <word> — two or three lower-case letters, optionally with a
# region of two capitals (ru, ua, pt-BR). Only the form is checked, so the code
# of any language passes and no list is kept
_task_is_lang() {
  local base="${1%%-*}"
  case "$base" in
    '' | *[!abcdefghijklmnopqrstuvwxyz]*) return 1 ;;
  esac
  [ ${#base} -ge 2 ] && [ ${#base} -le 3 ] || return 1
  case "${1#"$base"}" in
    '' | -[ABCDEFGHIJKLMNOPQRSTUVWXYZ][ABCDEFGHIJKLMNOPQRSTUVWXYZ]) return 0 ;;
  esac
  return 1
}

# ----
# _task_number <word> — set n to the number of an issue or PR in the word: 42,
# #42, or its address with any tail (/files, #discussion_r5, ?w=1), whose repo,
# as host/owner/repo in lower case, goes to address. Both stay empty for a word
# that is none; status 1 for an address of GitHub that is not one of those
_task_number() {
  local low
  n="" address=""
  # A sentence in quotes is a task in words, whatever it starts with
  case "$1" in *[[:space:]]*) return 0 ;; esac
  low="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  low="${low#http://}"
  low="${low#https://}"
  low="${low#www.}"
  case "$low" in
    */issues/[0-9]* | */pull/[0-9]*)
      address="${low%%/issues/[0-9]*}"
      address="${address%%/pull/[0-9]*}"
      n="${low#"$address"/*/}"
      n="${n%%[/?#]*}"
      ;;
    *) n="${low#\#}" ;;
  esac
  case "$n" in
    '' | *[!0-9]*) n="" address="" ;;
    *) return 0 ;;
  esac
  case "$low" in
    github.com/*) return 1 ;;
  esac
}

# ----
# _task_me <repo> — set me to the login gh is signed in with, unless it is set
_task_me() {
  [ -n "$me" ] && return 0
  if ! me="$(builtin cd "$1" && gh api user --jq .login)" || [ -z "$me" ]; then
    _wt_log_red "gh could not tell who you are" "Is gh signed in? See: gh auth status"
    return 1
  fi
}

# ----
# _task_worktree <repo> <branch> — print the worktree that has the branch
# checked out, nothing when none has; status 2 when it is the main repo
_task_worktree() {
  local list line wt="" first=""
  list="$(git -C "$1" worktree list --porcelain)" || return 1
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt="${line#worktree }"
        [ -z "$first" ] && first="$wt"
        ;;
      "branch refs/heads/$2")
        [ "$wt" = "$first" ] && return 2
        printf '%s\n' "$wt"
        return 0
        ;;
    esac
  done <<< "$list"
}

# ----
# _task_wt_path <name> <repo> <worktree name> — where the project's worktree of
# that name is, or goes. Project files generated before PROJECT_<N>_WT_DIR
# existed have no function for it: their worktrees are next to the main repo
_task_wt_path() {
  if command -v "_$1_wt_path" > /dev/null 2>&1; then
    "_$1_wt_path" "$3"
  else
    printf '%s\n' "$(dirname "$2")/$1-$3"
  fi
}

# ----
# _task_at_prompt <pane> — whether the pane shows the prompt of a shell: the
# foreground of its terminal is one shell and nothing else. The name of the
# command alone does not tell: a script, or sh -c <command>, is named sh too
_task_at_prompt() {
  local tty stat cmd args count=0
  tty="$(tmux display-message -p -t "$1" '#{pane_tty}')"
  [ -n "$tty" ] || return 1
  while read -r stat cmd args; do
    case "$stat" in
      *+*) ;; # in the foreground
      *) continue ;;
    esac
    count=$((count + 1))
    cmd="${cmd##*/}"
    case "${cmd#-}" in
      sh | bash | zsh | dash | ksh | fish) ;;
      *) return 1 ;;
    esac
    # Anything but options is a script or a command
    case " $args" in
      *" "[!-]*) return 1 ;;
    esac
  done <<< "$(ps -t "${tty#/dev/}" -o stat= -o args=)"
  [ "$count" -eq 1 ]
}

# ----
# _task_agent <session> <worktree> <agent> <prompt> <check> — start the agent in
# the window agent of the session, added when it has none. With <check> true a
# window that shows no shell prompt, as one with an agent, gets no keys: status 2
_task_agent() {
  local session_name="$1" wt_path="$2" agent_cmd="$3" task_prompt="$4" check="$5"
  local pane prompt_file quoted_file tries=0
  pane="$(tmux list-panes -t "=$session_name:=agent" -F '#{pane_id}' 2> /dev/null | head -n 1)"
  if [ -z "$pane" ]; then
    pane="$(tmux new-window -d -P -F '#{pane_id}' -t "=$session_name:" -n agent -c "$wt_path")"
    _tmux_resurrect_save
  elif [ "$check" = true ]; then
    _task_at_prompt "$pane" || return 2
  fi
  if [ -z "$pane" ]; then
    _wt_log_red "No tmux window for the agent" "session: $session_name"
    return 1
  fi
  # The prompt goes through a file, so the typed command holds only its path
  prompt_file="$(mktemp)" || return 1
  printf '%s' "$task_prompt" > "$prompt_file"
  quoted_file="$(_task_quote "$prompt_file")"
  # Keys typed before the shell has drawn its prompt may get lost; ten seconds at most
  while [ "$tries" -lt 50 ] && ! tmux capture-pane -p -t "$pane" | grep -q '[^[:space:]]'; do
    sleep 0.2
    tries=$((tries + 1))
  done
  tmux send-keys -t "$pane" -l "$agent_cmd \"\$(cat $quoted_file; rm -f $quoted_file)\""
  tmux send-keys -t "$pane" Enter
  # In a window with several panes the last one made has the cursor
  tmux select-pane -t "$pane"
}

# ----
# _task_mark <worktree> Issue|Prs|Told [<value>] — print, or set, what the
# review of an issue's set of PRs keeps in the git config of its own worktree:
# the issue, all PRs that were ever in the set, and those its agent was given.
# Nothing is printed for a worktree without it. Numbers, separated by spaces. A
# value that cannot be written (a lock left behind) is said, and stops nothing
_task_mark() {
  if [ $# -gt 2 ]; then
    git -C "$1" config --worktree "dev.review$2" "$3" ||
      _task_warn "Cannot record dev.review$2 = $3 in the git config of $1" \
        "Run this command again once git can write there, before you remove finished reviews"
  else
    git -C "$1" config --worktree --get "dev.review$2" 2> /dev/null
  fi
}

# ----
# _task_marked <repo> <issue> — set marked to the branch and found to the
# worktree of the open review of the issue's set; both empty without one
_task_marked() {
  local list line wt=""
  marked="" found=""
  list="$(git -C "$1" worktree list --porcelain)" || return 1
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) wt="${line#worktree }" ;;
      "branch refs/heads/review-"*)
        if [ "$(_task_mark "$wt" Issue)" = "$2" ]; then
          marked="${line#branch refs/heads/}" found="$wt"
          return 0
        fi
        ;;
    esac
  done <<< "$list"
}

# ----
# _task_go <session> — show the window agent of the session: switch to it inside
# tmux, attach to it in a terminal; elsewhere (a script) the message says where
_task_go() {
  if [ -n "${TMUX:-}" ]; then
    tmux select-window -t "=$1:=agent" && tmux switch-client -t "=$1"
  elif [ -t 0 ] && [ -t 1 ]; then
    tmux select-window -t "=$1:=agent" && tmux attach -t "=$1"
  fi
}

# ----
# _task_warn <line>... — a warning that does not stop the command
_task_warn() {
  printf '\033[1;33m⚠ %s\033[0m\n' "$@"
}

# ----
# _task_put <placeholder> <value> — replace each placeholder in filled by the
# value, literally: ${x//p/v} would turn & in the value into p on bash 5.2
_task_put() {
  local rest="$filled" out=""
  while :; do
    case "$rest" in
      *"$1"*) ;;
      *) break ;;
    esac
    out="$out${rest%%"$1"*}$2"
    rest="${rest#*"$1"}"
  done
  filled="$out$rest"
}

# ----
# _task_add <prompt> <label> <value> — add a value the prompt has no place for
# to filled: after a slash command as one more argument, else on a line
# "<label>: <value>"; nothing when the value is empty
_task_add() {
  [ -n "$3" ] || return 0
  case "$1" in
    /*) filled="$filled $3" ;;
    *) filled="$filled
$2: $3" ;;
  esac
}

# ----
# _task_fill <prompt> <url> — set filled to the prompt with {url} and {lang}
# (from $lang) replaced; a language the prompt has no {lang} for is added
_task_fill() {
  filled="$1"
  case "$1" in
    *'{lang}'*) _task_put '{lang}' "$lang" ;;
    *) _task_add "$1" "Chat language" "$lang" ;;
  esac
  _task_put '{url}' "$2"
}

# ----
# _task_authors <repo> <what> <api path>... — refuse when a comment or review at
# one of the paths (issues/<n>/comments, pulls/<n>/reviews, pulls/<n>/comments)
# is by an author outside the repo: the agent reads them too. Among reviews and
# review comments an author of GitHub's type Bot does not count (the login does
# not tell: Copilot has no [bot] in it). Only their association, type, login and
# link are read, never their text
_task_authors() {
  local repo="$1" what="$2" api_path kind bots authors author type login url
  shift 2
  for api_path; do
    case "$api_path" in
      */reviews) kind="A review" bots=true ;;
      pulls/*) kind="A review comment" bots=true ;;
      *) kind="A comment" bots=false ;;
    esac
    if ! authors="$(builtin cd "$repo" && gh api "repos/{owner}/{repo}/$api_path" \
      --paginate --jq '.[] | "\(.author_association) \(.user.type) \(.user.login) \(.html_url)"' < /dev/null)"; then
      _wt_log_red "gh could not read the comments and reviews of $what" "Is gh signed in? See: gh auth status"
      return 1
    fi
    while read -r author type login url; do
      [ "$bots:$type" = true:Bot ] && continue
      case "$author" in
        '' | OWNER | MEMBER | COLLABORATOR) ;;
        *)
          _wt_log_red "$kind on $what is by an author outside the repo" "$login ($author)" \
            "$url" "Read them first; --any-author takes it anyway"
          return 1
          ;;
      esac
    done <<< "$authors"
  done
}

# ----
# _task_locate <repo> <branch> — set found to the worktree of the branch, empty
# when none has it; refuses the main repo and a worktree whose folder is gone
_task_locate() {
  found="$(_task_worktree "$1" "$2")"
  case $? in
    0) ;;
    2)
      _wt_log_red "$2 is checked out in the main repo" "$1" "Nothing was created"
      return 1
      ;;
    *)
      _wt_log_red "Cannot list the worktrees of the main repo" "$1"
      return 1
      ;;
  esac
  if [ -n "$found" ] && [ ! -d "$found" ]; then
    _wt_log_red "The worktree of $2 is missing" "$found" \
      "Let git forget it first:" "git -C $(_task_quote "$1") worktree prune"
    return 1
  fi
}

# ----
# _task_ff <repo> <branch> <tip> <rev> — a local branch behind the tip (a local
# commit, named <rev> in messages) moves forward to it; one that has gone
# another way is left to the user
_task_ff() {
  local repo="$1" branch="$2" tip="$3" rev="$4" local_tip
  local_tip="$(git -C "$repo" rev-parse -q --verify "refs/heads/$branch")"
  if [ -z "$local_tip" ] || [ "$local_tip" = "$tip" ]; then
    return 0
  fi
  if git -C "$repo" merge-base --is-ancestor "$local_tip" "$tip"; then
    git -C "$repo" update-ref "refs/heads/$branch" "$tip" "$local_tip" && return 0
    _wt_log_red "Cannot move $branch forward to $rev" "Nothing was created"
    return 1
  elif ! git -C "$repo" merge-base --is-ancestor "$tip" "$local_tip"; then
    _wt_log_red "$branch and $rev have diverged" "It cannot move fast-forward; compare them:" \
      "git -C $(_task_quote "$repo") log --oneline --left-right $branch...$rev" "Nothing was created"
    return 1
  fi
}

# ----
# _task_no_hooks <repo> [<worktree>] — make sure each worktree of the repo can
# have its own git config (extensions.worktreeConfig in the repo's local config,
# turned on once), then give the worktree core.hooksPath=/dev/null: no git hook
# runs on the files of a review there, whoever runs git, also later. A main repo
# whose core.bare or core.worktree would then apply to every worktree is refused
_task_no_hooks() {
  if [ "$(git -C "$1" config --local --bool extensions.worktreeConfig)" != true ]; then
    if [ "$(git -C "$1" config --local --bool core.bare)" = true ] ||
      [ -n "$(git -C "$1" config --local core.worktree)" ]; then
      _wt_log_red "The main repo sets core.bare or core.worktree" "$1" \
        "A review needs extensions.worktreeConfig, which would apply them to every worktree" "Nothing was created"
      return 1
    fi
    if ! git -C "$1" config --local extensions.worktreeConfig true; then
      _wt_log_red "Cannot turn on extensions.worktreeConfig in the main repo" "$1" "Nothing was created"
      return 1
    fi
  fi
  [ -n "${2:-}" ] || return 0
  [ "$(git -C "$2" config --worktree core.hooksPath)" = /dev/null ] && return 0
  if ! git -C "$2" config --worktree core.hooksPath /dev/null; then
    _wt_log_red "Cannot turn git hooks off in the review worktree" "$2" "Remove it before you use it:" \
      "git -C $(_task_quote "$1") worktree remove --force $(_task_quote "$2")"
    return 1
  fi
}

# ----
# _task_open <name> <repo> <agent> <tmux> <kind> <what> <url> <branch> <prompt>
# <make> [<make args>...] — open the task or review (<kind>) of a branch in its
# worktree <name>-<branch>, tmux session of that name and window agent. An
# open one is opened again: a missing session or agent is started, an agent
# that runs gets no keys, and inside tmux it switches there. Else, unless that
# folder or session exists already, <make> <worktree> <make args>... makes the
# worktree. <tmux> is empty without a tmux layout: then the command that starts
# the agent is printed. For a review _task_start also sets set_issue, set_prs,
# set_all and untold, see there
_task_open() {
  local name="$1" project_dir="$2" agent_cmd="$3" use_tmux="$4" kind="$5" what="$6" url="$7" branch="$8" agent_prompt="$9"
  shift 9
  local make="$1" found label=Task started="Agent started" note="" check=true session_name wt_path marked=""
  shift
  session_name="$name-${branch//\//-}"
  session_name="${session_name//./_}" # as tmux writes it
  wt_path="$(_task_wt_path "$name" "$project_dir" "${branch//\//-}")"
  if [ "$kind" = review ]; then
    label=Review started="Review started; nothing was installed or run" note=" (nothing was installed or run there)"
    # Claude reads only the user's settings there (and the managed ones): the PR's own
    # .claude/settings*.json, its project hooks among them, are the PR's content
    case "${agent_cmd%% *}" in
      claude | claude-*) agent_cmd="$agent_cmd --setting-sources user" ;;
    esac
  fi
  _task_locate "$project_dir" "$branch" || return 1
  if [ -n "$found" ]; then
    # One made before reviews had their own git config gets it now
    if [ "$kind" = review ]; then
      _task_no_hooks "$project_dir" "$found" || return 1
      marked="$(_task_mark "$found" Issue)"
      if [ -n "$marked" ] && [ "$marked" = "$set_issue" ]; then
        _task_mark "$found" Prs "$set_all"
      fi
    fi
    if [ -z "$use_tmux" ]; then
      [ -z "$marked" ] || _task_mark "$found" Told "$set_prs"
      [ -z "$untold" ] || printf '\nNew in this review: %s\n' "$untold"
      printf '\n%s has its worktree already.\nStart the agent in the worktree%s:\n  cd %s && %s %s\n' \
        "$what" "$note" "$(_task_quote "$found")" "$agent_cmd" "$(_task_quote "$agent_prompt")"
      return 0
    fi
    if ! tmux has-session -t "=$session_name" 2> /dev/null; then
      "_${name}_wt_session" "$session_name" "$found"
      check=false
    fi
    _task_agent "$session_name" "$found" "$agent_cmd" "$agent_prompt" "$check"
    case $? in
      0)
        [ -z "$marked" ] || _task_mark "$found" Told "$set_prs"
        _wt_log_green "$label opened again, agent started" "$what: $url" "tmux: $session_name, window agent"
        [ -z "$untold" ] || printf 'New in this review: %s\n' "$untold"
        ;;
      2)
        _wt_log_green "$label opened again" "$what: $url" "tmux: $session_name, window agent" \
          "Something runs there already, so it got no keys"
        [ -z "$untold" ] || _task_warn "The agent there was not told of: $untold" \
          "Tell it, or end it and run this command again"
        ;;
      *) return 1 ;;
    esac
    _task_go "$session_name"
    return
  fi
  if [ -e "$wt_path" ]; then
    _wt_log_red "$wt_path exists" "but it is not the worktree of $branch" "Nothing was created"
    return 1
  fi
  # Its windows may run programs that must not get the agent's keys
  if [ -n "$use_tmux" ] && tmux has-session -t "=$session_name" 2> /dev/null; then
    _wt_log_red "$what has a tmux session already" "$session_name" "but no worktree; nothing was created"
    return 1
  fi
  "$make" "$wt_path" "$@" || return 1
  if [ -n "$set_issue" ]; then
    # The PRs first: cut off after any of these, task-clean still keeps the review
    _task_mark "$wt_path" Prs "$set_all"
    _task_mark "$wt_path" Told "$set_prs"
    _task_mark "$wt_path" Issue "$set_issue"
  fi
  if [ -z "$use_tmux" ]; then
    printf '\nStart the agent in the worktree%s:\n  cd %s && %s %s\n' \
      "$note" "$(_task_quote "$wt_path")" "$agent_cmd" "$(_task_quote "$agent_prompt")"
    return 0
  fi
  tmux has-session -t "=$session_name" 2> /dev/null || "_${name}_wt_session" "$session_name" "$wt_path"
  _task_agent "$session_name" "$wt_path" "$agent_cmd" "$agent_prompt" false || return 1
  _wt_log_green "$started" "$what: $url" "tmux: $session_name, window agent"
}

# ----
# _task_make_review <worktree> <repo> <branch> <n> — the worktree of the review
# of PR n, from the PR's head (also from a fork). Its code is only read: no env
# files, no install, no WT_AFTER_NEW, no git hook (one would run on the PR's
# files; the worktree's own git config keeps them off), and no upstream
_task_make_review() {
  local wt_path="$1" project_dir="$2" branch="$3" n="$4" head
  # By its hash, not through FETCH_HEAD: another fetch in the repo, as of a second
  # review started at the same time, may write that in between
  head="$(git -C "$project_dir" ls-remote origin "refs/pull/$n/head" < /dev/null)"
  head="${head%%[[:space:]]*}"
  if [ -z "$head" ] ||
    ! git -C "$project_dir" fetch -q --no-write-fetch-head origin "$head" < /dev/null; then
    _wt_log_red "Cannot fetch pull request $n from origin" "Nothing was created"
    return 1
  fi
  _task_ff "$project_dir" "$branch" "$head" "$head" || return 1
  _task_no_hooks "$project_dir" || return 1
  # Its own config does not exist yet, so the checkout gets the setting directly
  if git -C "$project_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$project_dir" -c core.hooksPath=/dev/null worktree add -q "$wt_path" "$branch"
  else
    git -C "$project_dir" -c core.hooksPath=/dev/null worktree add -q -b "$branch" "$wt_path" "$head"
  fi || {
    _wt_log_red "Cannot make the worktree of $branch" "Nothing was installed or run"
    return 1
  }
  _task_no_hooks "$project_dir" "$wt_path"
}

# ----
# _task_make_task <worktree> <name> <repo> <branch> <what> <n> — the worktree of
# a task, by <name>-wt-new. It comes back from its branch, but not after its PR
# was merged or closed, and not into the PR of someone else
_task_make_task() {
  local name="$2" project_dir="$3" branch="$4" what="$5" n="$6"
  local prs pr_state pr_author pr_url open_url="" open_author="" ended="" ended_state=""
  if ! prs="$(builtin cd "$project_dir" && gh pr list --head "$branch" --state all \
    --json state,author,url --jq '.[] | "\(.state) \(.author.login) \(.url)"')"; then
    _wt_log_red "gh could not tell whether $branch has a PR" "Nothing was created"
    return 1
  fi
  while read -r pr_state pr_author pr_url; do
    case "$pr_state" in
      OPEN) open_url="$pr_url" open_author="$pr_author" ;;
      MERGED | CLOSED) [ -z "$ended" ] && ended="$pr_url" ended_state="$pr_state" ;;
    esac
  done <<< "$prs"
  if [ -n "$open_url" ]; then
    _task_me "$project_dir" || return 1
    if [ "$open_author" != "$me" ]; then
      _wt_log_red "$branch has an open PR of $open_author" "$open_url" "Nothing was created"
      return 1
    fi
  elif [ -n "$ended" ]; then
    _wt_log_red "The PR of $branch is $(printf '%s' "$ended_state" | tr '[:upper:]' '[:lower:]')" "$ended" \
      "Its task is not opened again; nothing was created"
    return 1
  fi
  local remote="" remote_tip=""
  # Exit 2: origin has no such branch; anything else but 0: origin did not answer
  remote="$(git -C "$project_dir" ls-remote --exit-code origin "refs/heads/$branch" 2> /dev/null)"
  case $? in
    0) remote_tip="${remote%%[[:space:]]*}" ;;
    2)
      if [ "$what" = "Pull request $n" ]; then
        _wt_log_red "The branch $branch of pull request $n is not on origin" "Nothing was created"
        return 1
      fi
      # A remote-tracking branch that origin no longer has (deleted after its
      # merge) is stale: wt-new must not check it out
      if git -C "$project_dir" show-ref --verify --quiet "refs/remotes/origin/$branch" &&
        ! git -C "$project_dir" update-ref -d "refs/remotes/origin/$branch"; then
        _wt_log_red "Cannot remove the stale origin/$branch" "Nothing was created"
        return 1
      fi
      ;;
    *)
      _wt_log_red "Cannot ask origin whether $branch exists" "Nothing was created"
      return 1
      ;;
  esac
  if [ -n "$remote_tip" ] && git -C "$project_dir" show-ref --verify --quiet "refs/heads/$branch" &&
    [ "$(git -C "$project_dir" rev-parse "refs/heads/$branch")" != "$remote_tip" ]; then
    if ! git -C "$project_dir" fetch -q origin "refs/heads/$branch" < /dev/null; then
      _wt_log_red "Cannot fetch $branch from origin" "Nothing was created"
      return 1
    fi
    _task_ff "$project_dir" "$branch" "$remote_tip" "origin/$branch" || return 1
  fi
  if ! "$name-wt-new" "$branch"; then
    _wt_log_red "$name-wt-new failed; the agent was not started"
    return 1
  fi
}

# ----
# _task_start <name> <repo> <agent> <prompt> <tmux> <review prompt> <words
# prompt> [words...] — <project>-task. The first word that is not claude-<account>
# or an option decides: the number or URL of an issue or PR starts or opens
# its task (the user's own PR) or its review (somebody else's PR, or the open
# PRs of others that close the issue); any other words are a task in words, for
# which the agent starts here, in the main repo, to write its issue first; its
# prompt names claude-<account>, so that the task starts under it too.
# Open PRs of others that only mention the issue don't tell which is wanted, so
# nothing starts: --review takes them, and those that close it, as one review,
# --own starts a task of one's own whatever PRs there are. The review of an
# issue's PRs is marked with them (_task_mark), and both the plain number and
# --review go back to it; a review-<n> without the mark is only named. An
# address is read with any tail, one that is no issue or PR of this repo refused.
# After a number, claude-<account> starts instead of <agent>, and one other
# word is the language for {lang}: a code like ru or pt-BR, else English with a
# warning. A second word of a kind creates nothing. <tmux> is empty without a
# tmux layout (then it prints the command that starts the agent)
_task_start() {
  local name="$1" project_dir="$2" agent_cmd="$3" task_prompt="$4" use_tmux="$5" review_prompt="$6"
  local words_prompt="$7"
  shift 7
  local word n arg="" text="" lang="" lang_word="" lang_given=false account="" any_author=false way="" me="" filled
  local address="" repo_address=""
  local asked
  # Of a review: the PRs its agent is given; with the issue of a set, all PRs that
  # were ever in the set, and the URLs of those the agent there was not given yet
  local set_issue="" set_prs="" set_all="" untold=""
  local usage="Usage: $name-task <issue> [<language>] [claude-<account>] [--review|--own] [--any-author] | $name-task <task in words>"
  for word in "$@"; do
    case "$word" in
      --any-author)
        if [ "$any_author" = true ]; then
          _wt_log_red "$usage" "Only one --any-author"
          return 1
        fi
        any_author=true
        continue
        ;;
      --review | --own)
        # Inside a task in words it is one of the words
        if [ -z "$text" ]; then
          if [ -n "$way" ]; then
            _wt_log_red "$usage" "Only one of --review and --own"
            return 1
          fi
          way="$word"
          continue
        fi
        ;;
      claude-*)
        if [ -n "$account" ]; then
          _wt_log_red "$usage" "Only one claude-<account>: $account, $word"
          return 1
        fi
        account="$word"
        continue
        ;;
      -*)
        # Not one of the words of a task, nor a quoted sentence that starts with a dash
        case "${text:+a word}$word" in
          *[[:space:]]*) ;;
          *)
            _wt_log_red "$usage" "Unknown option: $word"
            return 1
            ;;
        esac
        ;;
    esac
    n=""
    if [ -z "$text" ] && ! _task_number "$word"; then
      _wt_log_red "$usage" "Not the address of an issue or PR: $word"
      return 1
    fi
    if [ -n "$text" ] || { [ -z "$arg" ] && [ -z "$n" ]; }; then
      text="${text:+$text }$word"
    elif [ -z "$arg" ]; then
      arg="$n" repo_address="$address"
    elif [ -n "$n" ]; then
      _wt_log_red "$usage" "Only one <issue>: $arg, $n"
      return 1
    elif [ "$lang_given" = true ]; then
      _wt_log_red "$usage" "Only one <language>: $lang_word, $word"
      return 1
    else
      lang_word="$word"
      lang_given=true
    fi
  done
  if [ -z "$arg" ] && [ -z "$text" ]; then
    _wt_log_red "$usage" "Give an issue or PR (number or URL), or the task in words"
    return 1
  fi
  if [ -n "$way" ] && [ -n "$text" ]; then
    _wt_log_red "$usage" "$way goes with the number or URL of an issue"
    return 1
  fi
  if [ -n "$account" ]; then
    # It is typed into a shell later, so only a plain command name passes
    case "${account#claude-}" in
      '' | *[!A-Za-z0-9_-]*)
        _wt_log_red "$usage" "Not a Claude account: $account" "<account> has only letters, digits, _ and -"
        return 1
        ;;
    esac
    # Any such command counts: a generated account or a function of the user's own
    if ! command -v "$account" > /dev/null 2>&1; then
      _wt_log_red "No command $account in this shell" "Claude accounts: CLAUDE_ACCOUNT_<N>_NAME in config.sh"
      return 1
    fi
    agent_cmd="$account"
  fi
  if [ -n "$text" ]; then
    # A task in words: the agent talks about its issue here and creates it after
    # the user's yes, then starts it by its number. The words are one argument,
    # never shell code; nothing is made in the main repo. The account is named
    # for the task's start, like a language without {lang}
    _task_fill "$words_prompt" "$text"
    _task_add "$words_prompt" "Claude account" "$account"
    _wt_log_green "The agent writes the issue first, here" "Nothing is made in the main repo; after your yes" \
      "it creates the issue and starts $name-task <number>"
    (builtin cd "$project_dir" && eval "$agent_cmd \"\$filled\"")
    return
  fi
  if [ "$lang_given" = true ]; then
    if _task_is_lang "$lang_word"; then
      lang="$lang_word"
    else
      _task_warn "Not a language code: $lang_word" "The chat stays in English (codes: ru, ua, pt-BR)"
    fi
  fi
  if ! command -v gh > /dev/null 2>&1; then
    _wt_log_red "$name-task needs gh (GitHub CLI)"
    return 1
  fi
  n="$arg"
  # The command again, for messages that offer it with one more option
  asked="$name-task $n${lang:+ $lang}${account:+ $account}"
  [ "$any_author" = true ] && asked="$asked --any-author"
  local info issue_url issue_state author login by what branch pr_info pr_state
  # Only these fields are read, and the login is only printed: title and body
  # never reach the shell. Issues and pull requests share their numbers
  if ! info="$(builtin cd "$project_dir" && gh api "repos/{owner}/{repo}/issues/$n" \
    --jq '[.html_url, .state, .author_association, .user.login] | join(" ")')"; then
    _wt_log_red "gh could not read issue $n" "Is gh signed in? See: gh auth status"
    return 1
  fi
  read -r issue_url issue_state author login <<< "$info"
  by="$login"
  case "$issue_url" in
    */issues/"$n") what="Issue $n" ;;
    */pull/"$n") what="Pull request $n" ;;
    *)
      _wt_log_red "GitHub gave no issue or pull request $n"
      return 1
      ;;
  esac
  address="${issue_url#https://}"
  address="$(printf '%s' "${address%/*/*}" | tr '[:upper:]' '[:lower:]')"
  if [ -n "$repo_address" ] && [ "$repo_address" != "$address" ]; then
    _wt_log_red "Not an issue or PR of this project's repo" "expected: $issue_url"
    return 1
  fi
  if [ "$what" = "Issue $n" ] && [ "$issue_state" != open ]; then
    _wt_log_red "Issue $n is $issue_state"
    return 1
  fi
  case "$author" in
    OWNER | MEMBER | COLLABORATOR) ;;
    *)
      if [ "$any_author" != true ]; then
        _wt_log_red "The author of $what is outside the repo" "$login ($author)" "$issue_url" \
          "Read it first; --any-author takes it anyway"
        return 1
      fi
      ;;
  esac
  [ "$any_author" = true ] || _task_authors "$project_dir" "$what" "issues/$n/comments" || return 1
  local found
  branch="issue-$n"
  if [ "$what" = "Pull request $n" ]; then
    if ! pr_info="$(builtin cd "$project_dir" && gh pr view "$n" --json state,headRefName \
      --jq '[.state, .headRefName] | join(" ")')"; then
      _wt_log_red "gh could not read pull request $n" "Is gh signed in? See: gh auth status"
      return 1
    fi
    read -r pr_state branch <<< "$pr_info"
    case "$pr_state" in
      OPEN) ;;
      *)
        _wt_log_red "Pull request $n is $(printf '%s' "$pr_state" | tr '[:upper:]' '[:lower:]')" "$issue_url" \
          "It is not opened again"
        return 1
        ;;
    esac
    _task_me "$project_dir" || return 1
    if [ "$by" != "$me" ]; then
      if [ "$way" = --own ]; then
        _wt_log_red "Pull request $n is by $by" "$issue_url" "--own goes with an issue or a PR of yours"
        return 1
      fi
      # Somebody else's PR: its review, which reads its reviews too
      [ "$any_author" = true ] || _task_authors "$project_dir" "$what" "pulls/$n/reviews" "pulls/$n/comments" ||
        return 1
      _task_fill "$review_prompt" "$issue_url"
      set_prs="$n"
      _task_open "$name" "$project_dir" "$agent_cmd" "$use_tmux" review "$what" "$issue_url" "review-$n" "$filled" \
        _task_make_review "$project_dir" "review-$n" "$n"
      return
    fi
    if [ "$way" = --review ]; then
      _wt_log_red "Pull request $n is your own" "$issue_url" "--review goes with an issue or a PR of somebody else"
      return 1
    fi
    # The user's own PR leads into its task: the worktree of its head branch,
    # whose name is a name of a worktree, a session and a branch here
    case "$branch" in
      '' | -* | *[!A-Za-z0-9._/-]*)
        _wt_log_red "The branch of pull request $n has an unusual name" "$branch" "Nothing was created"
        return 1
        ;;
    esac
  else
    # An open task of the issue is opened again before anything else is asked,
    # unless the review is asked for by name
    found=""
    [ "$way" = --review ] || _task_locate "$project_dir" "$branch" || return 1
    if [ -z "$found" ] && [ "$way" != --own ]; then
      # Open PRs of others that GitHub links to the issue (as by "closes #42"):
      # the task is being done there, so only their review starts, as one set.
      # PRs that only mention it (a chain often does) join with --review. Only
      # those of this repo count; the others are named. Each line:
      # <number> closes|mentions <state> <login> <association> <url>, and first
      # "0 older <n>" when there are more references than the 100 read.
      # An open review of the issue's set, known by its mark, is the one to go
      # back to: the PRs in it count without --review too
      local linked pr_n how pr_login pr_assoc pr_url first="" review_url="" elsewhere="" mentions="" older=""
      local marked marked_prs="" told="" own=false issue_too="" unseen="" beside=()
      _task_marked "$project_dir" "$n" || return 1
      if [ -n "$marked" ]; then
        marked_prs="$(_task_mark "$found" Prs)" told="$(_task_mark "$found" Told)"
      fi
      set_all="$marked_prs" unseen=" $marked_prs "
      # The issue goes along: PRs that only mention it don't lead the agent to what is wanted
      [ "$way" = --review ] && issue_too=" $issue_url"
      if ! linked="$(builtin cd "$project_dir" && gh api graphql -F owner='{owner}' -F repo='{repo}' \
        -F n="$n" -f query='query($owner: String!, $repo: String!, $n: Int!) {
          repository(owner: $owner, name: $repo) { issue(number: $n) {
            closedByPullRequestsReferences(first: 50, includeClosedPrs: false) { nodes { ...pr } }
            timelineItems(last: 100, itemTypes: [CROSS_REFERENCED_EVENT]) { filteredCount
              nodes { ... on CrossReferencedEvent { source { ...pr } } } } } } }
          fragment pr on PullRequest { number state url authorAssociation author { login } }' \
        --jq 'def pr($how): "\(.number) \($how) \(.state) \(.author.login) \(.authorAssociation) \(.url)";
          .data.repository.issue
          | (.timelineItems | .filteredCount - (.nodes | length) | select(. > 0) | "0 older \(.)"),
            (.closedByPullRequestsReferences.nodes[] | select(.state == "OPEN") | pr("closes")),
            (.timelineItems.nodes[].source | select(.number) | pr("mentions"))')"; then
        _wt_log_red "gh could not read the PRs linked to issue $n" "Is gh signed in? See: gh auth status"
        return 1
      fi
      while read -r pr_n how pr_state pr_login pr_assoc pr_url; do
        [ -n "$pr_n" ] || continue
        if [ "$how" = older ]; then
          older="$pr_state"
          continue
        fi
        # A PR that closes the issue mostly mentions it too; it is in the set already
        case " $review_url " in *" $pr_url "*) continue ;; esac
        case "$pr_url" in
          "${issue_url%/issues/*}/pull/$pr_n") ;;
          *)
            if [ "$pr_state" = OPEN ] && { [ "$how" = closes ] || [ "$way" = --review ]; }; then
              case " $elsewhere " in *" $pr_url "*) ;; *) elsewhere="${elsewhere:+$elsewhere }$pr_url" ;; esac
            fi
            continue
            ;;
        esac
        unseen="${unseen/ $pr_n / }"
        [ "$pr_state" = OPEN ] || continue
        _task_me "$project_dir" || return 1
        if [ "$pr_login" = "$me" ]; then
          # The user does the issue in it, so its task is their own
          [ "$how" = closes ] && own=true
          continue
        fi
        if [ "$how" = mentions ] && [ "$way" != --review ]; then
          case " $marked_prs " in
            *" $pr_n "*) issue_too=" $issue_url" ;;
            *)
              mentions="${mentions:+$mentions }$pr_url"
              continue
              ;;
          esac
        fi
        case "$pr_assoc" in
          OWNER | MEMBER | COLLABORATOR) ;;
          *)
            if [ "$any_author" != true ]; then
              _wt_log_red "A PR linked to issue $n is by an author outside the repo" "$pr_login ($pr_assoc)" \
                "$pr_url" "Read it first; --any-author takes it anyway"
              return 1
            fi
            ;;
        esac
        # Its comments and reviews count as those of a PR given by its number
        [ "$any_author" = true ] || _task_authors "$project_dir" "pull request $pr_n" "issues/$pr_n/comments" \
          "pulls/$pr_n/reviews" "pulls/$pr_n/comments" || return 1
        [ -z "$first" ] && first="$pr_n"
        review_url="${review_url:+$review_url }$pr_url"
        set_prs="${set_prs:+$set_prs }$pr_n"
        case " $set_all " in *" $pr_n "*) ;; *) set_all="${set_all:+$set_all }$pr_n" ;; esac
        if [ -n "$marked" ]; then
          case " $told " in *" $pr_n "*) ;; *) untold="${untold:+$untold }$pr_url" ;; esac
          continue
        fi
        _task_locate "$project_dir" "review-$pr_n" || return 1
        [ -z "$found" ] ||
          beside+=("$found: go on there with $name-task $pr_n, or remove it (with its .task/) by $name-wt-done review-$pr_n")
      done <<< "$(printf '%s\n' "$linked" | LC_ALL=C sort -u | sort -s -n -k 1,1)"
      [ -z "$elsewhere" ] || _task_warn "PRs of other repos are linked to issue $n: $elsewhere" "They are not reviewed here"
      if [ -n "$older" ] && { [ "$way" = --review ] || [ -z "$review_url" ]; }; then
        _task_warn "Issue $n has $older older references that were not looked at" \
          "A PR among them is not named here; its review starts by its own number"
      fi
      if [ -z "$review_url" ] && [ -n "$older" ] && [ -n "${unseen// /}" ]; then
        # They may be open, among the references that were not read
        _wt_log_red "Issue $n has an open review, but no reference to its PRs was read:$unseen" "$found" \
          "To go on there, while PR ${marked#review-} is open: $name-task ${marked#review-}" \
          "To start a task of your own: $asked --own" "Nothing was started"
        return 1
      fi
      if [ "$way" = --review ] && [ -z "$review_url" ]; then
        _wt_log_red "No open PR of somebody else closes or mentions issue $n" "$issue_url" "Nothing was created"
        return 1
      fi
      if [ -n "$review_url" ]; then
        # A review that is not marked as the one of this set is not taken over: its
        # agent may know other PRs. That of the only PR that closes the issue is the same one
        if [ ${#beside[@]} -gt 0 ] && { [ "$way" = --review ] || [ "$set_prs" != "$first" ]; }; then
          _wt_log_red "A PR of issue $n has a review of its own, so none starts for all of them: $review_url" \
            "${beside[@]}" "Nothing was created"
          return 1
        fi
        if [ -n "$marked" ]; then
          first="${marked#review-}"
          [ "$way" = --review ] ||
            _task_warn "Issue $n has an open review" "A task of your own instead: $asked --own"
        elif [ "$way" != --review ]; then
          _task_warn "Issue $n is already being done: $review_url" "Only the review starts, no task of your own"
        fi
      fi
      # Without a PR of others that closes it, the user's own PR or local branch
      # tells whose task it is; a mere mention does not. A PR on the task's branch
      # need not name the issue
      if [ -n "$mentions" ] && [ -z "$review_url" ] && [ "$own" = false ]; then
        if ! linked="$(builtin cd "$project_dir" && gh pr list --head "$branch" --state open \
          --json author --jq '.[].author.login')"; then
          _wt_log_red "gh could not tell whether $branch has a PR" "Nothing was created"
          return 1
        fi
        while read -r pr_login; do
          [ "$pr_login" = "$me" ] && own=true
        done <<< "$linked"
      fi
      if [ -n "$mentions" ] && [ -z "$review_url" ] && [ "$own" = false ] &&
        ! git -C "$project_dir" show-ref --verify --quiet "refs/heads/$branch"; then
        _wt_log_red "Open PRs of others mention issue $n, but none closes it: $mentions" \
          "To review them:             $asked --review" \
          "To start a task of your own: $asked --own" "Nothing was created"
        return 1
      fi
      [ -z "$mentions" ] || _task_warn "Open PRs of others only mention issue $n and are left out: $mentions" \
        "To review them too: $asked --review"
      if [ -n "$review_url" ]; then
        what="Issue $n"
        [ -n "$marked" ] || [ "$way" = --review ] || what="Pull request $first"
        _task_fill "$review_prompt" "$review_url$issue_too"
        set_issue="$n"
        _task_open "$name" "$project_dir" "$agent_cmd" "$use_tmux" review "$what" "$review_url" \
          "review-$first" "$filled" _task_make_review "$project_dir" "review-$first" "$first"
        return
      fi
    fi
  fi
  _task_fill "$task_prompt" "$issue_url"
  _task_open "$name" "$project_dir" "$agent_cmd" "$use_tmux" task "$what" "$issue_url" "$branch" "$filled" \
    _task_make_task "$name" "$project_dir" "$branch" "$what" "$n"
}

# ----
# _task_clean <name> <repo> [args...] — <project>-task-clean
_task_clean() {
  local name="$1" project_dir="$2"
  shift 2
  local dry_run=false yes=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry_run=true ;;
      --yes) yes=true ;;
      *)
        _wt_log_red "Usage: $name-task-clean [--dry-run] [--yes]"
        return 1
        ;;
    esac
    shift
  done
  if ! command -v gh > /dev/null 2>&1; then
    _wt_log_red "$name-task-clean needs gh (GitHub CLI)" "Nothing was removed"
    return 1
  fi
  local list line wt="" main_wt="" prefix="" branch tip heads number head contained missing unfetched current="" answer failed=0
  local tasks=() reviews=() remove=() kept=() pr_state prs open_prs
  if ! list="$(git -C "$project_dir" worktree list --porcelain)"; then
    _wt_log_red "Cannot list the worktrees of the main repo" "$project_dir"
    return 1
  fi
  # Tasks are the worktrees <name>-issue-<n> on their branch issue-<n>, reviews
  # the worktrees <name>-review-<n> on review-<n>; the first entry is the main
  # repo, whose path as git prints it gives the prefix. With WT_DIR the
  # project's file knows where they are, and what they are called
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt="${line#worktree }"
        if [ -z "$main_wt" ]; then
          main_wt="$wt"
          prefix="$(dirname "$main_wt")/$name-"
        fi
        ;;
      "branch refs/heads/issue-"*)
        branch="${line#branch refs/heads/}"
        case "${branch#issue-}" in
          '' | *[!0-9]*) ;;
          *) { [ "$wt" = "$prefix$branch" ] || [ "$wt" = "$(_task_wt_path "$name" "$project_dir" "$branch")" ]; } && tasks+=("$branch") ;;
        esac
        ;;
      "branch refs/heads/review-"*)
        branch="${line#branch refs/heads/}"
        case "${branch#review-}" in
          '' | *[!0-9]*) ;;
          *) { [ "$wt" = "$prefix$branch" ] || [ "$wt" = "$(_task_wt_path "$name" "$project_dir" "$branch")" ]; } && reviews+=("$branch") ;;
        esac
        ;;
    esac
  done <<< "$list"
  [ -n "${TMUX:-}" ] && current="$(tmux display-message -p '#S')"
  # Everything is checked before anything is removed
  for branch in "${tasks[@]}"; do
    if [ "$current" = "$name-$branch" ]; then
      kept+=("$branch  this command runs in its tmux session")
      continue
    fi
    # Whatever git config hides from a plain status counts, and so does a failing status
    wt="$(_task_worktree "$project_dir" "$branch")"
    if [ -n "$(git -C "$wt" status --porcelain --untracked-files=normal \
      --ignore-submodules=none 2>&1)" ]; then
      kept+=("$branch  uncommitted or untracked files")
      continue
    fi
    if ! heads="$(builtin cd "$project_dir" && gh pr list --head "$branch" --state merged \
      --json number,headRefOid --jq '.[] | "\(.number) \(.headRefOid)"')"; then
      _wt_log_red "GitHub did not answer about $branch" "Nothing was removed"
      return 1
    fi
    if [ -z "$heads" ]; then
      kept+=("$branch  no merged PR")
      continue
    fi
    # Merged when the branch ends in the last commit of a merged PR, or before it
    tip="$(git -C "$project_dir" rev-parse "refs/heads/$branch")"
    contained=false
    missing=false
    unfetched=false
    while read -r number head; do
      # That commit may exist only on GitHub (made on the PR's page, its branch
      # deleted after a squash merge), but the PR's own ref keeps it
      if ! git -C "$project_dir" cat-file -e "$head^{commit}" 2> /dev/null &&
        ! git -C "$project_dir" fetch -q origin "refs/pull/$number/head" < /dev/null; then
        unfetched=true
        continue
      fi
      if [ "$head" = "$tip" ] ||
        git -C "$project_dir" merge-base --is-ancestor "$tip" "$head" < /dev/null 2> /dev/null; then
        contained=true
      elif ! git -C "$project_dir" cat-file -e "$head^{commit}" 2> /dev/null; then
        missing=true
      fi
    done <<< "$heads"
    if [ "$contained" = true ]; then
      remove+=("$branch")
    elif [ "$unfetched" = true ]; then
      kept+=("$branch  the last commit of its merged PR could not be fetched from origin")
    elif [ "$missing" = true ]; then
      kept+=("$branch  the last commit of its merged PR is not on origin")
    else
      kept+=("$branch  commits that are not in its merged PR")
    fi
  done
  # A review is done when its PR is merged or closed, the one of a set when all its
  # PRs are. Its commits are not compared with the PR's: a WT_BEFORE_DONE may do
  # that, and stop the removal
  for branch in "${reviews[@]}"; do
    if [ "$current" = "$name-$branch" ]; then
      kept+=("$branch  this command runs in its tmux session")
      continue
    fi
    wt="$(_task_worktree "$project_dir" "$branch")"
    if [ -n "$(git -C "$wt" status --porcelain --untracked-files=normal \
      --ignore-submodules=none 2>&1)" ]; then
      kept+=("$branch  uncommitted or untracked files")
      continue
    fi
    prs="$(_task_mark "$wt" Prs | tr ' ' '\n')"
    if [ -z "$prs" ] && [ -n "$(_task_mark "$wt" Issue)" ]; then
      kept+=("$branch  the PRs of its set are not recorded (dev.reviewPrs)")
      continue
    fi
    open_prs=""
    while read -r number; do
      if ! pr_state="$(builtin cd "$project_dir" && gh pr view "$number" --json state --jq .state < /dev/null)"; then
        _wt_log_red "GitHub did not answer about pull request $number" "Nothing was removed"
        return 1
      fi
      case "$pr_state" in
        MERGED | CLOSED) ;;
        *) open_prs="${open_prs:+$open_prs, }$number" ;;
      esac
    done <<< "${prs:-${branch#review-}}"
    if [ -z "$open_prs" ]; then
      remove+=("$branch")
    elif [ -z "$prs" ]; then
      kept+=("$branch  its PR is open")
    else
      kept+=("$branch  open PRs of its set: $open_prs")
    fi
  done
  if [ ${#remove[@]} -gt 0 ]; then
    printf 'Done, to be removed (worktree, tmux session, local branch):\n'
    printf '  %s\n' "${remove[@]}"
  fi
  if [ ${#kept[@]} -gt 0 ]; then
    printf 'Kept:\n'
    printf '  %s\n' "${kept[@]}"
  fi
  if [ ${#remove[@]} -eq 0 ]; then
    _wt_log_green "No merged task or finished review to remove"
    return 0
  fi
  [ "$dry_run" = true ] && return 0
  if [ "$yes" != true ]; then
    printf 'Remove %s merged task(s) and finished review(s)? Their .task/ goes too. [y/N] ' "${#remove[@]}"
    read -r answer
    case "$answer" in
      y | Y) ;;
      *)
        printf 'Nothing was removed.\n'
        return 1
        ;;
    esac
  fi
  for branch in "${remove[@]}"; do
    "$name-wt-done" "$branch" || failed=1
  done
  return $failed
}
