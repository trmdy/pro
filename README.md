# pro

`pro` is a small Bash CLI for managing a human-first project tree:

```text
~/Projects/
  oss/
    area.json
    pro/
      project.json
      repos/
        pro/
```

It is intentionally folder-native. You can create directories yourself, then run:

```bash
pro init
pro fix
```

## Install

`pro` targets Bash 3.2, so the stock macOS Bash is supported.

Install into `~/.local`:

```bash
./install.sh
```

Install somewhere else, or symlink the checkout for development:

```bash
./install.sh --prefix "$HOME/.local"
./install.sh --prefix "$HOME/.local" --symlink
./install.sh --prefix "$HOME/.local" --uninstall
```

The installer places the runnable copy under `$PREFIX/lib/pro`, exposes
`$PREFIX/bin/pro`, and prints the zsh hook line to add to your shell startup:

```bash
source "$HOME/.local/lib/pro/shell/pro.zsh"
```

## Commands

```bash
pro init [path]          # create or repair metadata for the current area/project
pro fix [path]           # repair/migrate metadata; repos are read from disk
pro mk area NAME         # create an area
pro mk project NAME      # create a project in the current area
pro mk repo [[area:]project:]NAME [--no-git]
                         # create a repo under the current (or named) project
pro mk NAME              # auto-detect: inside an area creates a project;
                         # inside a project (or its repos/ dir) creates a repo
pro ls [areas|projects|repos]
pro path QUERY           # print a matching area/project/repo path
pro doctor [path]        # report metadata/configuration issues without changing them
pro cache rebuild        # force-rebuild the normally automatic lookup cache
pro migrate plan TARGET  # preview migration from ~/Code/<owner>--<project>
pro migrate apply TARGET # move the old workspace into ~/Projects
pro move project SRC DST # move project to area/project
pro move repo SRC DST    # move repo to another project, optionally renamed
pro pool [sub]           # named pools of checkouts: l c e d y (see below)
pro sync HOST [ROOT]     # git-first sync current repo/branch to HOST over ssh
pro push HOST [ROOT]     # alias for sync
pro pull HOST [ROOT]     # git-first pull current repo/branch from HOST over ssh
pro build [HOST [ROOT]]  # build locally, or sync + build on HOST
```

For real shell navigation, source the zsh wrapper:

```bash
source ~/Projects/oss/pro/repos/pro/shell/pro.zsh
pro cd oss/pro
pro cd pro
```

When a project and a repo share a name (the common case), bare `pro cd <name>`
resolves to the project. Force a scope with a prefix, a flag, or a colon-qualified
path:

```bash
pro cd r:pro          # repo named pro
pro cd p:pro          # project named pro
pro cd a:oss          # area named oss

pro cd -r pro         # same as r:
pro cd -p pro
pro cd -a oss

pro cd oss:pro        # area:project
pro cd pro:pro        # project:repo
pro cd oss:pro:pro    # area:project:repo
```

Tab completion in the zsh wrapper surfaces all forms.

`jq` is required for JSON reads and writes.

## Metadata and automatic indexing

The folder tree is the source of truth for repository inventory. Every
immediate, slug-named directory under `AREA/PROJECT/repos/` is a repository,
including repositories created with `--no-git`. `project.json` stores only
deliberate project and per-repository configuration; it does not duplicate the
directory inventory:

```json
{
  "schema": 2,
  "id": "oss/pro",
  "area": "oss",
  "project": "pro",
  "repo_config": {
    "pro": {
      "pools": []
    }
  }
}
```

`pro ls`, `pro path`, `pro cd`, and other lookup commands maintain
`$PRO_ROOT/_system/index.jsonl` lazily. They rebuild it when area/project
metadata changes, when a project is added or removed, or when a `repos/`
directory gains, loses, or renames a child. Cache rebuilds use a lock and an
atomic file replacement, so concurrent readers never observe a partial index.
They do not inspect Git branch, HEAD, dirty state, or remotes; commands that
need volatile Git state calculate it on demand.

As a result, cloning or moving a repository directly under `repos/` is visible
to the next lookup without running a maintenance command. `pro cache rebuild`
is an expert/debug escape hatch. The legacy `pro index [--refresh|--force]`
surface remains as a compatibility alias but is no longer needed in normal
workflows.

`pro fix` creates missing metadata and migrates schema-1 `repos[].pools`
configuration into schema-2 `repo_config`; it never rewrites repository
inventory. If a repository was renamed outside Pro, its old configuration is
preserved as an orphan for `pro doctor` to report rather than silently deleted.

