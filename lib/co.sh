# `pro co` — manage long-lived full clones beside a project's repos/.
# Slot layout: <root>/<area>/<project>/checkouts/<repo>/<name>

cmd_co_help() {
  cat <<'USAGE'
pro co - manage long-lived checkouts (full --local clones) beside repos/

Usage:
  pro co                       List checkouts in current project/repo (or show help)
  pro co l|list                List checkouts
  pro co c|create <name>       Create checkout <name> (git clone --local from primary)
                                 -b BRANCH        check out BRANCH after cloning
                                 --from-origin    clone fresh from origin instead
                                 -x|--execute CMD run CMD in the checkout (replaces shell)
  pro co s|switch [-c] <name>  Print path to checkout
                                 -c               create if missing
                                 -x|--execute CMD run CMD in the checkout
  pro co b|back                Print path to canonical primary repo
  pro co d|delete <name>       Move checkout to ~/.Trash
                                 --force allow unmerged/uncommitted work
                                 --hard  delete permanently (skip trash)
  pro co y|sync [name]         Fetch + ff-only from origin/<current branch>.
                                 Refuses dirty or detached state. No NAME = use
                                 current checkout.
  pro co Y|sync-all            Sync every checkout in current project atomically:
                                 preflight (refuse if any dirty/detached); on any
                                 ff failure, all prior syncs in the batch are
                                 reset to their pre-sync SHAs.

Inside a multi-repo project, qualify with REPO:NAME.
Templates in -x: {{branch}}, {{worktree_path}}, {{path}}.
USAGE
}

_co_dir() {
  printf '%s/%s/%s/checkouts/%s/%s\n' "$(root_path)" "$1" "$2" "$3" "$4"
}

cmd_co_list() {
  local ctx kind area project repo
  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
      _co_list_repo "$area" "$project" "$repo"
      ;;
    project)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      project_repo_names "$(root_path)/$area/$project" | while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        _co_list_repo "$area" "$project" "$repo"
      done
      ;;
    *) die "run inside a project or repo to list checkouts" ;;
  esac
}

_co_list_repo() {
  local area="$1" project="$2" repo="$3" base dir name branch
  base="$(root_path)/$area/$project/checkouts/$repo"
  [ -d "$base" ] || return 0
  find "$base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r dir; do
    name=$(basename "$dir")
    branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || printf '%s' '(detached)')
    printf '%s\t%s\t%s\t%s\n' "$repo" "$name" "$branch" "$dir"
  done
}

cmd_co_create() {
  local arg="" branch="" from_origin=0 exec_cmd=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -b|--branch) require_val "$1" "$#"; branch="$2"; shift 2 ;;
      --branch=*) branch="${1#*=}"; shift ;;
      --from-origin) from_origin=1; shift ;;
      -x|--execute) require_val "$1" "$#"; exec_cmd="$2"; shift 2 ;;
      --execute=*) exec_cmd="${1#*=}"; shift ;;
      --) shift; break ;;
      -?*) die "unknown co create flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro co c [REPO:]NAME [-b BRANCH] [--from-origin] [-x CMD]"

  local target area project repo name primary co_dir source primary_origin branch_name
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  primary="$(root_path)/$area/$project/repos/$repo"
  co_dir=$(_co_dir "$area" "$project" "$repo" "$name")

  [ -d "$primary/.git" ] || [ -f "$primary/.git" ] || die "$primary is not a git repo"
  [ -e "$co_dir" ] && die "checkout already exists: $co_dir"
  mkdir -p "$(dirname "$co_dir")"

  if [ "$from_origin" -eq 1 ]; then
    source=$(git -C "$primary" remote get-url origin 2>/dev/null) || die "primary has no origin remote"
    git clone "$source" "$co_dir" >&2
  else
    git clone --local "$primary" "$co_dir" >&2
    primary_origin=$(git -C "$primary" remote get-url origin 2>/dev/null || true)
    if [ -n "$primary_origin" ]; then
      git -C "$co_dir" remote set-url origin "$primary_origin"
    fi
  fi

  if [ -n "$branch" ]; then
    git -C "$co_dir" checkout "$branch" >&2 || die "branch not found: $branch"
  fi

  refresh_project_repos "$area" "$project" >/dev/null
  build_index --quiet
  branch_name=$(git -C "$co_dir" symbolic-ref --short HEAD 2>/dev/null || printf '')
  _finalize_target "$co_dir" "$branch_name" "$exec_cmd"
}

