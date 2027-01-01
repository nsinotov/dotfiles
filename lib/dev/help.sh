# shellcheck shell=bash
# Sourced by tools/dev — dev help

# dev_help [<command>] — short and exact: agents read it at each start
dev_help() {
  case "${1:-}" in
    wt | worktree)
      shift
      set -- "worktree${1:+ $1}"
      ;;
  esac
  case "${1:-}" in
    '' | help)
      cat << 'HELP'
Usage: dev <command> [-C <path>] [--json] [args]

Tasks, reviews and git worktrees of any repository on this machine, each with its
branch, its agent, and a tmux session or a background session of Claude Code. No setup is
needed; projects in config.sh add settings.

Commands:
  status [--all]                     What waits for you, what goes on, and whom you wait for
  task <issue|own PR>                Start its agent in a worktree of its own, or open it again
  review <PR|issue>...               The same to review PRs of others; nothing of them is run
  open <number|branch>               Show the conversation of a task or review
  pause <number|branch>... | --all   Pause background sessions of tasks and reviews
  resume <number|branch>... | --all  Let them go on, with --all those that a restart has ended
  worktree new <branch>              Make a worktree, or finish one that was interrupted
  worktree ls [--all]                List the worktrees of the repository, or of all known ones
  worktree rm <branch|path>...       Remove worktrees with their branches and sessions
  worktree rm --finished             Remove merged tasks and finished reviews
  run [<name>] [--force] [-- args]   Run a command of the project: app, test, ...; without a name list them
  stop [--force]                     Stop the app and the api of this checkout
  help [<command>]                   More about a command, such as: dev help worktree rm
dev wt is short for dev worktree.

dev works in the repository of the current folder, also from one of its worktrees.

Options of every command:
  -C <path>  Work as if dev had been called in that folder, as with git -C
  --json     The result as JSON, always one document. A failure is
             {"error": {code, kind (failed|usage|not-found|refused), message, details}}

stdout holds only the result, stderr the messages. Without a terminal nothing is asked, and
a server that does not answer is given up after a minute (a fetch after 15).
Exit codes: 0 done, 1 failed, 2 wrong usage, 3 not found or ambiguous, 4 refused (nothing changed).
An agent never passes --force or --any-author by itself: a refusal that names them is for the user.
HELP
      ;;
    worktree)
      cat << 'HELP'
Usage: dev worktree new <branch> [--from <base>]
       dev worktree ls [--all]
       dev worktree rm <branch|path>... [--force] [--dry-run]
       dev worktree rm --finished [--yes] [--dry-run]

Make, list and remove the git worktrees of a repository, each with its branch and its
tmux session. dev wt is short for dev worktree. dev task and dev review make theirs
themselves.

More: dev help worktree new, dev help worktree ls, dev help worktree rm
HELP
      ;;
    status)
      cat << 'HELP'
Usage: dev status [--all] [--cached] [--json]

What is open, in three groups: what waits for you, what is in progress, and whom you wait
for. It reads the tasks (~/.local/state/agent-forge/tasks/), the sessions of Claude under
each account of config.sh, in tmux and in the background, the worktrees and reviews of dev,
and GitHub. It starts, stops and changes none of them. It writes its own cache of GitHub and,
as dev worktree ls does, when dev has last seen a session alive.

The folder is the filter: in a repository or one of its worktrees that repository, in the
folder of a project (PROJECT_<N>_DIR, the deepest one) the project, elsewhere everything. PRs
of repositories that no project has are only under everything.

  --all     Everything, whatever the folder
  --cached  Never ask GitHub: show what was read last

GitHub is asked again when its answer is older than five minutes, or does not know a new
task; that takes about five seconds. The age of its answer is shown. A source that fails is
named at the end ("Not complete"), and the rest is shown all the same, with exit code 0. When
GitHub did not answer, or not all of it, the next minute shows its last answer without asking.
While another dev status asks GitHub, this one waits for its answer, ten seconds at most, and
then shows the last one.

