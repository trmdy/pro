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

# ----- pro wt / pro co -----

# Set up a project + primary with an initial commit so worktrees/clones work.
mkdir -p "$tmp_root/lab/wtdemo/repos/main"
git -C "$tmp_root/lab/wtdemo/repos/main" init -q -b main
git -C "$tmp_root/lab/wtdemo/repos/main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab/wtdemo" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix  "$tmp_root/lab/wtdemo" >/dev/null

# Use a per-test trash dir so we don't touch the real ~/.Trash.
trash="$tmp_root/.trash"
mkdir -p "$trash"

# wt c creates a worktree on a new branch from default.
# All wt/co commands are relative to the current project/repo context.
wt_dir=$(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-x)
test "$wt_dir" = "$tmp_root/lab/wtdemo/worktrees/main/feat-x"
test -d "$wt_dir/.git" || test -f "$wt_dir/.git"
test "$(git -C "$wt_dir" symbolic-ref --short HEAD)" = "feat-x"

# wt s returns the path; bare-name resolves to switch when wt exists.
test "$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt s feat-x)" = "$wt_dir"
test "$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt   feat-x)" = "$wt_dir"

# Bare-name on a missing wt creates it.
new_wt=$(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt feat-y)
test "$new_wt" = "$tmp_root/lab/wtdemo/worktrees/main/feat-y"
test "$(git -C "$new_wt" symbolic-ref --short HEAD)" = "feat-y"

# Listing from inside the project enumerates worktrees across all repos.
list_out=$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt l)
printf '%s\n' "$list_out" | grep -q $'main\tfeat-x\t'
printf '%s\n' "$list_out" | grep -q $'main\tfeat-y\t'

# Listing from inside the primary only shows that repo's worktrees.
list_repo=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" wt l)
printf '%s\n' "$list_repo" | grep -q $'main\tfeat-x\t'

# Listing also works from inside a worktree.
list_wt=$(cd "$wt_dir" && PRO_ROOT="$tmp_root" "$pro_bin" wt l)
printf '%s\n' "$list_wt" | grep -q $'main\tfeat-x\t'

# wt c rejects duplicate name.
! (cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-x) >/dev/null 2>&1

# wt d with unmerged commits is blocked without --force.
git -C "$new_wt" -c user.email=t@t -c user.name=t commit -q --allow-empty -m work
! (cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-y) >/dev/null 2>&1
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-y --force) >/dev/null
test ! -d "$new_wt"
ls "$trash" | grep -q "^wt-wtdemo-main-feat-y-"

# Clean wt deletes without --force.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-x) >/dev/null
test ! -d "$wt_dir"

# Multi-repo project requires REPO:NAME qualification.
mkdir -p "$tmp_root/lab/wtdemo/repos/other"
git -C "$tmp_root/lab/wtdemo/repos/other" init -q -b main
git -C "$tmp_root/lab/wtdemo/repos/other" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
PRO_ROOT="$tmp_root" "$pro_bin" fix "$tmp_root/lab/wtdemo" >/dev/null
! (cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-ambiguous) >/dev/null 2>&1
qual=$(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c other:feat-q)
test "$qual" = "$tmp_root/lab/wtdemo/worktrees/other/feat-q"

# In a repo dir, bare name uses that repo even though the project has many.
in_main=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-here)
test "$in_main" = "$tmp_root/lab/wtdemo/worktrees/main/feat-here"

# ----- pro co -----

co_dir=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c review)
test "$co_dir" = "$tmp_root/lab/wtdemo/checkouts/main/review"
test -d "$co_dir/.git"
# Independent working tree (not a worktree of primary).
test ! -f "$co_dir/.git/gitdir"

# bare name switches when checkout exists.
test "$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" co review)"   = "$co_dir"
test "$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" co s review)" = "$co_dir"

# co l includes the new checkout.
co_list=$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" co l)
printf '%s\n' "$co_list" | grep -q $'main\treview\t'

# co d trashes by default.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co d review) >/dev/null
test ! -d "$co_dir"
ls "$trash" | grep -q "^co-wtdemo-main-review-"

# co c --from-origin requires an origin remote.
! (cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c origin-fail --from-origin) >/dev/null 2>&1

printf 'ok\n'
