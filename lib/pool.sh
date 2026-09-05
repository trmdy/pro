# shellcheck shell=bash
# `pro pool` — named pools of long-lived checkouts beside a project's repos/.
# Pool config lives in project.json under repo_config.<repo>.pools[]; members are
# checkouts/<repo>/<pool>-<n> directories. Membership is derived from the
# directory name (folder-native): any checkout named <pool>-<n> with a purely
# numeric <n> belongs to pool <pool>. Numbering is monotonic — the next member
# is max existing + 1; gaps left by deleted members are never reused.

cmd_pool_help() {
  cat <<'USAGE'
pro pool - manage named pools of checkouts (see: pro co)

Usage:
  pro pool                     List pools in current project/repo (or show help)
  pro pool l|ls|list           List pools (name, branch, per-member branch+dirty)
                                 --porcelain  stable machine format:
                                   pool TSV:   pool <repo> <name> <branch>
                                               <maxOccupancy> <maxSize> <minFree>
                                               (minFree is '-' when unset)
                                   member TSV: member <repo> <pool> <n> <path>
                                               <branch> <dirty> <ahead> <behind>
  pro pool c|create <name>     Define pool <name> on the current repo
                                 -b BRANCH      base branch (default: repo default)
                                 --occupancy N  max occupants per member (default 1)
                                 --max-size N   soft member cap (default 32)
                                 --min-free N   advisory free-member floor (hive's
                                                daemon pre-extends below it; 0/unset
                                                disables)
                                 --size N       pre-extend N members
  pro pool e|extend <name> [N] Clone the next N members (default 1) from the
                                 primary (exactly `pro co c`), check out the
                                 base branch; prints created paths
  pro pool d|delete <name>     Drop pool config
                                 --members       trash member checkouts too
                                                 (same safety rails as `pro co d`)
                                 --keep-members  keep members as ad-hoc checkouts
                                 --force         allow dirty members with --members
  pro pool y|sync <name>       Per-member sync to origin/<base branch>: skip
                                 dirty (skipped-dirty) and off-base members
                                 (skipped-parked), ff when possible (synced-ff),
                                 else rebase (synced-rebase); a conflicted
                                 rebase is aborted and the member reverted
                                 byte-identical (failed-rebase-reverted).
                                 Nonzero exit if any member failed.
                                 --strict  atomic all-or-nothing: preflight +
                                           rollback, like `pro co Y`
                                           (parked members are still skipped)

Inside a multi-repo project, qualify with REPO:NAME.
maxSize is a soft limit: extending past it succeeds with a loud warning.
USAGE
}

_pool_project_file() {
  printf '%s/%s/%s/project.json\n' "$(root_path)" "$1" "$2"
}

