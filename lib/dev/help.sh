# shellcheck shell=bash
# Sourced by tools/dev — dev help

# dev_help [<command>] — short and exact: agents read it at each start
dev_help() {
  case "${1:-}" in
    '' | help)
      cat << 'HELP'
Usage: dev <command> [-R <repo>] [--json] [args]

Git worktrees of any repository on this machine, each with its branch and its
tmux session. No setup is needed; projects in config.sh add settings.

Commands:
  new <branch> [--from <base>]           Make a worktree, or finish one that was interrupted
  ls [--all]                             List the worktrees of the repository, or of all known ones
  rm <branch|path>... [--force] [--dry-run]
                                         Remove worktrees with their branches and sessions
  rm --finished [--yes] [--dry-run]      Remove merged tasks and finished reviews
  run [<name>] [--force] [-- args]       Run a command of the project: app, test, ...; without a name list them
  stop [--force]                         Stop the app and the api of this checkout
  help [<command>]                       More about a command

Options of every command:
  -R, --repo <repo>  The repository; default: the one of the current folder, also from a worktree.
                     <repo> is a project of config.sh, the folder name of a known repository
                     (dev ls --all), a path that begins with / . or ~, owner/repo, or a GitHub URL
  --json             The result as JSON

stdout holds only the result, stderr the messages. Without a terminal nothing is asked.
Exit codes: 0 done, 1 failed, 2 wrong usage, 3 not found or ambiguous, 4 refused (nothing changed).
HELP
      ;;
    new)
      cat << 'HELP'
Usage: dev new <branch> [--from <base>] [-R <repo>] [--json]

Make a worktree and print its path. An existing local branch, or one on origin,
is checked out; else the branch starts from <base> (default: WT_BRANCH of the
project, else origin's default branch). Then the project's settings apply: env files,
PRETEST, WT_INSTALL, WT_AFTER_NEW, and a tmux session.
The same call again is safe: it prints the same path, and finishes a setup that was
interrupted or failed. A failed WT_INSTALL is only a warning ("install": "failed").

JSON: {repo, project, branch, path, session, created, from, install}

Examples:
  dev new feature/login
  dev new fix-42 --from release -R acme --json
HELP
      ;;
    ls)
      cat << 'HELP'
Usage: dev ls [--all | -R <repo>] [--json]

List the worktrees, a line each with tabs between: branch, state, path, tmux session.
The state is clean, or a list of: uncommitted, unpushed:<commits>, detached, locked,
missing (the folder is gone), setup-unfinished, prs:<n>+<n> (a review of several). Origin is not asked: unpushed
counts what the last fetch did not see there.

  --all  Every known repository with its main checkout: the projects of config.sh, and the
         repositories directly in their folders (PROJECT_<N>_DIR)

JSON: [{repo, project, settings, kind (main|worktree), branch, path, session,
        uncommitted, unpushed, locked, missing, setup_finished, prs}]

Examples:
  dev ls
  dev ls --all --json
HELP
      ;;
    rm)
      cat << 'HELP'
Usage: dev rm <branch|path>... [--force] [--dry-run] [-R <repo>] [--json]
       dev rm --finished [--yes] [--dry-run] [-R <repo>] [--json]

Remove worktrees, each with its local branch and the tmux sessions opened in it,
whoever made them. Refused, with nothing changed (exit 4): uncommitted or untracked
files; commits neither on origin nor in a merged PR; what cannot be found out; a
.task/ that nothing saves; the main checkout; a locked worktree; the one this
command runs in. Other ignored files are not looked at. WT_BEFORE_DONE and
WT_STOP of config.sh run first, and their failure refuses too.

  --force     Lose uncommitted files, unpushed commits and .task/. Only the user decides this
  --finished  Every issue-<n> whose commits are in a merged PR, and every review-<n>
              of which no PR is open any more. It asks; without a terminal it needs --yes
  --dry-run   Check and list, remove nothing

A line for each, tabs between: status, name, path or reason. The statuses: removed,
would-remove, kept, refused, not-found, failed. One that is refused does not stop the others.

JSON: [{name, status, reason, repo, branch, path, sessions}]

Examples:
  dev rm feature/login
  dev rm issue-12 issue-15 -R acme --json
  dev rm --finished --dry-run
HELP
      ;;
    run)
      cat << 'HELP'
Usage: dev run <name> [--force] [-R <repo>] [-- args]
       dev run [--json] [-R <repo>]

Run a command of the project, or list those it has: name, port, command, tabs between.
They are settings of config.sh: PROJECT_<N>_APP, _API, _TEST, _E2E, _STORYBOOK, _INSTALL
and _REINSTALL, in the project whose WT_REPO is this repository. Nothing is guessed from
the repository's files.

It runs at the top of the current worktree, or of the one -R names by its path; from
elsewhere in the main checkout. PRETEST goes first, but not for e2e, and its failure
stops; ENV is set, but not for installs. The arguments after -- are appended.
stdout and the exit code are those of the command, or of a failed PRETEST. dev itself
fails with the codes of dev help before anything has started. It ends when the command
ends, so start a server in the background.

app and api run in a process group of their own and get no input, so no keys either. The
one that dev run started in this checkout before is stopped first. Whoever else holds the
port (_APP_PORT, _API_PORT) is named and nothing starts: exit 4, or 1 when one was stopped.

  --force  End whoever holds the port, that process alone. Only the user decides this

JSON: [{name, command, port, pretest, env, path}]

Examples:
  dev run
  dev run test -- --watch=false src/login.spec.ts
  dev run app -R ~/work/acme.worktrees/issue-12
HELP
      ;;
    stop)
      cat << 'HELP'
Usage: dev stop [--force] [-R <repo>] [--json]

Stop the app and the api that dev run started in the current worktree, or in the one -R
names by its path, with the processes of their group. Whatever else listens on their ports
is named and stays, also when it was started by hand in this checkout; that is no failure.

  --force  End these listeners too, each alone, not what started them. Only the user
           decides this

A line for each, tabs between: name, status, processes. The statuses: stopped,
not-running, failed (exit 1).

JSON: [{name, status, path, pids, others}]

Examples:
  dev stop
  dev stop -R ~/work/acme.worktrees/issue-12 --json
HELP
      ;;
    *) dev_usage "Unknown command: $1" ;;
  esac
}
