#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)
pro_bin="$repo_root/bin/pro"
# shellcheck source=tests/harness.sh
. "$repo_root/tests/harness.sh"
trap 't_abort "$LINENO" "$BASH_COMMAND"' ERR

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/pro-pool.XXXXXX")
tmp_root=$(cd "$tmp_root" && pwd -P)
trap 'rm -rf "$tmp_root"' EXIT

trash="$tmp_root/.trash"
mkdir -p "$trash"

git_id() {
  git -C "$1" config user.email t@t
  git -C "$1" config user.name t
}

t_group "setup"

proj="$tmp_root/lab/pooldemo"
primary="$proj/repos/main"
mkdir -p "$primary"
git -C "$primary" init -q -b main
git_id "$primary"
printf 'base\n' >"$primary/file.txt"
git -C "$primary" add file.txt
git -C "$primary" commit -q -m init
PRO_ROOT="$tmp_root" "$pro_bin" init "$proj" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix "$proj" >/dev/null

t_group "pool create"

create_out=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c core --size 2 2>/dev/null)
expected="$proj/checkouts/main/core-1"$'\n'"$proj/checkouts/main/core-2"
assert_eq "$expected" "$create_out" "pool create --size prints member paths"
test -d "$proj/checkouts/main/core-1/.git"
test -d "$proj/checkouts/main/core-2/.git"
assert_eq "main" "$(git -C "$proj/checkouts/main/core-1" symbolic-ref --short HEAD)" "member is on base branch"

# Config persisted with defaults.
assert_eq "core" "$(jq -r '.repo_config.main.pools[0].name' "$proj/project.json")" "pool name in project.json"
assert_eq "main" "$(jq -r '.repo_config.main.pools[0].branch' "$proj/project.json")" "pool branch defaults to repo default"
assert_eq "1"    "$(jq -r '.repo_config.main.pools[0].maxOccupancy' "$proj/project.json")" "maxOccupancy defaults to 1"
assert_eq "32"   "$(jq -r '.repo_config.main.pools[0].maxSize' "$proj/project.json")" "maxSize defaults to 32"

# Duplicate pool refused.
assert_fails_in "duplicate pool refused" "$primary" env PRO_ROOT="$tmp_root" "$pro_bin" pool c core

# Concurrent config writers serialize instead of losing one update.
(cd "$primary" && PRO_ROOT="$tmp_root" "$pro_bin" pool c parallel-a) >/dev/null 2>&1 &
parallel_a_pid=$!
(cd "$primary" && PRO_ROOT="$tmp_root" "$pro_bin" pool c parallel-b) >/dev/null 2>&1 &
parallel_b_pid=$!
wait "$parallel_a_pid"
wait "$parallel_b_pid"
assert_eq "2" "$(jq '[.repo_config.main.pools[] | select(.name == "parallel-a" or .name == "parallel-b")] | length' "$proj/project.json")" "concurrent pool writes are not lost"
(cd "$primary" && PRO_ROOT="$tmp_root" "$pro_bin" pool d parallel-a) >/dev/null 2>&1
(cd "$primary" && PRO_ROOT="$tmp_root" "$pro_bin" pool d parallel-b) >/dev/null 2>&1

# Collision refusal: an ad-hoc checkout matching <pool>-<n> blocks creation.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c victim-3) >/dev/null
assert_fails_in "pool create refuses colliding ad-hoc checkout" "$primary" env PRO_ROOT="$tmp_root" "$pro_bin" pool c victim
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co d victim-3) >/dev/null

# A checkout named <pool>-<not-a-number> is not a member and does not collide.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c core-adhoc) >/dev/null

# pro fix preserves pool config without rebuilding a stored repo inventory.
PRO_ROOT="$tmp_root" "$pro_bin" fix "$proj" >/dev/null
assert_eq "core" "$(jq -r '.repo_config.main.pools[0].name' "$proj/project.json")" "pro fix preserves pool config"
assert_eq "false" "$(jq 'has("repos")' "$proj/project.json")" "project metadata has no derived repo inventory"

t_group "extend and numbering"

ext=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool e core 2>/dev/null)
assert_eq "$proj/checkouts/main/core-3" "$ext" "extend appends next member"

# Gaps are never reused: trash core-1, next member is still max+1.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co d core-1) >/dev/null
ext=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool e core 2>/dev/null)
assert_eq "$proj/checkouts/main/core-4" "$ext" "gap left by deleted member is not reused"