Waits for you: a task in its interview, direction or result, with a question, or whose agent
does not work; an agent that asks; on your PRs a person's comment, requested changes, failed
CI, a conflict, an approval, nobody asked to review; PRs of others where your review is asked
for, or somebody answered your comment. A comment on your PR waits until you reply, react to it
(a thumbs-up is enough) or anybody resolves its thread. An answer to you on a PR of others waits
until you reply, react, review, or resolve the thread yourself: that its author resolved it does
not count. A PR of others that you have approved is done until your review is asked for again.
Comments of bots do not count. In progress: an agent that works, whatever its task
says, and one that you have paused. An accepted task stays until its PR is merged or closed.
Your drafts without a task are a number for each repository, unless a person's comment waits.
Assigned issues without a task or a PR of yours are a number too; the list behind the link
has those with one as well. An epic is the parent issue on GitHub, not one named in a text.

The question of an agent is shown only at a terminal, never by --json or in a pipe. Colours
only at a terminal, without NO_COLOR.

JSON: {version: 1, at, complete, scope, sources, entries, drafts, assigned}
  complete  false when a source failed or was not read to its end
  scope     {kind (all|project|repository), project, path}
  sources   [{name, ok, error, at (of GitHub's answer)}]
  entries   [{group (waits_for_you|in_progress|you_wait_for), kind (task|review|pr|session),
            state (waiting|working|paused|unknown|waiting_for_others|failed|ready), title, since,
            reasons: [{code, text, since}] (the first one decides), notes: [text], project,
            repository: {slug, path}, epics: [{number, title, url}] (the outermost first),
            issue: {number, title, url}, prs: [{number, title, url, draft, state}],
            task: {phase, accepted, questions (how many wait), updated}, worktree, session: {state, id, account, kind}}]
  drafts    [{project, repository, count, url}]
  assigned  {count, url}, null when GitHub was never read
What is not known or does not exist is null. The version changes when a field goes or gets
another meaning; new fields and codes may come without that. Codes of reasons: question, phase,
agent_asks, agent_idle, agent_failed, agent_works, paused, unknown, never_accepted, no_pr,
changes_requested, comment, ci_failed, conflict, approved, ready, draft, ask_review, ask_again,
review, ci (your PR); review_requested, answer, author, review_idle (PRs of others).

Examples:
  dev status
  dev status --all --json
HELP
      ;;
    task)
      cat << 'HELP'
Usage: dev task <issue|own PR> [--lang <code>] [--agent <name>] [--background|--tmux]
                [--any-author] [--json]
       dev task --new "<words>" [--lang <code>] [--agent <name>]

Start an agent on an issue of GitHub in a worktree of its own (branch issue-<n>), or on
your own open PR in the one of its branch, and print the path. <issue> is a number or an
address; one of another repository works when config.sh leads to a checkout of it. The
worktree is made as by dev worktree new. In tmux, the default, the agent starts in the window
agent of its session, and leaves a shell there when it ends. Without tmux the command that
starts it is printed on stderr and given as "start".

The same call again is safe: it opens the task again, starts a missing session or an agent
that has ended, and leaves one that runs alone. In a terminal it then goes to that window.
A removed task comes back from its branch: the local one, moved fast-forward to origin's,
the one on origin, or a new one. A stale origin/issue-<n> that origin no longer has is dropped.

In the background (--background, or AGENT_SESSION=background in config.sh) Claude Code gets
the same worktree, prompt and account, and no tmux session. The first call starts it and
returns; it sends a system notification when a turn ends or it asks. The same call again
opens the conversation in a terminal, and lets one that is paused or has ended go on. It
goes on when you leave it (left arrow, or ctrl+z back to the shell). An agent that is there
already, in tmux or in the background, stays where it is, whatever the setting says now.
Refused in the background (exit 4): an agent other than Claude Code; an account with ENV,
SECRET_ENV or PRE_CMD; a Claude Code without background sessions; a repository that the
account does not trust yet; a worktree with a session of Claude that dev has not started.
When one account does not answer, that is not known, and nothing starts either (exit 1).

Refused, with nothing made: a closed issue; a PR of somebody else (dev review), or of yours
from a fork; a branch whose PR is merged or closed, or belongs to someone else; a local branch
that has diverged from origin's; an author of the issue, or of a comment or review, who is not
owner, member or collaborator of the repository. Open PRs of others that close or mention
the issue are named ("others"), and the task starts all the same.

  --lang <code>   The language the agent talks in: two or three letters, maybe with a region
                  (ru, ua, pt-BR); default English
  --agent <name>  A command of your interactive shell, such as claude-<account>; default: AGENT
                  of the project, else claude
  --background    Start the agent as a background session of Claude Code
  --tmux          Start it in tmux, whatever AGENT_SESSION says
  --any-author    Take what outsiders wrote. Only the user, who has read it, decides this
  --new           A task in words, in a terminal only: the agent writes its issue with you, in
                  the main repository where it changes no file, and then starts its task

The prompt is CLAUDE_TASK_PROMPT of config.sh: {url} is the issue or PR, {lang} the language.
Only the number and the address of an issue reach a command line, never its title or text.

JSON: {repo, project, kind, urls, prs, branch, path, session, created, from, install,
       agent (started|continued|running|ended|pending|none), start, untold, others, behind,
       background (null in tmux, else {id, name, state, config_dir}; see dev help worktree ls)}

Examples:
  dev task 42
  dev task 42 --background
  dev task https://github.com/acme/core/issues/42 --lang ru --agent claude-work --json
  dev task --new "add a CSV export"
HELP
      ;;
    review)
      cat << 'HELP'
Usage: dev review <PR|issue>... [--lang <code>] [--agent <name>] [--background|--tmux]
                  [--any-author] [--json]

Start an agent that reviews open PRs of others, in the worktree review-<n> of the lowest
number, or open that review again, and print the path. Each <PR> or <issue> is a number or
an address, as in dev help task. An issue stands for the open PRs of others that
close or only mention it; they, and several arguments, are one review. PRs of other
repositories are named, not reviewed.

The code is only read: it comes from the PR's head, nothing is installed, copied or run,
WT_AFTER_NEW neither; git hooks stay off, and symbolic links are text files, through the
worktree's own git config (extensions.worktreeConfig is turned on once in the repository);
the branch has no upstream. Claude (claude or claude-<account>) starts there with
--setting-sources user, so the PR's own .claude/settings*.json never load.

The review of a set is marked in its worktree. The same call finds it again, also when its
first PR is merged; PRs that joined are named, and an agent that runs is not told of them
("untold"). New commits of the first PR are named too ("behind"), with the command that takes
them. A review of one PR that was started by its number is not taken over: it is named, with
how to go on.

Refused, with nothing made: your own PR (dev task); a merged or closed one; an issue without
such PRs; an author of a PR, a comment, a review or a review comment from outside the
repository. GitHub's type Bot does not count among reviews and review comments.

  --lang, --agent, --background, --tmux, --any-author   As in dev help task

JSON: as in dev help task, with kind "review"

Examples:
  dev review 57
  dev review 57 58 --lang ru
  dev review https://github.com/acme/core/issues/42 --json
HELP
      ;;
    open)
      cat << 'HELP'
