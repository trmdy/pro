# shellcheck shell=bash
# Smart build detection for the current git repo, plus remote build support.

_build_die() {
  printf 'pro: %s\n' "$*" >&2
  return 1
}

_build_need_cmd() {
  command -v "$1" >/dev/null 2>&1 || _build_die "build command not found: $1"
}

_build_run() {
  printf 'pro: build:' >&2
  printf ' %s' "$@" >&2
  printf '\n' >&2
  "$@"
}

_build_package_manager() {
  local pm=""
  if [ -f package.json ]; then
    pm=$(sed -n 's/.*"packageManager"[[:space:]]*:[[:space:]]*"\([^"@]*\)@.*".*/\1/p' package.json | head -1)
    case "$pm" in
      npm|pnpm|yarn|bun) printf '%s\n' "$pm"; return ;;
    esac
  fi
  if [ -f pnpm-lock.yaml ]; then printf 'pnpm\n'; return; fi
  if [ -f yarn.lock ]; then printf 'yarn\n'; return; fi
  if [ -f bun.lockb ] || [ -f bun.lock ]; then printf 'bun\n'; return; fi
  if [ -f package-lock.json ] || [ -f npm-shrinkwrap.json ]; then printf 'npm\n'; return; fi
  printf 'npm\n'
}

_build_package_has_script() {
  [ -f package.json ] || return 1
  if command -v node >/dev/null 2>&1; then
    node -e 'const p = require("./package.json"); process.exit(p.scripts && p.scripts.build ? 0 : 1)' >/dev/null 2>&1
    return
  fi
  grep -Eq '"build"[[:space:]]*:' package.json
}

_build_makefile() {
  local file
  for file in GNUmakefile makefile Makefile; do
    [ -f "$file" ] && { printf '%s\n' "$file"; return; }
  done
  return 1
}

_build_make_has_target() {
  local file="$1" target="$2"
  awk -F ':' -v target="$target" '
    $0 !~ /^[[:space:]]*#/ && $1 == target { found = 1 }
    END { exit found ? 0 : 1 }
  ' "$file"
}

_run_smart_build() {
  local repo="$1" pm makefile py
  [ -n "$repo" ] || _build_die "build repo is required" || return 1
  cd "$repo" || _build_die "cannot cd to $repo" || return 1

  if [ -x ./build.sh ]; then
    _build_run ./build.sh
    return
  fi

  if _build_package_has_script; then
    pm=$(_build_package_manager)
    _build_need_cmd "$pm" || return 1
    case "$pm" in
      npm)  _build_run npm run build ;;
      pnpm) _build_run pnpm run build ;;
      yarn) _build_run yarn build ;;
      bun)  _build_run bun run build ;;
    esac
    return
  fi

  if [ -f Justfile ] || [ -f justfile ]; then
    _build_need_cmd just || return 1
    _build_run just build
    return
  fi

  if makefile=$(_build_makefile); then
    _build_need_cmd make || return 1
    if _build_make_has_target "$makefile" build; then
      _build_run make build
    else
      _build_run make
    fi
    return
  fi

  if [ -f Cargo.toml ]; then
    _build_need_cmd cargo || return 1
    _build_run cargo build
    return
  fi

  if [ -f go.mod ]; then
    _build_need_cmd go || return 1
    _build_run go build ./...
    return
  fi

  if [ -f pyproject.toml ]; then
    if command -v python3 >/dev/null 2>&1; then
      py=python3
    else
      py=python
    fi
    _build_need_cmd "$py" || return 1
    "$py" -m build --version >/dev/null 2>&1 || _build_die "python build module is not available ($py -m build)" || return 1
    _build_run "$py" -m build
    return
  fi

  if [ -f pom.xml ]; then
    _build_need_cmd mvn || return 1
    _build_run mvn package
    return
  fi

  if [ -x ./gradlew ]; then
    _build_run ./gradlew build
    return
  fi

  if [ -f build.gradle ] || [ -f build.gradle.kts ] || [ -f settings.gradle ] || [ -f settings.gradle.kts ]; then
    _build_need_cmd gradle || return 1
    _build_run gradle build
    return
  fi

  if [ -f CMakeLists.txt ]; then
    _build_need_cmd cmake || return 1
    printf 'pro: build: cmake -S . -B build && cmake --build build\n' >&2
    cmake -S . -B build && cmake --build build
    return
  fi

  if [ -f Package.swift ]; then
    _build_need_cmd swift || return 1
    _build_run swift build
    return
  fi

  if [ -f flake.nix ]; then
    _build_need_cmd nix || return 1
    _build_run nix build
    return
  fi

  _build_die "no build recipe detected in $repo"
}

cmd_build() {
  local target="" remote_root="" repo remote_info host resolved_remote_root remote_repo
  while [ $# -gt 0 ]; do
    case "$1" in
      --root|--remote-root)
        [ $# -ge 2 ] || die "$1 requires a path"
        remote_root="$2"; shift 2
        ;;
      --root=*|--remote-root=*)
        remote_root="${1#*=}"; shift
        ;;
      --)
        shift; break
        ;;
      -?*)
        die "unknown build flag: $1"
        ;;
      *)
        if [ -z "$target" ]; then
          target="$1"
        elif [ -z "$remote_root" ]; then
          remote_root="$1"
        else
          die "too many build arguments"
        fi
        shift
        ;;
    esac
  done

  if [ -z "$target" ]; then
    repo=$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null) || die "run inside a git repo"
    _run_smart_build "$repo"
    return
  fi

  remote_info=$(_parse_ssh_target "$target" "$remote_root")
  IFS=$'\t' read -r host resolved_remote_root <<<"$remote_info" || true

  remote_repo=$(cmd_sync "$host" "$resolved_remote_root")
  _remote_smart_build "$host" "$remote_repo"
}

_remote_smart_build() {
  local host="$1" repo="$2" remote_cmd funcs
  funcs="$(
    declare -f _build_die
    declare -f _build_need_cmd
    declare -f _build_run
    declare -f _build_package_manager
    declare -f _build_package_has_script
    declare -f _build_makefile
    declare -f _build_make_has_target
    declare -f _run_smart_build
  )"
  remote_cmd="PRO_BUILD_DIR=$(shell_quote "$repo") bash -s"
  # shellcheck disable=SC2029,SC2087 # Local function definitions are intentionally expanded into the remote bash session.
  ssh "$host" "$remote_cmd" <<EOF
$funcs
export PATH="\$HOME/.cargo/bin:\$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:\$PATH"
_run_smart_build "\$PRO_BUILD_DIR"
EOF
}
