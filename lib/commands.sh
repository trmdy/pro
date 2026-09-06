# shellcheck shell=bash
# Subcommand handlers for the non-slot commands.
# `pro wt` and `pro co` live in wt.sh and co.sh respectively.

cmd_init() {
  local target="${1:-$PWD}" ctx kind area project project_dir
  ctx=$(context_for "$target")
  IFS=$'\t' read -r kind area project project_dir <<<"$ctx" || true
  case "$kind" in
    root) die "run pro init inside an area or project folder" ;;
    area)
      ensure_area "$area"
      printf '%s\n' "$(root_path)/$area"
      ;;
    project)
      project_dir=$(root_path)/$area/$project
      ensure_project "$area" "$project"
      printf '%s\n' "$project_dir"
      ;;
  esac
}

_fix_path() {
  local target="${1:-$PWD}" ctx kind area project root area_dir child child_name
  ctx=$(context_for "$target")
  IFS=$'\t' read -r kind area project _ <<<"$ctx" || true
  root=$(root_path)
  case "$kind" in
    root)
      find "$root" -mindepth 1 -maxdepth 1 -type d ! -name '_*' ! -name '.*' -print | sort | while IFS= read -r child; do
        child_name=$(basename "$child")
        if ! is_slug "$child_name"; then
          printf 'pro: warning: skipping non-area directory: %s\n' "$child" >&2
          continue
        fi
        _fix_path "$child"
      done
      ;;
    area)
      ensure_area "$area"
      area_dir="$root/$area"
      find "$area_dir" -mindepth 1 -maxdepth 1 -type d ! -name '_*' ! -name '.*' -print | sort | while IFS= read -r child; do
        child_name=$(basename "$child")
        is_slug "$child_name" || continue
        ensure_project "$area" "$child_name"
      done
      printf '%s\n' "$area_dir"
      ;;
    project)
      ensure_project "$area" "$project"
      printf '%s\n' "$root/$area/$project"
      ;;
  esac
}

cmd_fix() {
  [ "$#" -le 1 ] || die "usage: pro fix [path]"
  _fix_path "${1:-$PWD}"
  build_index --quiet
}

cmd_index() {
  local force=0
  while [ $# -gt 0 ]; do
    case "$1" in
      -r|--refresh|-f|--force) force=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown index flag: $1" ;;
      *)   die "unknown index argument: $1" ;;
    esac
  done

  if [ "$force" -eq 1 ]; then
    build_index --force
  else
    build_index
  fi
}

cmd_cache() {
  local sub="${1:-}"
  if [ "$#" -gt 0 ]; then shift; fi
  case "$sub" in
    rebuild)
      [ "$#" -eq 0 ] || die "usage: pro cache rebuild"
      build_index --force
      ;;
    path)
      [ "$#" -eq 0 ] || die "usage: pro cache path"
      printf '%s/_system/index.jsonl\n' "$(root_path)"
      ;;
    *) die "usage: pro cache rebuild | pro cache path" ;;
  esac
}

