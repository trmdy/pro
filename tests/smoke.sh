#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)
pro_bin="$repo_root/bin/pro"
# shellcheck source=tests/harness.sh
. "$repo_root/tests/harness.sh"
trap 't_abort "$LINENO" "$BASH_COMMAND"' ERR

mtime_of() {
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1"
}

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/pro-smoke.XXXXXX")
tmp_root=$(cd "$tmp_root" && pwd -P)
trap 'rm -rf "$tmp_root"' EXIT

t_group "setup"
mkdir -p "$tmp_root/oss/pro/repos/pro"
git -C "$tmp_root/oss/pro/repos/pro" init -q

PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/oss" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/oss/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix "$tmp_root/oss/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null
index_file="$tmp_root/_system/index.jsonl"
assert_eq "2" "$(jq -r '.schema' "$tmp_root/oss/pro/project.json")" "new project metadata uses schema 2"
assert_eq "false" "$(jq 'has("repos")' "$tmp_root/oss/pro/project.json")" "project metadata omits derived repo inventory"
assert_eq "$index_file" "$(PRO_ROOT="$tmp_root" "$pro_bin" cache path)" "cache path is discoverable"
index_mtime_before=$(mtime_of "$index_file")
sleep 1
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null
index_mtime_after=$(mtime_of "$index_file")
assert_eq "$index_mtime_before" "$index_mtime_after" "fresh index is not rewritten"

t_group "install"
install_prefix="$tmp_root/install-prefix"
install_version=$(sed -n 's/^PRO_VERSION="\([^"]*\)".*/\1/p' "$repo_root/bin/pro" | sed -n '1p')
"$repo_root/install.sh" --help | grep -q "pro $install_version"
"$repo_root/install.sh" --prefix "$install_prefix" >/dev/null
assert_eq "$install_version" "$("$install_prefix/bin/pro" --version)" "installed pro reports version"
assert_eq "$tmp_root" "$(PRO_ROOT="$tmp_root" "$install_prefix/bin/pro" root)" "installed pro resolves root"
"$repo_root/install.sh" --prefix "$install_prefix" --uninstall >/dev/null
test ! -e "$install_prefix/bin/pro"
test ! -L "$install_prefix/bin/pro"
test ! -e "$install_prefix/lib/pro"
test ! -L "$install_prefix/lib/pro"

t_group "listing"
ls_areas=$(PRO_ROOT="$tmp_root" "$pro_bin" ls areas)
ls_projects=$(PRO_ROOT="$tmp_root" "$pro_bin" ls projects)
ls_repos=$(PRO_ROOT="$tmp_root" "$pro_bin" ls repos)
assert_eq $'oss\tOss\tactive' "$ls_areas" "ls areas plain TSV"
assert_eq $'oss/pro\tPro\tactive\t1' "$ls_projects" "ls projects plain TSV"
assert_eq $'oss/pro\tpro\t'"$tmp_root/oss/pro/repos/pro" "$ls_repos" "ls repos plain TSV"

t_group "path resolution"
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss/pro)" "path area/project"
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro)" "bare path prefers project"

# Disambiguation: project and repo share the name "pro".
# Bare lookup prefers the project (existing behavior).
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro)" "bare project/repo collision prefers project"
# Prefix selects scope.
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path p:pro)" "p: prefix selects project"
assert_eq "$tmp_root/oss/pro/repos/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:pro)" "r: prefix selects repo"
assert_eq "$tmp_root/oss" "$(PRO_ROOT="$tmp_root" "$pro_bin" path a:oss)" "a: prefix selects area"
# Flags mirror prefixes.
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path -p pro)" "-p selects project"
assert_eq "$tmp_root/oss/pro/repos/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path -r pro)" "-r selects repo"
assert_eq "$tmp_root/oss" "$(PRO_ROOT="$tmp_root" "$pro_bin" path -a oss)" "-a selects area"
# Colon-qualified forms.
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro)" "area:project resolves project"
assert_eq "$tmp_root/oss/pro/repos/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path pro:pro)" "project:repo resolves repo"
assert_eq "$tmp_root/oss/pro/repos/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro:pro)" "area:project:repo resolves repo"
# Missing repo / wrong scope errors instead of silently falling through.
assert_fails "r:oss does not fall through" env PRO_ROOT="$tmp_root" "$pro_bin" path r:oss
assert_fails "missing project fails" env PRO_ROOT="$tmp_root" "$pro_bin" path p:nonexistent
assert_fails "missing area fails" env PRO_ROOT="$tmp_root" "$pro_bin" path a:nonexistent

# Bare resolve_any falls back to repo names when no project/area matches.
index_mtime_before=$(mtime_of "$index_file")
sleep 1
mkdir -p "$tmp_root/oss/pro/repos/solo"
git -C "$tmp_root/oss/pro/repos/solo" init -q
assert_eq "$tmp_root/oss/pro/repos/solo" "$(PRO_ROOT="$tmp_root" "$pro_bin" path solo)" "out-of-band repo is found without fix/index"
index_mtime_after=$(mtime_of "$index_file")
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if [ "$index_mtime_after" -le "$index_mtime_before" ]; then
  _t_fail "repo directory change refreshes index lazily"
fi

# Project name collision across areas exercises area:project disambiguation.
mkdir -p "$tmp_root/lab/pro/repos/solo"
git -C "$tmp_root/lab/pro/repos/solo" init -q
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab"     >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix  "$tmp_root/lab/pro" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" index >/dev/null

assert_fails "ambiguous project name fails" env PRO_ROOT="$tmp_root" "$pro_bin" path p:pro
assert_fails "ambiguous repo fallback fails" env PRO_ROOT="$tmp_root" "$pro_bin" path solo
assert_eq "$tmp_root/oss/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro)" "qualified oss project"
assert_eq "$tmp_root/lab/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path lab:pro)" "qualified lab project"
assert_eq "$tmp_root/oss/pro/repos/pro" "$(PRO_ROOT="$tmp_root" "$pro_bin" path oss:pro:pro)" "qualified repo after ambiguity"

t_group "migration and moves"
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

# Durable repo config follows a Pro-managed cross-project rename.
jq '.repo_config.demo = {note: "preserve-me"}' "$tmp_root/lab/demo2/project.json" >"$tmp_root/lab/demo2/project.tmp"
mv "$tmp_root/lab/demo2/project.tmp" "$tmp_root/lab/demo2/project.json"