## Migration

Migration helpers are dry-run first:

```bash
pro migrate plan oss--forge
```

When the plan looks right, apply it:

```bash
pro migrate apply oss--forge --link
```

`apply` moves the whole old workspace so dirty working trees and local files are
preserved exactly. `--link` leaves a compatibility symlink at the old path.

## Moving Things

Move a project between areas or rename it:

```bash
pro move project oss/pro personal/pro
```

Move a repo between projects:

```bash
pro move repo pro personal/pro
```

Rename while moving with `project:repo`:

```bash
pro move repo pro personal/pro:project-tool
```

## Worktrees and Checkouts

Each repo can have lightweight git worktrees (siblings of `repos/<name>/`) and
long-lived full clones. Both live beside `repos/`:

```text
oss/pro/
  repos/pro/             # primary
  worktrees/pro/feat-x/  # git worktree
  checkouts/pro/review/  # full --local clone
```

`pro wt` and `pro co` are context-relative — run them inside a project or
repo. In a multi-repo project, qualify with `REPO:NAME`.

```bash
pro wt                 # list worktrees in this project/repo
pro wt c feat-x        # create
pro wt s feat-x        # switch (errors if missing; -c to create)
pro wt s -c feat-x     # switch, creating if needed
pro wt back            # return to repos/<repo>
pro wt d feat-x        # trash + delete branch if merged
                       #   --force          uncommitted/unmerged work
                       #   --hard           skip trash, delete permanently
                       #   --no-delete-branch
                       #   -D               force-delete unmerged branch
pro wt m feat-x        # rebase, squash, ff target, remove worktree + branch
                       #   --no-squash      keep individual commits
                       #   -m "msg"         squashed commit message
                       #   -t main          override target branch
                       #   --no-remove      keep worktree (and branch)
```

Run a command in the worktree with `-x` (template variables: `{{branch}}`,
`{{worktree_path}}`, `{{path}}`):

```bash
pro wt c feat-x -x claude
pro wt s feat-x -x 'code {{worktree_path}}'
pro wt s feat-x -x 'tmux new -s {{branch}}'
```

`pro co` mirrors the same surface for full clones. `pro co c <name>` does
`git clone --local <primary>` so objects are hardlinked. Pass `--from-origin`
to clone fresh from the remote instead. `pro co back` returns to `repos/<repo>`.
`-x` works on `co c|s` too.

`pro co y [NAME…]` fetches and fast-forwards checkouts from `origin`. With no
name it syncs the current checkout; a single name syncs that checkout and
refuses dirty or detached state. Multiple names (or `--all` for every checkout
in the project) switch to per-checkout reporting: dirty or detached checkouts
are skipped with a status line and one failure does not block the rest (the
exit code is nonzero if any checkout failed). `--rebase` falls back to
rebasing local commits when a fast-forward is not possible; a conflicted
rebase is aborted and the checkout reverted to its pre-sync state. `pro co Y`
stays the atomic all-or-nothing batch sync.

`pro back` is the generic form; it returns to the canonical primary repo from
a primary repo, worktree, or checkout.

When sourcing `shell/pro.zsh`, `pro back`, `pro wt c|s|m|back`,
`pro co c|s|back`, and `pro pool c|e` cd into the result (for pools: the last
created member); with `-x` the shell skips the cd and the command runs in the
target (replacing the wt process).

## Checkout pools

A pool is a named set of checkouts of one repo, kept on a base branch, so a
clean working copy is always one command away. Pool config lives in
`project.json` under `repo_config.<repo>.pools[]` (`{name, branch, maxOccupancy,
maxSize, minFree?}`); the members are ordinary checkouts named
`checkouts/<repo>/<pool>-<n>`. Membership is derived from the directory name
— folder-native, so there is no member registry to drift.

```bash
pro pool                       # list pools with per-member branch + dirty state
pro pool c core                # define pool "core" on the current repo
                               #   -b BRANCH      base branch (default: repo default)
                               #   --occupancy N  max occupants per member (default 1)
                               #   --max-size N   soft member cap (default 32)
                               #   --min-free N   advisory free floor (0/unset off)
                               #   --size N       pre-extend N members
pro pool e core 2              # clone the next 2 members (prints their paths)
pro pool y core                # sync members to origin/<base>; see below
pro pool d core --members      # drop config and trash members (co d safety rails)
pro pool d core --keep-members # drop config, keep members as ad-hoc checkouts
```