Usage: dev open <number|address|branch> [--json]

Show the conversation of a task or review on this terminal, under the account it was
started with. The number or address is that of its issue or PR; the path of the worktree
works too. A background session that is paused, stopped, has ended or has failed is told
to go on first. One in tmux is shown there. It never starts a new one: that is dev task
and dev review. Without a terminal it opens nothing (exit 4). A number that no worktree is
known by is looked up on GitHub, as it may be the PR of a task; so do dev pause and dev
resume.

A background session goes on when you leave it: the left arrow leads to Claude's list of
sessions, ctrl+z back to the shell. What is typed into that list is no task of dev: it
starts in the main checkout.

JSON: {repo, branch, path, session, agent (running|continued|pending), background}

Examples:
  dev open 42
  dev open feature/login -C ~/work/acme
HELP
      ;;
    pause | resume)
      cat << 'HELP'
Usage: dev pause <number|address|branch>... [--json]
       dev pause --all [--json]
       dev resume <number|address|branch>... [--json]
       dev resume --all [--json]

Pause background sessions of tasks and reviews, and let them go on. pause ends the process
of a session and keeps its conversation; the app and the api of dev run keep running, and
dev stop ends them. resume tells it to go on, and to ask again what it was asking.

  --all  Every session of this repository and of the known ones (dev help worktree ls).
         dev resume --all is for after a restart of the machine: it lets those go on that
         worked then, or whose last turn an error has ended. It leaves what waits for an
         answer, has finished, was paused by dev pause, or was stopped or removed in Claude's
         own list, and names it. When the machine was off for two days, Claude calls stopped
         also what the restart has ended. So a stopped one goes on when the machine was
         started after the session was last seen alive, also if you had stopped it by hand
         before; without a restart since, or when that is not known, it is left

