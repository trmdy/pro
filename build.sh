#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
cd "$repo_root"

bash -n bin/pro tests/smoke.sh lib/*.sh

if command -v zsh >/dev/null 2>&1; then
  zsh -n shell/pro.zsh
fi

bash tests/smoke.sh
