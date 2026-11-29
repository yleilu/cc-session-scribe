#!/usr/bin/env bash
# Usage: tests/run.sh [file-regex] [name-regex]
# Runs each test_* function of each tests/test_<x>.sh whose <x> matches file-regex
# and whose name matches name-regex (both grep -E). Each test runs in its own
# subshell, in a sandbox HOME. Exit 0 when all pass, 1 when one fails, 2 on a guard.
set -u

# Saved before the sandbox changes HOME. An inherited value wins.
SS_REAL_HOME="${SS_REAL_HOME:-$HOME}"
export SS_REAL_HOME
REPO=$(cd "$(dirname "$0")/.." && pwd -P)
file_re="${1:-.}"
name_re="${2:-.}"
GUARD_RC=97

# The stubs must shadow the real tools. Check once, in the parent.
guard_stubs() {
  local t
  for t in ant launchctl crontab; do
    [ "$(command -v "$t" 2>/dev/null)" = "$REPO/tests/stub/$t" ] || {
      echo "run.sh: $t does not resolve to tests/stub/$t" >&2
      return 1
    }
  done
}

# Runs inside the per-test subshell.
sandbox_enter() {
  if [ -n "${SS_RUNNER_SELFTEST_HOME:-}" ]; then
    HOME="$SS_RUNNER_SELFTEST_HOME"
  else
    HOME=$(mktemp -d "${TMPDIR:-/tmp}/ss-test.XXXXXX") || exit $GUARD_RC
    SS_SANDBOX=$HOME
    trap 'rm -rf "$SS_SANDBOX"' EXIT
  fi
  if [ "$HOME" = "$SS_REAL_HOME" ]; then
    echo "run.sh: sandbox HOME equals the real HOME" >&2
    trap - EXIT
    exit $GUARD_RC
  fi
  export HOME
  PATH="$REPO/tests/stub:$PATH"
  export PATH
  guard_stubs || exit $GUARD_RC
  SS_TEST=1
  STUB_ANT_LOG="$HOME/.stub/ant.jsonl"
  STUB_ANT_DIR="$HOME/.stub/ant"
  SS_EXPORT_ROOT="$HOME/.export"
  SS_LIST_RETRY_SLEEP=0
  SS_POLL_SECS=0
  GIT_AUTHOR_NAME=test
  GIT_AUTHOR_EMAIL=test@example.invalid
  GIT_COMMITTER_NAME=test
  GIT_COMMITTER_EMAIL=test@example.invalid
  GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export SS_TEST REPO STUB_ANT_LOG STUB_ANT_DIR SS_EXPORT_ROOT SS_LIST_RETRY_SLEEP \
    SS_POLL_SECS GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME \
    GIT_COMMITTER_EMAIL GIT_CONFIG_GLOBAL
  unset ANTHROPIC_API_KEY ANTHROPIC_WORKSPACE_ID CLAUDE_PLUGIN_ROOT CC_SESSION_SCRIBE_DIR
  mkdir -p "$STUB_ANT_DIR"
  printf '[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n' > "$GIT_CONFIG_GLOBAL"
}

guard_stubs_parent() {
  local saved="$PATH"
  PATH="$REPO/tests/stub:$PATH"
  guard_stubs || exit 2
  PATH="$saved"
}
guard_stubs_parent

load_libs() {
  . "$REPO/tests/lib/assert.sh"
  . "$REPO/tests/lib/sandbox.sh"
}

failed=0
total=0
TESTS_DIR="${SS_TESTS_DIR:-$REPO/tests}"
for f in "$TESTS_DIR"/test_*.sh; do
  [ -e "$f" ] || continue
  base=$(basename "$f" .sh)
  x=${base#test_}
  printf '%s\n' "$x" | grep -Eq -- "$file_re" || continue
  decl=$( ( load_libs && . "$f" >/dev/null && declare -F ) 2>&1 ) || {
    echo "not ok $x:source"
    printf '%s\n' "$decl" | sed 's/^/# /'
    failed=$((failed + 1))
    total=$((total + 1))
    continue
  }
  fns=$(printf '%s\n' "$decl" | awk '{print $3}' | grep '^test_' | grep -E -- "$name_re")
  for fn in $fns; do
    total=$((total + 1))
    # No "||", "&&" or "if" around the test: each of them turns errexit off inside it.
    # The runner has no errexit, so the status is read on the next line.
    out=$( ( sandbox_enter; load_libs; . "$f"; set -e; "$fn" ) 2>&1 </dev/null )
    rc=$?
    if [ "$rc" = "$GUARD_RC" ]; then
      printf '%s\n' "$out" >&2
      exit 2
    fi
    if [ "$rc" = 0 ]; then
      echo "ok $x:$fn"
    else
      echo "not ok $x:$fn"
      printf '%s\n' "$out" | sed 's/^/# /'
      failed=$((failed + 1))
    fi
  done
done
echo "run.sh: $total run, $failed failed" >&2
[ "$total" -gt 0 ] || { echo "run.sh: the regexes select no test" >&2; exit 1; }
[ "$failed" = 0 ] || exit 1
