# `pro tmp` — quickly create throwaway scratch directories.
# Layout: <root>/_tmp/<stamp>  (or  <root>/_tmp/<name>-<stamp>)
# Override the base with $PRO_TMP_DIR. The base lives under $PRO_ROOT by
# default and uses the reserved `_` prefix so it never looks like an area.

cmd_tmp_help() {
  cat <<'USAGE'
pro tmp - quickly create throwaway scratch directories

Usage:
  pro tmp                  Create a fresh timestamped tmp dir and print its path.
  pro tmp <name>           Print (creating if needed) the tmp dir named <name>.
                             Stable: re-running returns the same dir.
  pro tmp l|ls|list        List existing tmp dirs, newest first (name<TAB>age).
  pro tmp d|clean [opts]   Remove tmp dirs (default: older than 7 days).
                             --days N   age threshold in days (default 7)
                             --all      remove every tmp dir regardless of age
                             --hard     skip ~/.Trash, delete permanently

Base dir: $PRO_TMP_DIR (defaults to $PRO_ROOT/_tmp).
Source shell/pro.zsh so `pro tmp` cd's into the new directory.
USAGE
}

# Resolve the tmp base directory, creating it on demand.
tmp_base() {
  local base="${PRO_TMP_DIR:-$(root_path)/_tmp}"
  mkdir -p "$base"
  (cd "$base" && pwd -P)
}

_tmp_mtime() {
  local path="$1" mtime
  mtime=$(stat -f %m "$path" 2>/dev/null) || mtime=$(stat -c %Y "$path" 2>/dev/null) || return 1
  case "$mtime" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$mtime"
}

_tmp_age() {
  local mtime="$1" now age
  now=$(date +%s)
  age=$((now - mtime))
  [ "$age" -ge 0 ] || age=0
  if [ "$age" -lt 60 ]; then
    printf '<1m\n'
  elif [ "$age" -lt 3600 ]; then
    printf '%dm\n' "$((age / 60))"
  elif [ "$age" -lt 86400 ]; then
    printf '%dh\n' "$((age / 3600))"
  else
    printf '%dd\n' "$((age / 86400))"
  fi
}

# `pro tmp [name]` — print a scratch dir's absolute path, creating it if needed.
# With a name, the dir is named exactly <name> and is stable: re-running with
# the same name returns the same dir (so you cd back into it). Without a name,
# a fresh timestamped dir is created every time.
cmd_tmp_new() {
  local name="${1:-}" base stamp label dir n
  base=$(tmp_base)
  if [ -n "$name" ]; then
    is_slug "$name" || die "invalid tmp name: $name"
    dir="$base/$name"
    if [ -e "$dir" ]; then
      [ -d "$dir" ] || die "not a directory: $dir"
    else
      mkdir "$dir"
    fi
    printf '%s\n' "$dir"
    return
  fi
  stamp=$(date +%Y%m%d-%H%M%S)
  label="$stamp"
  dir="$base/$label"
  if [ -e "$dir" ]; then
    n=2
    while [ -e "$base/$label-$n" ]; do n=$((n + 1)); done
    dir="$base/$label-$n"
  fi
  mkdir "$dir"
  printf '%s\n' "$dir"
}

# `pro tmp ls` — list scratch dirs, newest first, with a human-readable age.
cmd_tmp_ls() {
  local base dir name mtime age
  base=$(tmp_base)
  for dir in "$base"/*/; do
    [ -d "$dir" ] || continue
    dir=${dir%/}
    name=${dir##*/}
    mtime=$(_tmp_mtime "$dir") || continue
    age=$(_tmp_age "$mtime")
    printf '%s\t%s\t%s\n' "$mtime" "$name" "$age"
  done | sort -rn -k1,1 | awk -F '\t' '{print $2 "\t" $3}'
}

# `pro tmp clean` — trash (or delete) old scratch dirs.
cmd_tmp_clean() {
  local days=7 all=0 hard=0 base dir count=0 trashed
  while [ $# -gt 0 ]; do
    case "$1" in
      --days) days="${2:-}"; [ -n "$days" ] || die "--days needs a value"; shift 2 ;;
      --days=*) days="${1#--days=}"; shift ;;
      --all)  all=1;  shift ;;
      --hard) hard=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown flag: $1" ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  case "$days" in
    ''|*[!0-9]*) die "--days must be a non-negative integer: $days" ;;
  esac
  base=$(tmp_base)
  for dir in "$base"/*/; do
    [ -d "$dir" ] || continue
    dir=${dir%/}
    if [ "$all" -eq 0 ]; then
      # Skip dirs modified within the last $days days.
      [ -n "$(find "$dir" -maxdepth 0 -mtime +"$days" 2>/dev/null)" ] || continue
    fi
    if [ "$hard" -eq 1 ]; then
      rm -rf "$dir"
      printf 'deleted %s\n' "${dir##*/}" >&2
    else
      trashed=$(trash_path "$dir" "tmp")
      printf 'trashed %s -> %s\n' "${dir##*/}" "$trashed" >&2
    fi
    count=$((count + 1))
  done
  printf 'pro tmp: cleaned %d dir(s)\n' "$count" >&2
}

cmd_tmp() {
  local sub="${1:-}"
  case "$sub" in
    -h|--help|help) cmd_tmp_help ;;
    l|ls|list) shift; cmd_tmp_ls "$@" ;;
    d|clean|rm|remove) shift; cmd_tmp_clean "$@" ;;
    *) cmd_tmp_new "$@" ;;
  esac
}