A line for each, tabs between: status, name, path or reason. The statuses of pause: paused,
done (it has finished). Of resume: resumed, running, waiting (open it to answer), done,
pending (it has not come up within half a minute); with --all also paused, stopped, gone,
unstarted. Of both: refused, not-found, failed.

JSON: [{name, status, reason, repo, branch, path, background}]

Examples:
  dev pause 42 57
  dev resume --all
HELP
      ;;
    'worktree new')
      cat << 'HELP'
Usage: dev worktree new <branch> [--from <base>] [--json]

Make a worktree and print its path. An existing local branch, or one on origin,
is checked out; else the branch starts from <base> (default: WT_BRANCH of the
project, else origin's default branch). Then the project's settings apply: env files,
PRETEST, WT_INSTALL, WT_AFTER_NEW, and a tmux session.
The same call again is safe: it prints the same path, finishes a setup that was
interrupted or failed, and tries a failed install again. A failed WT_INSTALL is only a
warning ("install": "failed").

JSON: {repo, project, branch, path, session, created, from, install}

Examples:
  dev worktree new feature/login
  dev worktree new fix-42 --from release -C ~/work/acme --json
HELP
      ;;
    'worktree ls')
      cat << 'HELP'
Usage: dev worktree ls [--all] [--json]

List the worktrees, a line each with tabs between: branch, state, path, tmux session.
The state is clean, or a list of: uncommitted, unpushed:<commits>, detached, locked,
missing (the folder is gone), setup-unfinished, install-failed, prs:<n>+<n> (a review of
several), prs-unknown (its mark is damaged), agent:<state of its background session>: working,
starting (its process is not there yet), waiting (for you), done, paused (dev pause), stopped
(in Claude's own list, or after a restart of a machine that was off for two days), failed (an
error, such as a limit, ended its turn), ended (it crashed, or the machine was restarted), gone
(from Claude's list), unstarted (its start was cut off), unknown (Claude did not answer, or is
not on the PATH). The list does not wait to tell starting from ended: without a process a
session is starting until ten seconds after dev has last started it, woken it or seen it alive.
So one that has just crashed may still show as starting, and one that was just woken without
dev as ended, for a moment. The commands that act on a session wait and look again.
Origin is not asked: unpushed counts what the last fetch did not see there.

  --all  Every known repository with its main checkout: the projects of config.sh, and the
         repositories directly in their folders (PROJECT_<N>_DIR)

JSON: [{repo, project, settings, kind (main|worktree), branch, path, session,
        uncommitted, unpushed, locked, missing, setup_finished, install_failed, prs, background}]