t_group "max-size soft limit"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c tiny --max-size 2 --size 2) >/dev/null 2>&1
warn_log="$tmp_root/warn.log"
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool e tiny) >/dev/null 2>"$warn_log"
assert_grep "exceeds maxSize: 3/2" "$warn_log" "extension past maxSize warns loudly"
test -d "$proj/checkouts/main/tiny-3"

t_group "porcelain"

porc=$(cd "$proj" && PRO_ROOT="$tmp_root" "$pro_bin" pool ls --porcelain)
porc_expected="pool	main	core	main	1	32	-
member	main	core	2	$proj/checkouts/main/core-2	main	0	0	0
member	main	core	3	$proj/checkouts/main/core-3	main	0	0	0
member	main	core	4	$proj/checkouts/main/core-4	main	0	0	0
pool	main	tiny	main	1	2	-
member	main	tiny	1	$proj/checkouts/main/tiny-1	main	0	0	0
member	main	tiny	2	$proj/checkouts/main/tiny-2	main	0	0	0
member	main	tiny	3	$proj/checkouts/main/tiny-3	main	0	0	0"
assert_eq "$porc_expected" "$porc" "porcelain format is stable"

t_group "min-free (advisory)"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c warm --min-free 2) >/dev/null 2>&1
assert_eq "2" "$(jq -r '.repo_config.main.pools[] | select(.name == "warm") | .minFree' "$proj/project.json")" \
  "min-free persisted in project.json"
porc=$(cd "$proj" && PRO_ROOT="$tmp_root" "$pro_bin" pool ls --porcelain)
T_ASSERTIONS=$((T_ASSERTIONS + 1))
grep -q $'pool\tmain\twarm\tmain\t1\t32\t2' <<<"$porc" \
  || _t_fail "porcelain carries minFree column"

# --min-free 0 means unset: key omitted, porcelain prints '-'.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c cold --min-free 0) >/dev/null 2>&1
assert_eq "null" "$(jq -r '.repo_config.main.pools[] | select(.name == "cold") | .minFree' "$proj/project.json")" \
  "min-free 0 is not stored"
porc=$(cd "$proj" && PRO_ROOT="$tmp_root" "$pro_bin" pool ls --porcelain)
T_ASSERTIONS=$((T_ASSERTIONS + 1))
grep -q $'pool\tmain\tcold\tmain\t1\t32\t-' <<<"$porc" \
  || _t_fail "unset minFree prints '-'"

assert_fails_in "min-free rejects non-integers" "$primary" env PRO_ROOT="$tmp_root" "$pro_bin" pool c badminfree --min-free x
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d warm) >/dev/null 2>&1
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d cold) >/dev/null 2>&1

# Dirty flag flips to 1.
printf 'dirt\n' >"$proj/checkouts/main/core-2/untracked.txt"
porc=$(cd "$proj" && PRO_ROOT="$tmp_root" "$pro_bin" pool ls --porcelain)
grep -q $'member\tmain\tcore\t2\t'"$proj/checkouts/main/core-2"$'\tmain\t1\t0\t0' <<<"$porc"
rm "$proj/checkouts/main/core-2/untracked.txt"

t_group "pool sync skips and ff"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c sp --size 3) >/dev/null 2>&1
sp1="$proj/checkouts/main/sp-1"
sp2="$proj/checkouts/main/sp-2"
sp3="$proj/checkouts/main/sp-3"

# Advance the primary so members are behind.
printf 'v2\n' >"$primary/file.txt"
git -C "$primary" add file.txt
git -C "$primary" commit -q -m v2
main_v2=$(git -C "$primary" rev-parse main)

printf 'dirt\n' >"$sp1/untracked.txt"          # dirty -> skipped-dirty
git -C "$sp2" checkout -q -b feat              # parked -> skipped-parked
sp1_before=$(git -C "$sp1" rev-parse HEAD)
sp2_before=$(git -C "$sp2" rev-parse HEAD)

sync_out=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y sp)
printf '%s\n' "$sync_out" | grep -q $'skipped-dirty\t'"$sp1"
printf '%s\n' "$sync_out" | grep -q $'skipped-parked\t'"$sp2"$'\tfeat'
printf '%s\n' "$sync_out" | grep -q $'synced-ff\t'"$sp3"$'\tmain'
assert_eq "$main_v2" "$(git -C "$sp3" rev-parse HEAD)" "clean member fast-forwarded"
assert_eq "$sp1_before" "$(git -C "$sp1" rev-parse HEAD)" "dirty member untouched"
test -f "$sp1/untracked.txt"
assert_eq "$sp2_before" "$(git -C "$sp2" rev-parse HEAD)" "parked member untouched"
assert_eq "feat" "$(git -C "$sp2" symbolic-ref --short HEAD)" "parked member stays on its branch"

