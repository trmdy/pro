# `pro wt` — manage git worktrees beside a project's repos/.
# Slot layout: <root>/<area>/<project>/worktrees/<repo>/<name>

cmd_wt_help() {
  cat <<'USAGE'
pro wt - manage git worktrees beside repos/

Usage:
  pro wt                       List worktrees in current project/repo (or show help)
  pro wt l|list                List worktrees
  pro wt c|create <name>       Create worktree <name>
                                 -b BRANCH        branch to check out (defaults to name)
                                 -x|--execute CMD run CMD in the worktree (replaces shell)
  pro wt s|switch [-c] <name>  Print path to worktree
                                 -c               create if missing
                                 -x|--execute CMD run CMD in the worktree
  pro wt b|back                Print path to canonical primary repo
  pro wt d|delete <name>       Move worktree to ~/.Trash, prune, delete branch if merged
                                 --force              uncommitted/unmerged work
                                 --hard               skip trash, delete permanently
                                 --no-delete-branch   keep branch even if merged
                                 -D|--force-delete-branch  delete branch even if unmerged
  pro wt m|merge [name]        Rebase + squash + ff target + remove worktree
                                 -t|--target BRANCH   target branch (defaults to default)
                                 -m|--message MSG     squashed commit message
                                 --no-squash          keep individual commits
                                 --no-remove          keep worktree (and branch) after merge
  pro wt M|merge-all           Merge all worktrees in current project atomically:
                                 preflight (refuse if any dirty/detached); on any
                                 rebase or ff failure, all prior merges in the batch
                                 are reset to their pre-merge SHAs.
                                 -t|--target BRANCH   shared target branch
                                 -m|--message MSG     squashed commit message
                                 --no-squash          keep individual commits
                                 --no-remove          keep worktrees and branches

Inside a multi-repo project, qualify with REPO:NAME.
Templates in -x: {{branch}}, {{worktree_path}}, {{path}}.
USAGE
}

_wt_dir() {
  printf '%s/%s/%s/worktrees/%s/%s\n' "$(root_path)" "$1" "$2" "$3" "$4"
}

# Locate the worktree (if any) that has BRANCH checked out in PRIMARY's worktree set.
_worktree_holding_branch() {
  local primary="$1" branch="$2"
  git -C "$primary" worktree list --porcelain 2>/dev/null \
    | awk -v t="refs/heads/$branch" '
        /^worktree /{wt=$2}
        $0 == ("branch " t){print wt; exit}
      '
}

# Delete BRANCH in PRIMARY if it's merged into BASE.
# With force_del=1, delete even if unmerged.
_maybe_delete_branch() {
  local primary="$1" branch="$2" base="$3" no_del="$4" force_del="$5"
  [ "$no_del" -eq 1 ] && return 0
  [ -z "$branch" ] && return 0
  [ "$branch" = "$base" ] && return 0
  git -C "$primary" show-ref --verify --quiet "refs/heads/$branch" || return 0
  if git -C "$primary" merge-base --is-ancestor "$branch" "$base" 2>/dev/null; then
    git -C "$primary" branch -d "$branch" >&2 || true
  elif [ "$force_del" -eq 1 ]; then
    git -C "$primary" branch -D "$branch" >&2 || true
  fi
}

cmd_wt_list() {
  local ctx kind area project repo
  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
      _wt_list_repo "$area" "$project" "$repo"
      ;;
    project)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      project_repo_names "$(root_path)/$area/$project" | while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        _wt_list_repo "$area" "$project" "$repo"
      done
      ;;
    *) die "run inside a project or repo to list worktrees" ;;
  esac
}

_wt_list_repo() {
  local area="$1" project="$2" repo="$3" base dir name branch
  base="$(root_path)/$area/$project/worktrees/$repo"
  [ -d "$base" ] || return 0
  find "$base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r dir; do
    name=$(basename "$dir")
    branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || printf '%s' '(detached)')
    printf '%s\t%s\t%s\t%s\n' "$repo" "$name" "$branch" "$dir"
  done
}