# All pool records configured for AREA PROJECT REPO, one compact JSON per line.
_pool_records() {
  local file
  file=$(_pool_project_file "$1" "$2")
  [ -f "$file" ] || return 0
  jq -c --arg repo "$3" '
    def legacy_repo_config:
      reduce (.repos[]? | select((.name // "") != "")) as $item ({};
        ($item | del(.name, .path, .remote, .branch, .head)) as $config
        | if ($config | length) == 0 then . else .[$item.name] = $config end
      );
    ((legacy_repo_config * (.repo_config // {}))[$repo].pools // [])[]
  ' "$file" 2>/dev/null
}

# One pool record by name; prints it, or returns 1 when not configured.
_pool_record() {
  local rec
  rec=$(_pool_records "$1" "$2" "$3" | jq -c --arg name "$4" 'select(.name == $name)' | sed -n '1p')
  [ -n "$rec" ] || return 1
  printf '%s\n' "$rec"
}

# Insert or replace a pool record on the repo's entry in project.json.
_pool_write() {
  local area="$1" project="$2" repo="$3" record="$4" file tmp lock
  ensure_project "$area" "$project"
  file=$(_pool_project_file "$area" "$project")
  [ -f "$file" ] || die "missing project.json: $file"
  file_lock_acquire "$file" lock
  tmp=$(tmpfile_for "$file")
  if ! jq --arg repo "$repo" --argjson pool "$record" '
    .repo_config[$repo] = (.repo_config[$repo] // {})
    | .repo_config[$repo].pools = ([ .repo_config[$repo].pools[]? | select(.name != $pool.name) ] + [$pool])
  ' "$file" >"$tmp"; then
    rm -f "$tmp"
    die "failed to write $file"
  fi
  mv "$tmp" "$file"
  file_lock_release "$lock"
}

# Remove a pool record (all entries with that name) from the repo's entry.
_pool_erase() {
  local area="$1" project="$2" repo="$3" name="$4" file tmp lock
  ensure_project "$area" "$project"
  file=$(_pool_project_file "$area" "$project")
  [ -f "$file" ] || die "missing project.json: $file"
  file_lock_acquire "$file" lock
  tmp=$(tmpfile_for "$file")
  if ! jq --arg repo "$repo" --arg name "$name" '
    if .repo_config[$repo] == null then .
    else .repo_config[$repo].pools = [ .repo_config[$repo].pools[]? | select(.name != $name) ]
      | if .repo_config[$repo].pools == [] then del(.repo_config[$repo].pools) else . end
      | if (.repo_config[$repo] | length) == 0 then del(.repo_config[$repo]) else . end
    end
  ' "$file" >"$tmp"; then
    rm -f "$tmp"
    die "failed to write $file"
  fi
  mv "$tmp" "$file"
  file_lock_release "$lock"
}

# Member checkouts of POOL, sorted by n ascending. Output: n<TAB>path.
_pool_members() {
  local area="$1" project="$2" repo="$3" pool="$4" base dir name n
  base="$(root_path)/$area/$project/checkouts/$repo"
  [ -d "$base" ] || return 0
  find "$base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r dir; do
    name=$(basename "$dir")
    case "$name" in
      "$pool"-*) ;;
      *) continue ;;
    esac
    n=${name#"$pool"-}
    case "$n" in
      ''|*[!0-9]*) continue ;;
    esac
    printf '%s\t%s\n' "$n" "$dir"
  done | sort -n
}

# Next member number: max existing + 1 (never reuses gaps).
_pool_next_n() {
  local max
  max=$(_pool_members "$@" | cut -f1 | sort -n | tail -1)
  printf '%s\n' "$((${max:-0} + 1))"
}

# Validate FLAG's VALUE as an integer >= MIN.
_pool_nat() {
  local val="$1" flag="$2" min="$3"
  case "$val" in
    ''|*[!0-9]*) die "$flag requires an integer >= $min" ;;
  esac
  [ "$val" -ge "$min" ] || die "$flag requires an integer >= $min"
}

cmd_pool_list() {
  local porcelain=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --porcelain) porcelain=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown pool list flag: $1" ;;
      *) die "pool list takes no positional arguments" ;;
    esac
  done
  local ctx kind area project repo
  ctx=$(repo_context_for "$PWD")
  IFS=$'\t' read -r kind area project repo _ <<<"$ctx" || true
  case "$kind" in
    primary|worktree|checkout)
      _pool_list_repo "$area" "$project" "$repo" "$porcelain"
      ;;
    project)
      project_repo_names "$(root_path)/$area/$project" | while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        _pool_list_repo "$area" "$project" "$repo" "$porcelain"
      done
      ;;
    *) die "run inside a project or repo to list pools" ;;
  esac
}

_pool_list_repo() {
  local area="$1" project="$2" repo="$3" porcelain="$4"
  local record name branch occ max minfree members count n path mbranch dirty state ahead behind
  _pool_records "$area" "$project" "$repo" | while IFS= read -r record; do
    [ -n "$record" ] || continue
    name=$(printf '%s\n' "$record" | jq -r '.name // empty')
    [ -n "$name" ] || continue
    branch=$(printf '%s\n' "$record" | jq -r '.branch // empty')
    occ=$(printf '%s\n' "$record" | jq -r '.maxOccupancy // 1')
    max=$(printf '%s\n' "$record" | jq -r '.maxSize // 32')
    # minFree is optional/advisory (consumed by hive's daemon); '-' when unset.
    minfree=$(printf '%s\n' "$record" | jq -r '.minFree // empty')
    members=$(_pool_members "$area" "$project" "$repo" "$name")
    count=0
    [ -z "$members" ] || count=$(printf '%s\n' "$members" | wc -l | tr -d ' ')
    if [ "$porcelain" -eq 1 ]; then
      printf 'pool\t%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$name" "$branch" "$occ" "$max" "${minfree:--}"
    else
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$repo" "$name" "$branch" "$count" "$occ" "$max"
    fi
    [ -n "$members" ] || continue
    printf '%s\n' "$members" | while IFS=$'\t' read -r n path; do
      [ -n "$path" ] || continue
      mbranch=$(git -C "$path" symbolic-ref --short HEAD 2>/dev/null || printf '%s' '(detached)')
      if [ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]; then
        dirty=1 state=dirty
      else
        dirty=0 state=clean
      fi
      ahead='-'
      behind='-'
      if [ -n "$branch" ] && git -C "$path" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
        ahead=$(git -C "$path" rev-list --count "origin/$branch..HEAD" 2>/dev/null || printf '%s' '-')
        behind=$(git -C "$path" rev-list --count "HEAD..origin/$branch" 2>/dev/null || printf '%s' '-')
      fi
      if [ "$porcelain" -eq 1 ]; then
        printf 'member\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
          "$repo" "$name" "$n" "$path" "$mbranch" "$dirty" "$ahead" "$behind"
      else
        printf '%s\t%s-%s\t%s\t%s\t%s\n' "$repo" "$name" "$n" "$mbranch" "$state" "$path"
      fi
    done
  done
}