cmd_co_switch() {
  local create=0 arg="" exec_cmd=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -c|--create) create=1; shift ;;
      -x|--execute) require_val "$1" "$#"; exec_cmd="$2"; shift 2 ;;
      --execute=*) exec_cmd="${1#*=}"; shift ;;
      --) shift; break ;;
      -?*) die "unknown co switch flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro co s [-c] [REPO:]NAME [-x CMD]"

  local target area project repo name co_dir branch_name
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  co_dir=$(_co_dir "$area" "$project" "$repo" "$name")
  if [ ! -d "$co_dir" ]; then
    [ "$create" -eq 1 ] || die "checkout not found: $co_dir (use -c to create)"
    local -a fwd=("$arg")
    [ -n "$exec_cmd" ] && fwd+=(-x "$exec_cmd")
    cmd_co_create "${fwd[@]}"
    return
  fi
  branch_name=$(git -C "$co_dir" symbolic-ref --short HEAD 2>/dev/null || printf '')
  _finalize_target "$co_dir" "$branch_name" "$exec_cmd"
}

cmd_co_delete() {
  local force=0 hard=0 arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --force) force=1; shift ;;
      --hard)  hard=1;  shift ;;
      --) shift; break ;;
      -?*) die "unknown co delete flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro co d [REPO:]NAME [--force] [--hard]"

  local target area project repo name co_dir branch base ahead trashed
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  co_dir=$(_co_dir "$area" "$project" "$repo" "$name")
  [ -d "$co_dir" ] || die "checkout not found: $co_dir"

  if [ "$force" -ne 1 ]; then
    if [ -n "$(git -C "$co_dir" status --porcelain 2>/dev/null)" ]; then
      die "checkout has uncommitted changes (--force to override)"
    fi
    branch=$(git -C "$co_dir" symbolic-ref --short HEAD 2>/dev/null || true)
    if [ -n "$branch" ]; then
      base=$(default_branch_of "$co_dir")
      if [ "$branch" != "$base" ]; then
        ahead=$(git -C "$co_dir" rev-list --count "$branch" "^$base" 2>/dev/null || printf '0')
        [ "$ahead" = "0" ] || die "branch '$branch' has $ahead commit(s) not in '$base' (--force to override)"
      fi
    fi
  fi

  if [ "$hard" -eq 1 ]; then
    rm -rf "$co_dir"
  else
    trashed=$(trash_path "$co_dir" "co-${project}-${repo}-${name}")
    printf 'trashed: %s\n' "$trashed"
  fi
  refresh_project_repos "$area" "$project" >/dev/null
  build_index --quiet
}

# Fetch + ff-only sync of one checkout. Refuses dirty or detached state.
# Calls die on failure (so the parent shell sees the error). Batch callers
# should run this in a subshell to isolate the exit.
_co_sync_one() {
  local co_dir="$1" branch before after
  [ -d "$co_dir" ] || die "checkout not found: $co_dir"
  [ -z "$(git -C "$co_dir" status --porcelain 2>/dev/null)" ] \
    || die "checkout has uncommitted changes: $co_dir"
  branch=$(git -C "$co_dir" symbolic-ref --short HEAD 2>/dev/null) \
    || die "checkout HEAD is detached: $co_dir"
  git -C "$co_dir" remote get-url origin >/dev/null 2>&1 \
    || die "checkout has no origin remote: $co_dir"

  git -C "$co_dir" fetch --quiet origin "$branch" >&2 \
    || die "fetch failed: $co_dir on $branch"
  git -C "$co_dir" show-ref --verify --quiet "refs/remotes/origin/$branch" \
    || die "origin has no '$branch': $co_dir"

  before=$(git -C "$co_dir" rev-parse HEAD)
  git -C "$co_dir" merge --ff-only "origin/$branch" >&2 \
    || die "fast-forward of '$branch' failed (would not be linear): $co_dir"
  after=$(git -C "$co_dir" rev-parse HEAD)

  if [ "$before" = "$after" ]; then
    printf 'unchanged %s\t%s\n' "$co_dir" "$branch"
  else
    printf 'synced %s\t%s\t%s..%s\n' "$co_dir" "$branch" "$(printf %s "$before" | cut -c1-7)" "$(printf %s "$after" | cut -c1-7)"
  fi
}

cmd_co_sync() {
  local arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; break ;;
      -?*) die "unknown co sync flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done

  local area project repo name co_dir target ctx kind
  if [ -n "$arg" ]; then
    target=$(resolve_slot_target "$arg")
    area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
    project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
    repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
    name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  else
    ctx=$(repo_context_for "$PWD")
    kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
    [ "$kind" = checkout ] || die "no checkout specified; run inside a checkout or pass NAME"
    area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
    project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
    repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
    name=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $5}')
  fi
  co_dir=$(_co_dir "$area" "$project" "$repo" "$name")
  _co_sync_one "$co_dir"
}

