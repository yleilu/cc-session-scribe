# Tests of the test harness itself: runner, sandbox, stubs, assertions.

test_runner_isolates_home() {
  [ -z "${SS_HARNESS_PROBE:-}" ] || printf '%s' "$SS_REAL_HOME" > "$SS_HARNESS_PROBE"
  assert_ne "$SS_REAL_HOME" "$HOME" "HOME must differ from SS_REAL_HOME"
  assert_eq "$REPO/tests/stub/ant" "$(command -v ant)"
  assert_eq "$REPO/tests/stub/launchctl" "$(command -v launchctl)"
  assert_eq "$REPO/tests/stub/crontab" "$(command -v crontab)"
  assert_eq 1 "$SS_TEST"
  assert_eq "$HOME/.stub/ant.jsonl" "$STUB_ANT_LOG"
  assert_eq "$HOME/.gitconfig" "$GIT_CONFIG_GLOBAL"
  assert_eq "" "${ANTHROPIC_API_KEY:-}"
}

test_stub_records_argv_and_stdin() {
  printf body | ant beta:sessions create --format json >/dev/null
  assert_eq 1 "$(stub_ant_count beta:sessions.create)"
  assert_eq body "$(stub_ant_stdin beta:sessions.create 1)"
  assert_contains "$(stub_ant_argv beta:sessions.create 1)" '"--format"'
  # positive: a different key does not count
  assert_eq 0 "$(stub_ant_count files.upload)"
}

test_stub_queue_order_and_exit() {
  printf one > "$HOME/one"; printf two > "$HOME/two"
  stub_ant_reply files.upload "$HOME/one"
  stub_ant_reply files.upload "$HOME/two" 3
  local o1 o2 o3 rc2=0 rc3=0
  o1=$(ant files upload)
  o2=$(ant files upload) || rc2=$?
  o3=$(ant files upload) || rc3=$?
  assert_eq one "$o1"
  assert_eq two "$o2"
  assert_eq 3 "$rc2"
  assert_eq '{}' "$o3"
  assert_eq 0 "$rc3"
  assert_eq 3 "$(stub_ant_count files.upload)"
}

test_stub_consumes_stdin() {
  printf 'a\nb\nc\n' | while read -r line; do
    echo x >> "$HOME/loop"
    ant beta:sessions list >/dev/null
  done
  assert_lines 1 "$HOME/loop"
}

test_runner_refuses_real_home() {
  assert_exit 2 env SS_RUNNER_SELFTEST_HOME="$SS_REAL_HOME" bash "$REPO/tests/run.sh" harness
}

test_assert_no_file_on_dir() {
  mkdir "$HOME/d"
  if ( assert_no_file "$HOME/d" ) >/dev/null 2>&1; then
    fail "assert_no_file passed on an existing dir"
  fi
  # positive: it passes on a missing path
  assert_no_file "$HOME/missing"
}

test_runner_args_are_regexes() {
  local out
  out=$(bash "$REPO/tests/run.sh" 'harn.ss' 'stub_q.*' 2>/dev/null)
  assert_eq "ok harness:test_stub_queue_order_and_exit" "$out"
}

test_runner_keeps_inherited_real_home() {
  local probe="$HOME/probe"
  SS_HARNESS_PROBE="$probe" SS_REAL_HOME=/x/y bash "$REPO/tests/run.sh" '^harness$' 'isolates' >/dev/null 2>&1
  assert_eq /x/y "$(cat "$probe")"
}

test_run_suite_needs_ss_vm() {
  mkdir -p "$HOME/bin"
  printf '#!/bin/sh\necho "$@" >> "$HOME/rsync.log"\n' > "$HOME/bin/rsync"
  printf '#!/bin/sh\necho "$@" >> "$HOME/ssh.log"\nexit 7\n' > "$HOME/bin/ssh"
  chmod +x "$HOME/bin/rsync" "$HOME/bin/ssh"
  local err rc=0
  err=$(env -u SS_VM PATH="$HOME/bin:$PATH" bash "$REPO/tests/vm/run-suite.sh" 2>&1 >/dev/null) || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$err" 'set SS_VM'
  assert_no_file "$HOME/rsync.log"
  # positive: with SS_VM set, it syncs, then runs ssh with quoted args and returns its exit code
  mk_repo "$HOME/wt"
  mkdir -p "$HOME/wt/tests/vm"
  cp "$REPO/tests/vm/run-suite.sh" "$HOME/wt/tests/vm/"
  rc=0
  SS_VM=vmhost PATH="$HOME/bin:$PATH" bash "$HOME/wt/tests/vm/run-suite.sh" a 'b c' >/dev/null 2>&1 || rc=$?
  assert_eq 7 "$rc"
  assert_contains "$(cat "$HOME/rsync.log")" '-az --delete --exclude=.git'
  assert_contains "$(cat "$HOME/rsync.log")" "--filter=:- .gitignore"
  assert_contains "$(cat "$HOME/rsync.log")" 'vmhost:~/cc-session-scribe-dev/'
  assert_contains "$(cat "$HOME/ssh.log")" '"$sb" tests/run.sh a b\ c'
  assert_contains "$(cat "$HOME/ssh.log")" 'sb=$(command -v bash)'
  # SS_BASH names the bash of the runner. A local $HOME prefix becomes the remote $HOME.
  : > "$HOME/ssh.log"
  SS_BASH="$HOME/opt/bash-3.2/bin/bash" SS_VM=vmhost PATH="$HOME/bin:$PATH" bash "$HOME/wt/tests/vm/run-suite.sh" a >/dev/null 2>&1 || true
  assert_contains "$(cat "$HOME/ssh.log")" 'sb=$(command -v $HOME/opt/bash-3.2/bin/bash)'
}