# Second run reports unchanged for the synced member.
sync_out=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y sp)
printf '%s\n' "$sync_out" | grep -q $'unchanged\t'"$sp3"$'\tmain'

t_group "pool sync rebase"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c rp --size 2) >/dev/null 2>&1
rp1="$proj/checkouts/main/rp-1"
rp2="$proj/checkouts/main/rp-2"
git_id "$rp1"

# Non-conflicting local commit on the base branch in rp-1.
printf 'local\n' >"$rp1/local.txt"
git -C "$rp1" add local.txt
git -C "$rp1" commit -q -m "local work"
# Advance the primary with a non-conflicting change.
printf 'adv\n' >"$primary/other.txt"
git -C "$primary" add other.txt
git -C "$primary" commit -q -m advance
main_v3=$(git -C "$primary" rev-parse main)

sync_out=$(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y rp)
printf '%s\n' "$sync_out" | grep -q $'synced-rebase\t'"$rp1"$'\tmain'
printf '%s\n' "$sync_out" | grep -q "1 replayed"
printf '%s\n' "$sync_out" | grep -q $'synced-ff\t'"$rp2"$'\tmain'
test -f "$rp1/local.txt"
test -f "$rp1/other.txt"
git -C "$rp1" merge-base --is-ancestor "$main_v3" HEAD
assert_eq "1" "$(git -C "$rp1" rev-list --count "$main_v3..HEAD")" "exactly one commit replayed"

t_group "rebase conflict clean revert"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c cf --size 1) >/dev/null 2>&1
cf1="$proj/checkouts/main/cf-1"
git_id "$cf1"

printf 'local-edit\n' >"$cf1/file.txt"
git -C "$cf1" add file.txt
git -C "$cf1" commit -q -m "conflicting local edit"
printf 'remote-edit\n' >"$primary/file.txt"
git -C "$primary" add file.txt
git -C "$primary" commit -q -m "conflicting remote edit"

cf1_sha=$(git -C "$cf1" rev-parse HEAD)
assert_empty "$(git -C "$cf1" status --porcelain)" "member clean before conflict sync"
conflict_log="$tmp_root/conflict.log"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if (cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y cf >"$conflict_log" 2>/dev/null); then
  _t_fail "conflicted pool sync exits nonzero"
fi
assert_grep $'failed-rebase-reverted\t'"$cf1" "$conflict_log" "conflict reported as failed-rebase-reverted"
assert_eq "$cf1_sha" "$(git -C "$cf1" rev-parse HEAD)" "member HEAD identical to pre-sync"
assert_empty "$(git -C "$cf1" status --porcelain)" "member worktree clean after revert"
assert_empty "$(git -C "$cf1" diff "$cf1_sha")" "member tree byte-identical to pre-sync commit"
assert_eq "local-edit" "$(cat "$cf1/file.txt")" "conflicted file content reverted"
test ! -d "$cf1/.git/rebase-merge"
test ! -d "$cf1/.git/rebase-apply"

t_group "pool sync strict"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c st --size 2) >/dev/null 2>&1
st1="$proj/checkouts/main/st-1"
st2="$proj/checkouts/main/st-2"
git_id "$st2"

# Preflight: a dirty on-base member refuses the whole batch; nothing moves.
printf 'adv2\n' >"$primary/other.txt"
git -C "$primary" add other.txt
git -C "$primary" commit -q -m advance2
printf 'dirt\n' >"$st1/untracked.txt"
st2_before=$(git -C "$st2" rev-parse HEAD)
assert_fails_in "strict preflight rejects dirty member" "$primary" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y st --strict
assert_eq "$st2_before" "$(git -C "$st2" rev-parse HEAD)" "strict preflight leaves clean member untouched"
rm "$st1/untracked.txt"

# Clean batch syncs everything.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y st --strict) >/dev/null
main_now=$(git -C "$primary" rev-parse main)
assert_eq "$main_now" "$(git -C "$st1" rev-parse HEAD)" "strict sync ffs member 1"
assert_eq "$main_now" "$(git -C "$st2" rev-parse HEAD)" "strict sync ffs member 2"

