# Inspect legacy ~/Code/owner--project workspaces and build a migration plan.

resolve_old_workspace() {
  local target="$1" code path
  [ -n "$target" ] || die "migration target is required"
  code=$(code_root)

  if [ -d "$target" ]; then
    abspath "$target"
    return
  fi

  path="$code/$target"
  [ -d "$path" ] || die "old workspace not found: $target"
  abspath "$path"
}

parse_legacy_slug() {
  local slug="$1"
  case "$slug" in
    *--*)
      printf '%s\t%s\n' "${slug%%--*}" "${slug#*--}"
      ;;
    *)
      die "cannot infer area/project from non-legacy slug: $slug"
      ;;
  esac
}

repo_dirty() {
  local repo="$1"
  [ -n "$(git -C "$repo" status --porcelain 2>/dev/null)" ]
}

workspace_repo_summary() {
  local workspace="$1" repos_dir repo name dirty branch remote
  repos_dir="$workspace/repos"
  if [ -d "$repos_dir" ]; then
    find "$repos_dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print | sort | while IFS= read -r repo; do
      name=$(basename "$repo")
      if git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        dirty=false
        repo_dirty "$repo" && dirty=true
        branch=$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)
        remote=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
        jq -cn --arg name "$name" --arg path "repos/$name" --arg branch "$branch" --arg remote "$remote" --argjson dirty "$dirty" '
          {name: $name, path: $path, dirty: $dirty}
          + (if $branch == "" then {} else {branch: $branch} end)
          + (if $remote == "" then {} else {remote: $remote} end)
        '
      else
        jq -cn --arg name "$name" --arg path "repos/$name" '{name: $name, path: $path, git: false}'
      fi
    done | jq -s '.'
  else
    printf '[]\n'
  fi
}

migration_record() {
  need_jq
  local target="$1" workspace slug area project dest project_json repos extras root_git valid_project parsed
  workspace=$(resolve_old_workspace "$target")
  slug=$(basename "$workspace")
  parsed=$(parse_legacy_slug "$slug")
  area=$(printf '%s\n' "$parsed" | awk -F '\t' '{print $1}')
  project=$(printf '%s\n' "$parsed" | awk -F '\t' '{print $2}')
  dest="$(root_path)/$area/$project"
  project_json="$workspace/project.json"
  repos=$(workspace_repo_summary "$workspace")
  extras=$(find "$workspace" -mindepth 1 -maxdepth 1 ! -name project.json ! -name repos -print 2>/dev/null | sort | while IFS= read -r p; do basename "$p"; done | jq -R . | jq -s .)
  root_git=false
  git -C "$workspace" rev-parse --is-inside-work-tree >/dev/null 2>&1 && root_git=true
  valid_project=false
  [ -f "$project_json" ] && jq empty "$project_json" >/dev/null 2>&1 && valid_project=true

  jq -n \
    --arg slug "$slug" \
    --arg source "$workspace" \
    --arg area "$area" \
    --arg project "$project" \
    --arg dest "$dest" \
    --argjson valid_project "$valid_project" \
    --argjson root_git "$root_git" \
    --argjson repos "$repos" \
    --argjson extras "$extras" '
      {
        schema: 1,
        type: "migration_plan",
        legacy_slug: $slug,
        source: $source,
        destination: $dest,
        area: $area,
        project: $project,
        valid_project_json: $valid_project,
        root_git: $root_git,
        repo_count: ($repos | length),
        dirty_repos: ($repos | map(select(.dirty == true)) | length),
        repos: $repos,
        extra_entries: $extras
      }
    '
}
