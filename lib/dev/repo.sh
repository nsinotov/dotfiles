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
# dev_known — the main checkouts dev knows by name, a path a line: each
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
    [ -n "$dir" ] && [ -d "$dir/.git" ] && dev_real "$dir"
  done | awk '!seen[$0]++'
}

# ----
# dev_slug <URL> — owner/repo in lower case, of a web page or of a remote (also
# git@host:owner/repo.git); nothing for a local path. The host does not count:
# remotes use names of ~/.ssh/config there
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
  url="${url%%[?#]*}"
  url="${url#/}"
  case "$url" in
    */*/issues | */*/issues/* | */*/pull/* | */*/pulls | */*/tree/* | */*/blob/* | */*/commit/*)
      url="$(printf '%s\n' "$url" | cut -d / -f 1,2)"
      ;;
  esac
  url="${url%/}"
  printf '%s\n' "${url%.git}" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# dev_pick <what was asked> <paths> — set DEV_MAIN when there is exactly one path;
# status 1 when there is none
dev_pick() {
  case "$2" in
    '') return 1 ;;
    *$'\n'*)
      dev_say "$1 fits several repositories"
      printf '%s\n' "$2" | sed 's/^/  /' >&2
      dev_die 3 "Name one by its path: -R <path>"
      ;;
  esac
  DEV_MAIN="$2"
}

# ----
# dev_repo [<name|path|owner/repo|URL>] — set DEV_MAIN (the main checkout),
# DEV_COMMON (its .git), DEV_HERE (the path given, else the current folder) and
# the settings S_*; the default is the repository of
# the current folder. A path begins with / . or ~, so that owner/repo is never
# mistaken for one
dev_repo() {
  local want="${1:-}" i dir hits="" slug
  DEV_MAIN="" DEV_BLOCK="" DEV_HERE=.
  case "$want" in
    '')
      DEV_MAIN="$(dev_main_of .)" ||
        dev_die 3 "The current folder is in no git repository" "$(pwd)" "Name one: -R <name|path|owner/repo|URL>; dev ls --all lists the known ones"
      ;;
    /* | . | ./* | .. | ../* | '~' | '~/'*)
      case "$want" in '~'*) want="$HOME${want#\~}" ;; esac
      DEV_MAIN="$(dev_main_of "$want")" || dev_die 3 "No git repository at $want"
      DEV_HERE="$want"
      ;;
    *:* | */*)
      slug="$(printf '%s\n' "$want" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
      case "$want" in *:*) slug="$(dev_slug "$want")" ;; esac
      case "$slug" in
        ?*/?*) ;;
        *) dev_die 2 "Not a repository: $want" "Give a name, a path that begins with / . or ~, owner/repo, or a URL" ;;
      esac
      # The address as it is configured, before url.<base>.insteadOf changes it
      hits="$({
        dev_main_of .
        dev_known
      } | awk '!seen[$0]++' | while IFS= read -r dir; do
        [ "$(dev_slug "$(git -C "$dir" config remote.origin.url)")" != "$slug" ] || printf '%s\n' "$dir"
      done)"
      dev_pick "$want" "$hits" ||
        dev_die 3 "No known repository has $slug as its origin" \
          "dev knows the repositories of the projects in config.sh, and those directly in their folders" \
          "Any other one goes by its path: -R <path>"
      ;;
    *)
      for i in $(dev_blocks); do
        [ "$(dev_block "$i" NAME)" = "$want" ] || continue
        dir="$(dev_block "$i" WT_REPO)"
        [ -n "$dir" ] || break # only a folder: maybe a repository has that name
        [ -d "$dir" ] || dev_die 3 "Cannot enter the main repo of $want" "$dir"
        DEV_BLOCK="$i"
        DEV_MAIN="$(dev_real "$dir")"
        break
      done
      if [ -z "$DEV_MAIN" ]; then
        for i in $(dev_blocks); do
          dir="$(dev_block "$i" WT_REPO)"
          [ "$(basename "$dir")" != "$want" ] || [ ! -d "$dir" ] || hits="$hits$(dev_real "$dir")"$'\n'
        done
        dev_pick "$want" "$(printf '%s' "$hits" | awk '!seen[$0]++')" ||
          dev_pick "$want" "$(dev_known | awk -v n="$want" -F / '$NF == n')" ||
          dev_die 3 "No known repository is called $want" "dev ls --all lists the known ones; any other one goes by its path: -R <path>"
      fi
      ;;
  esac
  # git would act on an outer repository, or has no checkout to work with
  if [ "$(git -C "$DEV_MAIN" rev-parse --is-inside-work-tree 2> /dev/null)" != true ] ||
    ! [ "$(git -C "$DEV_MAIN" rev-parse --show-toplevel 2> /dev/null)" -ef "$DEV_MAIN" ]; then
    dev_die 4 "The main repo is not the top of a git repository" "$DEV_MAIN"
  fi
  DEV_COMMON="$(cd "$DEV_MAIN" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
  dev_settings
  dev_quiet_ssh
}

# dev_repo_word — the repository as -R takes it from any folder
dev_repo_word() {
  case "$S_SOURCE" in "project "*) printf '%s\n' "$S_NAME" ;; *) printf '%s\n' "$DEV_MAIN" ;; esac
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
    [ -n "$S_BASE" ] || S_BASE="$(git -C "$DEV_MAIN" ls-remote --symref origin HEAD 2> /dev/null |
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
