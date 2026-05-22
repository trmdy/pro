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
      -b|--branch) branch="$2"; shift 2 ;;
      --branch=*) branch="${1#*=}"; shift ;;
      -x|--execute) exec_cmd="$2"; shift 2 ;;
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
      -x|--execute) exec_cmd="$2"; shift 2 ;;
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

cmd_wt_merge() {
  local arg="" target_branch="" squash=1 remove=1 commit_msg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -t|--target) target_branch="$2"; shift 2 ;;
      --target=*) target_branch="${1#*=}"; shift ;;
      -m|--message) commit_msg="$2"; shift 2 ;;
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

  local primary wt_dir wt_branch base base_sha new_sha target_wt commits first_msg final
  primary="$(root_path)/$area/$project/repos/$repo"
  wt_dir=$(_wt_dir "$area" "$project" "$repo" "$name")
  [ -d "$wt_dir" ] || die "worktree not found: $wt_dir"

  [ -z "$(git -C "$wt_dir" status --porcelain 2>/dev/null)" ] || die "worktree has uncommitted changes; commit or stash first"

  wt_branch=$(git -C "$wt_dir" symbolic-ref --short HEAD 2>/dev/null) || die "worktree HEAD is detached"
  base="${target_branch:-$(default_branch_of "$primary")}"
  [ "$wt_branch" != "$base" ] || die "worktree branch '$wt_branch' is the same as target '$base'"
  git -C "$primary" show-ref --verify --quiet "refs/heads/$base" || die "target branch '$base' not found"

  base_sha=$(git -C "$primary" rev-parse "$base")

  git -C "$wt_dir" rebase "$base" >&2 || die "rebase onto '$base' failed; resolve conflicts and re-run"

  commits=$(git -C "$wt_dir" rev-list --count "$base..HEAD")
  [ "$commits" -gt 0 ] || die "worktree branch has no commits ahead of '$base'"

  if [ "$squash" -eq 1 ] && [ "$commits" -gt 1 ]; then
    first_msg=$(git -C "$wt_dir" log --reverse --format='%s' "$base..HEAD" | head -1)
    git -C "$wt_dir" reset --soft "$base" >&2
    git -C "$wt_dir" commit --allow-empty -m "${commit_msg:-$first_msg}" >&2
  elif [ -n "$commit_msg" ]; then
    git -C "$wt_dir" commit --amend -m "$commit_msg" >&2
  fi

  new_sha=$(git -C "$wt_dir" rev-parse HEAD)
  target_wt=$(_worktree_holding_branch "$primary" "$base")
  if [ -n "$target_wt" ]; then
    git -C "$target_wt" merge --ff-only "$wt_branch" >&2 || die "fast-forward of '$base' failed"
  else
    git -C "$primary" update-ref "refs/heads/$base" "$new_sha" "$base_sha" >&2 || die "update-ref of '$base' failed"
  fi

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
    l|list)             shift; cmd_wt_list   "$@" ;;
    c|create)           shift; cmd_wt_create "$@" ;;
    s|switch)           shift; cmd_wt_switch "$@" ;;
    d|delete|rm|remove) shift; cmd_wt_delete "$@" ;;
    m|merge)            shift; cmd_wt_merge  "$@" ;;
    *) die "unknown wt subcommand: $sub (try: l|c|s|d|m|help)" ;;
  esac
}
