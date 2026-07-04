# shellcheck shell=bash
# Resolve queries like "oss:pro" or "r:pro" to concrete paths and records.

resolve_any() {
  local query="$1" root index direct matches count
  need_jq
  root=$(root_path)

  case "$query" in
    *:*:*) resolve_repo "$query"; return ;;
    *:*)
      if matches=$(resolve_project "$query" 2>/dev/null); then
        printf '%s\n' "$matches"
        return
      fi
      resolve_repo "$query"
      return
      ;;
  esac

  direct="$root/$query"
  if [ -e "$direct" ]; then
    abspath "$direct"
    return
  fi

  build_index --quiet
  index="$root/_system/index.jsonl"
  matches=$(jq -r --arg q "$query" '
    select(.id == $q or (.area == $q) or (.project == $q) or ((.aliases // []) | index($q)))
    | .path
  ' "$index")

  if [ -z "$matches" ]; then
    matches=$(jq -r --arg q "$query" '
      . as $p
      | (.repos // [])[]
      | select(.name == $q)
      | $p.path + "/" + .path
    ' "$index")
  fi

  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$count" in
    0) die "no match for $query" ;;
    1) printf '%s\n' "$matches" | sed '/^$/d' ;;
    *) printf '%s\n' "$matches" >&2; die "ambiguous query: $query" ;;
  esac
}

resolve_area() {
  local query="$1" root dir
  case "$query" in
    *:*) die "area query cannot contain ':' — got $query" ;;
  esac
  root=$(root_path)
  dir="$root/$query"
  if [ -d "$dir" ] && [ -f "$dir/area.json" ]; then
    abspath "$dir"
    return
  fi
  die "no area matches: $query"
}

resolve_project() {
  local query="$1" area_q project_q root index matches count
  need_jq
  case "$query" in
    *:*:*) die "project query has too many ':' parts — got $query" ;;
    *:*)
      area_q=${query%:*}
      project_q=${query#*:}
      ;;
    *)
      area_q=""
      project_q="$query"
      ;;
  esac
  [ -n "$project_q" ] || die "empty project query"
  root=$(root_path)
  build_index --quiet
  index="$root/_system/index.jsonl"
  matches=$(jq -r --arg a "$area_q" --arg p "$project_q" '
    select(
      ($a == "" or .area == $a)
      and (
        .project == $p
        or .id == $p
        or ((.aliases // []) | index($p))
      )
    )
    | .path
  ' "$index")
  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$count" in
    0) die "no project matches: $query" ;;
    1) printf '%s\n' "$matches" | sed '/^$/d' ;;
    *) printf '%s\n' "$matches" >&2; die "ambiguous project: $query" ;;
  esac
}

resolve_repo() {
  local query="$1" area_q="" project_q="" repo_q rest root index matches count
  need_jq
  case "$query" in
    *:*:*:*) die "repo query has too many ':' parts — got $query" ;;
    *:*:*)
      area_q=${query%%:*}
      rest=${query#*:}
      project_q=${rest%:*}
      repo_q=${rest#*:}
      ;;
    *:*)
      project_q=${query%:*}
      repo_q=${query#*:}
      ;;
    *)
      repo_q="$query"
      ;;
  esac
  [ -n "$repo_q" ] || die "empty repo query"
  root=$(root_path)
  build_index --quiet
  index="$root/_system/index.jsonl"
  matches=$(jq -r --arg a "$area_q" --arg pp "$project_q" --arg r "$repo_q" '
    . as $p
    | (.repos // [])[]
    | select(
        ($a  == "" or $p.area    == $a)
        and ($pp == "" or $p.project == $pp or $p.id == $pp or (($p.aliases // []) | index($pp)))
        and (.name == $r)
      )
    | $p.path + "/" + .path
  ' "$index")
  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$count" in
    0) die "no repo matches: $query" ;;
    1) printf '%s\n' "$matches" | sed '/^$/d' ;;
    *) printf '%s\n' "$matches" >&2; die "ambiguous repo: $query" ;;
  esac
}

project_record_for() {
  local query="$1" root index matches count
  need_jq
  [ -n "$query" ] || die "project query is required"
  root=$(root_path)
  build_index --quiet
  index="$root/_system/index.jsonl"
  matches=$(jq -c --arg q "$query" '
    select(.id == $q or .path == $q or (.area + "/" + .project) == $q or .project == $q or ((.aliases // []) | index($q)))
  ' "$index")
  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$count" in
    0) die "project not found: $query" ;;
    1) printf '%s\n' "$matches" | sed '/^$/d' ;;
    *) printf '%s\n' "$matches" >&2; die "ambiguous project: $query" ;;
  esac
}

repo_record_for() {
  local query="$1" root index matches count
  need_jq
  [ -n "$query" ] || die "repo query is required"
  root=$(root_path)
  build_index --quiet
  index="$root/_system/index.jsonl"
  matches=$(jq -c --arg q "$query" '
    . as $p
    | (.repos // [])[]
    | select(
        .name == $q
        or ($p.id + "/" + .name) == $q
        or ($p.id + ":" + .name) == $q
        or ($p.path + "/" + .path) == $q
      )
    | {
        project_id: $p.id,
        project_path: $p.path,
        area: $p.area,
        project: $p.project,
        name: .name,
        relpath: .path,
        path: ($p.path + "/" + .path)
      }
  ' "$index")
  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$count" in
    0) die "repo not found: $query" ;;
    1) printf '%s\n' "$matches" | sed '/^$/d' ;;
    *) printf '%s\n' "$matches" >&2; die "ambiguous repo: $query" ;;
  esac
}

parse_project_dest() {
  local dest="$1" current_area="${2:-}" area project
  [ -n "$dest" ] || die "destination is required"
  case "$dest" in
    */*)
      area=${dest%%/*}
      project=${dest#*/}
      ;;
    *)
      [ -n "$current_area" ] || die "project destination without area needs current area"
      area="$current_area"
      project="$dest"
      ;;
  esac
  is_slug "$area" || die "invalid destination area: $area"
  is_slug "$project" || die "invalid destination project: $project"
  printf '%s\t%s\n' "$area" "$project"
}

parse_repo_dest() {
  local dest="$1" src_name="$2" project_part repo_name project_record project_path area project
  [ -n "$dest" ] || die "repo destination is required"
  case "$dest" in
    *:*)
      project_part=${dest%%:*}
      repo_name=${dest#*:}
      ;;
    */*/*)
      project_part=${dest%/*}
      repo_name=${dest##*/}
      ;;
    *)
      project_part="$dest"
      repo_name="$src_name"
      ;;
  esac
  is_slug "$repo_name" || die "invalid destination repo name: $repo_name"
  project_record=$(project_record_for "$project_part")
  project_path=$(printf '%s\n' "$project_record" | jq -r '.path')
  area=$(printf '%s\n' "$project_record" | jq -r '.area')
  project=$(printf '%s\n' "$project_record" | jq -r '.project')
  printf '%s\t%s\t%s\t%s\n' "$project_path" "$repo_name" "$area" "$project"
}