cmd_wt_create() {
  local arg="" branch="" exec_cmd=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -b|--branch) require_val "$1" "$#"; branch="$2"; shift 2 ;;
      --branch=*) branch="${1#*=}"; shift ;;
      -x|--execute) require_val "$1" "$#"; exec_cmd="$2"; shift 2 ;;
      --execute=*) exec_cmd="${1#*=}"; shift ;;
      --) shift; break ;;
      -?*) die "unknown wt create flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro wt c [REPO:]NAME [-b BRANCH] [-x CMD]"

  local target area project repo name primary wt_dir branch_name
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')

  primary="$(root_path)/$area/$project/repos/$repo"
  wt_dir=$(_wt_dir "$area" "$project" "$repo" "$name")
  [ -d "$primary/.git" ] || [ -f "$primary/.git" ] || die "$primary is not a git repo"
  [ -e "$wt_dir" ] && die "worktree already exists: $wt_dir"
  mkdir -p "$(dirname "$wt_dir")"

  branch_name="${branch:-$name}"
  if git -C "$primary" show-ref --verify --quiet "refs/heads/$branch_name"; then
    git -C "$primary" worktree add "$wt_dir" "$branch_name" >&2
  elif git -C "$primary" show-ref --verify --quiet "refs/remotes/origin/$branch_name"; then
    git -C "$primary" worktree add --track -b "$branch_name" "$wt_dir" "origin/$branch_name" >&2
  else
    local base
    base=$(default_branch_of "$primary")
    git -C "$primary" worktree add -b "$branch_name" "$wt_dir" "$base" >&2
  fi

  refresh_project_repos "$area" "$project" >/dev/null
  build_index --quiet
  _finalize_target "$wt_dir" "$branch_name" "$exec_cmd"
}

cmd_wt_switch() {
  local create=0 arg="" exec_cmd=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -c|--create) create=1; shift ;;
      -x|--execute) require_val "$1" "$#"; exec_cmd="$2"; shift 2 ;;
      --execute=*) exec_cmd="${1#*=}"; shift ;;
      --) shift; break ;;
      -?*) die "unknown wt switch flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro wt s [-c] [REPO:]NAME [-x CMD]"

  local target area project repo name wt_dir branch_name
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  wt_dir=$(_wt_dir "$area" "$project" "$repo" "$name")

  if [ ! -d "$wt_dir" ]; then
    [ "$create" -eq 1 ] || die "worktree not found: $wt_dir (use -c to create)"
    local -a fwd=("$arg")
    [ -n "$exec_cmd" ] && fwd+=(-x "$exec_cmd")
    cmd_wt_create "${fwd[@]}"
    return
  fi
  branch_name=$(git -C "$wt_dir" symbolic-ref --short HEAD 2>/dev/null || printf '%s' "$name")
  _finalize_target "$wt_dir" "$branch_name" "$exec_cmd"
}

cmd_wt_delete() {
  local force=0 hard=0 no_del=0 force_del=0 arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --force) force=1; shift ;;
      --hard)  hard=1;  shift ;;
      --no-delete-branch) no_del=1; shift ;;
      -D|--force-delete-branch) force_del=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown wt delete flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro wt d [REPO:]NAME [--force] [--hard] [--no-delete-branch] [-D]"

  local target area project repo name primary wt_dir branch base ahead trashed
  target=$(resolve_slot_target "$arg")
  area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
  repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
  name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  primary="$(root_path)/$area/$project/repos/$repo"
  wt_dir=$(_wt_dir "$area" "$project" "$repo" "$name")
  [ -d "$wt_dir" ] || die "worktree not found: $wt_dir"

  branch=$(git -C "$wt_dir" symbolic-ref --short HEAD 2>/dev/null || true)
  base=$(default_branch_of "$primary")

  if [ "$force" -ne 1 ]; then
    if ! git -C "$wt_dir" diff --quiet HEAD -- 2>/dev/null; then
      die "worktree has uncommitted changes (--force to override)"
    fi
    if [ -n "$(git -C "$wt_dir" status --porcelain 2>/dev/null)" ]; then
      die "worktree has untracked or modified files (--force to override)"
    fi
    if [ -n "$branch" ] && [ "$branch" != "$base" ] && git -C "$primary" show-ref --verify --quiet "refs/heads/$branch"; then
      ahead=$(git -C "$primary" rev-list --count "$branch" "^$base" 2>/dev/null || printf '0')
      [ "$ahead" = "0" ] || die "branch '$branch' has $ahead commit(s) not in '$base' (--force to override)"
    fi
  fi

  if [ "$hard" -eq 1 ]; then
    git -C "$primary" worktree remove --force "$wt_dir" >&2 2>/dev/null || rm -rf "$wt_dir"
  else
    trashed=$(trash_path "$wt_dir" "wt-${project}-${repo}-${name}")
    git -C "$primary" worktree prune >&2 || true
    printf 'trashed: %s\n' "$trashed"
  fi

  _maybe_delete_branch "$primary" "$branch" "$base" "$no_del" "$force_del"

  refresh_project_repos "$area" "$project" >/dev/null
  build_index --quiet
}