cmd_pool_create() {
  local arg="" branch="" occupancy="" max_size="" min_free="" size=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -b|--branch) require_val "$1" "$#"; branch="$2"; shift 2 ;;
      --branch=*) branch="${1#*=}"; shift ;;
      --occupancy) require_val "$1" "$#"; occupancy="$2"; shift 2 ;;
      --occupancy=*) occupancy="${1#*=}"; shift ;;
      --max-size) require_val "$1" "$#"; max_size="$2"; shift 2 ;;
      --max-size=*) max_size="${1#*=}"; shift ;;
      --min-free) require_val "$1" "$#"; min_free="$2"; shift 2 ;;
      --min-free=*) min_free="${1#*=}"; shift ;;
      --size) require_val "$1" "$#"; size="$2"; shift 2 ;;
      --size=*) size="${1#*=}"; shift ;;
      --) shift; break ;;
      -?*) die "unknown pool create flag: $1" ;;
      *)
        if [ -z "$arg" ]; then
          arg="$1"
        else
          die "too many args"
        fi
        shift
        ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro pool c [REPO:]NAME [-b BRANCH] [--occupancy N] [--max-size N] [--min-free N] [--size N]"
  occupancy="${occupancy:-1}"
  max_size="${max_size:-32}"
  min_free="${min_free:-0}"
  size="${size:-0}"
  _pool_nat "$occupancy" --occupancy 1
  _pool_nat "$max_size" --max-size 1
  _pool_nat "$min_free" --min-free 0
  _pool_nat "$size" --size 0
  occupancy=$((occupancy))
  max_size=$((max_size))
  min_free=$((min_free))
  size=$((size))

  local target area project repo name primary existing record
  target=$(resolve_slot_target "$arg")
  IFS=$'\t' read -r area project repo name <<<"$target" || true
  primary="$(root_path)/$area/$project/repos/$repo"
  [ -d "$primary/.git" ] || [ -f "$primary/.git" ] || die "$primary is not a git repo"

  ensure_project "$area" "$project" >/dev/null
  if _pool_record "$area" "$project" "$repo" "$name" >/dev/null; then
    die "pool already exists: $repo:$name"
  fi
  existing=$(_pool_members "$area" "$project" "$repo" "$name")
  if [ -n "$existing" ]; then
    printf '%s\n' "$existing" | cut -f2 >&2
    die "existing checkout(s) match '$name-<n>'; rename or delete them first"
  fi

  [ -n "$branch" ] || branch=$(default_branch_of "$primary")
  # minFree is optional: 0 means unset, and the key is omitted from the record
  # (older readers see the same shape as before).
  record=$(jq -cn --arg name "$name" --arg branch "$branch" \
    --argjson occ "$occupancy" --argjson max "$max_size" --argjson minfree "$min_free" \
    '{name: $name, branch: $branch, maxOccupancy: $occ, maxSize: $max}
     + (if $minfree > 0 then {minFree: $minfree} else {} end)')
  _pool_write "$area" "$project" "$repo" "$record"
  build_index --quiet
  printf 'created pool %s:%s (branch %s, occupancy %s, max size %s)\n' \
    "$repo" "$name" "$branch" "$occupancy" "$max_size" >&2

  if [ "$size" -gt 0 ]; then
    _pool_extend_members "$area" "$project" "$repo" "$name" "$size"
  fi
}