background is null, or {id, name, state, config_dir (null for Claude's default folder)}

Examples:
  dev worktree ls
  dev worktree ls --all --json
HELP
      ;;
    'worktree rm')
      cat << 'HELP'
Usage: dev worktree rm <branch|path>... [--force] [--dry-run] [--json]
       dev worktree rm --finished [--yes] [--dry-run] [--json]

Remove worktrees of the repository, each with its local branch, its background session
(taken out of Claude's list; Claude keeps the conversation), its own tmux sessions and the
servers dev run started there. Its own in tmux are the sessions opened in it that have its
name, or no pane elsewhere; what runs in them, an agent too, is named and ends.

Refused, with nothing changed (exit 4): uncommitted or untracked files; commits neither on
origin nor in a merged PR; what cannot be found out; a .task/ that nothing saves; a background
session that starts, works or waits for you (dev pause puts it aside), or with
AGENT_SESSION=background one of Claude there that dev has not started, also when an account
does not answer and this is not known (without claude on the PATH there is none, and dev says
so); a program that runs in the worktree in another tmux session; the main checkout; a locked
worktree; the one this command is called from. Other ignored files are not looked at.
WT_BEFORE_DONE and WT_STOP of config.sh run first, and their failure refuses too; for a review
WT_STOP does not run, as it is mostly code of the PR.

  --force     Lose uncommitted files, unpushed commits and .task/, and end a background
              session that works or waits. One that dev has not started stays and is named, as
              does its own while Claude does not answer or while it is still being started
              or woken; the same command again removes that. Only the user decides this
  --finished  Every issue-<n> whose commits are in a merged PR, also after a squash merge,
              and every review-<n> of which no PR is open any more. The others are kept,
              with the reason. It asks; without a terminal it needs --yes. When GitHub
              does not answer, nothing is removed. A branch on GitHub is never touched
  --dry-run   Check and list, remove nothing

A line for each, tabs between: status, name, path or reason. The statuses: removed,
would-remove, kept, refused, not-found, failed. One that is refused does not stop the
others. A removal that was cut off is finished by the same call.

JSON: [{name, status, reason, repo, branch, path, sessions, others}]; others are the tmux
sessions that stay and have a pane there

Examples:
  dev worktree rm feature/login
  dev worktree rm issue-12 issue-15 -C ~/work/acme --json
  dev worktree rm --finished --dry-run
HELP
      ;;
    run)
      cat << 'HELP'
Usage: dev run <name> [--force] [-- args]
       dev run [--json]

Run a command of the project, or list those it has: name, port, command, tabs between.
They are settings of config.sh: PROJECT_<N>_APP, _API, _TEST, _E2E, _STORYBOOK, _INSTALL
and _REINSTALL, in the project whose WT_REPO is this repository. Nothing is guessed from
the repository's files. They run in bash, which has no functions or aliases of your shell.

It runs at the top of the current checkout: the worktree you are in, or the main one.
PRETEST goes first, but not for e2e, and its failure stops; ENV is set, but not for installs.
The arguments after -- are appended.
stdout and the exit code are those of the command, or of a failed PRETEST. dev itself
fails with the codes of dev help before anything has started. It ends when the command
ends, so start a server in the background.

app and api run in a process group of their own. Started at a prompt they have the keyboard;
started by a script or an agent they get no input. The one that dev run started in this
checkout before is stopped first. Whoever else holds the port (_APP_PORT, _API_PORT) is named
and nothing starts: exit 4, or 1 when one was stopped.

  --force  End whoever holds the port, that process alone. Only the user decides this

JSON: [{name, command, port, pretest, env, path}]

Examples:
  dev run
  dev run test -- --watch=false src/login.spec.ts
  dev run app -C ~/work/acme.worktrees/issue-12
HELP
      ;;
    stop)
      cat << 'HELP'
Usage: dev stop [--force] [--json]

Stop the app and the api that dev run started in the current checkout, with the processes
of their group. Whatever else listens on their ports is named and stays, also when it was
started by hand in this checkout; that is no failure.

  --force  End these listeners too, each alone, not what started them. Only the user
           decides this

A line for each, tabs between: name, status, processes. The statuses: stopped,
not-running, failed (exit 1).

JSON: [{name, status, path, pids, others}]

Examples:
  dev stop
  dev stop -C ~/work/acme.worktrees/issue-12 --json
HELP
      ;;
    'worktree '*) dev_usage "Unknown command: $1" "There are: dev worktree new, dev worktree ls, dev worktree rm" ;;
    new | ls | rm) dev_usage "Unknown command: $1" "It is: dev worktree $1" ;;
    *) dev_usage "Unknown command: $1" ;;
  esac
}