# Rebase a worktree onto BASE, optionally squashing the resulting commits.
# Returns 0 on success. On rebase conflict, aborts the rebase and returns 1.
# Callers are responsible for rolling back prior state if they need atomicity.
_wt_rebase_and_squash() {
  local wt="$1" base="$2" squash="$3" commit_msg="$4" commits first_msg
  if ! git -C "$wt" rebase "$base" >&2; then
    git -C "$wt" rebase --abort >&2 2>/dev/null || true
    return 1
  fi
  commits=$(git -C "$wt" rev-list --count "$base..HEAD")
  if [ "$commits" -eq 0 ]; then
    return 0
  fi
  if [ "$squash" -eq 1 ] && [ "$commits" -gt 1 ]; then
    first_msg=$(git -C "$wt" log --reverse --format='%s' "$base..HEAD" | head -1)
    git -C "$wt" reset --soft "$base" >&2
    git -C "$wt" commit --allow-empty -m "${commit_msg:-$first_msg}" >&2
  elif [ -n "$commit_msg" ]; then
    git -C "$wt" commit --amend -m "$commit_msg" >&2
  fi
  return 0
}

# Advance the target branch BASE in PRIMARY to the current HEAD of WT.
# Uses update-ref (with the expected old SHA) when BASE isn't checked out,
# or merge --ff-only inside the worktree holding BASE otherwise.
# Returns 0 on success. On failure (non-ff or stale expected_sha), returns 1.
_wt_set_target_branch() {
  local primary="$1" base="$2" wt="$3" expected_sha="$4" new_sha target_wt
  new_sha=$(git -C "$wt" rev-parse HEAD)
  target_wt=$(_worktree_holding_branch "$primary" "$base")
  if [ -n "$target_wt" ]; then
    git -C "$target_wt" merge --ff-only "$new_sha" >&2 || return 1
  else
    git -C "$primary" update-ref "refs/heads/$base" "$new_sha" "$expected_sha" >&2 || return 1
  fi
  return 0
}

# Restore BASE in PRIMARY to RESTORE_SHA, even if it's checked out elsewhere.
_wt_reset_target_branch() {
  local primary="$1" base="$2" restore_sha="$3" target_wt cur
  target_wt=$(_worktree_holding_branch "$primary" "$base")
  if [ -n "$target_wt" ]; then
    cur=$(git -C "$target_wt" rev-parse HEAD)
    [ "$cur" = "$restore_sha" ] && return 0
    git -C "$target_wt" reset --hard "$restore_sha" >&2 2>/dev/null || true
  else
    cur=$(git -C "$primary" rev-parse "$base" 2>/dev/null || true)
    [ "$cur" = "$restore_sha" ] && return 0
    git -C "$primary" update-ref "refs/heads/$base" "$restore_sha" >&2 2>/dev/null || true
  fi
}