PRO_ROOT="$tmp_root" "$pro_bin" mk area tools >/dev/null
(cd "$tmp_root/tools" && PRO_ROOT="$tmp_root" "$pro_bin" mk project box >/dev/null)
PRO_ROOT="$tmp_root" "$pro_bin" move repo lab/demo2/demo tools/box:demo-renamed >/dev/null
test -d "$tmp_root/tools/box/repos/demo-renamed/.git"
assert_eq "preserve-me" "$(jq -r '.repo_config["demo-renamed"].note' "$tmp_root/tools/box/project.json")" "repo config follows managed rename"
assert_eq "null" "$(jq -r '.repo_config.demo // null' "$tmp_root/lab/demo2/project.json")" "repo config leaves source project"
assert_eq "$tmp_root/tools/box/repos/demo-renamed" "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:demo-renamed)" "moved repo is indexed from disk"

# pro mk repo: create a repo in a known project via PROJECT:NAME.
PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:fresh" >/dev/null
test -d "$tmp_root/tools/box/repos/fresh/.git"
test "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:fresh)" = "$tmp_root/tools/box/repos/fresh"

jq '.repo_config.fresh = {note: "same-project"}' "$tmp_root/tools/box/project.json" >"$tmp_root/tools/box/project.tmp"
mv "$tmp_root/tools/box/project.tmp" "$tmp_root/tools/box/project.json"
PRO_ROOT="$tmp_root" "$pro_bin" move repo tools/box:fresh tools/box:fresh-renamed >/dev/null
assert_eq "same-project" "$(jq -r '.repo_config["fresh-renamed"].note' "$tmp_root/tools/box/project.json")" "repo config follows same-project rename"
assert_eq "$tmp_root/tools/box/repos/fresh-renamed" "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:fresh-renamed)" "same-project rename refreshes lookup"

PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:collision-source" >/dev/null
jq '.repo_config["collision-source"] = {note: "source"}
  | .repo_config.reserved = {note: "orphan"}' "$tmp_root/tools/box/project.json" >"$tmp_root/tools/box/project.tmp"
mv "$tmp_root/tools/box/project.tmp" "$tmp_root/tools/box/project.json"
assert_fails "repo move refuses config collision before moving files" env PRO_ROOT="$tmp_root" "$pro_bin" move repo tools/box:collision-source tools/box:reserved
test -d "$tmp_root/tools/box/repos/collision-source"
test ! -e "$tmp_root/tools/box/repos/reserved"
jq 'del(.repo_config.reserved)' "$tmp_root/tools/box/project.json" >"$tmp_root/tools/box/project.tmp"
mv "$tmp_root/tools/box/project.tmp" "$tmp_root/tools/box/project.json"

# pro mk repo without --no-git skips git-init.
PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:bare" --no-git >/dev/null
test -d "$tmp_root/tools/box/repos/bare"
test ! -d "$tmp_root/tools/box/repos/bare/.git"
assert_eq "$tmp_root/tools/box/repos/bare" "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:bare)" "filesystem inventory includes --no-git repo"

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

# pro cd with no arguments resolves to $PRO_ROOT, even from outside it.
test "$(PRO_ROOT="$tmp_root" "$pro_bin" cd)" = "$tmp_root"
test "$(cd / && PRO_ROOT="$tmp_root" "$pro_bin" cd)" = "$tmp_root"
# pro cd with a query still resolves through the index.
test "$(PRO_ROOT="$tmp_root" "$pro_bin" cd oss/pro)" = "$tmp_root/oss/pro"

if command -v zsh >/dev/null 2>&1; then
  PRO_ROOT="$tmp_root" PRO_BIN="$pro_bin" PRO_SHELL="$repo_root/shell/pro.zsh" zsh -fc '
    set -e
    source "$PRO_SHELL"

    _describe() { return 0 }
    _values() { shift; added+=("$@") }
    _files() { return 0 }

    _wanted() {
      local tag="$1" explvar="$2" label="$3" cmd="$4"
      shift 4
      set -A "$explvar" -J "$tag"
      "$cmd" "${(@P)explvar}" "$@"
    }

    compadd() {
      local arr
      while (( $# )); do
        case "$1" in
          -a)
            shift
            arr="$1"
            added+=("${(@P)arr}")
            ;;
          -J|-V|-X|-d|-o)
            shift
            ;;
          "")
            print -u2 "empty compadd argument before candidates"
            return 42
            ;;
          --|-*)
            ;;
          *)
            added+=("$1")
            ;;
        esac
        shift
      done
    }

    _assert_added() {
      local value="$1" item
      for item in "${added[@]}"; do
        [[ "$item" == "$value" ]] && return 0
      done
      print -u2 "missing completion: $value"
      print -u2 "got: ${(@j: :)added}"
      exit 1
    }

    typeset -ga added

    words=(pro cd "")
    CURRENT=3
    added=()
    _pro_completion
    _assert_added oss/pro
    _assert_added pro
    _assert_added r:
    _assert_added p:
    _assert_added a:

    words=(pro cd "r:")
    CURRENT=3
    added=()
    _pro_completion
    _assert_added r:pro

    mkdir -p "$PRO_ROOT/Code/oss--legacy-demo" "$PRO_ROOT/Code/trmd--legacy-demo"
    PRO_CODE_ROOT="$PRO_ROOT/Code"

    words=(pro migrate "")
    CURRENT=3
    added=()
    _pro_completion
    _assert_added plan
    _assert_added apply

    words=(pro migrate plan "")
    CURRENT=4
    added=()
    _pro_completion
    _assert_added oss--legacy-demo
    _assert_added trmd--legacy-demo
  '
fi

t_group "build and sync"

# pro build detects a local repo build recipe.
standalone_build="$tmp_root/standalone-build"
mkdir -p "$standalone_build"
git -C "$standalone_build" init -q -b main
cat >"$standalone_build/Makefile" <<'MAKE'
build:
	printf built > built.txt
MAKE
(cd "$standalone_build" && "$pro_bin" build >/dev/null)
assert_eq "built" "$(cat "$standalone_build/built.txt")" "local build recipe ran"
assert_fails_in "build outside git repo fails" "$tmp_root" "$pro_bin" build

