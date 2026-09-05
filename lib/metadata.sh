# shellcheck shell=bash
# Read/write area.json and project.json. Repository inventory is derived from
# repos/ by the index builder; project.json stores only deliberate config.

ensure_area() {
  need_jq
  local area="$1" root area_dir file name existing tmp lock
  is_slug "$area" || die "invalid area name: $area"
  root=$(root_path)
  area_dir="$root/$area"
  file="$area_dir/area.json"
  name=$(pretty_name "$area")
  mkdir -p "$area_dir"
  file_lock_acquire "$file" lock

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
  file_lock_release "$lock"
}

ensure_project() {
  need_jq
  local area="$1" project="$2" root project_dir file id name existing tmp lock
  is_slug "$area" || die "invalid area name: $area"
  is_slug "$project" || die "invalid project name: $project"
  ensure_area "$area"
  root=$(root_path)
  project_dir="$root/$area/$project"
  file="$project_dir/project.json"
  id="$area/$project"
  name=$(pretty_name "$project")
  mkdir -p "$project_dir/repos"
  file_lock_acquire "$file" lock

  if [ -f "$file" ]; then
    jq empty "$file" >/dev/null || die "invalid JSON: $file"
    existing=$(jq -r '.id // empty' "$file")
    [ -z "$existing" ] || [ "$existing" = "$id" ] || die "$file id is $existing, expected $id"
    tmp=$(tmpfile_for "$file")
    if ! jq --arg id "$id" --arg area "$area" --arg project "$project" --arg name "$name" '
      def legacy_repo_config:
        reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
          ($repo | del(.name, .path, .remote, .branch, .head)) as $config
          | if ($config | length) == 0 then . else .[$repo.name] = $config end
        );
      (legacy_repo_config * (.repo_config // {})) as $repo_config
      | .schema = 2
      | .type = "project"
      | .id = (.id // $id)
      | .area = (.area // $area)
      | .project = (.project // $project)
      | .name = (.name // $name)
      | .state = (.state // "active")
      | .aliases = (.aliases // [])
      | .tags = (.tags // [])
      | .repo_config = $repo_config
      | del(.repos)
    ' "$file" >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  else
    tmp=$(tmpfile_for "$file")
    if ! jq -n --arg id "$id" --arg area "$area" --arg project "$project" --arg name "$name" '{
      schema: 2,
      type: "project",
      id: $id,
      area: $area,
      project: $project,
      name: $name,
      state: "active",
      aliases: [],
      tags: [],
      repo_config: {}
    }' >"$tmp"; then
      rm -f "$tmp"
      die "failed to write $file"
    fi
    mv "$tmp" "$file"
  fi
  file_lock_release "$lock"
}

write_migrated_project_json() {
  need_jq
  local dest="$1" area="$2" project="$3" legacy_slug="$4" file tmp name lock
  file="$dest/project.json"
  name=$(pretty_name "$project")
  ensure_project "$area" "$project"
  file_lock_acquire "$file" lock
  tmp=$(tmpfile_for "$file")
  if ! jq --arg id "$area/$project" --arg area "$area" --arg project "$project" --arg name "$name" --arg legacy "$legacy_slug" '
    .schema = 2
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
  file_lock_release "$lock"
}

project_repo_names() {
  local project_dir="$1" repo name
  [ -d "$project_dir/repos" ] || return 0
  find "$project_dir/repos" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r repo; do
    name=$(basename "$repo")
    is_slug "$name" || continue
    printf '%s\n' "$name"
  done
}

# Move durable per-repo config along with `pro move repo`. Out-of-band renames
# deliberately leave an orphaned key for doctor to report rather than deleting
# configuration based on a guess.
check_project_repo_config_move() {
  need_jq
  local src_area="$1" src_project="$2" src_repo="$3" dest_area="$4" dest_project="$5" dest_repo="$6"
  local root src_file dest_file
  root=$(root_path)
  ensure_project "$src_area" "$src_project"
  if [ "$src_area/$src_project" != "$dest_area/$dest_project" ]; then
    ensure_project "$dest_area" "$dest_project"
  fi
  src_file="$root/$src_area/$src_project/project.json"
  dest_file="$root/$dest_area/$dest_project/project.json"
  if jq -e --arg repo "$src_repo" '.repo_config[$repo] != null' "$src_file" >/dev/null \
    && [ "$src_file:$src_repo" != "$dest_file:$dest_repo" ] \
    && jq -e --arg repo "$dest_repo" '.repo_config[$repo] != null' "$dest_file" >/dev/null; then
    die "destination repo config already exists: $dest_area/$dest_project:$dest_repo"
  fi
}

move_project_repo_config() {
  need_jq
  local src_area="$1" src_project="$2" src_repo="$3" dest_area="$4" dest_project="$5" dest_repo="$6"
  local root src_file dest_file first second first_lock second_lock config src_tmp dest_tmp
  root=$(root_path)
  ensure_project "$src_area" "$src_project"
  if [ "$src_area/$src_project" != "$dest_area/$dest_project" ]; then
    ensure_project "$dest_area" "$dest_project"
  fi
  src_file="$root/$src_area/$src_project/project.json"
  dest_file="$root/$dest_area/$dest_project/project.json"

  if [ "$src_file" = "$dest_file" ]; then
    file_lock_acquire "$src_file" first_lock
    src_tmp=$(tmpfile_for "$src_file")
    if ! jq --arg src "$src_repo" --arg dest "$dest_repo" '
      if .repo_config[$src] == null then .
      elif $src == $dest then .
      elif .repo_config[$dest] != null then error("destination repo config already exists")
      else .repo_config[$dest] = .repo_config[$src] | del(.repo_config[$src])
      end
    ' "$src_file" >"$src_tmp"; then
      rm -f "$src_tmp"
      die "failed to move repo config in $src_file"
    fi
    mv "$src_tmp" "$src_file"
    file_lock_release "$first_lock"
    return
  fi

  if [[ "$src_file" < "$dest_file" ]]; then
    first="$src_file"; second="$dest_file"
  else
    first="$dest_file"; second="$src_file"
  fi
  file_lock_acquire "$first" first_lock
  file_lock_acquire "$second" second_lock
  config=$(jq -c --arg repo "$src_repo" '.repo_config[$repo] // empty' "$src_file")
  if [ -n "$config" ]; then
    if jq -e --arg repo "$dest_repo" '.repo_config[$repo] != null' "$dest_file" >/dev/null; then
      die "destination repo config already exists: $dest_area/$dest_project:$dest_repo"
    fi
    src_tmp=$(tmpfile_for "$src_file")
    dest_tmp=$(tmpfile_for "$dest_file")
    if ! jq --arg repo "$src_repo" 'del(.repo_config[$repo])' "$src_file" >"$src_tmp" \
      || ! jq --arg repo "$dest_repo" --argjson config "$config" '.repo_config[$repo] = $config' "$dest_file" >"$dest_tmp"; then
      rm -f "$src_tmp" "$dest_tmp"
      die "failed to move repo config"
    fi
    mv "$dest_tmp" "$dest_file"
    mv "$src_tmp" "$src_file"
  fi
  file_lock_release "$second_lock"
  file_lock_release "$first_lock"
}