# Rollback: st-1 ffs first, st-2 conflicts; st-1 must be rolled back.
printf 'st2-local\n' >"$st2/file.txt"
git -C "$st2" add file.txt
git -C "$st2" commit -q -m "st2 local conflicting edit"
printf 'st-remote\n' >"$primary/file.txt"
git -C "$primary" add file.txt
git -C "$primary" commit -q -m "conflicting advance"
st1_before=$(git -C "$st1" rev-parse HEAD)
st2_diverged=$(git -C "$st2" rev-parse HEAD)
assert_fails_in "strict sync fails on conflict" "$primary" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool y st --strict
assert_eq "$st1_before" "$(git -C "$st1" rev-parse HEAD)" "strict rollback resets earlier member"
assert_eq "$st2_diverged" "$(git -C "$st2" rev-parse HEAD)" "conflicted member reverted to its pre-sync SHA"
assert_empty "$(git -C "$st2" status --porcelain)" "conflicted member clean after strict revert"

t_group "co sync selectors"

# Separate project so earlier pool fixtures don't leak into --all.
coproj="$tmp_root/lab/codemo"
coprimary="$coproj/repos/main"
mkdir -p "$coprimary"
git -C "$coprimary" init -q -b main
git_id "$coprimary"
printf 'base\n' >"$coprimary/file.txt"
git -C "$coprimary" add file.txt
git -C "$coprimary" commit -q -m init
PRO_ROOT="$tmp_root" "$pro_bin" init "$coproj" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix "$coproj" >/dev/null