# pro sync uses ssh/scp but transfers committed git state, not dirty trees.
sync_repo="$tmp_root/net/syncdemo/repos/main"
mkdir -p "$sync_repo"
git -C "$sync_repo" init -q -b main
git -C "$sync_repo" config user.email t@t
git -C "$sync_repo" config user.name  t
printf 'one\n' >"$sync_repo/file.txt"
cat >"$sync_repo/Makefile" <<'MAKE'
build:
	cargo-sentinel > remote-built.txt
MAKE
git -C "$sync_repo" add file.txt Makefile
git -C "$sync_repo" commit -q -m init
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/net" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/net/syncdemo" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix "$tmp_root/net/syncdemo" >/dev/null

fake_bin="$tmp_root/fake-ssh-bin"
fake_ssh_tmp="$tmp_root/fake-ssh-tmp"
mkdir -p "$fake_bin" "$fake_ssh_tmp"
export FAKE_SSH_TMP="$fake_ssh_tmp"
cat >"$fake_bin/ssh" <<'SH'
#!/usr/bin/env sh
host=$1
shift
[ -n "$host" ] || exit 2
[ -z "${FAKE_SSH_HOME:-}" ] || HOME=$FAKE_SSH_HOME
[ -z "${FAKE_SSH_PATH:-}" ] || PATH=$FAKE_SSH_PATH
if [ -n "${FAKE_SSH_TMP:-}" ]; then
  mkdir -p "$FAKE_SSH_TMP"
  case "$*" in
    "mktemp /tmp/pro-"*)
      template=${*#mktemp /tmp/}
      mktemp "$FAKE_SSH_TMP/$template"
      exit
      ;;
  esac
fi
sh -c "$*"
SH
cat >"$fake_bin/scp" <<'SH'
#!/usr/bin/env sh
remote_path() {
  case "$1" in
    \[*\]:*) printf '%s\n' "${1#*\]:}" ;;
    *:*) printf '%s\n' "${1#*:}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

while [ "${1:-}" = "-q" ]; do
  shift
done
src=$1
dest=$2
case "$src" in
  *:*)
    path=$(remote_path "$src")
    cp "$path" "$dest"
    ;;
  *)
    path=$(remote_path "$dest")
    cp "$src" "$path"
    ;;
esac
SH
chmod +x "$fake_bin/ssh" "$fake_bin/scp"

