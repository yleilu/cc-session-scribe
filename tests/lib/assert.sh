# Assertions. Each failure prints to stderr and exits the test subshell with 1.

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  [ "$1" = "$2" ] || fail "${3:-assert_eq}: expected [$1] got [$2]"
}

assert_ne() {
  [ "$1" != "$2" ] || fail "${3:-assert_ne}: both are [$1]"
}

assert_contains() {
  case "$1" in
    *"$2"*) ;;
    *) fail "assert_contains: [$2] not found in [$1]" ;;
  esac
}

assert_not_contains() {
  case "$1" in
    *"$2"*) fail "assert_not_contains: [$2] found in [$1]" ;;
  esac
}

assert_file() {
  [ -f "$1" ] || fail "assert_file: no file $1"
}

# Fails when anything exists at the path, a dir or a broken link included.
assert_no_file() {
  if [ -e "$1" ] || [ -L "$1" ]; then fail "assert_no_file: $1 exists"; fi
}

assert_exit() {
  local want="$1" rc=0
  shift
  "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" = "$want" ] || fail "assert_exit: expected exit $want got $rc from: $*"
}

assert_lines() {
  local n
  n=$(wc -l < "$2" | tr -d ' ')
  [ "$n" = "$1" ] || fail "assert_lines: expected $1 lines in $2 got $n"
}
