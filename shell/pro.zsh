# Source this file from zsh to make `pro cd` change the current shell:
#
#   source ~/Projects/oss/pro/repos/pro/shell/pro.zsh

unalias pro 2>/dev/null || true

if [[ -n "${PRO_BIN:-}" ]]; then
  _pro_bin="$PRO_BIN"
elif _pro_found=$(command -v pro 2>/dev/null) && [[ "$_pro_found" == */* ]]; then
  _pro_bin="$_pro_found"
else
  _pro_bin="$HOME/Projects/oss/pro/repos/pro/bin/pro"
fi
unset _pro_found

_pro_run_or_cd() {
  local sub="$1"; shift
  local a
  for a in "$@"; do
    case "$a" in
      -x|--execute|--execute=*)
        "$_pro_bin" "$sub" "$@"
        return
        ;;
    esac
  done
  local dest
  dest="$("$_pro_bin" "$sub" "$@")" || return
  [[ -n "$dest" ]] && builtin cd "$dest"
}

pro() {
  case "${1:-}" in
    cd)
      shift
      local dest
      dest="$("$_pro_bin" cd "$@")" || return
      builtin cd "$dest"
      ;;
    back)
      shift
      local dest
      dest="$("$_pro_bin" back "$@")" || return
      builtin cd "$dest"
      ;;
    wt|co)
      local sub="$1"; shift
      case "${1:-}" in
        b|back|c|create|s|switch|m|merge)
          _pro_run_or_cd "$sub" "$@"
          ;;
        *)
          "$_pro_bin" "$sub" "$@"
          ;;
      esac
      ;;
    pool)
      shift
      case "${1:-}" in
        c|create|e|extend)
          # create --size / extend print one path per created member;
          # cd into the last one.
          local out dest
          out="$("$_pro_bin" pool "$@")" || return
          [[ -n "$out" ]] && print -r -- "$out"
          dest="${out##*$'\n'}"
          [[ -n "$dest" && -d "$dest" ]] && builtin cd "$dest"
          ;;
        *)
          "$_pro_bin" pool "$@"
          ;;
      esac
      ;;
    tmp)
      shift
      case "${1:-}" in
        l|ls|list|d|clean|rm|remove|help|-h|--help)
          "$_pro_bin" tmp "$@"
          ;;
        *)
          local dest
          dest="$("$_pro_bin" tmp "$@")" || return
          [[ -n "$dest" ]] && builtin cd "$dest"
          ;;
      esac
      ;;
    *)
      "$_pro_bin" "$@"
      ;;
  esac
}

_pro_completion_index() {
  local root index
  root="${PRO_ROOT:-$HOME/Projects}"
  index="$root/_system/index.jsonl"

  # The freshness check is cheap and also notices out-of-band changes under
  # repos/, so completion never reads a known-stale inventory.
  "$_pro_bin" index >/dev/null 2>&1 || return 1

  command -v jq >/dev/null 2>&1 || return 1
  [[ -s "$index" ]] || return 1
  printf '%s\n' "$index"
}

_pro_areas() {
  local index
  index=$(_pro_completion_index) || return
  jq -r '.area' "$index" 2>/dev/null | awk 'NF && !seen[$0]++'
}

_pro_projects() {
  local index
  index=$(_pro_completion_index) || return
  jq -r '
    .id,
    .project,
    (.area + ":" + .project),
    (.aliases // [])[]
  ' "$index" 2>/dev/null | awk 'NF && !seen[$0]++'
}

_pro_repos() {
  local index
  index=$(_pro_completion_index) || return
  jq -r '
    . as $p
    | (.repos // [])[]
    | (.name),
      ($p.project + ":" + .name),
      ($p.area + ":" + $p.project + ":" + .name)
  ' "$index" 2>/dev/null | awk 'NF && !seen[$0]++'
}

_pro_pools() {
  local index
  index=$(_pro_completion_index) || return
  jq -r '
    (.repos // [])[]
    | .name as $r
    | (.pools // [])[]
    | (.name),
      ($r + ":" + .name)
  ' "$index" 2>/dev/null | awk 'NF && !seen[$0]++'
}

_pro_completion_queries() {
  local index
  index=$(_pro_completion_index) || return
  # Keep areas, projects, and repos in their existing order, using one snapshot.
  jq -sr '
    ([.[].area]
     + [.[] | .id, .project, (.area + ":" + .project), (.aliases // [])[]]
     + [.[] | . as $p | (.repos // [])[]
        | .name, ($p.project + ":" + .name), ($p.area + ":" + $p.project + ":" + .name)])
    | .[]
  ' "$index" 2>/dev/null | awk 'NF && !seen[$0]++'
}

_pro_complete_targets() {
  local tag="$1" label="$2"
  shift 2
  local -a targets expl
  targets=("$@")
  (( ${#targets[@]} )) || return
  _wanted "$tag" expl "$label" compadd "$expl[@]" -a targets
}

_pro_legacy_workspace_queries() {
  local code_root
  code_root="${PRO_CODE_ROOT:-$HOME/Code}"
  [[ -d "$code_root" ]] || return
  find "$code_root" -mindepth 1 -maxdepth 1 -type d -name '*--*' ! -name '_*' -print 2>/dev/null \
    | sed 's#^'"$code_root"'/##' \
    | sort
}

_pro_completion() {
  local -a commands cd_targets

  commands=(
    'init:create or repair metadata for the current area/project'
    'fix:repair or migrate project metadata'
    'mk:create an area or project'
    'ls:list areas, projects, or repos'
    'path:print a matching area/project/repo path'
    'cd:change directory to an area, project, or repo'
    'back:go to the current repo canonical primary checkout'
    'doctor:report metadata and configuration issues'
    'cache:inspect or force-rebuild the automatic lookup cache'
    'migrate:plan or apply migration from old ~/Code workspaces'
    'move:move projects between areas or repos between projects'
    'wt:manage git worktrees beside repos/'
    'co:manage long-lived clones beside repos/'
    'pool:manage named pools of checkouts'
    'tmp:quickly create throwaway scratch directories'
    'sync:git-first sync current repo to an ssh host'
    'push:alias for sync'
    'pull:git-first pull current repo from an ssh host'
    'build:build current repo locally, or on an ssh host after sync'
    'root:print the project root'
    'version:print pro version'
    'help:show help'
  )

  if (( CURRENT == 2 )); then
    _describe -t commands 'pro command' commands
    return
  fi

  case "$words[2]" in
    cd|path)
      local scope="" current i
      current="${words[CURRENT]}"
      for (( i = 3; i < CURRENT; i++ )); do
        case "${words[i]}" in
          -r|--repo)    scope=repo ;;
          -p|--project) scope=project ;;
          -a|--area)    scope=area ;;
        esac
      done

      case "$current" in
        r:*) scope=repo;    current=${current#r:} ;;
        p:*) scope=project; current=${current#p:} ;;
        a:*) scope=area;    current=${current#a:} ;;
      esac

      local -a pieces
      local piece
      case "$scope" in
        area)    pieces=("${(@f)$(_pro_areas)}") ;;
        project) pieces=("${(@f)$(_pro_projects)}") ;;
        repo)    pieces=("${(@f)$(_pro_repos)}") ;;
        *)       pieces=("${(@f)$(_pro_completion_queries)}") ;;
      esac

      cd_targets=()
      case "${words[CURRENT]}" in
        r:*)
          for piece in "${pieces[@]}"; do
            cd_targets+=("r:$piece")
          done
          ;;
        p:*)
          for piece in "${pieces[@]}"; do
            cd_targets+=("p:$piece")
          done
          ;;
        a:*)
          for piece in "${pieces[@]}"; do
            cd_targets+=("a:$piece")
          done
          ;;
        *)   cd_targets=("${pieces[@]}") ;;
      esac

      if [[ -z "$scope" && "${words[CURRENT]}" != -* && "${words[CURRENT]}" != *:* ]]; then
        cd_targets+=(r: p: a:)
      fi

      if [[ "${words[CURRENT]}" == -* || ( -z "$scope" && CURRENT == 3 ) ]]; then
        local -a flag_targets
        flag_targets=(
          '-r:restrict to repos'
          '-p:restrict to projects'
          '-a:restrict to areas'
        )
        _describe -t pro-scope-flags 'scope' flag_targets
      fi

      _pro_complete_targets pro-targets 'pro target' "${cd_targets[@]}"
      ;;
    ls)
      _values 'list mode' areas projects repos
      ;;
    mk)
      if (( CURRENT == 3 )); then
        _values 'kind or project name' area project repo
      elif (( CURRENT >= 4 )) && [[ "${words[3]}" == repo ]]; then
        local -a projects repo_targets
        local project_target
        projects=("${(@f)$(_pro_projects)}")
        repo_targets=()
        for project_target in "${projects[@]}"; do
          repo_targets+=("$project_target:")
        done
        _pro_complete_targets pro-repo-targets 'project:name' "${repo_targets[@]}"
      fi
      ;;
    cache)
      _values 'cache command' 'rebuild[force-rebuild the lookup cache]' 'path[print the cache path]'
      ;;
    index)
      _values 'index flag' '--force[force a rebuild]' '--refresh[compatibility alias for --force]'
      ;;
    migrate)
      if (( CURRENT == 3 )); then
        _values 'migrate command' plan apply
      elif (( CURRENT == 4 )); then
        cd_targets=("${(@f)$(_pro_legacy_workspace_queries)}")
        _pro_complete_targets legacy-workspaces 'legacy workspace' "${cd_targets[@]}"
      fi
      ;;
    move)
      if (( CURRENT == 3 )); then
        _values 'move command' project repo
      elif (( CURRENT == 4 )); then
        case "$words[3]" in
          project)
            cd_targets=("${(@f)$(_pro_completion_queries)}")
            _pro_complete_targets pro-projects 'project' "${cd_targets[@]}"
            ;;
          repo)
            cd_targets=("${(@f)$(_pro_completion_queries)}")
            _pro_complete_targets pro-repos 'repo' "${cd_targets[@]}"
            ;;
        esac
      elif (( CURRENT == 5 )); then
        cd_targets=("${(@f)$(_pro_completion_queries)}")
        _pro_complete_targets pro-targets 'destination' "${cd_targets[@]}"
      fi
      ;;
    wt|co)
      if (( CURRENT == 3 )); then
        local -a subs
        subs=(
          'l:list'
          'list:list'
          'b:back to canonical primary repo'
          'back:back to canonical primary repo'
          'c:create'
          'create:create'
          's:switch'
          'switch:switch'
          'd:delete (trash)'
          'delete:delete (trash)'
          'help:show help'
        )
        case "${words[2]}" in
          wt)
            subs+=(
              'm:merge worktree into target'
              'merge:merge worktree into target'
              'M:merge all worktrees in current project atomically'
              'merge-all:merge all worktrees in current project atomically'
            )
            ;;
          co)
            subs+=(
              'y:sync checkout (ff-only) from origin'
              'sync:sync checkout (ff-only) from origin'
              'Y:sync all checkouts in current project atomically'
              'sync-all:sync all checkouts in current project atomically'
            )
            ;;
        esac
        _describe -t pro-slot-subs "${words[2]} subcommand" subs
      elif (( CURRENT >= 4 )); then
        case "${words[3]}" in
          s|switch|d|delete|rm|remove|m|merge|y|sync)
            local slot dirs base targets
            slot="${words[2]}"
            case "$slot" in
              wt) slot=worktrees ;;
              co) slot=checkouts ;;
            esac
            base="${PRO_ROOT:-$HOME/Projects}"
            targets=()
            for dir in $base/*/*/$slot/*/*(N/); do
              targets+=("${dir:t}")
            done
            _pro_complete_targets pro-slot-targets "$slot" "${targets[@]}"
            ;;
        esac
      fi
      ;;
    pool)
      if (( CURRENT == 3 )); then
        local -a subs
        subs=(
          'l:list pools'
          'ls:list pools'
          'list:list pools'
          'c:create a pool on the current repo'
          'create:create a pool on the current repo'
          'e:extend pool with the next member checkout(s)'
          'extend:extend pool with the next member checkout(s)'
          'd:delete pool config'
          'delete:delete pool config'
          'y:sync pool members to origin base branch'
          'sync:sync pool members to origin base branch'
          'help:show help'
        )
        _describe -t pro-pool-subs 'pool subcommand' subs
      elif (( CURRENT >= 4 )); then
        case "${words[3]}" in
          e|extend|d|delete|rm|remove|y|sync)
            local -a pool_targets
            pool_targets=("${(@f)$(_pro_pools)}")
            _pro_complete_targets pro-pool-targets 'pool' "${pool_targets[@]}"
            ;;
        esac
      fi
      ;;
    tmp)
      if (( CURRENT == 3 )); then
        local -a subs
        subs=(
          'ls:list tmp dirs, newest first'
          'clean:remove old tmp dirs (default older than 7 days)'
          'help:show help'
        )
        _describe -t pro-tmp-subs 'tmp subcommand' subs
      elif (( CURRENT >= 4 )) && [[ "${words[3]}" == (d|clean|rm|remove) ]]; then
        _values 'clean flag' \
          '--days[age threshold in days]' \
          '--all[remove every tmp dir]' \
          '--hard[skip trash, delete permanently]'
      fi
      ;;
    sync|push|pull|build)
      if (( CURRENT >= 4 )); then
        _files -/
      fi
      ;;
    init|fix|doctor)
      _files -/
      ;;
  esac
}

if ! whence -w compdef >/dev/null 2>&1; then
  autoload -Uz compinit
  compinit -i
fi

if whence -w compdef >/dev/null 2>&1; then
  compdef _pro_completion pro
fi