remote_root="$tmp_root/remote-projects"
sync_out=$(cd "$sync_repo" && PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" sync fake "$remote_root")
test "$sync_out" = "$remote_root/net/syncdemo/repos/main"
test "$(cat "$remote_root/net/syncdemo/repos/main/file.txt")" = "one"
test "$(git -C "$remote_root/net/syncdemo/repos/main" rev-parse HEAD)" = "$(git -C "$sync_repo" rev-parse HEAD)"

colon_sync_out=$(cd "$sync_repo" && PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" sync "fake:$remote_root")
test "$colon_sync_out" = "$remote_root/net/syncdemo/repos/main"
test -z "$(git -C "$remote_root/net/syncdemo/repos/main" for-each-ref --format='%(refname)' refs/remotes/pro-sync)"
test -z "$(find "$fake_ssh_tmp" -name 'pro-sync.*' -print)"

printf 'dirty\n' >"$sync_repo/dirty.txt"
assert_fails_in "sync refuses dirty local tree" "$sync_repo" env PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" sync fake "$remote_root"
rm "$sync_repo/dirty.txt"

printf 'two\n' >"$sync_repo/file.txt"
git -C "$sync_repo" add file.txt
git -C "$sync_repo" commit -q -m two
printf 'remote dirty\n' >"$remote_root/net/syncdemo/repos/main/file.txt"
assert_fails_in "sync refuses dirty remote tree" "$sync_repo" env PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" sync fake "$remote_root"
test -z "$(find "$fake_ssh_tmp" -name 'pro-sync.*' -print)"
git -C "$remote_root/net/syncdemo/repos/main" reset --hard >/dev/null

fake_ssh_home="$tmp_root/fake-ssh-home"
mkdir -p "$fake_ssh_home/.cargo/bin"
cat >"$fake_ssh_home/.cargo/bin/cargo-sentinel" <<'SH'
#!/usr/bin/env sh
printf remote-built
SH
chmod +x "$fake_ssh_home/.cargo/bin/cargo-sentinel"

(cd "$sync_repo" && \
  PATH="$fake_bin:$PATH" \
  FAKE_SSH_HOME="$fake_ssh_home" \
  FAKE_SSH_PATH="/usr/bin:/bin" \
  PRO_ROOT="$tmp_root" \
  "$pro_bin" build fake "$remote_root") >/dev/null
test "$(cat "$remote_root/net/syncdemo/repos/main/file.txt")" = "two"
test "$(cat "$remote_root/net/syncdemo/repos/main/remote-built.txt")" = "remote-built"
rm "$remote_root/net/syncdemo/repos/main/remote-built.txt"

git -C "$remote_root/net/syncdemo/repos/main" config user.email t@t
git -C "$remote_root/net/syncdemo/repos/main" config user.name  t
printf 'three\n' >"$remote_root/net/syncdemo/repos/main/file.txt"
git -C "$remote_root/net/syncdemo/repos/main" add file.txt
git -C "$remote_root/net/syncdemo/repos/main" commit -q -m three
pull_out=$(cd "$sync_repo" && PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" pull fake "$remote_root")
test "$pull_out" = "$sync_repo"
test "$(cat "$sync_repo/file.txt")" = "three"
test "$(git -C "$sync_repo" rev-parse HEAD)" = "$(git -C "$remote_root/net/syncdemo/repos/main" rev-parse HEAD)"
test -z "$(git -C "$sync_repo" for-each-ref --format='%(refname)' refs/remotes/pro-pull)"

printf 'dirty-local\n' >"$sync_repo/dirty-local.txt"
assert_fails_in "pull refuses dirty local tree" "$sync_repo" env PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" pull fake "$remote_root"
rm "$sync_repo/dirty-local.txt"

printf 'dirty-remote\n' >"$remote_root/net/syncdemo/repos/main/dirty-remote.txt"
assert_fails_in "pull refuses dirty remote tree" "$sync_repo" env PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" pull fake "$remote_root"
test -z "$(find "$fake_ssh_tmp" -name 'pro-pull.*' -print)"
rm "$remote_root/net/syncdemo/repos/main/dirty-remote.txt"

printf 'four\n' >"$sync_repo/file.txt"
git -C "$sync_repo" add file.txt
git -C "$sync_repo" commit -q -m four
push_out=$(cd "$sync_repo" && PATH="$fake_bin:$PATH" PRO_ROOT="$tmp_root" "$pro_bin" push fake "$remote_root")
test "$push_out" = "$remote_root/net/syncdemo/repos/main"
test "$(cat "$remote_root/net/syncdemo/repos/main/file.txt")" = "four"
test "$(git -C "$remote_root/net/syncdemo/repos/main" rev-parse HEAD)" = "$(git -C "$sync_repo" rev-parse HEAD)"

# Omitted remote root defaults to ~/Projects, expanded on the remote host.
local_home="$tmp_root/local-home"
remote_home="$tmp_root/remote-home"
default_root="$local_home/Projects"
default_repo="$default_root/net/syncdefault/repos/main"
mkdir -p "$default_repo" "$remote_home"
git -C "$default_repo" init -q -b main
git -C "$default_repo" config user.email t@t
git -C "$default_repo" config user.name  t
printf 'default\n' >"$default_repo/file.txt"
git -C "$default_repo" add file.txt
git -C "$default_repo" commit -q -m init
HOME="$local_home" PRO_ROOT="$default_root" "$pro_bin" init "$default_root/net" >/dev/null
HOME="$local_home" PRO_ROOT="$default_root" "$pro_bin" init "$default_root/net/syncdefault" >/dev/null
HOME="$local_home" PRO_ROOT="$default_root" "$pro_bin" fix "$default_root/net/syncdefault" >/dev/null
default_sync_out=$(
  cd "$default_repo" && \
    PATH="$fake_bin:$PATH" \
    HOME="$local_home" \
    FAKE_SSH_HOME="$remote_home" \
    PRO_ROOT="$default_root" \
    "$pro_bin" sync fake
)
test "$default_sync_out" = "$remote_home/Projects/net/syncdefault/repos/main"
case "$default_sync_out" in
  *'/~/'*) printf 'literal tilde in sync path: %s\n' "$default_sync_out" >&2; exit 1 ;;
esac
test "$(cat "$remote_home/Projects/net/syncdefault/repos/main/file.txt")" = "default"
ipv6_default_sync_out=$(
  cd "$default_repo" && \
    PATH="$fake_bin:$PATH" \
    HOME="$local_home" \
    FAKE_SSH_HOME="$remote_home" \
    PRO_ROOT="$default_root" \
    "$pro_bin" sync '[::1]'
)
test "$ipv6_default_sync_out" = "$remote_home/Projects/net/syncdefault/repos/main"

t_group "automatic index refresh"

# pro mk repo refuses to clobber existing repos.
assert_fails "mk repo refuses existing repo" env PRO_ROOT="$tmp_root" "$pro_bin" mk repo "tools/box:fresh-renamed"

# A manually dropped repo is visible to the next lookup without maintenance.
sleep 1
mkdir -p "$tmp_root/tools/box/repos/dropped"
git -C "$tmp_root/tools/box/repos/dropped" init -q
assert_eq "$tmp_root/tools/box/repos/dropped" "$(PRO_ROOT="$tmp_root" "$pro_bin" path r:dropped)" "manual repo triggers lazy refresh"

# The compatibility surface and the explicit cache surface both remain usable.
PRO_ROOT="$tmp_root" "$pro_bin" index --refresh >/dev/null
assert_eq "$index_file" "$(PRO_ROOT="$tmp_root" "$pro_bin" cache rebuild)" "cache rebuild prints rebuilt path"

t_group "tmp"

# pro tmp ls sorts by mtime newest-first and includes an age column.
tmp_ls_base="$tmp_root/tmp-ls"
mkdir -p "$tmp_ls_base/older" "$tmp_ls_base/newer"
touch -t 202001010000.00 "$tmp_ls_base/older"
touch -t 202101010000.00 "$tmp_ls_base/newer"
tmp_ls_out=$(PRO_TMP_DIR="$tmp_ls_base" PRO_ROOT="$tmp_root" "$pro_bin" tmp ls)
test "$(printf '%s\n' "$tmp_ls_out" | sed -n '1p' | cut -f1)" = "newer"
test "$(printf '%s\n' "$tmp_ls_out" | sed -n '2p' | cut -f1)" = "older"
printf '%s\n' "$tmp_ls_out" | awk -F '\t' '
  BEGIN { ok = 1 }
  NF != 2 { ok = 0 }
  $2 !~ /^(<1m|[0-9]+[mhd])$/ { ok = 0 }
  END { exit ok && NR == 2 ? 0 : 1 }
'
named_tmp_1=$(PRO_TMP_DIR="$tmp_ls_base" PRO_ROOT="$tmp_root" "$pro_bin" tmp stable-name)
named_tmp_2=$(PRO_TMP_DIR="$tmp_ls_base" PRO_ROOT="$tmp_root" "$pro_bin" tmp stable-name)
assert_eq "$named_tmp_1" "$named_tmp_2" "named tmp returns stable path"
test -d "$named_tmp_1"
missing_flag_err="$tmp_root/missing-flag.err"
if PRO_TMP_DIR="$tmp_ls_base" PRO_ROOT="$tmp_root" "$pro_bin" tmp clean --days 2>"$missing_flag_err"; then
  printf 'tmp clean --days without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: --days requires a value" "$missing_flag_err"

t_group "worktrees and checkouts"

# Set up a project + primary with an initial commit so worktrees/clones work.
mkdir -p "$tmp_root/lab/wtdemo/repos/main"
git -C "$tmp_root/lab/wtdemo/repos/main" init -q -b main
git -C "$tmp_root/lab/wtdemo/repos/main" config user.email t@t
git -C "$tmp_root/lab/wtdemo/repos/main" config user.name  t
git -C "$tmp_root/lab/wtdemo/repos/main" commit -q --allow-empty -m init
PRO_ROOT="$tmp_root" "$pro_bin" init "$tmp_root/lab/wtdemo" >/dev/null
PRO_ROOT="$tmp_root" "$pro_bin" fix  "$tmp_root/lab/wtdemo" >/dev/null

# Use a per-test trash dir so we don't touch the real ~/.Trash.
trash="$tmp_root/.trash"
mkdir -p "$trash"

# Missing flag values get a clear diagnostic instead of a raw shift error.
missing_flag_err="$tmp_root/missing-flag.err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt c foo -b) 2>"$missing_flag_err"; then
  printf 'wt c -b without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -b requires a value" "$missing_flag_err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt c foo -x) 2>"$missing_flag_err"; then
  printf 'wt c -x without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -x requires a value" "$missing_flag_err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt merge -m) 2>"$missing_flag_err"; then
  printf 'wt merge -m without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -m requires a value" "$missing_flag_err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt merge -t) 2>"$missing_flag_err"; then
  printf 'wt merge -t without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -t requires a value" "$missing_flag_err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" co c foo -b) 2>"$missing_flag_err"; then
  printf 'co c -b without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -b requires a value" "$missing_flag_err"
if (cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" co c foo -x) 2>"$missing_flag_err"; then
  printf 'co c -x without a value unexpectedly succeeded\n' >&2
  exit 1
fi
grep -q "pro: -x requires a value" "$missing_flag_err"

# wt c creates a worktree on a new branch from default.
# All wt/co commands are relative to the current project/repo context.
wt_dir=$(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-x)
test "$wt_dir" = "$tmp_root/lab/wtdemo/worktrees/main/feat-x"
test -d "$wt_dir/.git" || test -f "$wt_dir/.git"
test "$(git -C "$wt_dir" symbolic-ref --short HEAD)" = "feat-x"

# wt s returns the path for an existing worktree.
test "$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" wt s feat-x)" = "$wt_dir"

# back returns the canonical primary repo from inside a worktree.
test "$(cd "$wt_dir" && PRO_ROOT="$tmp_root" "$pro_bin" back)" = "$tmp_root/lab/wtdemo/repos/main"
test "$(cd "$wt_dir" && PRO_ROOT="$tmp_root" "$pro_bin" wt back)" = "$tmp_root/lab/wtdemo/repos/main"

# Bare name is rejected (no accidental create on typo).
assert_fails_in "bare wt subcommand rejects typo" "$tmp_root/lab/wtdemo" env PRO_ROOT="$tmp_root" "$pro_bin" wt feat-x

# wt s -c creates if missing.
new_wt=$(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt s -c feat-y)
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
assert_fails_in "wt create rejects duplicate name" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-x

# wt d with unmerged commits is blocked without --force.
git -C "$new_wt" commit -q --allow-empty -m work
assert_fails_in "wt delete blocks unmerged branch" "$tmp_root/lab/wtdemo/repos/main" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-y
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-y --force) >/dev/null
test ! -d "$new_wt"
assert_glob_exists "$trash/wt-wtdemo-main-feat-y-*" "wt delete trashes with prefix"

# Clean wt deletes without --force.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-x) >/dev/null
test ! -d "$wt_dir"

# Multi-repo project requires REPO:NAME qualification.
mkdir -p "$tmp_root/lab/wtdemo/repos/other"
git -C "$tmp_root/lab/wtdemo/repos/other" init -q -b main
git -C "$tmp_root/lab/wtdemo/repos/other" config user.email t@t
git -C "$tmp_root/lab/wtdemo/repos/other" config user.name  t
git -C "$tmp_root/lab/wtdemo/repos/other" commit -q --allow-empty -m init
PRO_ROOT="$tmp_root" "$pro_bin" fix "$tmp_root/lab/wtdemo" >/dev/null
assert_fails_in "multi-repo wt create requires qualifier" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c feat-ambiguous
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

# co s returns the path for an existing checkout.
test "$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" co s review)" = "$co_dir"