# Clone COUNT new members with the exact `pro co c` mechanics (git clone
# --local from the primary, origin re-pointed, base branch checked out).
# Prints each created path. maxSize is soft: warns loudly, never refuses.
_pool_extend_members() {
  local area="$1" project="$2" repo="$3" pool="$4" count="$5"
  local record branch max_size cur next i total member
  record=$(_pool_record "$area" "$project" "$repo" "$pool") \
    || die "pool not found: $repo:$pool (create it with: pro pool c $pool)"
  branch=$(printf '%s\n' "$record" | jq -r '.branch // empty')
  [ -n "$branch" ] || die "pool $repo:$pool has no branch configured"
  max_size=$(printf '%s\n' "$record" | jq -r '.maxSize // 32')
  cur=$(_pool_members "$area" "$project" "$repo" "$pool" | wc -l | tr -d ' ')
  next=$(_pool_next_n "$area" "$project" "$repo" "$pool")
  for ((i = 0; i < count; i++)); do
    total=$((cur + i + 1))
    if [ "$total" -gt "$max_size" ]; then
      printf 'pro: warning: pool %s:%s exceeds maxSize: %d/%d — consider cleaning up members or raising --max-size\n' \
        "$repo" "$pool" "$total" "$max_size" >&2
    fi
    member="$pool-$((next + i))"
    cmd_co_create "$repo:$member" -b "$branch"
  done
}

cmd_pool_extend() {
  local arg="" count=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; break ;;
      -?*) die "unknown pool extend flag: $1" ;;
      *)
        if [ -z "$arg" ]; then
          arg="$1"
        elif [ -z "$count" ]; then
          count="$1"
        else
          die "too many args"
        fi
        shift
        ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro pool e [REPO:]NAME [N]"
  count="${count:-1}"
  _pool_nat "$count" "extend count" 1
  count=$((count))

  local target area project repo name
  target=$(resolve_slot_target "$arg")
  IFS=$'\t' read -r area project repo name <<<"$target" || true
  _pool_extend_members "$area" "$project" "$repo" "$name" "$count"
}

cmd_pool_delete() {
  local arg="" members=0 keep=0 force=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --members) members=1; shift ;;
      --keep-members) keep=1; shift ;;
      --force) force=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown pool delete flag: $1" ;;
      *)
        if [ -z "$arg" ]; then
          arg="$1"
        else
          die "too many args"
        fi
        shift
        ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro pool d [REPO:]NAME [--members|--keep-members] [--force]"
  if [ "$members" -eq 1 ] && [ "$keep" -eq 1 ]; then
    die "--members and --keep-members are mutually exclusive"
  fi

  local target area project repo name mlist mn mp
  target=$(resolve_slot_target "$arg")
  IFS=$'\t' read -r area project repo name <<<"$target" || true
  _pool_record "$area" "$project" "$repo" "$name" >/dev/null || die "pool not found: $repo:$name"
  mlist=$(_pool_members "$area" "$project" "$repo" "$name")

  if [ -n "$mlist" ]; then
    if [ "$members" -eq 1 ]; then
      local -a victims=() fwd=()
      while IFS=$'\t' read -r mn mp; do
        [ -n "$mp" ] || continue
        victims+=("$name-$mn")
      done <<<"$mlist"
      for mn in "${victims[@]}"; do
        fwd=("$repo:$mn")
        [ "$force" -eq 1 ] && fwd+=(--force)
        cmd_co_delete "${fwd[@]}"
      done
    elif [ "$keep" -eq 1 ]; then
      printf 'keeping %s member checkout(s) as ad-hoc checkouts\n' \
        "$(printf '%s\n' "$mlist" | wc -l | tr -d ' ')" >&2
    else
      printf '%s\n' "$mlist" | cut -f2 >&2
      die "pool $repo:$name has member checkout(s); pass --members to trash them or --keep-members to leave them"
    fi
  fi

  _pool_erase "$area" "$project" "$repo" "$name"
  build_index --quiet
  printf 'deleted pool %s:%s\n' "$repo" "$name" >&2
}

