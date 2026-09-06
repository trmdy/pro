# shellcheck shell=bash
# Build and validate $PRO_ROOT/_system/index.jsonl.

_index_fresh() {
  local root="$1" index="$2" area file project_dir expected=0 actual newer
  local -a watched=()
  [ -f "$index" ] || return 1
  # Stay at metadata levels instead of walking unrelated workspace trees.
  for area in "$root"/*; do
    [[ -d "$area" && ! -L "$area" ]] || continue
    case "${area##*/}" in _*) continue ;; esac
    watched+=("$area")
    [ ! -f "$area/area.json" ] || watched+=("$area/area.json")
    for file in "$area"/*/project.json; do
      [ -f "$file" ] || continue
      project_dir=${file%/*}
      [ ! -L "$project_dir" ] || continue
      expected=$((expected + 1))
      # Parents catch removal/recreation; repos/ catches child inventory changes.
      watched+=("$file" "$project_dir")
      [ ! -d "$project_dir/repos" ] || watched+=("$project_dir/repos")
    done
  done
  # Stock macOS Bash compares -nt at whole-second precision. One find process
  # retains filesystem precision without descending into any of these paths.
  if [ "${#watched[@]}" -gt 0 ]; then
    newer=$(find "${watched[@]}" -maxdepth 0 -newer "$index" -print -quit 2>/dev/null) || return 1
    [ -z "$newer" ] || return 1
  fi
  actual=$(wc -l <"$index" 2>/dev/null | tr -d ' ')
  [ "$expected" = "$actual" ]
}

build_index() {
  need_jq
  local force=0 quiet=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --quiet) quiet=1 ;;
      --force) force=1 ;;
      *) die "unknown build_index flag: $1" ;;
    esac
    shift
  done

  local root index tmp areas_tmp scan_started lock area file project_dir repos_tmp repo repo_name
  local -a area_files=() project_files=()
  root=$(root_path)
  mkdir -p "$root/_system"
  index="$root/_system/index.jsonl"

  if [ "$force" -ne 1 ] && _index_fresh "$root" "$index"; then
    [ "$quiet" = 1 ] || printf '%s\n' "$index"
    return 0
  fi

  file_lock_acquire "$index" lock
  if [ "$force" -ne 1 ] && _index_fresh "$root" "$index"; then
    file_lock_release "$lock"
    [ "$quiet" = 1 ] || printf '%s\n' "$index"
    return 0
  fi

  # Stamp the completed index with the time the scan began. If a project or
  # repos/ directory changes while this rebuild is running, that change stays
  # newer than the index and the next lookup rebuilds again instead of treating
  # a raced snapshot as current.
  scan_started=$(tmpfile)
  tmp=$(tmpfile_for "$index")
  areas_tmp=$(tmpfile)

  repos_tmp=$(tmpfile)

  for area in "$root"/*; do
    [[ -d "$area" && ! -L "$area" ]] || continue
    case "${area##*/}" in _*) continue ;; esac
    [ ! -f "$area/area.json" ] || area_files+=("$area/area.json")
    for file in "$area"/*/project.json; do
      [ -f "$file" ] || continue
      [ ! -L "${file%/*}" ] || continue
      project_files+=("$file")
    done
  done

  if [ "${#area_files[@]}" -gt 0 ]; then
    if ! jq -s 'map({(.id // ""): .}) | add // {}' "${area_files[@]}" >"$areas_tmp"; then
      rm -f "$tmp" "$areas_tmp" "$repos_tmp" "$scan_started"
      die "failed to write $areas_tmp"
    fi
  else
    printf '{}\n' >"$areas_tmp"
  fi

  # Emit NUL-delimited project/name pairs and encode them in one process.
  # No subprocesses per project or repo, and paths can contain whitespace.
  if ! {
    for file in ${project_files[@]+"${project_files[@]}"}; do
      project_dir=${file%/*}
      [[ -d "$project_dir/repos" && ! -L "$project_dir/repos" ]] || continue
      for repo in "$project_dir/repos"/*; do
        [[ -d "$repo" && ! -L "$repo" ]] || continue
        repo_name=${repo##*/}
        is_slug "$repo_name" || continue
        printf '%s\0%s\0' "$project_dir" "$repo_name"
      done
    done
  } | jq -Rs '
    split("\u0000") | .[:-1] as $parts
    | reduce range(0; $parts | length; 2) as $i ({};
        .[$parts[$i]] += [{name: $parts[$i + 1], path: ("repos/" + $parts[$i + 1])}])
  ' >"$repos_tmp"; then
    rm -f "$tmp" "$areas_tmp" "$repos_tmp" "$scan_started"
    die "failed to scan repository directories"
  fi

  : >"$tmp"
  if [ "${#project_files[@]}" -gt 0 ]; then
    if ! jq -c --slurpfile areas "$areas_tmp" --slurpfile repos "$repos_tmp" '
      def legacy_repo_config:
        reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
          ($repo | del(.name, .path, .remote, .branch, .head)) as $config
          | if ($config | length) == 0 then . else .[$repo.name] = $config end
        );
      (input_filename | split("/") | .[:-1] | join("/")) as $path
      | ($path | split("/")) as $parts
      | $parts[-1] as $actual_project
      | $parts[-2] as $actual_area
      | ($areas[0]) as $A
      | (legacy_repo_config * (.repo_config // {})) as $repo_config
      | . as $p
      | {
          schema: 2,
          type: "project_index",
          id: ($p.id // ($actual_area + "/" + $actual_project)),
          path: $path,
          area: ($p.area // $actual_area),
          project: ($p.project // $actual_project),
          name: ($p.name // ""),
          state: ($p.state // "active"),
          aliases: ($p.aliases // []),
          tags: (($A[$p.area // $actual_area].default_tags // []) + ($p.tags // [])),
          repos: (($repos[0][$path] // []) | map(
            . as $repo
            | . + (($repo_config[$repo.name] // {}) | del(.name, .path, .remote, .branch, .head))
          ))
        }
    ' "${project_files[@]}" >"$tmp"; then
      rm -f "$tmp" "$areas_tmp" "$repos_tmp" "$scan_started"
      die "failed to write $index"
    fi
  fi

  touch -r "$scan_started" "$tmp"
  mv "$tmp" "$index"
  rm -f "$areas_tmp" "$repos_tmp" "$scan_started"
  file_lock_release "$lock"
  [ "$quiet" = 1 ] || printf '%s\n' "$index"
}