cmd_wt_merge() {
  local arg="" target_branch="" squash=1 remove=1 commit_msg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -t|--target) require_val "$1" "$#"; target_branch="$2"; shift 2 ;;
      --target=*) target_branch="${1#*=}"; shift ;;
      -m|--message) require_val "$1" "$#"; commit_msg="$2"; shift 2 ;;
      --message=*) commit_msg="${1#*=}"; shift ;;
      --no-squash) squash=0; shift ;;
      --no-remove) remove=0; shift ;;
      --) shift; break ;;
      -?*) die "unknown wt merge flag: $1" ;;
      *) [ -z "$arg" ] && arg="$1" || die "too many args"; shift ;;
    esac
  done

  local area project repo name target ctx kind
  if [ -n "$arg" ]; then
    target=$(resolve_slot_target "$arg")
    area=$(printf '%s\n' "$target" | awk -F '\t' '{print $1}')
    project=$(printf '%s\n' "$target" | awk -F '\t' '{print $2}')
    repo=$(printf '%s\n' "$target" | awk -F '\t' '{print $3}')
    name=$(printf '%s\n' "$target" | awk -F '\t' '{print $4}')
  else
    ctx=$(repo_context_for "$PWD")
    kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
    [ "$kind" = worktree ] || die "no worktree specified; run inside a worktree or pass NAME"
    area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
    project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
    repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
    name=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $5}')
  fi

  local primary wt_dir wt_branch base base_sha target_wt final
  primary="$(root_path)/$area/$project/repos/$repo"
  wt_dir=$(_wt_dir "$area" "$project" "$repo" "$name")
  [ -d "$wt_dir" ] || die "worktree not found: $wt_dir"

  [ -z "$(git -C "$wt_dir" status --porcelain 2>/dev/null)" ] || die "worktree has uncommitted changes; commit or stash first"

  wt_branch=$(git -C "$wt_dir" symbolic-ref --short HEAD 2>/dev/null) || die "worktree HEAD is detached"
  base="${target_branch:-$(default_branch_of "$primary")}"
  [ "$wt_branch" != "$base" ] || die "worktree branch '$wt_branch' is the same as target '$base'"
  git -C "$primary" show-ref --verify --quiet "refs/heads/$base" || die "target branch '$base' not found"

  base_sha=$(git -C "$primary" rev-parse "$base")

  _wt_rebase_and_squash "$wt_dir" "$base" "$squash" "$commit_msg" \
    || die "rebase onto '$base' failed; resolve conflicts and re-run"

  local commits
  commits=$(git -C "$wt_dir" rev-list --count "$base..HEAD")
  [ "$commits" -gt 0 ] || die "worktree branch has no commits ahead of '$base'"

  _wt_set_target_branch "$primary" "$base" "$wt_dir" "$base_sha" \
    || die "fast-forward of '$base' failed"

  target_wt=$(_worktree_holding_branch "$primary" "$base")
  if [ "$remove" -eq 1 ]; then
    git -C "$primary" worktree remove --force "$wt_dir" >&2 2>/dev/null || rm -rf "$wt_dir"
    _maybe_delete_branch "$primary" "$wt_branch" "$base" 0 0
    final="${target_wt:-$primary}"
  else
    final="$wt_dir"
  fi

  refresh_project_repos "$area" "$project" >/dev/null
  build_index --quiet
  printf 'merged %s into %s\n' "$wt_branch" "$base" >&2
  printf '%s\n' "$final"
}

