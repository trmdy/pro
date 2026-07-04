# Helpers shared by the worktree (wt) and checkout (co) command families.
# A "slot" is one entry under <project>/worktrees/<repo>/ or <project>/checkouts/<repo>/.

# Resolve a "[REPO:]NAME" argument against the current directory's context.
# Inside a project with multiple repos, NAME alone is ambiguous and must be
# qualified with REPO:NAME. Output is TSV: area\tproject\trepo\tname.
resolve_slot_target() {
  local arg="$1" repo_part="" name ctx kind area project repo names count
  case "$arg" in
    *:*)
      repo_part=${arg%:*}
      name=${arg#*:}
      ;;
    *)
      name="$arg"
      ;;
  esac
  [ -n "$name" ] || die "missing name"

  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
      [ -z "$repo_part" ] || repo="$repo_part"
      ;;
    project)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      if [ -n "$repo_part" ]; then
        repo="$repo_part"
      else
        names=$(project_repo_names "$(root_path)/$area/$project")
        count=$(printf '%s\n' "$names" | sed '/^$/d' | wc -l | tr -d ' ')
        case "$count" in
          0) die "project '$area/$project' has no repos" ;;
          1) repo=$(printf '%s\n' "$names" | sed -n '1p') ;;
          *) printf '%s\n' "$names" >&2
             die "project '$area/$project' has multiple repos; qualify with REPO:NAME" ;;
        esac
      fi
      ;;
    *) die "run inside a project or repo" ;;
  esac

  is_slug "$repo" || die "invalid repo name: $repo"
  is_slug "$name" || die "invalid name: $name"
  printf '%s\t%s\t%s\t%s\n' "$area" "$project" "$repo" "$name"
}

# Print the canonical primary repo path for the current repo context.
current_primary_repo_path() {
  local ctx kind area project repo
  ctx=$(repo_context_for "$PWD")
  kind=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $1}')
  case "$kind" in
    primary|worktree|checkout)
      area=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $2}')
      project=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $3}')
      repo=$(printf '%s\n' "$ctx" | awk -F '\t' '{print $4}')
      printf '%s/%s/%s/repos/%s\n' "$(root_path)" "$area" "$project" "$repo"
      ;;
    *) die "run inside a primary repo, worktree, or checkout" ;;
  esac
}

# Print DIR to stdout, OR exec a command in DIR with template expansion.
# Templates: {{branch}}, {{worktree_path}}, {{path}}.
# When exec_cmd is non-empty, replaces this process (never returns).
_finalize_target() {
  local dir="$1" branch="$2" exec_cmd="$3" expanded branch_ref path_ref
  if [ -z "$exec_cmd" ]; then
    printf '%s\n' "$dir"
    return
  fi
  branch_ref="\"\$PRO_BRANCH\""
  path_ref="\"\$PRO_TARGET_PATH\""
  expanded="$exec_cmd"
  expanded="${expanded//\{\{branch\}\}/$branch_ref}"
  expanded="${expanded//\{\{worktree_path\}\}/$path_ref}"
  expanded="${expanded//\{\{path\}\}/$path_ref}"
  cd "$dir" || die "cannot cd: $dir"
  export PRO_BRANCH="$branch"
  export PRO_TARGET_PATH="$dir"
  exec sh -c "$expanded"
}
