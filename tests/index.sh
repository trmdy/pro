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

t_group "index freshness"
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

t_group "empty workspace"
assert_fails "empty workspace has no repo" env PRO_ROOT="$tmp_root/empty" "$pro_bin" cd r:main1
test -f "$tmp_root/empty/_system/index.jsonl"
assert_empty "$(cat "$tmp_root/empty/_system/index.jsonl")" "empty workspace publishes empty index"

t_done