Like `pro wt` and `pro co`, pool commands are context-relative; qualify with
`REPO:NAME` in a multi-repo project. Member numbering is monotonic: the next
member is always `max existing + 1`, and gaps left by deleted members are
never reused. `pro pool c` refuses a name whose `<pool>-<n>` pattern collides
with existing checkouts. `--max-size` is a soft limit: extending past it
succeeds with a loud warning, never a hard failure.

`pro pool y <name>` syncs each member against `origin/<base>` independently:
dirty members are skipped (`skipped-dirty`), members on any other branch are
someone's work in progress and are never touched (`skipped-parked`), clean
members fast-forward (`synced-ff`) or, when they have local commits on the
base branch, rebase onto origin (`synced-rebase`). A conflicted rebase is
aborted and the member reverted byte-identical to its pre-sync state
(`failed-rebase-reverted`). The exit code is nonzero if any member failed;
every member ends either updated or exactly as it was. `--strict` restores
atomic all-or-nothing behavior like `pro co Y`: dirty members fail the
preflight, and any failure rolls earlier members back (parked members are
still skipped, never touched).

`pro pool ls --porcelain` prints a stable machine format for tooling (hive
and friends). Each line is tagged with its record type:

```text
pool	<repo>	<name>	<branch>	<maxOccupancy>	<maxSize>	<minFree>
member	<repo>	<pool>	<n>	<path>	<branch>	<dirty>	<ahead>	<behind>
```

`dirty` is `0|1`; `ahead`/`behind` count commits against the last-fetched
`origin/<branch>` (or `-` when that ref is missing). Listing never fetches.
`minFree` is `-` when unset; it is advisory only — pro never acts on it
(hive's daemon pre-extends a pool whose free count dips below it).

`pro doctor` validates pool config (slug names, branch, numeric limits,
duplicates), flags member directories that are not git repos, and reports
per-repository configuration whose repository directory no longer exists. A
pool with zero members is valid and produces no diagnostic.

## Sync, Pull, and Build

`pro sync` copies the current repo branch to another machine over SSH using a
git bundle. `pro push` is an alias for `pro sync`. Both refuse dirty local
trees, detached HEADs, dirty remote trees, and non-fast-forward remote branches.

```bash
pro sync mac-mini
pro sync mac-mini ~/Projects
pro sync mac-mini:/Volumes/Work/Projects
pro push mac-mini
```

`pro pull` performs the same Git-first transfer in the other direction for the
current repo branch. It refuses dirty local trees, detached HEADs, dirty remote
trees, missing remote branches, and non-fast-forward local branches.

```bash
pro pull mac-mini
pro pull mac-mini ~/Projects
pro pull mac-mini:/Volumes/Work/Projects
```

The `HOST:ROOT` shorthand only splits when `ROOT` starts with `/` or `~`, and
the host portion contains no square brackets. For IPv6 literals or other hosts
with colons, use the explicit two-argument form:

```bash
pro sync '[::1]' ~/Projects
pro pull '[::1]' ~/Projects
```

The remote path mirrors the local pro layout:
`ROOT/<area>/<project>/repos/<repo>`. If `ROOT` is omitted, it defaults to
`$PRO_REMOTE_ROOT`, then `~/Projects` when your local `$PRO_ROOT` is under
`$HOME`.

`pro build` runs a detected build command in the current git repo. It recognizes
common repo layouts such as `build.sh`, package.json build scripts, Just,
Make, Cargo, Go, Python packages, Maven, Gradle, CMake, Swift, and Nix.

```bash
pro build              # build the current local git repo
pro build mac-mini     # sync current branch, then build it on mac-mini
```

## Scratch directories

`pro tmp` makes a throwaway directory under `$PRO_ROOT/_tmp` (override with
`$PRO_TMP_DIR`) and, when `shell/pro.zsh` is sourced, cd's straight into it.

```sh
pro tmp                 # _tmp/<timestamp>, cd into it
pro tmp scratch         # _tmp/scratch (stable), cd in; re-run returns the same dir
pro tmp ls              # list scratch dirs, newest first
pro tmp clean           # trash dirs older than 7 days
pro tmp clean --days 1  # ...older than 1 day
pro tmp clean --all     # trash every scratch dir
pro tmp clean --hard    # skip ~/.Trash, delete permanently
```

The `_tmp` base uses the reserved `_` prefix, so scratch dirs never show up as
areas in `pro ls`, `pro cd`, or the index.
