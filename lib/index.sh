# shellcheck shell=bash
# Build and validate $PRO_ROOT/_system/index.jsonl.

_index_project_file_count() {
  local root="$1"
  find "$root" -mindepth 3 -maxdepth 3 -name project.json \
    -not -path "$root/_*" -not -path "$root/.*" -print 2>/dev/null \
    | wc -l | tr -d ' '
}

_index_fresh() {
  local root="$1" index="$2" expected actual
  [ -f "$index" ] || return 1
  if find "$root" -mindepth 2 -maxdepth 3 \
       \( -name project.json -o -name area.json \) \
       -not -path "$root/_*" -not -path "$root/.*" \
       -newer "$index" -print 2>/dev/null | grep -q .; then
    return 1
  fi
  # Creating, deleting, or renaming an immediate child changes repos/' mtime.
  # We intentionally do not inspect Git state here: branch/HEAD/dirty state is
  # volatile and is computed only by commands that actually display it.
  if find "$root" -mindepth 3 -maxdepth 3 -type d -name repos \
       -not -path "$root/_*" -not -path "$root/.*" \
       -newer "$index" -print 2>/dev/null | grep -q .; then
    return 1
  fi
  expected=$(_index_project_file_count "$root")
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

  local root index tmp areas_tmp scan_started lock file project_dir repos_dir repos_tmp repo repo_name actual_area actual_project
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

  if find "$root" -mindepth 2 -maxdepth 2 -name area.json \
       -not -path "$root/_*" -not -path "$root/.*" -print -quit 2>/dev/null | grep -q .; then
    if ! find "$root" -mindepth 2 -maxdepth 2 -name area.json \
      -not -path "$root/_*" -not -path "$root/.*" -print0 \
      | xargs -0 cat \
      | jq -s 'map({(.id // ""): .}) | add // {}' >"$areas_tmp"; then
      rm -f "$tmp" "$areas_tmp" "$scan_started"
      die "failed to write $areas_tmp"
    fi
  else
    printf '{}\n' >"$areas_tmp"
  fi

  : >"$tmp"
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    project_dir=$(dirname "$file")
    repos_dir="$project_dir/repos"
    actual_project=$(basename "$project_dir")
    actual_area=$(basename "$(dirname "$project_dir")")
    repos_tmp=$(tmpfile)
    if [ -d "$repos_dir" ]; then
      while IFS= read -r repo; do
        [ -n "$repo" ] || continue
        repo_name=$(basename "$repo")
        is_slug "$repo_name" || continue
        jq -cn --arg name "$repo_name" --arg path "repos/$repo_name" '{name: $name, path: $path}'
      done < <(find "$repos_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort) | jq -s '.' >"$repos_tmp"
    else
      printf '[]\n' >"$repos_tmp"
    fi

    if ! jq -c --slurpfile areas "$areas_tmp" --slurpfile repos "$repos_tmp" \
      --arg path "$project_dir" --arg actual_area "$actual_area" --arg actual_project "$actual_project" '
        def legacy_repo_config:
          reduce (.repos[]? | select((.name // "") != "")) as $repo ({};
            ($repo | del(.name, .path, .remote, .branch, .head)) as $config
            | if ($config | length) == 0 then . else .[$repo.name] = $config end
          );
        ($areas[0]) as $A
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
            repos: ($repos[0] | map(
              . as $repo
              | . + (($repo_config[$repo.name] // {}) | del(.name, .path, .remote, .branch, .head))
            ))
          }
      ' "$file" >>"$tmp"; then
      rm -f "$tmp" "$areas_tmp" "$repos_tmp" "$scan_started"
      die "failed to write $index"
    fi
    rm -f "$repos_tmp"
  done < <(find "$root" -mindepth 3 -maxdepth 3 -name project.json \
    -not -path "$root/_*" -not -path "$root/.*" -print 2>/dev/null | sort)

  touch -r "$scan_started" "$tmp"
  mv "$tmp" "$index"
  rm -f "$areas_tmp" "$scan_started"
  file_lock_release "$lock"
  [ "$quiet" = 1 ] || printf '%s\n' "$index"
}