# Atomic (--strict) sync: preflight refuses dirty or origin-less on-base
# members; parked members are still never touched. On any failure, every
# earlier member in the batch is reset to its pre-sync SHA.
_pool_sync_strict() {
  local branch="$1" m mbranch cur
  shift
  local -a sync=() dirty=() noremote=() before=()
  for m in "$@"; do
    mbranch=$(git -C "$m" symbolic-ref --short HEAD 2>/dev/null || true)
    if [ "$mbranch" != "$branch" ]; then
      printf 'skipped-parked\t%s\t%s\n' "$m" "${mbranch:-(detached)}"
      continue
    fi
    if [ -n "$(git -C "$m" status --porcelain 2>/dev/null)" ]; then
      dirty+=("$m")
      continue
    fi
    if ! git -C "$m" remote get-url origin >/dev/null 2>&1; then
      noremote+=("$m")
      continue
    fi
    sync+=("$m")
  done
  if [ ${#dirty[@]} -gt 0 ] || [ ${#noremote[@]} -gt 0 ]; then
    [ ${#dirty[@]}    -gt 0 ] && { printf 'dirty:\n'            >&2; printf '  %s\n' "${dirty[@]}"    >&2; }
    [ ${#noremote[@]} -gt 0 ] && { printf 'no origin remote:\n' >&2; printf '  %s\n' "${noremote[@]}" >&2; }
    die "refusing to sync pool (--strict)"
  fi
  [ ${#sync[@]} -gt 0 ] || return 0

  local n=${#sync[@]} i j
  for ((i = 0; i < n; i++)); do
    before[i]=$(git -C "${sync[$i]}" rev-parse HEAD)
  done
  for ((i = 0; i < n; i++)); do
    if ! _co_sync_report "${sync[$i]}" "$branch" 1 </dev/null; then
      printf 'pro: pool sync failed at %s; rolling back %d earlier member(s)\n' "${sync[$i]}" "$i" >&2
      for ((j = i - 1; j >= 0; j--)); do
        cur=$(git -C "${sync[$j]}" rev-parse HEAD 2>/dev/null || true)
        if [ "$cur" != "${before[$j]}" ]; then
          git -C "${sync[$j]}" reset --hard "${before[$j]}" >&2 2>/dev/null || true
        fi
      done
      die "atomic pool sync aborted at ${sync[$i]}"
    fi
  done
}

cmd_pool_sync() {
  local arg="" strict=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --strict) strict=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown pool sync flag: $1" ;;
      *)
        if [ -z "$arg" ]; then
          arg="$1"
        else
          die "too many args"
        fi
        shift
        ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro pool y [REPO:]NAME [--strict]"

  local target area project repo name record branch members mn mp
  target=$(resolve_slot_target "$arg")
  IFS=$'\t' read -r area project repo name <<<"$target" || true
  record=$(_pool_record "$area" "$project" "$repo" "$name") || die "pool not found: $repo:$name"
  branch=$(printf '%s\n' "$record" | jq -r '.branch // empty')
  [ -n "$branch" ] || die "pool $repo:$name has no branch configured"
  members=$(_pool_members "$area" "$project" "$repo" "$name")
  if [ -z "$members" ]; then
    printf 'pool %s:%s has no members\n' "$repo" "$name" >&2
    return 0
  fi
  local -a mpaths=()
  while IFS=$'\t' read -r mn mp; do
    [ -n "$mp" ] || continue
    mpaths+=("$mp")
  done <<<"$members"

  if [ "$strict" -eq 1 ]; then
    _pool_sync_strict "$branch" "${mpaths[@]}"
    return
  fi

  local failures=0
  for mp in "${mpaths[@]}"; do
    _co_sync_report "$mp" "$branch" 1 </dev/null || failures=$((failures + 1))
  done
  [ "$failures" -eq 0 ] || die "pool sync: $failures member(s) failed"
}

cmd_pool() {
  local sub="${1:-}"
  case "$sub" in
    help|-h|--help) cmd_pool_help ;;
    "")
      local ctx kind
      ctx=$(repo_context_for "$PWD")
      IFS=$'\t' read -r kind _ <<<"$ctx" || true
      case "$kind" in
        primary|worktree|checkout|project) cmd_pool_list ;;
        *) cmd_pool_help ;;
      esac
      ;;
    l|ls|list)          shift; cmd_pool_list   "$@" ;;
    c|create)           shift; cmd_pool_create "$@" ;;
    e|extend)           shift; cmd_pool_extend "$@" ;;
    d|delete|rm|remove) shift; cmd_pool_delete "$@" ;;
    y|sync)             shift; cmd_pool_sync   "$@" ;;
    *) die "unknown pool subcommand: $sub (try: l|c|e|d|y|help)" ;;
  esac
}
