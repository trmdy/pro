# Source this file from zsh to make `pro cd` change the current shell:
#
#   source ~/Projects/oss/pro/repos/pro/shell/pro.zsh

_pro_bin="${PRO_BIN:-$HOME/Projects/oss/pro/repos/pro/bin/pro}"

unalias pro 2>/dev/null || true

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
    wt|co)
      local sub="$1"; shift
      case "${1:-}" in
        c|create|s|switch|m|merge)
          _pro_run_or_cd "$sub" "$@"
          ;;
        *)
          "$_pro_bin" "$sub" "$@"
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

  if [[ ! -s "$index" ]]; then
    "$_pro_bin" index >/dev/null 2>&1 || return 1
  fi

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

_pro_completion_queries() {
  { _pro_areas; _pro_projects; _pro_repos; } | awk 'NF && !seen[$0]++'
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
    'fix:repair metadata and refresh repo inventory'
    'mk:create an area or project'
    'ls:list areas, projects, or repos'
    'path:print a matching area/project/repo path'
    'cd:change directory to an area, project, or repo'
    'doctor:report obvious metadata issues'
    'index:rebuild the project index'
    'migrate:plan or apply migration from old ~/Code workspaces'
    'move:move projects between areas or repos between projects'
    'wt:manage git worktrees beside repos/'
    'co:manage long-lived clones beside repos/'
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
      case "$scope" in
        area)    pieces=("${(@f)$(_pro_areas)}") ;;
        project) pieces=("${(@f)$(_pro_projects)}") ;;
        repo)    pieces=("${(@f)$(_pro_repos)}") ;;
        *)       pieces=("${(@f)$(_pro_completion_queries)}") ;;
      esac

      cd_targets=()
      case "${words[CURRENT]}" in
        r:*) cd_targets=("r:${^pieces}") ;;
        p:*) cd_targets=("p:${^pieces}") ;;
        a:*) cd_targets=("a:${^pieces}") ;;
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

      _describe -t pro-targets 'pro target' cd_targets
      ;;
    ls)
      _values 'list mode' areas projects repos
      ;;
    mk)
      if (( CURRENT == 3 )); then
        _values 'kind or project name' area project repo
      elif (( CURRENT >= 4 )) && [[ "${words[3]}" == repo ]]; then
        local -a repo_targets
        repo_targets=("${(@f)$(_pro_projects)}")
        repo_targets=("${^repo_targets}:")
        _describe -t pro-repo-targets 'project:name' repo_targets
      fi
      ;;
    index)
      _values 'index flag' '--refresh[re-scan repos/* into project.json before indexing]'
      ;;
    migrate)
      if (( CURRENT == 3 )); then
        _values 'migrate command' plan apply
      elif (( CURRENT == 4 )); then
        cd_targets=("${(@f)$(_pro_legacy_workspace_queries)}")
        _describe -t legacy-workspaces 'legacy workspace' cd_targets
      fi
      ;;
    move)
      if (( CURRENT == 3 )); then
        _values 'move command' project repo
      elif (( CURRENT == 4 )); then
        case "$words[3]" in
          project)
            cd_targets=("${(@f)$(_pro_completion_queries)}")
            _describe -t pro-projects 'project' cd_targets
            ;;
          repo)
            cd_targets=("${(@f)$(_pro_completion_queries)}")
            _describe -t pro-repos 'repo' cd_targets
            ;;
        esac
      elif (( CURRENT == 5 )); then
        cd_targets=("${(@f)$(_pro_completion_queries)}")
        _describe -t pro-targets 'destination' cd_targets
      fi
      ;;
    wt|co)
      if (( CURRENT == 3 )); then
        local -a subs
        subs=(
          'l:list'
          'list:list'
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
            _describe -t pro-slot-targets "$slot" targets
            ;;
        esac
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
