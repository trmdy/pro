# Map a path inside $PRO_ROOT to a structured context tuple.

# Coarse-grained context: root | area <area> | project <area> <project>.
# Used by commands that only care which level of the tree they're inside.
context_for() {
  local target="${1:-$PWD}" root path rel area rest project
  root=$(root_path)
  path=$(abspath "$target")

  case "$path" in
    "$root") printf 'root\t%s\n' "$root"; return 0 ;;
    "$root"/*) ;;
    *) die "$path is outside $root" ;;
  esac

  rel=${path#"$root"/}
  area=${rel%%/*}
  is_slug "$area" || die "invalid area name: $area"

  if [ "$area" = "$rel" ]; then
    printf 'area\t%s\t%s/%s\n' "$area" "$root" "$area"
    return 0
  fi

  rest=${rel#*/}
  project=${rest%%/*}
  is_slug "$project" || die "invalid project name: $project"
  printf 'project\t%s\t%s\t%s/%s/%s\n' "$area" "$project" "$root" "$area" "$project"
}

split_context() {
  context_for "${1:-$PWD}" | awk -F '\t' '{print $1 "\n" $2 "\n" $3 "\n" $4}'
}

# Fine-grained context that distinguishes primary repos, worktrees, and
# checkouts. Returns one of:
#   root | other | area <area> | project <area> <project>
#   primary  <area> <project> <repo>
#   worktree <area> <project> <repo> <name>
#   checkout <area> <project> <repo> <name>
# Unlike context_for, paths outside $PRO_ROOT are reported as 'other' (no
# error), since this is used by commands that may be invoked anywhere.
repo_context_for() {
  local target="${1:-$PWD}" root path rel area rest project after slot after2 repo after3 name
  root=$(root_path)
  path=$(abspath "$target")
  case "$path" in
    "$root") printf 'root\n'; return ;;
    "$root"/*) ;;
    *) printf 'other\n'; return ;;
  esac
  rel=${path#"$root"/}
  area=${rel%%/*}
  is_slug "$area" || { printf 'other\n'; return; }
  if [ "$area" = "$rel" ]; then
    printf 'area\t%s\n' "$area"
    return
  fi
  rest=${rel#*/}
  project=${rest%%/*}
  is_slug "$project" || { printf 'other\n'; return; }
  if [ "$project" = "$rest" ]; then
    printf 'project\t%s\t%s\n' "$area" "$project"
    return
  fi
  after=${rest#*/}
  slot=${after%%/*}
  case "$slot" in
    repos|worktrees|checkouts) ;;
    *) printf 'project\t%s\t%s\n' "$area" "$project"; return ;;
  esac
  if [ "$slot" = "$after" ]; then
    printf 'project\t%s\t%s\n' "$area" "$project"
    return
  fi
  after2=${after#*/}
  repo=${after2%%/*}
  is_slug "$repo" || { printf 'project\t%s\t%s\n' "$area" "$project"; return; }
  case "$slot" in
    repos)
      printf 'primary\t%s\t%s\t%s\n' "$area" "$project" "$repo"
      return
      ;;
    worktrees|checkouts)
      if [ "$repo" = "$after2" ]; then
        printf 'project\t%s\t%s\n' "$area" "$project"
        return
      fi
      after3=${after2#*/}
      name=${after3%%/*}
      is_slug "$name" || { printf 'project\t%s\t%s\n' "$area" "$project"; return; }
      case "$slot" in
        worktrees) printf 'worktree\t%s\t%s\t%s\t%s\n' "$area" "$project" "$repo" "$name" ;;
        checkouts) printf 'checkout\t%s\t%s\t%s\t%s\n' "$area" "$project" "$repo" "$name" ;;
      esac
      ;;
  esac
}