# back returns the canonical primary repo from inside a checkout.
test "$(cd "$co_dir" && PRO_ROOT="$tmp_root" "$pro_bin" back)" = "$tmp_root/lab/wtdemo/repos/main"
test "$(cd "$co_dir" && PRO_ROOT="$tmp_root" "$pro_bin" co back)" = "$tmp_root/lab/wtdemo/repos/main"

# Bare name is rejected.
assert_fails_in "bare co subcommand rejects typo" "$tmp_root/lab/wtdemo/repos/main" env PRO_ROOT="$tmp_root" "$pro_bin" co review

# co l includes the new checkout.
co_list=$(cd "$tmp_root/lab/wtdemo" && PRO_ROOT="$tmp_root" "$pro_bin" co l)
printf '%s\n' "$co_list" | grep -q $'main\treview\t'

# co d trashes by default.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co d review) >/dev/null
test ! -d "$co_dir"
assert_glob_exists "$trash/co-wtdemo-main-review-*" "co delete trashes with prefix"

# co c --from-origin requires an origin remote.
assert_fails_in "co --from-origin requires origin" "$tmp_root/lab/wtdemo/repos/main" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c origin-fail --from-origin

t_group "worktree merge"

# Branch cleanup on safe delete: feat-here exists from earlier setup, no commits ahead -> merged.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d feat-here) >/dev/null
assert_fails "safe wt delete removes merged branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/feat-here

# Create a worktree with commits, then merge it.
mrg_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c merge-me)
printf 'one\n' > "$mrg_wt/file-a"; git -C "$mrg_wt" add file-a; git -C "$mrg_wt" commit -q -m "first wt commit"
printf 'two\n' > "$mrg_wt/file-b"; git -C "$mrg_wt" add file-b; git -C "$mrg_wt" commit -q -m "second wt commit"
main_before=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
result=$(cd "$mrg_wt" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt merge merge-me)
test "$result" = "$tmp_root/lab/wtdemo/repos/main"
# main advanced by exactly one squashed commit.
main_after=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
test "$main_before" != "$main_after"
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-list --count "$main_before..$main_after")" = "1"
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" log -1 --format='%s' main)" = "first wt commit"
test ! -d "$mrg_wt"
assert_fails "wt merge deletes merged branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/merge-me

# --no-squash keeps individual commits.
ns_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c no-squash)
printf 'a\n' > "$ns_wt/ns-a"; git -C "$ns_wt" add ns-a; git -C "$ns_wt" commit -q -m "a"
printf 'b\n' > "$ns_wt/ns-b"; git -C "$ns_wt" add ns-b; git -C "$ns_wt" commit -q -m "b"
main_before=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
(cd "$ns_wt" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt merge --no-squash no-squash) >/dev/null
main_after=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-list --count "$main_before..$main_after")" = "2"