test_stub_key_skips_global_flags() {
  ant --format json --beta managed-agents-2026-04-01 beta:sessions create >/dev/null
  assert_eq 1 "$(stub_ant_count beta:sessions.create)"
  ant files upload --format json >/dev/null
  assert_eq 1 "$(stub_ant_count files.upload)"
}

test_stub_beta_files_download_writes_output() {
  printf 'payload' > "$HOME/src"
  stub_ant_reply beta:files.download "$HOME/src"
  ant beta:files download file_01TEST1 --output "$HOME/out" >/dev/null
  assert_eq payload "$(cat "$HOME/out")"
}

test_runner_fails_on_zero_selected() {
  assert_exit 1 bash "$REPO/tests/run.sh" '^harness$' 'no_such_test_name'
  # positive: a selecting regex exits 0
  assert_exit 0 bash "$REPO/tests/run.sh" '^harness$' 'isolates'
}

test_runner_fails_on_unsourceable_file() {
  mkdir "$HOME/td"
  printf 'test_x() { :; }\nthis is not valid bash (\n' > "$HOME/td/test_broken.sh"
  local out rc=0
  out=$(SS_TESTS_DIR="$HOME/td" bash "$REPO/tests/run.sh" broken 2>/dev/null) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" 'not ok broken:source'
  # positive: a valid file in the same dir passes
  printf 'test_y() { :; }\n' > "$HOME/td/test_fine.sh"
  assert_eq 'ok fine:test_y' "$(SS_TESTS_DIR="$HOME/td" bash "$REPO/tests/run.sh" fine 2>/dev/null)"
}

test_stub_download_is_binary_safe() {
  printf 'a\0b\0\nc' > "$HOME/bin.dat"
  stub_ant_reply files.download "$HOME/bin.dat"
  stub_ant_reply beta:files.download "$HOME/bin.dat"
  ant files download --file-id file_01TEST1 --output "$HOME/o1" >/dev/null
  ant beta:files download --file-id file_01TEST1 --output "$HOME/o2" >/dev/null
  cmp "$HOME/bin.dat" "$HOME/o1"
  cmp "$HOME/bin.dat" "$HOME/o2"
}

test_runner_errexit_is_on_in_a_test() {
  mkdir "$HOME/td"
  printf 'test_bare() { false; echo reached > "$HOME/reached"; }\ntest_ok() { true; }\n' > "$HOME/td/test_ee.sh"
  local out rc=0
  out=$(SS_TESTS_DIR="$HOME/td" bash "$REPO/tests/run.sh" ee 2>/dev/null) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" 'not ok ee:test_bare'
  # positive: the passing test in the same file is ok
  assert_contains "$out" 'ok ee:test_ok'
}

# The real ant apply 2.14.0 refuses a lock key that does not start with ./, ../ or https://.
test_stub_apply_refuses_bare_lock_key() {
  printf '{"version":1,"resources":{"src/agent.md":{"kind":"agent","id":"agent_01TEST1"}}}\n' > "$HOME/lock.json"
  local rc=0 err
  err=$(ant apply --dry-run --lock-file "$HOME/lock.json" src/agent.md 2>&1 >/dev/null) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$err" 'entry "src/agent.md": resource keys start with ./, ../ or https://'
}

# Positive twin: keys in the ./ and ../ forms pass to the reply.
test_stub_apply_accepts_relative_lock_keys() {
  printf '{"version":1,"resources":{"./src/agent.md":{"kind":"agent","id":"agent_01TEST1"},"../x/src/agent.md":{"kind":"agent","id":"agent_01TEST2"}}}\n' > "$HOME/lock.json"
  stub_ant_default apply "$(fixture apply-dry-run-unchanged.txt)"
  local out
  out=$(ant apply --dry-run --lock-file "$HOME/lock.json" src/agent.md)
  assert_contains "$out" 'unchanged'
}
