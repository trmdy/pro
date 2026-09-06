#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)
pro_bin="$repo_root/bin/pro"
# shellcheck source=tests/harness.sh
. "$repo_root/tests/harness.sh"
trap 't_abort "$LINENO" "$BASH_COMMAND"' ERR

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/pro-index.XXXXXX")
tmp_root=$(cd "$tmp_root" && pwd -P)
trap 'rm -rf "$tmp_root"' EXIT
export PRO_ROOT="$tmp_root/work space"
export PRO_TEST_JQ_LOG="$tmp_root/jq.log"
export PRO_TEST_JQ_BIN
PRO_TEST_JQ_BIN=$(command -v jq)
mkdir -p "$tmp_root/bin" "$PRO_ROOT/lab"
cat >"$tmp_root/bin/jq" <<'SH'
#!/usr/bin/env bash
printf 'jq\n' >>"$PRO_TEST_JQ_LOG"
exec "$PRO_TEST_JQ_BIN" "$@"
SH
chmod +x "$tmp_root/bin/jq"
export PATH="$tmp_root/bin:$PATH"

t_group "index lookup process budget"
printf '{"id":"lab","default_tags":["area-tag"]}\n' >"$PRO_ROOT/lab/area.json"
for n in {1..20}; do
  mkdir -p "$PRO_ROOT/lab/p$n/repos/main$n" "$PRO_ROOT/lab/p$n/repos/extra$n"
  printf '{"id":"lab/p%s","aliases":["alias%s"],"tags":["project-tag"],"repo_config":{"main%s":{"note":"kept"}}}\n' "$n" "$n" "$n" >"$PRO_ROOT/lab/p$n/project.json"
done
: >"$PRO_TEST_JQ_LOG"
assert_eq "$PRO_ROOT/lab/p1/repos/main1" "$("$pro_bin" cd r:main1)" "cold lookup resolves repo"
calls=$(wc -l <"$PRO_TEST_JQ_LOG")
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if [ "$calls" -gt 8 ]; then
  _t_fail "cold lookup launches $calls JSON processes for 20 projects; budget is 8"
fi
index="$PRO_ROOT/_system/index.jsonl"
assert_eq "kept" "$(jq -r 'select(.id == "lab/p1") | .repos[] | select(.name == "main1") | .note' "$index")" "batch preserves repo config"
assert_eq 'area-tag,project-tag' "$(jq -r 'select(.id == "lab/p1") | .tags | join(",")' "$index")" "batch preserves inherited tags"
assert_eq "$PRO_ROOT/lab/p1" "$("$pro_bin" cd p:alias1)" "batch preserves aliases"

t_group "listing process budgets"
for n in {1..10}; do
  mkdir -p "$PRO_ROOT/area$n"
  printf '{"id":"area%s","name":"Area %s"}\n' "$n" "$n" >"$PRO_ROOT/area$n/area.json"
done
: >"$PRO_TEST_JQ_LOG"
"$pro_bin" ls areas >"$tmp_root/areas.tsv"
calls=$(wc -l <"$PRO_TEST_JQ_LOG")
T_ASSERTIONS=$((T_ASSERTIONS + 1))
[ "$calls" -le 2 ] || _t_fail "area listing launches $calls JSON processes; budget is 2"
assert_eq "11" "$(wc -l <"$tmp_root/areas.tsv" | tr -d ' ')" "area listing includes areas without projects"
assert_eq $'area1\tArea 1\tactive' "$(head -1 "$tmp_root/areas.tsv")" "area rows preserve fields and path order"
assert_empty "$(PRO_ROOT="$tmp_root/no-areas" "$pro_bin" ls areas </dev/null)" "empty area listing does not read stdin"

if command -v zsh >/dev/null 2>&1; then
  t_group "completion process budget"
  export PRO_BIN="$pro_bin"
  # Existing scoped helpers provide the compatibility reference.
  # shellcheck disable=SC2016
  zsh -f -c 'source "$1"; _pro_areas; _pro_projects; _pro_repos' sh "$repo_root/shell/pro.zsh" | awk 'NF && !seen[$0]++' >"$tmp_root/completion-before"
  : >"$PRO_TEST_JQ_LOG"
  # shellcheck disable=SC2016
  zsh -f -c '
    source "$1"
    checks_file="$2"
    functions[_pro_original_index]=$functions[_pro_completion_index]
    _pro_completion_index() {
      printf "check\n" >>"$checks_file"
      _pro_original_index
    }
    _pro_completion_queries
  ' sh "$repo_root/shell/pro.zsh" "$tmp_root/checks" >"$tmp_root/completion-after"
  cmp "$tmp_root/completion-before" "$tmp_root/completion-after"
  assert_eq "1" "$(wc -l <"$tmp_root/checks" | tr -d ' ')" "completion checks cache once"
  calls=$(wc -l <"$PRO_TEST_JQ_LOG")
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  [ "$calls" -le 1 ] || _t_fail "completion launches $calls JSON processes; budget is 1"
fi

