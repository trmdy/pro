# shellcheck shell=bash

T_GROUP=""
T_ASSERTIONS=0
T_FAILURES=0

t_group() {
  T_GROUP="$1"
  printf '\n# %s\n' "$T_GROUP" >&2
}

_t_fail() {
  local label="$1"
  T_FAILURES=$((T_FAILURES + 1))
  printf 'FAIL [%s] %s\n' "${T_GROUP:-ungrouped}" "$label" >&2
}

t_abort() {
  local line="$1" command="$2" status=$?
  printf 'ABORT [%s] line %s: %s\n' "${T_GROUP:-ungrouped}" "$line" "$command" >&2
  exit "$status"
}

assert_eq() {
  local expected="$1" actual="$2" label="$3"
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  if [ "$expected" != "$actual" ]; then
    _t_fail "$label"
    printf '  expected: <%s>\n  actual:   <%s>\n' "$expected" "$actual" >&2
  fi
}

assert_empty() {
  local actual="$1" label="$2"
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  if [ -n "$actual" ]; then
    _t_fail "$label"
    printf '  actual: <%s>\n' "$actual" >&2
  fi
}

assert_grep() {
  local pattern="$1" file="$2" label="$3"
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  if ! grep -F -q -- "$pattern" "$file"; then
    _t_fail "$label"
    printf '  pattern: <%s>\n  file: %s\n' "$pattern" "$file" >&2
  fi
}

assert_fails() {
  local label="$1"
  shift
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  if "$@" >/dev/null 2>&1; then
    _t_fail "$label"
    printf '  command unexpectedly succeeded: %s\n' "$*" >&2
  fi
}

assert_glob_exists() {
  local pattern="$1" label="$2"
  T_ASSERTIONS=$((T_ASSERTIONS + 1))
  if ! compgen -G "$pattern" >/dev/null; then
    _t_fail "$label"
    printf '  glob: %s\n' "$pattern" >&2
  fi
}

assert_fails_in() {
  local label="$1" dir="$2"
  shift 2
  # shellcheck disable=SC2016 # Positional parameters are expanded by the child bash.
  assert_fails "$label" bash -c 'cd "$1" || exit 125; shift; "$@"' sh "$dir" "$@"
}

t_done() {
  printf '%d assertions, %d failures\n' "$T_ASSERTIONS" "$T_FAILURES" >&2
  if [ "$T_FAILURES" -gt 0 ]; then
    exit 1
  fi
}