cmd_ls() {
  local mode="${1:-projects}" root index pretty=0 dot
  need_jq
  root=$(root_path)
  _pro_ls_pretty && pretty=1
  dot=$'\xc2\xb7'

  case "$mode" in
    areas)
      if [ "$pretty" = 1 ]; then
        local data n_areas n_projects n_repos
        data=$(_pro_areas_tsv)
        n_areas=$(printf '%s' "$data" | grep -c '^.' || true)
        n_projects=$(printf '%s\n' "$data" | awk -F'\t' '{s+=$4} END{print s+0}')
        n_repos=$(printf '%s\n' "$data" | awk -F'\t' '{s+=$5} END{print s+0}')
        printf '%s\n' "$data" | _pro_render_table \
          "AREA,NAME,STATE,PROJECTS,REPOS" \
          "id,name,state,count,count" \
          "$n_areas areas $dot $n_projects projects $dot $n_repos repos"
      else
        local file
        local -a area_files=()
        while IFS= read -r -d '' file; do
          area_files+=("$file")
        done < <(find "$root" -mindepth 2 -maxdepth 2 -name area.json -print0 | sort -z)
        if [ "${#area_files[@]}" -gt 0 ]; then
          jq -r '[.id, .name, (.state // "active")] | @tsv' "${area_files[@]}"
        fi
      fi
      ;;
    projects)
      build_index --quiet
      index="$root/_system/index.jsonl"
      if [ "$pretty" = 1 ]; then
        local data n_projects n_repos
        data=$(jq -r '
          [(.id // ""), (.name // ""), (.state // "active"), (((.repos // []) | length) | tostring)] | @tsv
        ' "$index")
        n_projects=$(printf '%s' "$data" | grep -c '^.' || true)
        n_repos=$(printf '%s\n' "$data" | awk -F'\t' '{s+=$4} END{print s+0}')
        printf '%s\n' "$data" | _pro_render_table \
          "PROJECT,NAME,STATE,REPOS" \
          "id,name,state,count" \
          "$n_projects projects $dot $n_repos repos"
      else
        jq -r '[.id, .name, (.state // "active"), ((.repos // []) | length)] | @tsv' "$index"
      fi
      ;;
    repos)
      build_index --quiet
      index="$root/_system/index.jsonl"
      if [ "$pretty" = 1 ]; then
        local data n_repos
        data=$(jq -r --arg home "$HOME" '
          . as $p
          | (.repos // [])[]
          | ($p.path + "/" + .path) as $full
          | [
              $p.id,
              .name,
              ($full | (if ($home != "") and startswith($home + "/") then "~/" + .[($home | length) + 1:] else . end))
            ]
          | @tsv
        ' "$index")
        n_repos=$(printf '%s' "$data" | grep -c '^.' || true)
        printf '%s\n' "$data" | _pro_render_table \
          "PROJECT,REPO,PATH" \
          "id,repo,path" \
          "$n_repos repos"
      else
        jq -r '. as $p | (.repos // [])[] | [$p.id, .name, ($p.path + "/" + .path)] | @tsv' "$index"
      fi
      ;;
    *) die "unknown ls mode: $mode" ;;
  esac
}

cmd_path() {
  local scope="" query

  while [ $# -gt 0 ]; do
    case "$1" in
      -r|--repo)    scope=repo;    shift ;;
      -p|--project) scope=project; shift ;;
      -a|--area)    scope=area;    shift ;;
      --) shift; break ;;
      -?*) die "unknown flag: $1" ;;
      *) break ;;
    esac
  done

  query="${1:-}"
  if [ -z "$query" ]; then
    local ctx kind f2 f3 f4 current_path
    [ -z "$scope" ] || die "scope flag requires a query"
    ctx=$(context_for "$PWD")
    IFS=$'\t' read -r kind f2 f3 f4 <<<"$ctx" || true
    case "$kind" in
      root) current_path="$f2" ;;
      area) current_path="$f3" ;;
      project) current_path="$f4" ;;
      *) die "cannot resolve current path" ;;
    esac
    printf '%s\n' "$current_path"
    return
  fi

  case "$query" in
    r:*) [ -z "$scope" ] || [ "$scope" = repo    ] || die "scope conflict: -$scope and r: prefix"; scope=repo;    query=${query#r:} ;;
    p:*) [ -z "$scope" ] || [ "$scope" = project ] || die "scope conflict: -$scope and p: prefix"; scope=project; query=${query#p:} ;;
    a:*) [ -z "$scope" ] || [ "$scope" = area    ] || die "scope conflict: -$scope and a: prefix"; scope=area;    query=${query#a:} ;;
  esac

  [ -n "$query" ] || die "query is required"

  case "$scope" in
    area)    resolve_area    "$query" ;;
    project) resolve_project "$query" ;;
    repo)    resolve_repo    "$query" ;;
    "")      resolve_any     "$query" ;;
  esac
}

