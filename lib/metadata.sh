# shellcheck shell=bash
# Read/write area.json and project.json, and keep project.repos in sync with disk.

ensure_area() {
  need_jq
  local area="$1" root area_dir file name existing tmp
  is_slug "$area" || die "invalid area name: $area"
  root=$(root_path)
  area_dir="$root/$area"
  file="$area_dir/area.json"
  name=$(pretty_name "$area")
  mkdir -p "$area_dir"

  if [ -f "$file" ]; then
    jq empty "$file" >/dev/null || die "invalid JSON: $file"
    existing=$(jq -r '.id // empty' "$file")
    [ -z "$existing" ] || [ "$existing" = "$area" ] || die "$file id is $existing, expected $area"
    tmp=$(tmpfile_for "$file")
    if ! jq --arg id "$area" --arg name "$name" '
      .schema = (.schema // 1)
      | .type = "area"
      | .id = (.id // $id)
      | .name = (.name // $name)
      | .kind = (.kind // "workspace")
      | .state = (.state // "active")
      | .aliases = (.aliases // [])
      | .default_tags = (.default_tags // [])
    ' "$file" >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  else
    tmp=$(tmpfile_for "$file")
    if ! jq -n --arg id "$area" --arg name "$name" '{
      schema: 1,
      type: "area",
      id: $id,
      name: $name,
      kind: "workspace",
      state: "active",
      aliases: [],
      default_tags: []
    }' >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  fi
}

ensure_project() {
  need_jq
  local area="$1" project="$2" root project_dir file id name existing tmp
  is_slug "$area" || die "invalid area name: $area"
  is_slug "$project" || die "invalid project name: $project"
  ensure_area "$area"
  root=$(root_path)
  project_dir="$root/$area/$project"
  file="$project_dir/project.json"
  id="$area/$project"
  name=$(pretty_name "$project")
  mkdir -p "$project_dir/repos"

  if [ -f "$file" ]; then
    jq empty "$file" >/dev/null || die "invalid JSON: $file"
    existing=$(jq -r '.id // empty' "$file")
    [ -z "$existing" ] || [ "$existing" = "$id" ] || die "$file id is $existing, expected $id"
    tmp=$(tmpfile_for "$file")
    if ! jq --arg id "$id" --arg area "$area" --arg project "$project" --arg name "$name" '
      .schema = (.schema // 1)
      | .type = "project"
      | .id = (.id // $id)
      | .area = (.area // $area)
      | .project = (.project // $project)
      | .name = (.name // $name)
      | .state = (.state // "active")
      | .aliases = (.aliases // [])
      | .tags = (.tags // [])
      | .repos = (.repos // [])
    ' "$file" >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  else
    tmp=$(tmpfile_for "$file")
    if ! jq -n --arg id "$id" --arg area "$area" --arg project "$project" --arg name "$name" '{
      schema: 1,
      type: "project",
      id: $id,
      area: $area,
      project: $project,
      name: $name,
      state: "active",
      aliases: [],
      tags: [],
      repos: []
    }' >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  fi
}

refresh_project_repos() {
  need_jq
  local area="$1" project="$2" root project_dir repos_dir file repos_json tmp repo name remote branch head
  root=$(root_path)
  project_dir="$root/$area/$project"
  repos_dir="$project_dir/repos"
  file="$project_dir/project.json"
  ensure_project "$area" "$project"

  repos_json=$(tmpfile)
  if [ -d "$repos_dir" ]; then
    find "$repos_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r repo; do
      if git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        name=$(basename "$repo")
        remote=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
        branch=$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)
        head=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || true)
        jq -cn --arg name "$name" --arg path "repos/$name" --arg remote "$remote" --arg branch "$branch" --arg head "$head" '
          {name: $name, path: $path}
          + (if $remote == "" then {} else {remote: $remote} end)
          + (if $branch == "" then {} else {branch: $branch} end)
          + (if $head == "" then {} else {head: $head} end)
        '
      fi
    done | jq -s '.' >"$repos_json"
  else
    printf '[]\n' >"$repos_json"
  fi

  # Re-scan repos/ from disk, but carry per-repo pool config (repos[].pools)
  # over from the previous entries — pools are configuration, not derivable
  # from the directory scan.
  tmp=$(tmpfile_for "$file")
  if ! jq --slurpfile repos "$repos_json" '
    ([ .repos[]? | select(.pools != null) | {key: .name, value: .pools} ] | from_entries) as $pools
    | .repos = ($repos[0] | map(. + (if $pools[.name] then {pools: $pools[.name]} else {} end)))
  ' "$file" >"$tmp"; then
    rm -f "$tmp" "$repos_json"
    die "failed to write $file"
  fi
  mv "$tmp" "$file"
  rm -f "$repos_json"
}

write_migrated_project_json() {
  need_jq
  local dest="$1" area="$2" project="$3" legacy_slug="$4" file tmp name
  file="$dest/project.json"
  name=$(pretty_name "$project")
  if [ ! -f "$file" ]; then
    ensure_project "$area" "$project"
  fi
  tmp=$(tmpfile_for "$file")
  if ! jq --arg id "$area/$project" --arg area "$area" --arg project "$project" --arg name "$name" --arg legacy "$legacy_slug" '
    .schema = (.schema // 1)
    | .type = "project"
    | .id = $id
    | .area = $area
    | .project = $project
    | .name = (.name // $name)
    | .state = (.state // "active")
    | .aliases = (.aliases // [])
    | .tags = (.tags // [])
    | .legacy_slugs = (((.legacy_slugs // []) + [$legacy]) | unique)
  ' "$file" >"$tmp"; then
    rm -f "$tmp"
    die "failed to write $file"
  fi
  mv "$tmp" "$file"
}

project_repo_names() {
  local project_dir="$1"
  jq -r '.repos[].name' "$project_dir/project.json" 2>/dev/null
}
