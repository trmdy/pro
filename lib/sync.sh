# shellcheck shell=bash
# Git-first SSH sync for the repo implied by the current directory.

_default_remote_root() {
  if [ -n "${PRO_REMOTE_ROOT:-}" ]; then
    printf '%s\n' "$PRO_REMOTE_ROOT"
    return
  fi
  case "$PRO_ROOT" in
    "$HOME") printf '~\n' ;;
    "$HOME"/*) printf '~/%s\n' "${PRO_ROOT#"$HOME"/}" ;;
    *) printf '%s\n' "$PRO_ROOT" ;;
  esac
}

_parse_ssh_target() {
  local spec="$1" root="${2:-}" host path
  [ -n "$spec" ] || die "ssh host is required"

  host="$spec"
  if [ -z "$root" ]; then
    case "$spec" in
      *:*)
        host=${spec%%:*}
        path=${spec#*:}
        case "$host" in
          *'['*|*']'*)
            host="$spec"
            ;;
          *)
            case "$path" in
              /*|~*)
                if [ -n "$host" ] && [ -n "$path" ]; then
                  root="$path"
                else
                  host="$spec"
                fi
                ;;
              *)
                host="$spec"
                ;;
            esac
            ;;
        esac
        ;;
    esac
  fi

  [ -n "$root" ] || root=$(_default_remote_root)
  printf '%s\t%s\n' "$host" "$root"
}

_cleanup_sync_tmp() {
  local bundle="$1" remote_tmp="$2" host="$3" remote_out="$4"
  rm -f "$bundle"
  [ -z "$remote_out" ] || rm -f "$remote_out"
  if [ -n "$remote_tmp" ]; then
    # shellcheck disable=SC2029
    ssh "$host" "rm -f $(shell_quote "$remote_tmp")" >/dev/null 2>&1 || true
  fi
}

_current_sync_repo_record() {
  local top ctx kind area project repo branch origin head
  top=$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null) || die "run inside a git repo"
  ctx=$(repo_context_for "$top")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
      ;;
    *)
      die "run inside a pro-managed primary repo, worktree, or checkout"
      ;;
  esac

  [ -z "$(git -C "$top" status --porcelain 2>/dev/null)" ] \
    || die "refusing to sync dirty working tree: $top"
  branch=$(git -C "$top" symbolic-ref --short HEAD 2>/dev/null) \
    || die "refusing to sync detached HEAD: $top"
  head=$(git -C "$top" rev-parse --verify HEAD 2>/dev/null) \
    || die "repo has no commits: $top"
  origin=$(git -C "$top" remote get-url origin 2>/dev/null || true)

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$top" "$area" "$project" "$repo" "$branch" "$origin" "$head"
}

cmd_sync() {
  local target="" remote_root="" remote_info host bundle remote_tmp record
  local repo_dir area project repo branch origin head remote_cmd remote_repo remote_out

  while [ $# -gt 0 ]; do
    case "$1" in
      --root|--remote-root)
        [ $# -ge 2 ] || die "$1 requires a path"
        remote_root="$2"; shift 2
        ;;
      --root=*|--remote-root=*)
        remote_root="${1#*=}"; shift
        ;;
      --)
        shift; break
        ;;
      -?*)
        die "unknown sync flag: $1"
        ;;
      *)
        if [ -z "$target" ]; then
          target="$1"
        elif [ -z "$remote_root" ]; then
          remote_root="$1"
        else
          die "too many sync arguments"
        fi
        shift
        ;;
    esac
  done
  [ -n "$target" ] || die "usage: pro sync HOST [REMOTE_ROOT] (use HOST REMOTE_ROOT for hosts containing colons)"

  remote_info=$(_parse_ssh_target "$target" "$remote_root")
  host=$(printf '%s\n' "$remote_info" | awk -F '\t' '{print $1}')
  remote_root=$(printf '%s\n' "$remote_info" | awk -F '\t' '{print $2}')

  record=$(_current_sync_repo_record)
  repo_dir=$(printf '%s\n' "$record" | awk -F '\t' '{print $1}')
  area=$(printf '%s\n' "$record" | awk -F '\t' '{print $2}')
  project=$(printf '%s\n' "$record" | awk -F '\t' '{print $3}')
  repo=$(printf '%s\n' "$record" | awk -F '\t' '{print $4}')
  branch=$(printf '%s\n' "$record" | awk -F '\t' '{print $5}')
  origin=$(printf '%s\n' "$record" | awk -F '\t' '{print $6}')
  head=$(printf '%s\n' "$record" | awk -F '\t' '{print $7}')

  bundle=$(tmpfile)
  remote_tmp=""
  remote_out=""
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"' EXIT
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - HUP; kill -HUP $$' HUP
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - INT; kill -INT $$' INT
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - TERM; kill -TERM $$' TERM

  git -C "$repo_dir" bundle create "$bundle" "$branch" >/dev/null
  remote_tmp=$(ssh "$host" "mktemp /tmp/pro-sync.bundle.XXXXXX")
  scp -q "$bundle" "$host:$remote_tmp"

  remote_cmd="PRO_SYNC_BUNDLE=$(shell_quote "$remote_tmp") \
PRO_SYNC_ROOT=$(shell_quote "$remote_root") \
PRO_SYNC_AREA=$(shell_quote "$area") \
PRO_SYNC_PROJECT=$(shell_quote "$project") \
PRO_SYNC_REPO=$(shell_quote "$repo") \
PRO_SYNC_BRANCH=$(shell_quote "$branch") \
PRO_SYNC_ORIGIN=$(shell_quote "$origin") \
PRO_SYNC_HEAD=$(shell_quote "$head") sh -s"

  remote_out=$(tmpfile)
  if ! ssh "$host" "$remote_cmd" >"$remote_out" <<'REMOTE'
set -eu

die() {
  printf 'pro: %s\n' "$*" >&2
  exit 1
}

expand_remote_root() {
  case "$1" in
    "~") printf '%s\n' "$HOME" ;;
    "~/"*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

bundle=$PRO_SYNC_BUNDLE
root=$(expand_remote_root "$PRO_SYNC_ROOT")
area=$PRO_SYNC_AREA
project=$PRO_SYNC_PROJECT
repo=$PRO_SYNC_REPO
branch=$PRO_SYNC_BRANCH
origin=$PRO_SYNC_ORIGIN
head=$PRO_SYNC_HEAD

trap 'rm -f "$bundle"' EXIT
trap 'rm -f "$bundle"; trap - HUP; kill -HUP $$' HUP
trap 'rm -f "$bundle"; trap - INT; kill -INT $$' INT
trap 'rm -f "$bundle"; trap - TERM; kill -TERM $$' TERM

command -v git >/dev/null 2>&1 || die "git is required on remote host"
mkdir -p "$root"
root=$(cd "$root" && pwd -P)
repo_dir="$root/$area/$project/repos/$repo"
parent=$(dirname "$repo_dir")

if [ -e "$repo_dir" ] && ! git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  die "remote path exists but is not a git repo: $repo_dir"
fi

if [ ! -e "$repo_dir" ]; then
  mkdir -p "$parent"
  git clone --quiet --branch "$branch" "$bundle" "$repo_dir"
  if [ -n "$origin" ]; then
    git -C "$repo_dir" remote set-url origin "$origin" 2>/dev/null \
      || git -C "$repo_dir" remote add origin "$origin"
  else
    git -C "$repo_dir" remote remove origin >/dev/null 2>&1 || true
  fi
else
  [ -z "$(git -C "$repo_dir" status --porcelain 2>/dev/null)" ] \
    || die "refusing to sync into dirty remote tree: $repo_dir"

  git -C "$repo_dir" fetch --quiet "$bundle" "refs/heads/$branch:refs/remotes/pro-sync/$branch"
  fetched=$(git -C "$repo_dir" rev-parse "refs/remotes/pro-sync/$branch")
  [ "$fetched" = "$head" ] || die "bundle head mismatch for $branch"
  git -C "$repo_dir" update-ref -d "refs/remotes/pro-sync/$branch"

  if git -C "$repo_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$repo_dir" merge-base --is-ancestor "refs/heads/$branch" "$fetched" \
      || die "remote branch '$branch' is not an ancestor of local '$branch'"
    git -C "$repo_dir" update-ref "refs/heads/$branch" "$fetched"
  else
    git -C "$repo_dir" branch "$branch" "$fetched"
  fi

  git -C "$repo_dir" checkout -q "$branch"
  git -C "$repo_dir" reset --hard -q "$fetched"
fi

printf '%s\n' "$repo_dir"
REMOTE
  then
    _cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"
    trap - EXIT HUP INT TERM
    return 1
  fi
  remote_repo=$(cat "$remote_out")
  rm -f "$remote_out"

  rm -f "$bundle"
  ssh "$host" "rm -f $(shell_quote "$remote_tmp")" >/dev/null 2>&1 || true
  trap - EXIT HUP INT TERM

  printf '%s\n' "$remote_repo"
}

cmd_push() {
  cmd_sync "$@"
}

cmd_pull() {
  local target="" remote_root="" remote_info host bundle remote_tmp record
  local repo_dir area project repo branch local_head remote_cmd remote_head fetched
  local remote_out

  while [ $# -gt 0 ]; do
    case "$1" in
      --root|--remote-root)
        [ $# -ge 2 ] || die "$1 requires a path"
        remote_root="$2"; shift 2
        ;;
      --root=*|--remote-root=*)
        remote_root="${1#*=}"; shift
        ;;
      --)
        shift; break
        ;;
      -?*)
        die "unknown pull flag: $1"
        ;;
      *)
        if [ -z "$target" ]; then
          target="$1"
        elif [ -z "$remote_root" ]; then
          remote_root="$1"
        else
          die "too many pull arguments"
        fi
        shift
        ;;
    esac
  done
  [ -n "$target" ] || die "usage: pro pull HOST [REMOTE_ROOT] (use HOST REMOTE_ROOT for hosts containing colons)"

  remote_info=$(_parse_ssh_target "$target" "$remote_root")
  host=$(printf '%s\n' "$remote_info" | awk -F '\t' '{print $1}')
  remote_root=$(printf '%s\n' "$remote_info" | awk -F '\t' '{print $2}')

  record=$(_current_sync_repo_record)
  repo_dir=$(printf '%s\n' "$record" | awk -F '\t' '{print $1}')
  area=$(printf '%s\n' "$record" | awk -F '\t' '{print $2}')
  project=$(printf '%s\n' "$record" | awk -F '\t' '{print $3}')
  repo=$(printf '%s\n' "$record" | awk -F '\t' '{print $4}')
  branch=$(printf '%s\n' "$record" | awk -F '\t' '{print $5}')
  local_head=$(printf '%s\n' "$record" | awk -F '\t' '{print $7}')

  bundle=$(tmpfile)
  remote_tmp=""
  remote_out=""
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"' EXIT
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - HUP; kill -HUP $$' HUP
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - INT; kill -INT $$' INT
  trap '_cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"; trap - TERM; kill -TERM $$' TERM

  remote_tmp=$(ssh "$host" "mktemp /tmp/pro-pull.bundle.XXXXXX")
  remote_cmd="PRO_PULL_BUNDLE=$(shell_quote "$remote_tmp") \
PRO_PULL_ROOT=$(shell_quote "$remote_root") \
PRO_PULL_AREA=$(shell_quote "$area") \
PRO_PULL_PROJECT=$(shell_quote "$project") \
PRO_PULL_REPO=$(shell_quote "$repo") \
PRO_PULL_BRANCH=$(shell_quote "$branch") sh -s"

  remote_out=$(tmpfile)
  if ! ssh "$host" "$remote_cmd" >"$remote_out" <<'REMOTE'
set -eu

die() {
  printf 'pro: %s\n' "$*" >&2
  exit 1
}

expand_remote_root() {
  case "$1" in
    "~") printf '%s\n' "$HOME" ;;
    "~/"*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

bundle=$PRO_PULL_BUNDLE
root=$(expand_remote_root "$PRO_PULL_ROOT")
area=$PRO_PULL_AREA
project=$PRO_PULL_PROJECT
repo=$PRO_PULL_REPO
branch=$PRO_PULL_BRANCH

command -v git >/dev/null 2>&1 || die "git is required on remote host"
[ -d "$root" ] || die "remote root not found: $root"
root=$(cd "$root" && pwd -P)
repo_dir="$root/$area/$project/repos/$repo"

[ -e "$repo_dir" ] || die "remote repo not found: $repo_dir"
git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || die "remote path exists but is not a git repo: $repo_dir"
[ -z "$(git -C "$repo_dir" status --porcelain 2>/dev/null)" ] \
  || die "refusing to pull from dirty remote tree: $repo_dir"
git -C "$repo_dir" show-ref --verify --quiet "refs/heads/$branch" \
  || die "remote branch '$branch' not found: $repo_dir"

head=$(git -C "$repo_dir" rev-parse --verify "refs/heads/$branch")
git -C "$repo_dir" bundle create "$bundle" "$branch" >/dev/null
printf '%s\n' "$head"
REMOTE
  then
    _cleanup_sync_tmp "$bundle" "$remote_tmp" "$host" "$remote_out"
    trap - EXIT HUP INT TERM
    return 1
  fi
  remote_head=$(cat "$remote_out")
  rm -f "$remote_out"

  scp -q "$host:$remote_tmp" "$bundle"
  git -C "$repo_dir" fetch --quiet "$bundle" "+refs/heads/$branch:refs/remotes/pro-pull/$branch"
  fetched=$(git -C "$repo_dir" rev-parse "refs/remotes/pro-pull/$branch")
  [ "$fetched" = "$remote_head" ] || die "bundle head mismatch for $branch"
  git -C "$repo_dir" update-ref -d "refs/remotes/pro-pull/$branch"
  git -C "$repo_dir" merge-base --is-ancestor "$local_head" "$fetched" \
    || die "local branch '$branch' is not an ancestor of remote '$branch'"
  git -C "$repo_dir" update-ref "refs/heads/$branch" "$fetched"
  git -C "$repo_dir" checkout -q "$branch"
  git -C "$repo_dir" reset --hard -q "$fetched"

  rm -f "$bundle"
  ssh "$host" "rm -f $(shell_quote "$remote_tmp")" >/dev/null 2>&1 || true
  trap - EXIT HUP INT TERM

  printf '%s\n' "$repo_dir"
}