# Discover all worktrees in the current project (across all repos in repos/).
# Sets the caller's WTS array (paths). Requires caller to declare `local -a WTS=()`.
# Returns area and project via AREA/PROJECT.
_wt_collect_in_project() {
  local ctx kind wt_base repo_dir wt_dir rel
  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      AREA=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      PROJECT=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      ;;
    project)
      AREA=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      PROJECT=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      ;;
    *) die "run inside a project, primary repo, worktree, or checkout" ;;
  esac
  wt_base="$(root_path)/$AREA/$PROJECT/worktrees"
  [ -d "$wt_base" ] || return 0
  while IFS= read -r repo_dir; do
    [ -d "$repo_dir" ] || continue
    while IFS= read -r wt_dir; do
      [ -d "$wt_dir/.git" ] || [ -f "$wt_dir/.git" ] || continue
      WTS+=("$wt_dir")
    done < <(find "$repo_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort)
  done < <(find "$wt_base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort)
}

cmd_wt_merge_all() {
  local target_branch="" squash=1 remove=1 commit_msg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -t|--target) require_val "$1" "$#"; target_branch="$2"; shift 2 ;;
      --target=*) target_branch="${1#*=}"; shift ;;
      -m|--message) require_val "$1" "$#"; commit_msg="$2"; shift 2 ;;
      --message=*) commit_msg="${1#*=}"; shift ;;
      --no-squash) squash=0; shift ;;
      --no-remove) remove=0; shift ;;
      --) shift; break ;;
      -?*) die "unknown wt merge-all flag: $1" ;;
      *) die "wt merge-all takes no positional arguments" ;;
    esac
  done

  local AREA PROJECT
  local -a WTS=()
  _wt_collect_in_project
  [ ${#WTS[@]} -gt 0 ] || { printf 'no worktrees in %s/%s\n' "$AREA" "$PROJECT" >&2; return 0; }

  # Snapshot per worktree (parallel arrays, since bash 3.2 has no assoc arrays).
  local -a wt_primary=() wt_branch=() wt_branch_sha=() wt_base=() wt_base_sha=()
  local i wt rel repo name primary branch base
  for ((i = 0; i < ${#WTS[@]}; i++)); do
    wt="${WTS[$i]}"
    rel=${wt#$(root_path)/$AREA/$PROJECT/worktrees/}
    repo=${rel%%/*}
    name=${rel#*/}
    primary="$(root_path)/$AREA/$PROJECT/repos/$repo"

    if [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then
      die "refusing: dirty worktree $wt"
    fi
    branch=$(git -C "$wt" symbolic-ref --short HEAD 2>/dev/null) \
      || die "refusing: detached worktree $wt"
    base="${target_branch:-$(default_branch_of "$primary")}"
    [ "$branch" != "$base" ] || die "refusing: worktree $wt is on target '$base'"
    git -C "$primary" show-ref --verify --quiet "refs/heads/$base" \
      || die "refusing: target '$base' missing in $primary"

    wt_primary[$i]="$primary"
    wt_branch[$i]="$branch"
    wt_branch_sha[$i]=$(git -C "$wt" rev-parse HEAD)
    wt_base[$i]="$base"
    wt_base_sha[$i]=$(git -C "$primary" rev-parse "$base")
  done

  # Roll back batches 0..up_to-1 to their snapshot SHAs (worktree + target).
  _wt_merge_all_rollback() {
    local up_to="$1" j p b
    for ((j = up_to - 1; j >= 0; j--)); do
      [ "$(git -C "${WTS[$j]}" rev-parse HEAD 2>/dev/null)" = "${wt_branch_sha[$j]}" ] \
        || git -C "${WTS[$j]}" reset --hard "${wt_branch_sha[$j]}" >&2 2>/dev/null || true
    done
    for ((j = up_to - 1; j >= 0; j--)); do
      p="${wt_primary[$j]}"; b="${wt_base[$j]}"
      _wt_reset_target_branch "$p" "$b" "${wt_base_sha[$j]}"
    done
  }

  local n=${#WTS[@]} target_wt base_sha_cur
  for ((i = 0; i < n; i++)); do
    wt="${WTS[$i]}"
    primary="${wt_primary[$i]}"
    branch="${wt_branch[$i]}"
    base="${wt_base[$i]}"

    printf '[%d/%d] merging %s onto %s\n' "$((i + 1))" "$n" "$wt" "$base" >&2

    if ! _wt_rebase_and_squash "$wt" "$base" "$squash" "$commit_msg"; then
      _wt_merge_all_rollback "$i"
      die "rebase failed at $wt onto $base; rolled back $i prior merge(s)"
    fi

    local commits
    commits=$(git -C "$wt" rev-list --count "$base..HEAD")
    if [ "$commits" -eq 0 ]; then
      continue
    fi

    target_wt=$(_worktree_holding_branch "$primary" "$base")
    if [ -n "$target_wt" ]; then
      base_sha_cur=$(git -C "$target_wt" rev-parse HEAD)
    else
      base_sha_cur=$(git -C "$primary" rev-parse "$base")
    fi
    if ! _wt_set_target_branch "$primary" "$base" "$wt" "$base_sha_cur"; then
      _wt_merge_all_rollback "$((i + 1))"
      die "fast-forward of '$base' failed at $primary; rolled back"
    fi
  done

  # Cleanup phase: remove worktrees and prune merged branches. Best effort.
  if [ "$remove" -eq 1 ]; then
    for ((i = 0; i < n; i++)); do
      wt="${WTS[$i]}"
      primary="${wt_primary[$i]}"
      branch="${wt_branch[$i]}"
      base="${wt_base[$i]}"
      git -C "$primary" worktree remove --force "$wt" >&2 2>/dev/null || rm -rf "$wt"
      _maybe_delete_branch "$primary" "$branch" "$base" 0 0
    done
  fi

  refresh_project_repos "$AREA" "$PROJECT" >/dev/null
  build_index --quiet
  printf 'merged %d worktree(s) in %s/%s\n' "$n" "$AREA" "$PROJECT" >&2
}

cmd_wt() {
  local sub="${1:-}"
  case "$sub" in
    help|-h|--help) cmd_wt_help ;;
    "")
      local ctx kind
      ctx=$(repo_context_for "$PWD")
      kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
      case "$kind" in
        primary|worktree|checkout|project) cmd_wt_list ;;
        *) cmd_wt_help ;;
      esac
      ;;
    l|list)             shift; cmd_wt_list      "$@" ;;
    b|back)             shift; cmd_back         "$@" ;;
    c|create)           shift; cmd_wt_create    "$@" ;;
    s|switch)           shift; cmd_wt_switch    "$@" ;;
    d|delete|rm|remove) shift; cmd_wt_delete    "$@" ;;
    m|merge)            shift; cmd_wt_merge     "$@" ;;
    M|merge-all)        shift; cmd_wt_merge_all "$@" ;;
    *) die "unknown wt subcommand: $sub (try: l|b|c|s|d|m|M|help)" ;;
  esac
}
