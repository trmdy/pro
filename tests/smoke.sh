#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)
pro_bin="$repo_root/bin/pro"
tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/pro-smoke.XXXXXX")
tmp_root=$(cd "$tmp_root" && pwd -P)
trap 'rm -rf "$tmp_root"' EXIT

mkdir -p "$tmp_root/oss/pro/repos/pro"
git -C "$tmp_root/oss/pro/repos/pro" init -q

PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/oss" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/oss/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix "$tmp_root/oss/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null

test "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss/pro)" = "$tmp_root/oss/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro)" = "$tmp_root/oss/pro"
PRO_ROOT="$tmp_root" "$pro_bin" ls repos | grep -q $'oss/pro\tpro\t'

# Disambiguation: project and repo share the name "pro".
# Bare lookup prefers the project (existing behavior).
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro)"     = "$tmp_root/oss/pro"
# Prefix selects scope.
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path p:pro)"   = "$tmp_root/oss/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:pro)"   = "$tmp_root/oss/pro/repos/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path a:oss)"   = "$tmp_root/oss"
# Flags mirror prefixes.
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path -p pro)"  = "$tmp_root/oss/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path -r pro)"  = "$tmp_root/oss/pro/repos/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path -a oss)"  = "$tmp_root/oss"
# Colon-qualified forms.
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro)"      = "$tmp_root/oss/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro:pro)"      = "$tmp_root/oss/pro/repos/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro:pro)"  = "$tmp_root/oss/pro/repos/pro"
# Missing repo / wrong scope errors instead of silently falling through.
! PRO_ROOT="$tmp_root" "$pro_bin" path r:oss >/dev/null 2>&1
! PRO_ROOT="$tmp_root" "$pro_bin" path p:nonexistent >/dev/null 2>&1
! PRO_ROOT="$tmp_root" "$pro_bin" path a:nonexistent >/dev/null 2>&1

# Project name collision across areas exercises area:project disambiguation.
mkdir -p "$tmp_root/lab/pro/repos"
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab"     >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix  "$tmp_root/lab/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null

! PRO_ROOT="$tmp_root" "$pro_bin" path p:pro >/dev/null 2>&1
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro)" = "$tmp_root/oss/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path lab:pro)" = "$tmp_root/lab/pro"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro:pro)" = "$tmp_root/oss/pro/repos/pro"

old_root="$tmp_root/Code"
mkdir -p "$old_root/personal--demo/repos/demo"
git -C "$old_root/personal--demo/repos/demo" init -q
jq -n '{
  schema: 1,
  slug: "personal--demo",
  owner: "personal",
  name: "demo",
  state: "active",
  repos: []
}' >"$old_root/personal--demo/project.json"

plan=$(PRO_ROOT="$tmp_root" PRO_CODE_ROOT="$old_root" "$pro_bin" migrate plan personal--demo)
test "$(printf '%s\n' "$plan" | jq -r '.destination')" = "$tmp_root/personal/demo"
test "$(printf '%s\n' "$plan" | jq -r '.repo_count')" = "1"

PRO_ROOT="$tmp_root" PRO_CODE_ROOT="$old_root" "$pro_bin" migrate apply personal--demo --link >/dev/null
test -L "$old_root/personal--demo"
test -d "$tmp_root/personal/demo/repos/demo/.git"
test "$(jq -r '.id' "$tmp_root/personal/demo/project.json")" = "personal/demo"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path demo)" = "$tmp_root/personal/demo"

PRO_ROOT="$tmp_root" "$pro_bin" mk area lab >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" move project personal/demo lab/demo2 >/dev/null
test -d "$tmp_root/lab/demo2/repos/demo/.git"
test "$(jq -r '.id' "$tmp_root/lab/demo2/project.json")" = "lab/demo2"

PRO_ROOT="$tmp_root" "$pro_bin" mk area tools >/dev/null
(cd "$tmp_root/tools" && PRO_ROOT="$tmp_root" "$pro_bin" mk project box >/dev/null)
PRO_ROOT="$tmp_root" "$pro_bin" move repo lab/demo2/demo tools/box:demo-renamed >/dev/null
test -d "$tmp_root/tools/box/repos/demo-renamed/.git"
test "$(jq -r '.repos[0].name' "$tmp_root/tools/box/project.json")" = "demo-renamed"
test "$(jq -r '.repos | length' "$tmp_root/lab/demo2/project.json")" = "0"

# pro mk repo: create a repo in a known project via PROJECT:NAME.
PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:fresh" >/dev/null
test -d "$tmp_root/tools/box/repos/fresh/.git"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:fresh)" = "$tmp_root/tools/box/repos/fresh"

# pro mk repo without --no-git skips git-init.
PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:bare" --no-git >/dev/null
test -d "$tmp_root/tools/box/repos/bare"
test ! -d "$tmp_root/tools/box/repos/bare/.git"

# pro mk repo from inside a project uses current project.
(cd "$tmp_root/tools/box" && PRO_ROOT="$tmp_root" "$pro_bin" mk repo here >/dev/null)
test -d "$tmp_root/tools/box/repos/here/.git"

# pro mk auto-detects context: inside a project, bare name creates a repo.
(cd "$tmp_root/tools/box"       && PRO_ROOT="$tmp_root" "$pro_bin" mk auto-from-project >/dev/null)
test -d "$tmp_root/tools/box/repos/auto-from-project/.git"

# pro mk auto-detects context: inside the repos/ dir, bare name creates a repo.
(cd "$tmp_root/tools/box/repos" && PRO_ROOT="$tmp_root" "$pro_bin" mk auto-from-repos >/dev/null)
test -d "$tmp_root/tools/box/repos/auto-from-repos/.git"

# pro mk auto-detects context: inside an existing repo, still creates a sibling repo.
(cd "$tmp_root/tools/box/repos/here" && PRO_ROOT="$tmp_root" "$pro_bin" mk auto-sibling >/dev/null)
test -d "$tmp_root/tools/box/repos/auto-sibling/.git"

# pro mk auto-detects context: inside an area, bare name still creates a project.
(cd "$tmp_root/tools" && PRO_ROOT="$tmp_root" "$pro_bin" mk auto-project >/dev/null)
test -f "$tmp_root/tools/auto-project/project.json"

# pro mk --no-git is honored by the auto path too.
(cd "$tmp_root/tools/box" && PRO_ROOT="$tmp_root" "$pro_bin" mk auto-bare --no-git >/dev/null)
test -d "$tmp_root/tools/box/repos/auto-bare"
test ! -d "$tmp_root/tools/box/repos/auto-bare/.git"

# pro mk repo refuses to clobber existing repos.
! PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:fresh" >/dev/null 2>&1

# Manually dropped repo is invisible until --refresh.
mkdir -p "$tmp_root/tools/box/repos/dropped"
git -C "$tmp_root/tools/box/repos/dropped" init -q
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null
! PRO_ROOT="$tmp_root" "$pro_bin" path r:dropped >/dev/null 2>&1
PRO_ROOT="$tmp_root" "$pro_bin" index --refresh >/dev/null
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:dropped)" = "$tmp_root/tools/box/repos/dropped"

printf 'ok\n'