# Custom commit message.
m_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c custom-msg)
printf 'x\n' > "$m_wt/cm-a"; git -C "$m_wt" add cm-a; git -C "$m_wt" commit -q -m "internal subject"
printf 'y\n' > "$m_wt/cm-b"; git -C "$m_wt" add cm-b; git -C "$m_wt" commit -q -m "more work"
(cd "$m_wt" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt merge -m "publish: my feature" custom-msg) >/dev/null
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" log -1 --format='%s' main)" = "publish: my feature"

# merge refuses on dirty wt.
d_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c dirty)
printf 'x\n' > "$d_wt/dirty-a"; git -C "$d_wt" add dirty-a; git -C "$d_wt" commit -q -m "x"
printf 'dirt\n' > "$d_wt/uncommitted.txt"
assert_fails_in "wt merge refuses dirty worktree" "$d_wt" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt merge dirty
rm "$d_wt/uncommitted.txt"
(cd "$d_wt" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt merge dirty) >/dev/null

t_group "worktree branch cleanup"

# Default: branch deleted when merged.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c clean-branch) >/dev/null
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d clean-branch) >/dev/null
assert_fails "wt delete removes clean merged branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/clean-branch

# --no-delete-branch keeps the merged branch.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c keep-branch) >/dev/null
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d keep-branch --no-delete-branch) >/dev/null
git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/keep-branch

# Unmerged branch: default keeps it (after --force on the wt removal).
u_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c unmerged)
printf 'u\n' > "$u_wt/u-a"; git -C "$u_wt" add u-a; git -C "$u_wt" commit -q -m work
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d unmerged --force) >/dev/null
git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/unmerged

# -D force-deletes the unmerged branch.
f_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c force-del)
printf 'f\n' > "$f_wt/f-a"; git -C "$f_wt" add f-a; git -C "$f_wt" commit -q -m work
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d force-del --force -D) >/dev/null
assert_fails "wt delete -D removes unmerged branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/force-del

t_group "execute templates"

probe="$tmp_root/probe.txt"

# wt c -x runs CMD in the new worktree, with templates expanded.
rm -f "$probe"
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" \
  wt c exec-c -x "pwd > $probe; echo {{branch}} >> $probe")
test "$(sed -n 1p "$probe")" = "$tmp_root/lab/wtdemo/worktrees/main/exec-c"
test "$(sed -n 2p "$probe")" = "exec-c"

# wt s -x runs CMD in an existing worktree.
rm -f "$probe"
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" wt s exec-c -x "pwd > $probe")
test "$(cat "$probe")" = "$tmp_root/lab/wtdemo/worktrees/main/exec-c"

# Template {{path}} expands to the worktree directory.
rm -f "$probe"
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" wt s exec-c -x "echo {{path}} > $probe")
test "$(cat "$probe")" = "$tmp_root/lab/wtdemo/worktrees/main/exec-c"

# Hostile branch names stay literal in -x templates and cannot inject shell.
inj_branch="inj''\$(touch\${IFS}pwned)"
inj_out="$tmp_root/injection-branch.txt"
rm -f "$inj_out"
inj_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c inj-safe -b "$inj_branch")
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_ROOT="$tmp_root" "$pro_bin" wt s inj-safe -x "echo {{branch}} > $inj_out")
test "$(cat "$inj_out")" = "$inj_branch"
test ! -e "$inj_wt/pwned"
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d inj-safe) >/dev/null

# co c -x runs CMD in the new checkout.
rm -f "$probe"
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" \
  co c exec-co -x "pwd > $probe")
test "$(cat "$probe")" = "$tmp_root/lab/wtdemo/checkouts/main/exec-co"

t_group "worktree merge all"

# Clean slate: the exec-c worktree from earlier is still around. Remove it so
# the batch suite starts with a known empty worktree set in repos/main.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d exec-c) >/dev/null

# Happy path: three non-conflicting worktrees, batch-merge.
ma1=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c ma-one)
printf 'one\n' > "$ma1/ma-1"; git -C "$ma1" add ma-1; git -C "$ma1" commit -q -m "ma one"
ma2=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c ma-two)
printf 'two\n' > "$ma2/ma-2"; git -C "$ma2" add ma-2; git -C "$ma2" commit -q -m "ma two"
ma3=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c ma-three)
printf 'three\n' > "$ma3/ma-3"; git -C "$ma3" add ma-3; git -C "$ma3" commit -q -m "ma three"

main_before=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt M) >/dev/null
main_after=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
# main advanced by exactly three squashed commits, history stays linear.
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-list --count "$main_before..$main_after")" = "3"
test -z "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-list --merges "$main_before..$main_after")"
test ! -d "$ma1" && test ! -d "$ma2" && test ! -d "$ma3"
assert_fails "merge-all removes ma-one branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/ma-one
assert_fails "merge-all removes ma-two branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/ma-two
assert_fails "merge-all removes ma-three branch" git -C "$tmp_root/lab/wtdemo/repos/main" show-ref --verify --quiet refs/heads/ma-three

# Preflight rejection: one dirty worktree aborts the whole batch, no state mutated.
mb1=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c mb-one)
printf 'a\n' > "$mb1/mb-1"; git -C "$mb1" add mb-1; git -C "$mb1" commit -q -m "mb a"
mb2=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c mb-two)
printf 'b\n' > "$mb2/mb-2"; git -C "$mb2" add mb-2; git -C "$mb2" commit -q -m "mb b"
printf 'dirt\n' > "$mb2/uncommitted.txt"
main_before=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
mb1_sha=$(git -C "$mb1" rev-parse HEAD)
mb2_sha=$(git -C "$mb2" rev-parse HEAD)
assert_fails_in "merge-all preflight rejects dirty worktree" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt M
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)" = "$main_before"
test -d "$mb1" && test -d "$mb2"
test "$(git -C "$mb1" rev-parse HEAD)" = "$mb1_sha"
test "$(git -C "$mb2" rev-parse HEAD)" = "$mb2_sha"
# Resolve dirt, retry, should merge both.
rm "$mb2/uncommitted.txt"
(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt M) >/dev/null
test ! -d "$mb1" && test ! -d "$mb2"

