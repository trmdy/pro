#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
cd "$repo_root"

bash -n bin/pro tests/smoke.sh tests/pool.sh tests/index.sh tests/harness.sh lib/*.sh

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x bin/pro lib/*.sh install.sh build.sh tests/smoke.sh tests/pool.sh tests/index.sh tests/harness.sh
else
  printf 'shellcheck not found; skipping shellcheck\n' >&2
fi

if command -v zsh >/dev/null 2>&1; then
  zsh -n shell/pro.zsh
fi

bash tests/index.sh
bash tests/smoke.sh
bash tests/pool.sh
