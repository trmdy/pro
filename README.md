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
pro fix [path]           # repair metadata and refresh repos
pro mk area NAME         # create an area
pro mk project NAME      # create a project in the current area
pro mk repo [[area:]project:]NAME [--no-git]
                         # create a repo under the current (or named) project
pro mk NAME              # auto-detect: inside an area creates a project;
                         # inside a project (or its repos/ dir) creates a repo
pro ls [areas|projects|repos]
pro path QUERY           # print a matching area/project/repo path
pro index [--refresh]    # rebuild ~/Projects/_system/index.jsonl;
                         # --refresh also re-scans repos/ on disk into project.json
pro doctor               # report obvious metadata issues
pro migrate plan TARGET  # preview migration from ~/Code/<owner>--<project>
pro migrate apply TARGET # move the old workspace into ~/Projects
pro move project SRC DST # move project to area/project
pro move repo SRC DST    # move repo to another project, optionally renamed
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

`pro back` is the generic form; it returns to the canonical primary repo from
a primary repo, worktree, or checkout.

When sourcing `shell/pro.zsh`, `pro back`, `pro wt c|s|m|back`, and
`pro co c|s|back` cd into the result; with `-x` the shell skips the cd and the
command runs in the target (replacing the wt process).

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