# Conflict rollback: two worktrees touching the same file with different contents.
# ma-one is merged first (cleanly), then ma-two's rebase conflicts; everything
# must be reset to the pre-batch state.
mc1=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c mc-one)
printf 'one\n' > "$mc1/shared.txt"; git -C "$mc1" add shared.txt; git -C "$mc1" commit -q -m "mc one"
mc2=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c mc-two)
printf 'two\n' > "$mc2/shared.txt"; git -C "$mc2" add shared.txt; git -C "$mc2" commit -q -m "mc two"
main_before=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
mc1_sha=$(git -C "$mc1" rev-parse HEAD)
mc2_sha=$(git -C "$mc2" rev-parse HEAD)
assert_fails_in "merge-all rolls back on conflict" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt M
test "$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)" = "$main_before"
test -d "$mc1" && test -d "$mc2"
test "$(git -C "$mc1" rev-parse HEAD)" = "$mc1_sha"
test "$(git -C "$mc2" rev-parse HEAD)" = "$mc2_sha"
# Cleanup so subsequent suites start clean.
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d mc-one --force -D) >/dev/null
(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt d mc-two --force -D) >/dev/null

t_group "checkout sync"

# Single sync ff-only: create a checkout, advance primary, sync the checkout.
sy=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c sync-one)
git -C "$tmp_root/lab/wtdemo/repos/main" commit -q --allow-empty -m "advance 1"
new_main=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
test "$(git -C "$sy" rev-parse HEAD)" != "$new_main"
(cd "$sy" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co y) >/dev/null
test "$(git -C "$sy" rev-parse HEAD)" = "$new_main"

# Single sync refuses when checkout is dirty.
printf 'dirt\n' > "$sy/uncommitted.txt"
assert_fails_in "co sync refuses dirty checkout" "$sy" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co y
rm "$sy/uncommitted.txt"

# Single sync fails ff-only when checkout has diverged. State unchanged on failure.
git -C "$sy" commit -q --allow-empty -m "local fork"
sy_diverged=$(git -C "$sy" rev-parse HEAD)
git -C "$tmp_root/lab/wtdemo/repos/main" commit -q --allow-empty -m "advance fork"
assert_fails_in "co sync refuses divergent checkout" "$sy" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co y
test "$(git -C "$sy" rev-parse HEAD)" = "$sy_diverged"
# Reset sy back so the next tests start fresh.
git -C "$sy" reset --hard HEAD~1 >/dev/null
(cd "$sy" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co y) >/dev/null

# sync-all: three checkouts, advance primary, batch syncs all of them.
sa1=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c sa-one)
sa2=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co c sa-two)
git -C "$tmp_root/lab/wtdemo/repos/main" commit -q --allow-empty -m "advance 2"
newer_main=$(git -C "$tmp_root/lab/wtdemo/repos/main" rev-parse main)
(cd "$tmp_root/lab/wtdemo" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co Y) >/dev/null
test "$(git -C "$sy"  rev-parse HEAD)" = "$newer_main"
test "$(git -C "$sa1" rev-parse HEAD)" = "$newer_main"
test "$(git -C "$sa2" rev-parse HEAD)" = "$newer_main"

# sync-all preflight: one dirty checkout aborts the whole batch.
printf 'd\n' > "$sa1/uncommitted.txt"
git -C "$tmp_root/lab/wtdemo/repos/main" commit -q --allow-empty -m "advance 3"
assert_fails_in "co sync-all preflight rejects dirty checkout" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co Y
# Nothing moved.
test "$(git -C "$sa1" rev-parse HEAD)" = "$newer_main"
test "$(git -C "$sa2" rev-parse HEAD)" = "$newer_main"
test "$(git -C "$sy"  rev-parse HEAD)" = "$newer_main"
rm "$sa1/uncommitted.txt"

# sync-all rollback: alphabetical order is sa-one, sa-two, sync-one. Diverge
# sa-two so it fails in the middle; the already-synced sa-one must be reset.
git -C "$sa2" commit -q --allow-empty -m "sa-two local fork"
sa2_diverged=$(git -C "$sa2" rev-parse HEAD)
sa1_before=$(git -C "$sa1" rev-parse HEAD)
sy_before=$(git -C "$sy" rev-parse HEAD)
assert_fails_in "co sync-all rolls back after failure" "$tmp_root/lab/wtdemo" env PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" co Y
test "$(git -C "$sa1" rev-parse HEAD)" = "$sa1_before"
test "$(git -C "$sa2" rev-parse HEAD)" = "$sa2_diverged"
test "$(git -C "$sy"  rev-parse HEAD)" = "$sy_before"

t_group "doctor and metadata"

atomic_dir="$tmp_root/atomic"
mkdir -p "$atomic_dir"
atomic_tmp=$(bash -c '. "$1"; tmpfile_for "$2"' sh "$repo_root/lib/core.sh" "$atomic_dir/project.json")
case "$atomic_tmp" in
  "$atomic_dir/.pro-tmp."*) ;;
  *) printf 'tmpfile_for used wrong directory: %s\n' "$atomic_tmp" >&2; exit 1 ;;
esac
rm -f "$atomic_tmp"

# Root repair skips unrelated non-slug directories instead of aborting all
# valid areas.
messy_root="$tmp_root/messy-root"
mkdir -p "$messy_root/Bad Dir" "$messy_root/good/project/repos/repo"
git -C "$messy_root/good/project/repos/repo" init -q -b main
messy_log="$tmp_root/messy.log"
PRO_ROOT="$messy_root" "$pro_bin" fix "$messy_root" >/dev/null 2>"$messy_log"
test -f "$messy_root/good/project/project.json"
assert_grep "skipping non-area directory: $messy_root/Bad Dir" "$messy_log" "root fix skips non-slug directories"

doctor_root="$tmp_root/doctor-root"
doctor_a="$doctor_root/doctor-a"
doctor_b="$doctor_root/doctor-b"
mkdir -p "$doctor_a/missing/repos/vanish" "$doctor_b/mismatch/repos/ok"
git -C "$doctor_a/missing/repos/vanish" init -q -b main
git -C "$doctor_b/mismatch/repos/ok" init -q -b main
PRO_ROOT="$doctor_root" "$pro_bin" init "$doctor_a" >/dev/null
PRO_ROOT="$doctor_root" "$pro_bin" init "$doctor_a/missing" >/dev/null
PRO_ROOT="$doctor_root" "$pro_bin" fix "$doctor_a/missing" >/dev/null
PRO_ROOT="$doctor_root" "$pro_bin" init "$doctor_b" >/dev/null
PRO_ROOT="$doctor_root" "$pro_bin" init "$doctor_b/mismatch" >/dev/null
PRO_ROOT="$doctor_root" "$pro_bin" fix "$doctor_b/mismatch" >/dev/null
doctor_healthy=$(PRO_ROOT="$doctor_root" "$pro_bin" doctor)
assert_empty "$doctor_healthy" "doctor reports nothing for healthy tree"