# Bare `pro cd` (no query) goes to $PRO_ROOT; otherwise behaves like `pro path`.
cmd_cd() {
  if [ $# -eq 0 ]; then
    root_path
    return
  fi
  cmd_path "$@"
}

cmd_back() {
  [ $# -eq 0 ] || die "usage: pro back"
  current_primary_repo_path
}

cmd_mk() {
  local kind="${1:-}" name ctx ctx_kind area
  case "$kind" in
    area)
      name="${2:-}"
      [ -n "$name" ] || die "usage: pro mk area <name>"
      is_slug "$name" || die "invalid area name: $name"
      ensure_area "$name"
      printf '%s\n' "$(root_path)/$name"
      ;;
    project)
      name="${2:-}"
      [ -n "$name" ] || die "usage: pro mk project <name>"
      ctx=$(context_for "$PWD")
      IFS=$'\t' read -r ctx_kind area _ <<<"$ctx" || true
      case "$ctx_kind" in
        area|project) ;;
        *) area="" ;;
      esac
      [ -n "$area" ] || die "run inside an area to create a project"
      ensure_project "$area" "$name"
      printf '%s\n' "$(root_path)/$area/$name"
      ;;
    repo)
      shift
      cmd_mk_repo "$@"
      ;;
    *)
      [ -n "$kind" ] || die "usage: pro mk <name> | pro mk area|project|repo <name>"
      ctx=$(context_for "$PWD")
      IFS=$'\t' read -r ctx_kind area _ <<<"$ctx" || true
      case "$ctx_kind" in
        project)
          cmd_mk_repo "$@"
          ;;
        area)
          ensure_project "$area" "$kind"
          printf '%s\n' "$(root_path)/$area/$kind"
          ;;
        *)
          die "run inside an area (to create a project) or a project (to create a repo)"
          ;;
      esac
      ;;
  esac
}

cmd_mk_repo() {
  local arg="" name area project rest project_part record ctx kind init_git=1 repo_dir project_dir
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-git) init_git=0; shift ;;
      --git)    init_git=1; shift ;;
      --) shift; break ;;
      -?*) die "unknown flag: $1" ;;
      *)
        [ -z "$arg" ] || die "too many arguments for pro mk repo"
        arg="$1"; shift
        ;;
    esac
  done
  [ -n "$arg" ] || die "usage: pro mk repo [[AREA:]PROJECT:]NAME [--no-git]"

  case "$arg" in
    *:*:*:*) die "too many ':' parts: $arg" ;;
    *:*:*)
      area=${arg%%:*}
      rest=${arg#*:}
      project=${rest%:*}
      name=${rest#*:}
      ;;
    *:*)
      project_part=${arg%:*}
      name=${arg#*:}
      record=$(project_record_for "$project_part")
      area=$(printf '%s\n' "$record" | jq -r '.area')
      project=$(printf '%s\n' "$record" | jq -r '.project')
      ;;
    *)
      name="$arg"
      ctx=$(context_for "$PWD")
      IFS=$'\t' read -r kind area project _ <<<"$ctx" || true
      [ "$kind" = project ] || die "run inside a project, or use [AREA:]PROJECT:NAME"
      ;;
  esac

  is_slug "$name" || die "invalid repo name: $name"
  is_slug "$area" || die "invalid area name: $area"
  is_slug "$project" || die "invalid project name: $project"

  ensure_project "$area" "$project"
  project_dir="$(root_path)/$area/$project"
  repo_dir="$project_dir/repos/$name"
  [ -e "$repo_dir" ] && die "repo already exists: $repo_dir"
  mkdir -p "$project_dir/repos"
  mkdir "$repo_dir"

  if [ "$init_git" -eq 1 ]; then
    git -C "$repo_dir" init -q
  fi

  build_index --quiet

  printf '%s\n' "$repo_dir"
}

