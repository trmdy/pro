# shellcheck shell=bash
# Core utilities: error handling, path helpers, slug validation, git/fs helpers.

die() {
  printf 'pro: %s\n' "$*" >&2
  exit 1
}

need_jq() {
  command -v jq >/dev/null 2>&1 || die "jq is required"
}

require_val() {
  [ "$2" -ge 2 ] || die "$1 requires a value"
}

tmpfile() {
  mktemp "${TMPDIR:-/tmp}/pro.XXXXXX"
}

tmpfile_for() {
  local target="$1" dir
  dir=$(dirname "$target")
  mktemp "$dir/.pro-tmp.XXXXXX"
}

# mkdir-based locks keep read-modify-write JSON updates and index rebuilds from
# trampling each other. They need no non-stock macOS utilities and are released
# on normal exit and common termination signals.
declare -a _PRO_HELD_LOCKS=()
_PRO_LOCK_TRAPS_INSTALLED="${_PRO_LOCK_TRAPS_INSTALLED:-0}"

_release_file_lock_if_owned() {
  local lock="$1" owner=""
  [ -f "$lock/owner" ] && owner=$(sed -n '1p' "$lock/owner" 2>/dev/null || true)
  [ "$owner" = "$$" ] || return 0
  rm -f "$lock/owner"
  rmdir "$lock" 2>/dev/null || true
}

_release_all_file_locks() {
  local lock
  for lock in "${_PRO_HELD_LOCKS[@]}"; do
    _release_file_lock_if_owned "$lock"
  done
}

file_lock_acquire() {
  local target="$1" outvar="$2" lock_dir attempts=0
  lock_dir="$target.pro-lock"
  while ! mkdir "$lock_dir" 2>/dev/null; do
    local owner=""
    [ -f "$lock_dir/owner" ] && owner=$(sed -n '1p' "$lock_dir/owner" 2>/dev/null || true)
    case "$owner" in
      ''|*[!0-9]*) ;;
      *)
        if ! kill -0 "$owner" 2>/dev/null; then
          rm -f "$lock_dir/owner"
          rmdir "$lock_dir" 2>/dev/null || true
          continue
        fi
        ;;
    esac
    attempts=$((attempts + 1))
    [ "$attempts" -lt 200 ] || die "timed out waiting for lock: $lock_dir"
    sleep 0.05
  done
  printf '%s\n' "$$" >"$lock_dir/owner"
  _PRO_HELD_LOCKS+=("$lock_dir")
  if [ "$_PRO_LOCK_TRAPS_INSTALLED" -ne 1 ]; then
    trap '_release_all_file_locks' EXIT
    trap '_release_all_file_locks; exit 130' HUP INT TERM
    _PRO_LOCK_TRAPS_INSTALLED=1
  fi
  printf -v "$outvar" '%s' "$lock_dir"
}

file_lock_release() {
  local lock="$1"
  _release_file_lock_if_owned "$lock"
}

shell_quote() {
  printf "'"
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
  printf "'"
}

abspath() {
  local target="${1:-$PWD}"
  if [ -d "$target" ]; then
    (cd "$target" && pwd -P)
  else
    local dir base
    dir=$(dirname "$target")
    base=$(basename "$target")
    (cd "$dir" && printf '%s/%s\n' "$(pwd -P)" "$base")
  fi
}

is_slug() {
  case "$1" in
    _*|.*|''|*-|-* ) return 1 ;;
  esac
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]]
}

pretty_name() {
  printf '%s\n' "$1" | tr '-' ' ' | awk '{
    for (i = 1; i <= NF; i++) {
      $i = toupper(substr($i, 1, 1)) substr($i, 2)
    }
    print
  }'
}

root_path() {
  if [ -n "${_PRO_ROOT_RESOLVED:-}" ]; then
    printf '%s\n' "$_PRO_ROOT_RESOLVED"
    return
  fi
  mkdir -p "$PRO_ROOT"
  _PRO_ROOT_RESOLVED=$(cd "$PRO_ROOT" && pwd -P)
  printf '%s\n' "$_PRO_ROOT_RESOLVED"
}

code_root() {
  local root="${PRO_CODE_ROOT:-$HOME/Code}"
  if [ -d "$root" ]; then
    (cd "$root" && pwd -P)
  else
    printf '%s\n' "$root"
  fi
}

# Best-effort: resolve the repo's "default" branch via origin/HEAD, then by
# checking for common names (main/master/trunk), then current HEAD.
default_branch_of() {
  local repo="$1" branch origin_head
  origin_head=$(git -C "$repo" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||' || true)
  if [ -n "$origin_head" ]; then printf '%s\n' "$origin_head"; return; fi
  local b
  for b in main master trunk; do
    if git -C "$repo" show-ref --verify --quiet "refs/heads/$b"; then
      printf '%s\n' "$b"; return
    fi
  done
  branch=$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)
  [ -n "$branch" ] || die "cannot determine default branch for $repo"
  printf '%s\n' "$branch"
}

# Move a file or directory into $PRO_TRASH_DIR (default ~/.Trash), prefixed
# and timestamped to keep recoveries straightforward.
trash_path() {
  local src="$1" prefix="$2" trash ts dest base stem n
  trash="${PRO_TRASH_DIR:-$HOME/.Trash}"
  [ -d "$trash" ] || die "trash dir not found: $trash (use --hard to delete permanently)"
  ts=$(date +%Y%m%d-%H%M%S)
  base=$(basename "$src")
  stem="$trash/${prefix}-${base}-${ts}"
  dest="$stem"
  if [ -e "$dest" ]; then
    n=2
    while [ -e "$stem-$n" ]; do n=$((n + 1)); done
    dest="$stem-$n"
  fi
  mv "$src" "$dest"
  printf '%s\n' "$dest"
}
