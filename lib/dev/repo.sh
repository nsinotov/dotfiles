# shellcheck shell=bash
# Sourced by tools/dev — find the repository a call is about

# ----
# dev_main_of <folder> — the main checkout of the repository the folder is in,
# also from a linked worktree or a subfolder; status 1 when it is in none
dev_main_of() {
  (
    cd "$1" 2> /dev/null || exit 1
    top="$(git rev-parse --show-toplevel 2> /dev/null)" || exit 1
    # In the main checkout git has one folder of its own, in a linked worktree two
    if [ "$(git rev-parse --git-dir)" -ef "$(git rev-parse --git-common-dir)" ]; then
      printf '%s\n' "$top"
    else
      list="$(git worktree list --porcelain)" || exit 1
      list="${list%%$'\n'*}"
      printf '%s\n' "${list#worktree }"
    fi
  )
}

# ----
# dev_known — the main checkouts config.sh leads to, a path a line: each
# PROJECT_<N>_WT_REPO, then what is directly in each PROJECT_<N>_DIR. A linked
# worktree has a file .git, so only a folder .git counts there
dev_known() {
  local i dir
  {
    for i in $(dev_blocks); do dev_block "$i" WT_REPO; done
    for i in $(dev_blocks); do
      dir="$(dev_block "$i" DIR)"
      [ -n "$dir" ] || continue
      for dir in "$dir" "$dir"/*/; do printf '%s\n' "${dir%/}"; done
    done
  } | while IFS= read -r dir; do
    if [ -n "$dir" ] && [ -d "$dir/.git" ]; then dev_real "$dir"; fi
  done | awk '!seen[$0]++'
}

# ----
# dev_slug <URL of a remote> — owner/repo in lower case (also of git@host:owner/repo.git);
# nothing for a local path. The host does not count: remotes use names of ~/.ssh/config
# there
dev_slug() {
  local url="$1"
  case "$url" in
    /* | ./* | ../* | file:*) return 0 ;;
    *://*)
      url="${url#*://}"
      url="${url#*/}"
      ;;
    *:*) url="${url#*:}" ;;
    *) return 0 ;;
  esac
  url="${url#/}"
  url="${url%/}"
  printf '%s\n' "${url%.git}" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# dev_slugs <folder> [<remote>] — the same of the remotes of a repository, a line each, as
# they are configured, before url.<base>.insteadOf changes them
dev_slugs() {
  git -C "$1" config --get-regexp "^remote[.]${2:-.*}[.]url\$" | while read -r _ url; do dev_slug "$url"; done
}

# ----
# dev_repo [<host/owner/repo>] — set DEV_MAIN (the main checkout), DEV_COMMON (its .git)
# and the settings S_*, for the repository of the current folder. <host/owner/repo>
# comes from the address of an issue or PR: when no remote of the current one has it
# (that of a fork may be called upstream), the repository is taken from the ones
# config.sh leads to, if exactly one of them has that origin. A current one whose
# remotes tell no address stays, as dev_issue compares the address with GitHub's.
# DEV_AT is what a command in a message needs to work from the caller's folder
dev_repo() {
  local slug="${1:-}" hits dir own=""
  slug="${slug#*/}" DEV_AT=""
  DEV_MAIN="$(dev_main_of .)" || DEV_MAIN=""
  [ -z "$DEV_MAIN" ] || own="$(dev_slugs "$DEV_MAIN")"
  if [ -n "$slug" ] && ! grep -qxF "$slug" <<< "$own"; then
    hits="$(dev_known | while IFS= read -r dir; do
      [ "$(dev_slugs "$dir" origin)" != "$slug" ] || printf '%s\n' "$dir"
    done)"
    [ -n "$hits" ] || [ -n "$own" ] || hits="$DEV_MAIN"
    case "$hits" in
      '') dev_die 3 "The address is of $slug, and this folder is not in that repository" "$(pwd)" \
        "Call dev in the folder of $slug, or name it: -C <path>" ;;
      *$'\n'*)
        dev_say "Several folders have $slug as their origin"
        printf '%s\n' "$hits" | sed 's/^/  /' >&2
        dev_die 3 "It is not clear which folder of $slug is meant" "Call dev in one of them, or name it: -C <path>"
        ;;
    esac
    [ "$DEV_MAIN" = "$hits" ] || DEV_ELSEWHERE=true
    DEV_MAIN="$hits"
  fi
  [ -n "$DEV_MAIN" ] || dev_die 3 "This folder is in no git repository" "$(pwd)" \
    "Call dev in a repository, or name its folder: -C <path>. dev worktree ls --all lists the known ones"
  # git would act on an outer repository, or has no checkout to work with
  if [ "$(git -C "$DEV_MAIN" rev-parse --is-inside-work-tree 2> /dev/null)" != true ] ||
    ! [ "$(git -C "$DEV_MAIN" rev-parse --show-toplevel 2> /dev/null)" -ef "$DEV_MAIN" ]; then
    dev_die 4 "The main repo is not the top of a git repository" "$DEV_MAIN"
  fi
  DEV_COMMON="$(cd "$DEV_MAIN" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
  [ "${DEV_ELSEWHERE:-}" != true ] || DEV_AT=" -C $(dev_quote "$DEV_MAIN")"
  dev_settings
  dev_quiet_ssh
}

# ----
# dev_origin <git arguments> — git in the main checkout, for what asks origin. A fetch
# may bring much, so it gets more time; both end when nothing comes for a minute
dev_origin() {
  local limit=60
  [ "$1" != fetch ] || limit=900
  dev_limit "$limit" git -C "$DEV_MAIN" -c http.lowSpeedLimit=1 -c http.lowSpeedTime=60 "$@"
}

# dev_has_origin — whether the repository has a remote called origin
dev_has_origin() { [ -n "$(git -C "$DEV_MAIN" config remote.origin.url)" ]; }

# ----
# dev_base — set S_BASE, the branch new ones start from, unless its block names
# it: origin's default branch, as git remembers it or else as origin says;
# without origin main, master or the branch of the main checkout. Status 1 when
# none is known
dev_base() {
  [ -z "$S_BASE" ] || return 0
  if dev_has_origin; then
    S_BASE="$(git -C "$DEV_MAIN" symbolic-ref -q refs/remotes/origin/HEAD)"
    S_BASE="${S_BASE#refs/remotes/origin/}"
    [ -n "$S_BASE" ] || S_BASE="$(dev_origin ls-remote --symref origin HEAD 2> /dev/null |
      awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }')"
  else
    local name
    for name in main master "$(git -C "$DEV_MAIN" symbolic-ref -q --short HEAD)"; do
      [ -n "$name" ] && git -C "$DEV_MAIN" show-ref --verify --quiet "refs/heads/$name" || continue
      S_BASE="$name"
      break
    done
  fi
  [ -n "$S_BASE" ]
}