# Schema-1 repo inventory is migrated into durable schema-2 repo_config.
jq '.schema = 1
  | .repos = [{name: "vanish", path: "repos/vanish", branch: "main", head: "abc123", pools: [{name: "warm", branch: "main", maxOccupancy: 1, maxSize: 32}]}]
  | del(.repo_config)' "$doctor_a/missing/project.json" >"$doctor_a/missing/project.tmp"
mv "$doctor_a/missing/project.tmp" "$doctor_a/missing/project.json"
doctor_log="$tmp_root/doctor.log"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$doctor_root" "$pro_bin" doctor "$doctor_a/missing" >"$doctor_log"; then
  _t_fail "doctor reports legacy project metadata"
fi
assert_grep $'legacy project metadata\t'"$doctor_a/missing/project.json" "$doctor_log" "doctor suggests migration"
PRO_ROOT="$doctor_root" "$pro_bin" fix "$doctor_a/missing" >/dev/null
assert_eq "2" "$(jq -r '.schema' "$doctor_a/missing/project.json")" "fix migrates legacy project schema"
assert_eq "warm" "$(jq -r '.repo_config.vanish.pools[0].name' "$doctor_a/missing/project.json")" "fix preserves legacy pool config"
assert_eq "false" "$(jq 'has("repos")' "$doctor_a/missing/project.json")" "fix removes legacy derived inventory"
doctor_healthy=$(PRO_ROOT="$doctor_root" "$pro_bin" doctor "$doctor_a/missing")
assert_empty "$doctor_healthy" "zero-member pool is healthy and silent"

rm -rf "$doctor_a/missing/repos/vanish"
mkdir -p "$doctor_a/missing/repos/ghost"
git -C "$doctor_a/missing/repos/ghost" init -q -b main
# Out-of-band changes are immediately reflected in lookup, while durable config
# for the old name remains for explicit reconciliation.
assert_eq "$doctor_a/missing/repos/ghost" "$(PRO_ROOT="$doctor_root" "$pro_bin" path r:ghost)" "doctor fixture repo is auto-indexed"
assert_fails "removed repo disappears automatically" env PRO_ROOT="$doctor_root" "$pro_bin" path r:vanish
PRO_ROOT="$doctor_root" "$pro_bin" fix "$doctor_a/missing" >/dev/null
assert_eq "warm" "$(jq -r '.repo_config.vanish.pools[0].name' "$doctor_a/missing/project.json")" "fix never drops orphaned config"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$doctor_root" "$pro_bin" doctor "$doctor_a" >"$doctor_log"; then
  _t_fail "doctor rejects broken area"
fi
assert_grep $'orphaned repo config\t'"$doctor_a/missing/project.json"$'\tvanish' "$doctor_log" "doctor reports orphaned repo config"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if grep -F -q "unregistered repo" "$doctor_log"; then
  _t_fail "filesystem-derived repo is never reported as unregistered"
fi

jq '.id = "wrong-area"' "$doctor_b/area.json" >"$doctor_b/area.tmp"
mv "$doctor_b/area.tmp" "$doctor_b/area.json"
jq '.id = "doctor-b/wrong-project"' "$doctor_b/mismatch/project.json" >"$doctor_b/mismatch/project.tmp"
mv "$doctor_b/mismatch/project.tmp" "$doctor_b/mismatch/project.json"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$doctor_root" "$pro_bin" doctor "$doctor_b" >"$doctor_log"; then
  _t_fail "doctor rejects mismatched ids"
fi
assert_grep $'area id mismatch\t'"$doctor_b/area.json" "$doctor_log" "doctor reports area id mismatch"
assert_grep $'project id mismatch\t'"$doctor_b/mismatch/project.json" "$doctor_log" "doctor reports project id mismatch"

T_ASSERTIONS=$((T_ASSERTIONS + 1))
if PRO_ROOT="$doctor_root" "$pro_bin" doctor "$doctor_a" >"$doctor_log"; then
  _t_fail "doctor rejects broken scoped area"
fi
assert_grep $'orphaned repo config\t'"$doctor_a/missing/project.json"$'\tvanish' "$doctor_log" "scoped doctor reports orphaned config"
T_ASSERTIONS=$((T_ASSERTIONS + 1))
if grep -F -q "$doctor_b" "$doctor_log"; then
  _t_fail "doctor area scope does not leak outside target"
fi

fake_date_bin="$tmp_root/fake-date-bin"
mkdir -p "$fake_date_bin"
cat >"$fake_date_bin/date" <<'SH'
#!/usr/bin/env sh
if [ "${1:-}" = "+%Y%m%d-%H%M%S" ]; then
  printf '20000101-000000\n'
else
  /bin/date "$@"
fi
SH
chmod +x "$fake_date_bin/date"

trash_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c trash-collision)
(cd "$tmp_root/lab/wtdemo/repos/main" && \
  PATH="$fake_date_bin:$PATH" \
  PRO_TRASH_DIR="$trash" \
  PRO_ROOT="$tmp_root" \
  "$pro_bin" wt d trash-collision) >/dev/null
test ! -d "$trash_wt"
trash_wt=$(cd "$tmp_root/lab/wtdemo/repos/main" && PRO_TRASH_DIR="$trash" PRO_ROOT="$tmp_root" "$pro_bin" wt c trash-collision)
(cd "$tmp_root/lab/wtdemo/repos/main" && \
  PATH="$fake_date_bin:$PATH" \
  PRO_TRASH_DIR="$trash" \
  PRO_ROOT="$tmp_root" \
  "$pro_bin" wt d trash-collision) >/dev/null
test ! -d "$trash_wt"
trash_stem="$trash/wt-wtdemo-main-trash-collision-trash-collision-20000101-000000"
test -d "$trash_stem"
test -d "$trash_stem-2"
test ! -e "$trash_stem/trash-collision"

t_done
printf 'ok\n'