t_group "pool listing process budget"
jq '.repo_config.main1.pools = [range(1; 13) | {name: ("pool" + tostring), branch: "main", maxOccupancy: 1, maxSize: 32}]' \
  "$PRO_ROOT/lab/p1/project.json" >"$tmp_root/pools.json"
mv "$tmp_root/pools.json" "$PRO_ROOT/lab/p1/project.json"
: >"$PRO_TEST_JQ_LOG"
(cd "$PRO_ROOT/lab/p1/repos/main1" && "$pro_bin" pool ls --porcelain) >"$tmp_root/pools.tsv"
calls=$(wc -l <"$PRO_TEST_JQ_LOG")
T_ASSERTIONS=$((T_ASSERTIONS + 1))
[ "$calls" -le 2 ] || _t_fail "pool listing launches $calls JSON processes; budget is 2"
for n in {1..12}; do
  printf 'pool\tmain1\tpool%s\tmain\t1\t32\t-\n' "$n"
done >"$tmp_root/pools-expected.tsv"
cmp "$tmp_root/pools-expected.tsv" "$tmp_root/pools.tsv"

t_group "pool divergence counts"
primary="$PRO_ROOT/lab/p1/repos/main1"
member="$PRO_ROOT/lab/p1/checkouts/main1/pool1-1"
git -C "$primary" init -q -b main
git -C "$primary" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m base
git clone -q "$primary" "$member"
git -C "$member" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m ahead
git -C "$primary" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m behind-one
git -C "$primary" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m behind-two
git -C "$member" fetch -q origin
(cd "$primary" && "$pro_bin" pool ls --porcelain) >"$tmp_root/diverged.tsv"
assert_grep $'member\tmain1\tpool1\t1\t'"$member"$'\tmain\t0\t1\t2' "$tmp_root/diverged.tsv" "divergence counts distinguish ahead from behind"
git -C "$member" update-ref -d refs/remotes/origin/main
(cd "$primary" && "$pro_bin" pool ls --porcelain) >"$tmp_root/no-remote.tsv"
assert_grep $'member\tmain1\tpool1\t1\t'"$member"$'\tmain\t0\t-\t-' "$tmp_root/no-remote.tsv" "missing remote preserves unknown counts"

t_group "index freshness"
"$pro_bin" index >/dev/null
cp "$index" "$tmp_root/before.jsonl"
"$pro_bin" cd r:main1 >/dev/null
cmp "$index" "$tmp_root/before.jsonl"
sleep 1
mkdir -p "$PRO_ROOT/lab/p1/repos/new"
assert_eq "$PRO_ROOT/lab/p1/repos/new" "$("$pro_bin" cd r:new)" "repo creation invalidates cache"
sleep 1
mv "$PRO_ROOT/lab/p1/repos/new" "$PRO_ROOT/lab/p1/repos/renamed"
assert_eq "$PRO_ROOT/lab/p1/repos/renamed" "$("$pro_bin" cd r:renamed)" "repo rename invalidates cache"
assert_fails "old repo name disappears" "$pro_bin" cd r:new

sleep 1
mv "$PRO_ROOT/lab/p1/repos" "$tmp_root/removed-repos"
assert_fails "removing repos directory invalidates cache" "$pro_bin" cd r:main1
sleep 1
mv "$PRO_ROOT/lab/p2" "$tmp_root/removed-project"
assert_fails "removing project invalidates cache" "$pro_bin" cd r:main2

t_group "failed rebuild preserves cache"
cp "$index" "$tmp_root/before.jsonl"
printf '{broken\n' >"$PRO_ROOT/lab/p3/project.json"
assert_fails "malformed metadata fails rebuild" "$pro_bin" cache rebuild
cmp "$index" "$tmp_root/before.jsonl"

if command -v python3 >/dev/null 2>&1; then
  t_group "subsecond freshness"
  # Pin nanoseconds within one second so this is independent of machine speed.
  python3 - "$tmp_root/subsecond" <<'PY'
import os
import sys
from pathlib import Path
root = Path(sys.argv[1])
project = root / 'lab/demo'
repos = project / 'repos'
repos.mkdir(parents=True)
metadata = project / 'project.json'
metadata.write_text('{}')
index = root / 'index'
index.write_text('{}\n')
for path in [root / 'lab', project, repos, metadata]:
    os.utime(path, ns=(1000000000100000000, 1000000000100000000))
os.utime(index, ns=(1000000000200000000, 1000000000200000000))
os.utime(repos, ns=(1000000000300000000, 1000000000300000000))
PY
  # shellcheck disable=SC2016
  assert_fails "subsecond repo mutation invalidates cache" bash -c 'source "$1"; _index_fresh "$2" "$3"' sh "$repo_root/lib/index.sh" "$tmp_root/subsecond" "$tmp_root/subsecond/index"
fi

t_group "empty workspace"
assert_fails "empty workspace has no repo" env PRO_ROOT="$tmp_root/empty" "$pro_bin" cd r:main1
test -f "$tmp_root/empty/_system/index.jsonl"
assert_empty "$(cat "$tmp_root/empty/_system/index.jsonl")" "empty workspace publishes empty index"

t_done
