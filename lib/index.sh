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

  local root index tmp areas_tmp
  root=$(root_path)
  mkdir -p "$root/_system"
  index="$root/_system/index.jsonl"

  if [ "$force" -ne 1 ] && _index_fresh "$root" "$index"; then
    [ "$quiet" = 1 ] || printf '%s\n' "$index"
    return 0
  fi

  tmp=$(tmpfile_for "$index")
  areas_tmp=$(tmpfile)

  if find "$root" -mindepth 2 -maxdepth 2 -name area.json \
       -not -path "$root/_*" -not -path "$root/.*" -print -quit 2>/dev/null | grep -q .; then
    if ! find "$root" -mindepth 2 -maxdepth 2 -name area.json \
      -not -path "$root/_*" -not -path "$root/.*" -print0 \
      | xargs -0 cat \
      | jq -s 'map({(.id // ""): .}) | add // {}' >"$areas_tmp"; then
      rm -f "$tmp" "$areas_tmp"
      die "failed to write $areas_tmp"
    fi
  else
    printf '{}\n' >"$areas_tmp"
  fi

  if find "$root" -mindepth 3 -maxdepth 3 -name project.json \
       -not -path "$root/_*" -not -path "$root/.*" -print -quit 2>/dev/null | grep -q .; then
    if ! find "$root" -mindepth 3 -maxdepth 3 -name project.json \
      -not -path "$root/_*" -not -path "$root/.*" -print0 \
      | sort -z \
      | xargs -0 cat \
      | jq -c --slurpfile areas "$areas_tmp" --arg root "$root" '
          ($areas[0]) as $A
          | . as $p
          | {
              schema: 1,
              type: "project_index",
              id: ($p.id // (($p.area // "") + "/" + ($p.project // ""))),
              path: ($root + "/" + ($p.area // "") + "/" + ($p.project // "")),
              area: ($p.area // ""),
              project: ($p.project // ""),
              name: ($p.name // ""),
              state: ($p.state // "active"),
              aliases: ($p.aliases // []),
              tags: (($A[$p.area // ""].default_tags // []) + ($p.tags // [])),
              repos: ($p.repos // [])
            }
        ' >"$tmp"; then
      rm -f "$tmp" "$areas_tmp"
      die "failed to write $index"
    fi
  else
    if ! : >"$tmp"; then
      rm -f "$tmp" "$areas_tmp"
      die "failed to write $index"
    fi
  fi

  mv "$tmp" "$index"
  rm -f "$areas_tmp"
  [ "$quiet" = 1 ] || printf '%s\n' "$index"
}
