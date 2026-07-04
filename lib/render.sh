# shellcheck shell=bash
# Pretty-printed tables for `pro ls`.

_pro_ls_pretty() {
  [ -t 1 ] || return 1
  [ -z "${NO_COLOR:-}" ] || return 1
  [ -z "${PRO_PLAIN:-}" ] || return 1
  return 0
}

# Read TSV on stdin; arguments are comma-separated headers and column types
# (id|name|state|count|path|repo) plus an optional footer line.
_pro_render_table() {
  awk -v HEADERS="$1" -v TYPES="$2" -v FOOTER="${3:-}" '
    function lj(s, w,   pad, out, i) { out = s; pad = w - length(s); for (i = 0; i < pad; i++) out = out " "; return out }
    function rj(s, w,   pad, out, i) { out = ""; pad = w - length(s); for (i = 0; i < pad; i++) out = out " "; return out s }
    function ansi(c, s) { return "\033[" c "m" s "\033[0m" }
    function dim(s)  { return ansi("2", s) }
    function bold(s) { return ansi("1", s) }
    function decorate(t, v) {
      if (t == "id")    return ansi("36", v)
      if (t == "state") return (v == "active" ? ansi("32", v) : ansi("33", v))
      if (t == "count") return (v == "0" ? dim(v) : v)
      if (t == "path")  return dim(v)
      if (t == "repo")  return ansi("35", v)
      return v
    }
    function align(t, v, w) { return (t == "count" ? rj(v, w) : lj(v, w)) }
    BEGIN {
      FS = "\t"
      n = split(HEADERS, H, ",")
      split(TYPES, T, ",")
      for (i = 1; i <= n; i++) w[i] = length(H[i])
    }
    {
      r++
      for (i = 1; i <= n; i++) {
        row[r, i] = $i
        if (length($i) > w[i]) w[i] = length($i)
      }
    }
    END {
      total = 0
      for (i = 1; i <= n; i++) total += w[i]
      total += 2 * (n - 1)

      printf "\n  "
      for (i = 1; i <= n; i++) {
        printf "%s", bold(align(T[i], H[i], w[i]))
        if (i < n) printf "  "
      }
      printf "\n  "
      for (i = 0; i < total; i++) printf "\xe2\x94\x80"
      printf "\n"

      if (r == 0) {
        printf "  %s\n\n", dim("(empty)")
      } else {
        for (k = 1; k <= r; k++) {
          printf "  "
          for (i = 1; i <= n; i++) {
            printf "%s", decorate(T[i], align(T[i], row[k, i], w[i]))
            if (i < n) printf "  "
          }
          printf "\n"
        }
        if (FOOTER != "") printf "\n  %s\n", dim(FOOTER)
        else printf "\n"
      }
    }
  '
}

_pro_areas_tsv() {
  local root index areas_tmp
  root=$(root_path)
  build_index --quiet
  index="$root/_system/index.jsonl"
  areas_tmp=$(tmpfile)
  find "$root" -mindepth 2 -maxdepth 2 -name area.json -exec jq -c '.' {} + >"$areas_tmp" 2>/dev/null || true
  jq -s -r --slurpfile idx "$index" '
    ( $idx
      | group_by(.area)
      | map({key: .[0].area, value: {p: length, r: (map((.repos // []) | length) | add)}})
      | from_entries
    ) as $c
    | sort_by(.id)
    | .[]
    | [
        (.id // ""),
        (.name // ""),
        (.state // "active"),
        (($c[.id].p // 0) | tostring),
        (($c[.id].r // 0) | tostring)
      ]
    | @tsv
  ' "$areas_tmp"
  rm -f "$areas_tmp"
}