cmd_doctor() {
  local target="${1:-$(root_path)}" root ctx kind found=0 projects_tmp dir area project project_dir file id expected repos_dir repo_name repo_dir schema
  local pool_repo pool_name pool_branch pool_occ pool_max pool_minfree pool_dir
  root=$(root_path)
  ctx=$(context_for "$target")
  IFS=$'\t' read -r kind area project project_dir <<<"$ctx" || true
  projects_tmp=$(tmpfile)

  case "$kind" in
    root)
      while IFS= read -r dir; do
        area=$(basename "$dir")
        file="$dir/area.json"
        if [ ! -f "$file" ]; then
          printf 'missing area.json\t%s\n' "$dir"
          found=1
        elif ! jq empty "$file" >/dev/null 2>&1; then
          printf 'invalid area.json\t%s\n' "$file"
          found=1
        else
          id=$(jq -r '.id // empty' "$file")
          if [ "$id" != "$area" ]; then
            printf 'area id mismatch\t%s\n' "$file"
            found=1
          fi
        fi
        find "$dir" -mindepth 1 -maxdepth 1 -type d ! -name '_*' ! -name '.*' -print | sort >>"$projects_tmp"
      done < <(find "$root" -mindepth 1 -maxdepth 1 -type d ! -name '_*' ! -name '.*' -print | sort)
      ;;
    area)
      dir="$project"
      file="$dir/area.json"
      if [ ! -f "$file" ]; then
        printf 'missing area.json\t%s\n' "$dir"
        found=1
      elif ! jq empty "$file" >/dev/null 2>&1; then
        printf 'invalid area.json\t%s\n' "$file"
        found=1
      else
        id=$(jq -r '.id // empty' "$file")
        if [ "$id" != "$area" ]; then
          printf 'area id mismatch\t%s\n' "$file"
          found=1
        fi
      fi
      find "$dir" -mindepth 1 -maxdepth 1 -type d ! -name '_*' ! -name '.*' -print | sort >>"$projects_tmp"
      ;;
    project)
      printf '%s\n' "$project_dir" >>"$projects_tmp"
      ;;
  esac

  while IFS= read -r project_dir; do
    [ -n "$project_dir" ] || continue
    case "$(basename "$project_dir")" in repos) continue ;; esac

    area=$(basename "$(dirname "$project_dir")")
    project=$(basename "$project_dir")
    file="$project_dir/project.json"
    repos_dir="$project_dir/repos"
    expected="$area/$project"

    if [ ! -f "$file" ]; then
      printf 'missing project.json\t%s\n' "$project_dir"
      found=1
      continue
    elif ! jq empty "$file" >/dev/null 2>&1; then
      printf 'invalid project.json\t%s\n' "$file"
      found=1
      continue
    fi

    id=$(jq -r '.id // empty' "$file")
    if [ "$id" != "$expected" ]; then
      printf 'project id mismatch\t%s\n' "$file"
      found=1
    fi

    schema=$(jq -r '.schema // 1' "$file")
    if [ "$schema" != 2 ]; then
      printf 'legacy project metadata\t%s\trun: pro fix %s\n' "$file" "$project_dir"
      found=1
    fi

    if [ ! -d "$repos_dir" ]; then
      printf 'missing repos directory\t%s\n' "$repos_dir"
      found=1
    fi

    if [ -d "$repos_dir" ]; then
      while IFS= read -r repo_dir; do
        repo_name=$(basename "$repo_dir")
        if ! is_slug "$repo_name"; then
          printf 'invalid repo name\t%s\n' "$repo_dir"
          found=1
        fi
      done < <(find "$repos_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort)
    fi

    while IFS= read -r repo_name; do
      [ -n "$repo_name" ] || continue
      if ! is_slug "$repo_name"; then
        printf 'invalid repo config name\t%s\t%s\n' "$file" "$repo_name"
        found=1
      elif [ ! -d "$repos_dir/$repo_name" ]; then
        printf 'orphaned repo config\t%s\t%s\n' "$file" "$repo_name"
        found=1
      fi
    done < <(jq -r '
      def legacy_repo_config:
        reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
          ($repo | del(.name, .path, .remote, .branch, .head)) as $config
          | if ($config | length) == 0 then . else .[$repo.name] = $config end
        );
      (legacy_repo_config * (.repo_config // {})) | keys[]
    ' "$file" 2>/dev/null)

    # Checkout pools: validate config and the <pool>-<n> member convention.
    # A pool with zero members is valid and intentionally silent.
    while IFS=$'\t' read -r pool_repo pool_name pool_branch pool_occ pool_max pool_minfree; do
      [ -n "$pool_repo" ] || continue
      if [ -z "$pool_name" ] || ! is_slug "$pool_name"; then
        printf 'invalid pool name\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"
        found=1
        continue
      fi
      if [ -z "$pool_branch" ]; then
        printf 'pool missing branch\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"
        found=1
      fi
      case "$pool_occ" in
        ''|*[!0-9]*|0) printf 'invalid pool maxOccupancy\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"; found=1 ;;
      esac
      case "$pool_max" in
        ''|*[!0-9]*|0) printf 'invalid pool maxSize\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"; found=1 ;;
      esac
      # minFree is optional: '-' (unset) is fine; when present it must be a
      # positive integer (0 is stored as absent by pool create).
      case "$pool_minfree" in
        -) ;;
        ''|*[!0-9]*|0) printf 'invalid pool minFree\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"; found=1 ;;
      esac
      while IFS=$'\t' read -r _ pool_dir; do
        [ -n "$pool_dir" ] || continue
        if ! git -C "$pool_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
          printf 'pool member not a git repo\t%s\n' "$pool_dir"
          found=1
        fi
      done < <(_pool_members "$area" "$project" "$pool_repo" "$pool_name")
    done < <(jq -r '
      def legacy_repo_config:
        reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
          ($repo | del(.name, .path, .remote, .branch, .head)) as $config
          | if ($config | length) == 0 then . else .[$repo.name] = $config end
        );
      (legacy_repo_config * (.repo_config // {}))
      | to_entries[] | .key as $r | .value.pools[]?
      | [$r, (.name // ""), (.branch // ""), (.maxOccupancy // 1 | tostring), (.maxSize // 32 | tostring), (.minFree // "-" | tostring)]
      | @tsv
    ' "$file" 2>/dev/null)

    while IFS=$'\t' read -r pool_repo pool_name; do
      [ -n "$pool_name" ] || continue
      printf 'duplicate pool\t%s\t%s:%s\n' "$file" "$pool_repo" "$pool_name"
      found=1
    done < <(jq -r '
      def legacy_repo_config:
        reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
          ($repo | del(.name, .path, .remote, .branch, .head)) as $config
          | if ($config | length) == 0 then . else .[$repo.name] = $config end
        );
      (legacy_repo_config * (.repo_config // {}))
      | to_entries[] | .key as $r
      | ((.value.pools // []) | group_by(.name) | .[] | select(length > 1) | [$r, (.[0].name // "")] | @tsv)
    ' "$file" 2>/dev/null)
  done <"$projects_tmp"

  rm -f "$projects_tmp"
  return "$found"
}

cmd_migrate() {
  local sub="${1:-plan}"
  if [ $# -gt 0 ]; then shift; fi
  case "$sub" in
    plan|preview|dry-run) cmd_migrate_plan "$@" ;;
    apply|move) cmd_migrate_apply "$@" ;;
    *) die "unknown migrate subcommand: $sub" ;;
  esac
}

cmd_migrate_plan() {
  local target="${1:-}"
  migration_record "$target"
}

cmd_migrate_apply() {
  local target="" keep_link=false plan source dest area project legacy parent
  while [ $# -gt 0 ]; do
    case "$1" in
      --link|--keep-link) keep_link=true; shift ;;
      --no-link) keep_link=false; shift ;;
      --) shift; break ;;
      -*) die "unknown migrate apply flag: $1" ;;
      *) target="$1"; shift ;;
    esac
  done
  [ -n "$target" ] || die "usage: pro migrate apply TARGET [--link]"

  plan=$(migration_record "$target")
  source=$(printf '%s\n' "$plan" | jq -r '.source')
  dest=$(printf '%s\n' "$plan" | jq -r '.destination')
  area=$(printf '%s\n' "$plan" | jq -r '.area')
  project=$(printf '%s\n' "$plan" | jq -r '.project')
  legacy=$(printf '%s\n' "$plan" | jq -r '.legacy_slug')

  [ -e "$dest" ] && die "destination already exists: $dest"
  [ -d "$source" ] || die "source no longer exists: $source"
  parent=$(dirname "$dest")
  mkdir -p "$parent"
  ensure_area "$area"

  mv "$source" "$dest"
  write_migrated_project_json "$dest" "$area" "$project" "$legacy"
  build_index --quiet

  if [ "$keep_link" = true ]; then
    ln -s "$dest" "$source"
  fi

  jq -n --arg source "$source" --arg dest "$dest" --arg id "$area/$project" --argjson linked "$keep_link" '{
    migrated: true,
    id: $id,
    source: $source,
    destination: $dest,
    compatibility_link: $linked
  }'
}