# Discover all checkouts in the current project (across all repos in checkouts/).
# Populates the caller's COS array. Sets AREA/PROJECT.
_co_collect_in_project() {
  local ctx kind co_base repo_dir co
  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout|project)
      AREA=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      PROJECT=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      ;;
    *) die "run inside a project, primary repo, worktree, or checkout" ;;
  esac
  co_base="$(root_path)/$AREA/$PROJECT/checkouts"
  [ -d "$co_base" ] || return 0
  while IFS= read -r repo_dir; do
    [ -d "$repo_dir" ] || continue
    while IFS= read -r co; do
      [ -d "$co/.git" ] || [ -f "$co/.git" ] || continue
      COS+=("$co")
    done < <(find "$repo_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort)
  done < <(find "$co_base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort)
}

cmd_co_sync_all() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; break ;;
      -?*) die "unknown co sync-all flag: $1" ;;
      *) die "co sync-all takes no positional arguments" ;;
    esac
  done

  local AREA PROJECT
  local -a COS=()
  _co_collect_in_project
  [ ${#COS[@]} -gt 0 ] || { printf 'no checkouts in %s/%s\n' "$AREA" "$PROJECT" >&2; return 0; }

  # Preflight: reject dirty / detached / origin-less.
  local -a dirty=() detached=() noremote=()
  local co branch
  for co in "${COS[@]}"; do
    if [ -n "$(git -C "$co" status --porcelain 2>/dev/null)" ]; then
      dirty+=("$co"); continue
    fi
    branch=$(git -C "$co" symbolic-ref --short HEAD 2>/dev/null || true)
    [ -n "$branch" ] || { detached+=("$co"); continue; }
    git -C "$co" remote get-url origin >/dev/null 2>&1 || noremote+=("$co")
  done
  if [ ${#dirty[@]} -gt 0 ] || [ ${#detached[@]} -gt 0 ] || [ ${#noremote[@]} -gt 0 ]; then
    [ ${#dirty[@]}    -gt 0 ] && { printf 'dirty:\n'           >&2; printf '  %s\n' "${dirty[@]}"    >&2; }
    [ ${#detached[@]} -gt 0 ] && { printf 'detached HEAD:\n'   >&2; printf '  %s\n' "${detached[@]}" >&2; }
    [ ${#noremote[@]} -gt 0 ] && { printf 'no origin remote:\n' >&2; printf '  %s\n' "${noremote[@]}" >&2; }
    die "refusing to sync"
  fi

  # Snapshot SHAs so we can roll back.
  local n=${#COS[@]} i
  local -a co_before=()
  for ((i = 0; i < n; i++)); do
    co_before[$i]=$(git -C "${COS[$i]}" rev-parse HEAD)
  done

  local synced=0
  for ((i = 0; i < n; i++)); do
    co="${COS[$i]}"
    printf '[%d/%d] syncing %s\n' "$((i + 1))" "$n" "$co" >&2
    if ! ( _co_sync_one "$co" ); then
      printf 'pro: sync failed at %s; rolling back %d earlier checkout(s)\n' "$co" "$i" >&2
      local j cur
      for ((j = i - 1; j >= 0; j--)); do
        cur=$(git -C "${COS[$j]}" rev-parse HEAD 2>/dev/null || true)
        if [ "$cur" != "${co_before[$j]}" ]; then
          git -C "${COS[$j]}" reset --hard "${co_before[$j]}" >&2 2>/dev/null || true
        fi
      done
      die "atomic sync-all aborted at $co"
    fi
    synced=$((synced + 1))
  done

  printf 'synced %d checkout(s) in %s/%s\n' "$synced" "$AREA" "$PROJECT" >&2
}

cmd_co() {
  local sub="${1:-}"
  case "$sub" in
    help|-h|--help) cmd_co_help ;;
    "")
      local ctx kind
      ctx=$(repo_context_for "$PWD")
      kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
      case "$kind" in
        primary|worktree|checkout|project) cmd_co_list ;;
        *) cmd_co_help ;;
      esac
      ;;
    l|list)             shift; cmd_co_list     "$@" ;;
    b|back)             shift; cmd_back        "$@" ;;
    c|create)           shift; cmd_co_create   "$@" ;;
    s|switch)           shift; cmd_co_switch   "$@" ;;
    d|delete|rm|remove) shift; cmd_co_delete   "$@" ;;
    y|sync)             shift; cmd_co_sync     "$@" ;;
    Y|sync-all)         shift; cmd_co_sync_all "$@" ;;
    *) die "unknown co subcommand: $sub (try: l|b|c|s|d|y|Y|help)" ;;
  esac
}
