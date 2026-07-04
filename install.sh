#!/usr/bin/env bash
set -euo pipefail

die() {
  printf 'pro: %s\n' "$*" >&2
  exit 1
}

repo_root=$(cd "$(dirname "$0")" && pwd -P)

pro_version() {
  local version
  version=$(sed -n 's/^PRO_VERSION="\([^"]*\)".*/\1/p' "$repo_root/bin/pro" | sed -n '1p')
  [ -n "$version" ] || die "cannot read PRO_VERSION from $repo_root/bin/pro"
  printf '%s\n' "$version"
}

usage() {
  local version
  version=$(pro_version)
  cat <<USAGE
pro install.sh (installs pro $version)

Usage:
  ./install.sh [--prefix PATH] [--symlink]
  ./install.sh [--prefix PATH] --uninstall
  ./install.sh --help

Options:
  --prefix PATH   Install under PATH (default: \$HOME/.local)
  --symlink       Link \$PREFIX/lib/pro to this checkout instead of copying
  --uninstall     Remove \$PREFIX/bin/pro and \$PREFIX/lib/pro
USAGE
}

link_bin() {
  local prefix="$1" bin_link
  bin_link="$prefix/bin/pro"

  mkdir -p "$prefix/bin"
  if [ -d "$bin_link" ] && [ ! -L "$bin_link" ]; then
    die "$bin_link is a directory"
  fi
  rm -f "$bin_link"
  ln -s "../lib/pro/bin/pro" "$bin_link"
}

install_copy() {
  local prefix="$1" install_dir
  install_dir="$prefix/lib/pro"

  mkdir -p "$prefix/lib"
  rm -rf "$install_dir"
  mkdir -p "$install_dir/bin" "$install_dir/lib" "$install_dir/shell"
  cp "$repo_root/bin/pro" "$install_dir/bin/pro"
  cp -R "$repo_root/lib/." "$install_dir/lib/"
  cp "$repo_root/shell/pro.zsh" "$install_dir/shell/pro.zsh"
  chmod +x "$install_dir/bin/pro"
  link_bin "$prefix"
}

install_symlink() {
  local prefix="$1" install_dir
  install_dir="$prefix/lib/pro"

  mkdir -p "$prefix/lib"
  rm -rf "$install_dir"
  ln -s "$repo_root" "$install_dir"
  link_bin "$prefix"
}

uninstall_pro() {
  local prefix="$1" install_dir bin_link
  install_dir="$prefix/lib/pro"
  bin_link="$prefix/bin/pro"

  if [ -e "$bin_link" ] || [ -L "$bin_link" ]; then
    if [ -d "$bin_link" ] && [ ! -L "$bin_link" ]; then
      die "$bin_link is a directory"
    fi
    rm -f "$bin_link"
  fi
  if [ -e "$install_dir" ] || [ -L "$install_dir" ]; then
    rm -rf "$install_dir"
  fi
}

main() {
  local prefix="${PREFIX:-$HOME/.local}" symlink=0 uninstall=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --prefix)
        [ $# -ge 2 ] || die "--prefix requires a path"
        prefix="$2"; shift 2
        ;;
      --prefix=*)
        prefix="${1#*=}"; shift
        ;;
      --symlink)
        symlink=1; shift
        ;;
      --uninstall)
        uninstall=1; shift
        ;;
      --help|-h)
        usage; exit 0
        ;;
      *)
        die "unknown install flag: $1"
        ;;
    esac
  done

  prefix=${prefix%/}
  [ -n "$prefix" ] || prefix="/"

  if [ "$uninstall" -eq 1 ]; then
    uninstall_pro "$prefix"
    printf 'uninstalled pro from %s\n' "$prefix"
    return
  fi

  if [ "$symlink" -eq 1 ]; then
    install_symlink "$prefix"
  else
    install_copy "$prefix"
  fi

  printf 'installed pro %s to %s\n' "$(pro_version)" "$prefix"
  printf 'source "%s/lib/pro/shell/pro.zsh"\n' "$prefix"
}

main "$@"