cmd_move() {
  local sub="${1:-}"
  if [ $# -gt 0 ]; then shift; fi
  case "$sub" in
    project) cmd_move_project "$@" ;;
    repo) cmd_move_repo "$@" ;;
    *) die "usage: pro move project SRC DST | pro move repo SRC DST" ;;
  esac
}

cmd_move_project() {
  local src="${1:-}" dest="${2:-}" record src_path old_area parsed new_area new_project new_path old_id tmp
  [[ -n "$src" && -n "$dest" ]] || die "usage: pro move project SRC DST"
  record=$(project_record_for "$src")
  src_path=$(printf '%s\n' "$record" | jq -r '.path')
  old_area=$(printf '%s\n' "$record" | jq -r '.area')
  old_id=$(printf '%s\n' "$record" | jq -r '.id')
  parsed=$(parse_project_dest "$dest" "$old_area")
  IFS=$'\t' read -r new_area new_project <<<"$parsed" || true
  new_path="$(root_path)/$new_area/$new_project"

  [ "$src_path" != "$new_path" ] || die "source and destination are the same"
  [ -e "$new_path" ] && die "destination already exists: $new_path"
  ensure_area "$new_area"
  mkdir -p "$(dirname "$new_path")"
  mv "$src_path" "$new_path"

  tmp=$(tmpfile_for "$new_path/project.json")
  if ! jq --arg id "$new_area/$new_project" --arg area "$new_area" --arg project "$new_project" --arg old "$old_id" '
    .id = $id
    | .area = $area
    | .project = $project
    | .legacy_ids = (((.legacy_ids // []) + [$old]) | unique)
  ' "$new_path/project.json" >"$tmp"; then
    rm -f "$tmp"
    die "failed to write $new_path/project.json"
  fi
  mv "$tmp" "$new_path/project.json"
  build_index --quiet

  jq -n --arg from "$src_path" --arg to "$new_path" --arg id "$new_area/$new_project" '{
    moved: true,
    type: "project",
    id: $id,
    from: $from,
    to: $to
  }'
}

cmd_move_repo() {
  local src="${1:-}" dest="${2:-}" record src_path src_area src_project src_name parsed dest_project_path dest_name dest_area dest_project dest_path
  [[ -n "$src" && -n "$dest" ]] || die "usage: pro move repo SRC DST"
  record=$(repo_record_for "$src")
  src_path=$(printf '%s\n' "$record" | jq -r '.path')
  src_area=$(printf '%s\n' "$record" | jq -r '.area')
  src_project=$(printf '%s\n' "$record" | jq -r '.project')
  src_name=$(printf '%s\n' "$record" | jq -r '.name')
  parsed=$(parse_repo_dest "$dest" "$src_name")
  IFS=$'\t' read -r dest_project_path dest_name dest_area dest_project <<<"$parsed" || true
  dest_path="$dest_project_path/repos/$dest_name"

  [ "$src_path" != "$dest_path" ] || die "source and destination are the same"
  [ -e "$dest_path" ] && die "destination repo already exists: $dest_path"
  check_project_repo_config_move "$src_area" "$src_project" "$src_name" "$dest_area" "$dest_project" "$dest_name"
  mkdir -p "$dest_project_path/repos"
  mv "$src_path" "$dest_path"
  move_project_repo_config "$src_area" "$src_project" "$src_name" "$dest_area" "$dest_project" "$dest_name"
  build_index --quiet

  jq -n --arg from "$src_path" --arg to "$dest_path" --arg repo "$dest_name" --arg project "$dest_area/$dest_project" '{
    moved: true,
    type: "repo",
    repo: $repo,
    project: $project,
    from: $from,
    to: $to
  }'
}