ca=$(cd "$coprimary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c a)
cb=$(cd "$coprimary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c b)
cd_dir=$(cd "$coprimary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c d)
git_id "$cd_dir"

git -C "$coprimary" commit -q --allow-empty -m advance
co_main=$(git -C "$coprimary" rev-parse main)

# Multiple selectors sync each named checkout with status reporting.
multi_out=$(cd "$coprimary" && PRO_ROOT="$tmp_root" "$pro_bin" co y a b)
printf '%s\n' "$multi_out" | grep -q $'synced-ff\t'"$ca"
printf '%s\n' "$multi_out" | grep -q $'synced-ff\t'"$cb"
assert_eq "$co_main" "$(git -C "$ca" rev-parse HEAD)" "multi-selector synced a"
assert_eq "$co_main" "$(git -C "$cb" rev-parse HEAD)" "multi-selector synced b"

# Diverge d: single-name sync without --rebase keeps the old die behavior.
git -C "$cd_dir" commit -q --allow-empty -m "local fork"
git -C "$coprimary" commit -q --allow-empty -m "advance fork"
cd_diverged=$(git -C "$cd_dir" rev-parse HEAD)
assert_fails_in "single co sync still refuses divergence without --rebase" "$coprimary" env PRO_ROOT="$tmp_root" "$pro_bin" co y d
assert_eq "$cd_diverged" "$(git -C "$cd_dir" rev-parse HEAD)" "failed single sync leaves checkout untouched"

# Multi-selector without --rebase: divergent member fails, others still sync.
multi_log="$tmp_root/multi.log"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if (cd "$coprimary" && PRO_ROOT="$tmp_root" "$pro_bin" co y a d >"$multi_log" 2>/dev/null); then
  _t_fail "multi-selector sync exits nonzero when one checkout fails"
fi
assert_grep $'synced-ff\t'"$ca" "$multi_log" "healthy checkout synced despite failure"
assert_grep $'failed-ff\t'"$cd_dir" "$multi_log" "divergent checkout reported failed-ff"
assert_eq "$cd_diverged" "$(git -C "$cd_dir" rev-parse HEAD)" "failed checkout untouched in batch"

# --rebase resolves the divergence.
rebase_out=$(cd "$coprimary" && PRO_ROOT="$tmp_root" "$pro_bin" co y a d --rebase)
printf '%s\n' "$rebase_out" | grep -q $'synced-rebase\t'"$cd_dir"
git -C "$cd_dir" merge-base --is-ancestor "$(git -C "$coprimary" rev-parse main)" HEAD

# Single-name --rebase uses the strict path but rebases.
git -C "$cd_dir" commit -q --allow-empty -m "local fork 2"
git -C "$coprimary" commit -q --allow-empty -m "advance fork 2"
single_rebase=$(cd "$coprimary" && PRO_ROOT="$tmp_root" "$pro_bin" co y d --rebase)
printf '%s\n' "$single_rebase" | grep -q "synced-rebase $cd_dir"

# --all sweeps every checkout in the project; dirty ones are skipped.
git -C "$coprimary" commit -q --allow-empty -m "advance all"
printf 'dirt\n' >"$cb/untracked.txt"
all_out=$(cd "$coproj" && PRO_ROOT="$tmp_root" "$pro_bin" co y --all --rebase)
printf '%s\n' "$all_out" | grep -q $'synced-ff\t'"$ca"
printf '%s\n' "$all_out" | grep -q $'skipped-dirty\t'"$cb"
printf '%s\n' "$all_out" | grep -q $'synced-rebase\t'"$cd_dir"
rm "$cb/untracked.txt"

# Backward compat: single dirty checkout still dies.
printf 'dirt\n' >"$ca/untracked.txt"
assert_fails_in "single co sync refuses dirty checkout" "$coprimary" env PRO_ROOT="$tmp_root" "$pro_bin" co y a
rm "$ca/untracked.txt"

t_group "pool delete"

(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c dl --size 2) >/dev/null 2>&1

# Bare delete refuses while members exist.
assert_fails_in "pool delete refuses with members and no flag" "$primary" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d dl

# --keep-members drops config, keeps directories as ad-hoc checkouts.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d dl --keep-members) >/dev/null 2>&1
assert_empty "$(jq -r '.repo_config.main.pools[]? | select(.name == "dl") | .name' "$proj/project.json")" "pool config removed"
test -d "$proj/checkouts/main/dl-1"
test -d "$proj/checkouts/main/dl-2"

# Re-creating the pool now collides with the kept ad-hoc checkouts.
assert_fails_in "recreate refused over kept members" "$primary" env PRO_ROOT="$tmp_root" "$pro_bin" pool c dl

# --members: dirty member blocks without --force, then --force trashes all.
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool c dm --size 2) >/dev/null 2>&1
printf 'dirt\n' >"$proj/checkouts/main/dm-1/untracked.txt"
assert_fails_in "pool delete --members respects co d safety rails" "$primary" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d dm --members
test -d "$proj/checkouts/main/dm-2"
assert_eq "dm" "$(jq -r '.repo_config.main.pools[]? | select(.name == "dm") | .name' "$proj/project.json")" "config intact after blocked delete"
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d dm --members --force) >/dev/null 2>&1
test ! -d "$proj/checkouts/main/dm-1"
test ! -d "$proj/checkouts/main/dm-2"
assert_glob_exists "$trash/co-pooldemo-main-dm-1-*" "deleted members go to trash"
assert_empty "$(jq -r '.repo_config.main.pools[]? | select(.name == "dm") | .name' "$proj/project.json")" "pool config removed with members"

t_group "doctor"

# Empty pools are valid and keep healthy doctor output silent.
(cd "$primary" && PRO_ROOT="$tmp_root" "$pro_bin" pool c dr) >/dev/null 2>&1
doctor_log="$tmp_root/doctor.log"
PRO_ROOT="$tmp_root" "$pro_bin" doctor "$proj" >"$doctor_log"
assert_empty "$(cat "$doctor_log")" "doctor is silent for an empty pool"

# Non-git member dir is an error.
mkdir -p "$proj/checkouts/main/dr-1"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$tmp_root" "$pro_bin" doctor "$proj" >"$doctor_log"; then
  _t_fail "doctor rejects non-git pool member"
fi
assert_grep $'pool member not a git repo\t'"$proj/checkouts/main/dr-1" "$doctor_log" "doctor reports non-git member"
rm -rf "$proj/checkouts/main/dr-1"

# Duplicate pool entries are an error.
jq '.repo_config.main.pools += [{name: "dr", branch: "main", maxOccupancy: 1, maxSize: 32}]' \
  "$proj/project.json" >"$proj/project.tmp"
mv "$proj/project.tmp" "$proj/project.json"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$tmp_root" "$pro_bin" doctor "$proj" >"$doctor_log"; then
  _t_fail "doctor rejects duplicate pool"
fi
assert_grep "duplicate pool" "$doctor_log" "doctor reports duplicate pool"
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d dr) >/dev/null 2>&1

# Hand-edited zero/garbage minFree is flagged ('-'/absent and positives are fine).
jq '.repo_config.main.pools += [{name: "mf", branch: "main", maxOccupancy: 1, maxSize: 32, minFree: 0}]' \
  "$proj/project.json" >"$proj/project.tmp"
mv "$proj/project.tmp" "$proj/project.json"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$tmp_root" "$pro_bin" doctor "$proj" >"$doctor_log"; then
  _t_fail "doctor rejects invalid minFree"
fi
assert_grep "invalid pool minFree" "$doctor_log" "doctor reports invalid minFree"
(cd "$primary" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" pool d mf) >/dev/null 2>&1
PRO_ROOT="$tmp_root" "$pro_bin" doctor "$proj" >"$doctor_log"

t_done
printf 'ok\n'
