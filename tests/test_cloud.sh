# Tests of scripts/lib-cloud.sh: ss_ant, export dir, lock-file reads, session facts, credential state.

canon() { (cd "$1" && pwd -P); }

test_ant_wrapper_closes_stdin() {
  load_lib
  stub_ant_default files.list - <<< '{}'
  local out
  out=$(printf 'a\nb\nc\n' | while read -r line; do ss_ant files list >/dev/null; echo "$line"; done)
  assert_eq 3 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  assert_eq 3 "$(stub_ant_count files.list)"
  assert_eq '' "$(stub_ant_stdin files.list 1)"
}

test_ant_body_passes_stdin() {
  load_lib
  printf 'body-text' | ss_ant_body beta:agents create >/dev/null
  assert_eq body-text "$(stub_ant_stdin beta:agents.create 1)"
}

test_ant_logs_failure_and_returns_code() {
  load_lib
  stub_ant_reply beta:agents.list - 7 <<< '{}'
  local rc=0
  ss_ant beta:agents list --max-items 1 >/dev/null || rc=$?
  assert_eq 7 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'ant-error cmd=beta:agents list rc=7'
}

test_ant_success_logs_nothing() {
  load_lib
  ss_ant beta:agents list >/dev/null
  assert_no_file "$SS_LOG"
}

# A sleeping stub with a limit of 1 second.
_ant_hung() {
  STUB_ANT_SLEEP=30 SS_ANT_TIMEOUT=1 ss_ant "$@" >/dev/null
}

# _watcher_count <pattern>: the processes whose command line holds "sleep <pattern>". A test
# names the watcher with a unique SS_ANT_TICK, and the stub with a unique sleep value.
_watcher_count() {
  ps -eo args | grep -c "[s]leep $1" || true
}

# _gone <pattern>: the count of "sleep <pattern>" processes after a wait of at most 5 seconds for 0.
# The watcher is a child of the call, but its last tick sleep can outlive it for one tick.
_gone() {
  local n=0
  while [ "$(_watcher_count "$1")" != 0 ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  _watcher_count "$1"
}

test_ant_timeout_returns_124_and_logs() {
  load_lib
  local rc=0
  _ant_hung beta:sessions retrieve --session-id s || rc=$?
  assert_eq 124 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'ant-timeout cmd=beta:sessions retrieve secs=1'
  assert_not_contains "$(cat "$SS_LOG")" ant-error
}

test_ant_fast_call_keeps_stdout_and_code() {
  load_lib
  echo '{"id":"x"}' | stub_ant_reply beta:sessions.retrieve - 3
  local out rc=0
  out=$(SS_ANT_TIMEOUT=30 ss_ant beta:sessions retrieve) || rc=$?
  assert_eq 3 "$rc"
  assert_eq '{"id":"x"}' "$out"
  assert_contains "$(cat "$SS_LOG")" 'ant-error cmd=beta:sessions retrieve rc=3'
  assert_not_contains "$(cat "$SS_LOG")" ant-timeout
}

test_ant_body_stdin_survives_the_limit() {
  load_lib
  SS_ANT_TIMEOUT=30 ss_ant_body beta:agents create <<< 'body-text' >/dev/null
  assert_eq body-text "$(stub_ant_stdin beta:agents.create 1)"
}

test_ant_watcher_is_gone_after_a_fast_call() {
  load_lib
  # The unique tick 1.7771 names the watcher sleep.
  SS_ANT_TICK=1.7771 ss_ant beta:agents list >/dev/null
  assert_eq 0 "$(_gone 1.7771)"
}

test_ant_watcher_is_gone_after_a_timeout() {
  load_lib
  STUB_ANT_SLEEP=30 SS_ANT_TIMEOUT=1 SS_ANT_TICK=1.7773 ss_ant beta:agents list >/dev/null || true
  assert_eq 0 "$(_gone 1.7773)"
}

test_ant_fast_failure_returns_at_once() {
  load_lib
  # ant exits 127 at once (as when it is not on PATH). No call may wait for the limit or a tick.
  local i start rc
  for i in $(seq 1 50); do
    echo '{}' | stub_ant_reply beta:agents.list - 127
    start=$(date +%s)
    rc=0
    out=$(ss_ant beta:agents list) || rc=$?
    assert_eq 127 "$rc"
    [ $(($(date +%s) - start)) -lt 2 ] || fail "call $i took 2 seconds or more"
  done
}

test_ant_timeout_kills_a_process_that_ignores_term() {
  load_lib
  local rc=0
  STUB_ANT_SLEEP=30 STUB_ANT_IGNORE_TERM=1 SS_ANT_TIMEOUT=1 SS_ANT_KILL_GRACE=1 \
    ss_ant beta:agents list >/dev/null || rc=$?
  assert_eq 124 "$rc"
}

test_ant_upload_and_apply_use_the_long_limit() {
  load_lib
  # A hung upload is still alive after the short limit. The long limit of 1 second ends it.
  local rc=0
  STUB_ANT_SLEEP=30 SS_ANT_TIMEOUT=60 SS_ANT_TIMEOUT_LONG=1 ss_ant files upload --file x >/dev/null || rc=$?
  assert_eq 124 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'ant-timeout cmd=files upload secs=1'
  rc=0
  STUB_ANT_SLEEP=30 SS_ANT_TIMEOUT=60 SS_ANT_TIMEOUT_LONG=1 ss_ant apply --yes >/dev/null || rc=$?
  assert_eq 124 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'ant-timeout cmd=apply --yes secs=1'
  rc=0
  STUB_ANT_SLEEP=30 SS_ANT_TIMEOUT=60 SS_ANT_TIMEOUT_LONG=1 ss_ant files download --file-id f >/dev/null || rc=$?
  assert_eq 124 "$rc"
}

# _signal_wrapper <signal> [ignore-term] [extra-script]: run ss_ant in its own shell, hang the stub
# ant, send the signal to the shell, and wait for it. The stub sleep value 7775 and the watcher tick
# 1.7774 name the processes. The wrapper must exit within the grace time plus 3 seconds.
# INT needs perl: a background job of a script ignores INT, and a shell cannot trap an ignored signal.
_signal_wrapper() {
  local sig="$1" ign="${2:-}" extra="${3:-}" p n=0 rc=0 start
  local script="$extra"'. "$REPO/scripts/lib.sh"; ss_ant beta:agents list'
  export STUB_ANT_SLEEP=7775 SS_ANT_TIMEOUT=7774 SS_ANT_TICK=1.7774 SS_ANT_KILL_GRACE=2
  [ -z "$ign" ] || export STUB_ANT_IGNORE_TERM=1
  if [ "$sig" = INT ]; then
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash -c "$script" &
  else
    bash -c "$script" &
  fi
  p=$!
  # Wait for the stub to log its start, with a limit of 10 seconds.
  while [ "$(stub_ant_count beta:agents.list)" = 0 ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  assert_eq 1 "$(stub_ant_count beta:agents.list)" 'the stub did not start'
  start=$(date +%s)
  kill -s "$sig" "$p"
  wait "$p" || rc=$?
  assert_eq $((128 + $(kill -l "$sig"))) "$rc" "exit code after $sig"
  [ $(($(date +%s) - start)) -le 5 ] || fail "the wrapper needed more than 5 seconds to stop after $sig"
  assert_eq 0 "$(_gone 1.7774)" "watcher after $sig"
  assert_eq 0 "$(_gone 7775)" "stub ant after $sig"
  assert_eq 0 "$(ps -eo args | grep -c '[t]ests/stub/ant')" "stub ant process after $sig"
}

test_ant_signal_term_stops_ant_and_watcher() { load_lib; _signal_wrapper TERM; }
test_ant_signal_hup_stops_ant_and_watcher() { load_lib; _signal_wrapper HUP; }
test_ant_signal_int_stops_ant_and_watcher() { load_lib; _signal_wrapper INT; }

test_ant_signal_kills_an_ant_that_ignores_term() {
  load_lib
  _signal_wrapper TERM ignore
}

test_ant_signal_ignores_other_children_of_the_shell() {
  load_lib
  # A long background child of the shell, as the event stream of the waiter. The shell must not wait for it.
  _signal_wrapper TERM '' 'sleep 7776 & trap "kill \$(jobs -p) 2>/dev/null" EXIT; '
  assert_eq 0 "$(_gone 7776)"
}

test_ant_signal_restores_the_trap_of_the_caller() {
  load_lib
  trap 'echo caller-int' INT
  ss_ant beta:agents list >/dev/null
  assert_contains "$(trap -p INT)" caller-int
}

test_ant_default_limits() {
  load_lib
  assert_eq 300 "$SS_ANT_TIMEOUT"
  assert_eq 1800 "$SS_ANT_TIMEOUT_LONG"
}

test_ant_list_adds_max_items() {
  load_lib
  ss_ant_list beta:agents list >/dev/null
  local argv
  argv=$(stub_ant_argv beta:agents.list 1)
  assert_eq '["--max-items","-1"]' "$(printf '%s' "$argv" | jq -c '[.[] | select(. == "--max-items" or . == "-1")]')"
  assert_eq jsonl "$(printf '%s' "$argv" | jq -r '.[index("--format") + 1]')"
  assert_eq -1 "$(printf '%s' "$argv" | jq -r '.[index("--max-items") + 1]')"
}

test_export_dir_stable_and_rel() {
  load_lib
  local a b
  a=$(ss_export_dir P j)
  b=$(ss_export_dir P j)
  assert_eq "$a" "$b"
  assert_eq "$(canon "$SS_EXPORT_ROOT")/P/j" "$a"
  [ -d "$a" ] || fail "export dir not created"
  local rel
  rel=$(ss_export_dir_rel P j)
  assert_eq "$a" "$(cd "$SS_STATE_DIR/P" && cd "$rel" && pwd -P)"
}

test_export_dir_path_with_space() {
  SS_EXPORT_ROOT="$HOME/my exports"
  load_lib
  local d
  d=$(ss_export_dir P j)
  assert_eq "$(canon "$HOME/my exports")/P/j" "$d"
  local rel
  rel=$(ss_export_dir_rel P j)
  assert_eq "$d" "$(cd "$SS_STATE_DIR/P" && cd "$rel" && pwd -P)"
}

# mk_lock <project-id> <job>: the spike lock file with <EXPORT> replaced.
mk_lock() {
  local rel
  rel=$(ss_export_dir_rel "$1" "$2")
  mkdir -p "$SS_STATE_DIR/$1"
  sed "s#<EXPORT>#$rel#g" "$(fixture lock-spike.json)" > "$(ss_lockfile "$1")"
}

test_lockfile_path() {
  load_lib
  assert_eq "$SS_STATE_DIR/P/claude-lock.json" "$(ss_lockfile P)"
}

test_lock_ids() {
  load_lib
  mk_lock -test-project testjob
  local j
  j=$(ss_lock_ids -test-project testjob)
  assert_eq agent_01TEST1 "$(printf '%s' "$j" | jq -r .lead)"
  assert_eq agent_01TEST2 "$(printf '%s' "$j" | jq -r .helpers.scribe)"
  assert_eq agent_01TEST3 "$(printf '%s' "$j" | jq -r .helpers.dream)"
  assert_eq env_01TEST1 "$(printf '%s' "$j" | jq -r .environment)"
  assert_eq memstore_01TEST1 "$(printf '%s' "$j" | jq -r .memory_store)"
  assert_eq vlt_01TEST1 "$(printf '%s' "$j" | jq -r .vault)"
  assert_eq 1 "$(printf '%s' "$j" | jq -r '.versions["src/scribe/agent.md"]')"
}

test_lock_ids_other_job_not_selected() {
  load_lib
  mk_lock -test-project testjob
  local j
  j=$(ss_lock_ids -test-project test)
  assert_eq null "$(printf '%s' "$j" | jq -c .lead)"
  assert_eq null "$(printf '%s' "$j" | jq -c .memory_store)"
  assert_eq null "$(printf '%s' "$j" | jq -c .vault)"
  assert_eq '{}' "$(printf '%s' "$j" | jq -c .helpers)"
}

test_lock_ids_no_lock_file() {
  load_lib
  local j
  j=$(ss_lock_ids P j)
  assert_eq null "$(printf '%s' "$j" | jq -c .lead)"
}

test_cost_and_budget() {
  load_lib
  local b i
  b=$(cat "$(fixture session-budget-reached.json)")
  i=$(cat "$(fixture session-idle.json)")
  ss_at_budget "$b"
  assert_eq 4 "$(ss_cost_cents "$b")"
  assert_exit 1 ss_at_budget "$i"
  assert_eq 2000 "$(ss_budget_cents "$i")"
  assert_eq 3 "$(ss_cost_cents "$i")"
  assert_eq idle "$(ss_session_status "$i")"
  assert_eq running "$(ss_session_status "$(cat "$(fixture session-running.json)")")"
}

test_session_json_retrieves() {
  load_lib
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  assert_eq idle "$(ss_session_status "$(ss_session_json sesn_01TEST1)")"
  assert_contains "$(stub_ant_argv beta:sessions.retrieve 1)" sesn_01TEST1
}

test_child_threads() {
  load_lib
  stub_ant_default beta:sessions:threads.list "$(fixture threads-s2.jsonl)"
  assert_eq 2 "$(ss_child_threads sesn_01TEST1)"
}

# An archived child thread does not count (dream -> Session lifecycle and rotation). The archived
# row has the form of a real row. Positive control: the two live child threads count.
test_child_threads_skips_archived() {
  load_lib
  {
    cat "$(fixture threads-s2.jsonl)"
    echo '{"id":"sthr_01TEST9","agent":{"name":"ss-test/helper"},"parent_thread_id":"sthr_01TEST1","status":"terminated","archived_at":"2026-12-09T10:12:47.333503Z"}'
  } | stub_ant_default beta:sessions:threads.list -
  assert_eq 2 "$(ss_child_threads sesn_01TEST1)"
}

# model_end <id> <input> <cache-creation> <cache-read>: one span.model_request_end event.
model_end() {
  printf '{"id":"%s","type":"span.model_request_end","model_usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":9}}\n' "$@"
}

# The context size is the sum of the three input fields of the last span.model_request_end.
test_thread_size_last_request() {
  load_lib
  { model_end sevt_01TEST1 10 20 30; echo '{"id":"sevt_01TEST2","type":"agent.message"}'
    model_end sevt_01TEST3 4 500 20000; echo '{"id":"sevt_01TEST4","type":"agent.message"}'; } |
    stub_ant_default beta:sessions:threads:events.list -
  assert_eq 20504 "$(ss_thread_size sesn_01TEST2 sthr_01TEST3)"
  assert_contains "$(stub_ant_argv beta:sessions:threads:events.list 1)" '"--thread-id","sthr_01TEST3"'
  assert_contains "$(stub_ant_argv beta:sessions:threads:events.list 1)" '"--session-id","sesn_01TEST2"'
}

# A thread with no model request has the size 0. A failed list is an error.
test_thread_size_empty_and_error() {
  load_lib
  echo '{"id":"sevt_01TEST1","type":"agent.message"}' | stub_ant_reply beta:sessions:threads:events.list -
  assert_eq 0 "$(ss_thread_size sesn_01TEST2 sthr_01TEST3)"
  echo '{"error":"overloaded"}' | stub_ant_reply beta:sessions:threads:events.list - 1
  assert_exit 1 ss_thread_size sesn_01TEST2 sthr_01TEST3
}

test_thread_archive_call() {
  load_lib
  ss_thread_archive sesn_01TEST2 sthr_01TEST3
  assert_eq 1 "$(stub_ant_count beta:sessions:threads.archive)"
  assert_contains "$(stub_ant_argv beta:sessions:threads.archive 1)" '"--session-id","sesn_01TEST2","--thread-id","sthr_01TEST3"'
}

test_events_lists_jsonl() {
  load_lib
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  assert_eq 144 "$(ss_events sesn_01TEST1 | wc -l | tr -d ' ')"
}

test_last_turn_failed_cases() {
  load_lib
  assert_exit 1 ss_last_turn_failed "$(fixture events-s2.jsonl)"
  assert_exit 0 ss_last_turn_failed "$(fixture events-s6.jsonl)"
}

# ev <file> <type>...: write events; "idle:<reason>" is a status_idle with that stop reason.
ev() {
  local f="$1" t
  shift
  : > "$f"
  for t in "$@"; do
    case "$t" in
      idle:*) printf '{"type":"session.status_idle","stop_reason":{"type":"%s"},"processed_at":"t"}\n' "${t#idle:}" >> "$f" ;;
      *) printf '{"type":"%s","processed_at":"t"}\n' "$t" >> "$f" ;;
    esac
  done
}

test_last_turn_failed_after_last_message_only() {
  load_lib
  local f="$HOME/ev.jsonl"
  # a failed idle before the last message does not count
  ev "$f" user.message idle:budget_reached user.message idle:end_turn
  assert_exit 1 ss_last_turn_failed "$f"
  # an ok idle before the last message does not hide a failed idle after it
  ev "$f" user.message idle:end_turn user.message idle:budget_reached
  assert_exit 0 ss_last_turn_failed "$f"
  # no idle after the last message: still running, never use an earlier failed idle
  ev "$f" user.message idle:budget_reached user.message agent.message
  assert_exit 1 ss_last_turn_failed "$f" running
  assert_exit 1 ss_last_turn_failed "$f"
  # no message and an empty file are not failed
  ev "$f" idle:budget_reached
  assert_exit 1 ss_last_turn_failed "$f"
  : > "$f"
  assert_exit 1 ss_last_turn_failed "$f"
}

test_last_turn_failed_session_error() {
  load_lib
  local f="$HOME/ev.jsonl"
  # an error before an ok idle does not count
  ev "$f" user.message session.error idle:end_turn
  assert_exit 1 ss_last_turn_failed "$f"
  assert_exit 1 ss_last_turn_failed "$f" idle
  # an error with no idle after it: failed when the status is not running
  ev "$f" user.message session.error
  assert_exit 0 ss_last_turn_failed "$f" idle
  assert_exit 0 ss_last_turn_failed "$f" terminated
  assert_exit 0 ss_last_turn_failed "$f"
  # the session keeps running after the error
  assert_exit 1 ss_last_turn_failed "$f" running
  # an error before the last message does not count
  ev "$f" user.message session.error user.message idle:end_turn
  assert_exit 1 ss_last_turn_failed "$f" idle
  # a failed idle fails the turn also with an error
  ev "$f" user.message session.error idle:budget_reached
  assert_exit 0 ss_last_turn_failed "$f" idle
}

test_all_processed() {
  load_lib
  assert_exit 0 ss_all_processed "$(fixture events-s2.jsonl)"
  local f="$HOME/ev.jsonl"
  echo '{"type":"user.message","processed_at":null}' > "$f"
  assert_exit 1 ss_all_processed "$f"
}

test_fingerprint_reads_list_only() {
  load_lib
  stub_ant_default beta:memory-stores:memories.list "$(fixture memories.jsonl)"
  local a b
  a=$(ss_store_fingerprint memstore_01TEST1)
  b=$(ss_store_fingerprint memstore_01TEST1)
  assert_eq "$a" "$b"
  assert_eq 64 "${#a}"
  assert_eq 2 "$(stub_ant_count beta:memory-stores:memories.list)"
  assert_eq 0 "$(stub_ant_count beta:memory-stores:memories.retrieve)"
  assert_not_contains "$(cat "$STUB_ANT_LOG")" '--view'
  assert_not_contains "$(cat "$STUB_ANT_LOG")" '--beta'
  assert_contains "$(stub_ant_argv beta:memory-stores:memories.list 1)" '"--path-prefix","/"'
}

test_fingerprint_changes_with_hash() {
  load_lib
  stub_ant_default beta:memory-stores:memories.list "$(fixture memories.jsonl)"
  local a b
  a=$(ss_store_fingerprint memstore_01TEST1)
  sed 's/"content_sha256":"da58/"content_sha256":"db58/' "$(fixture memories.jsonl)" > "$STUB_ANT_DIR/beta:memory-stores:memories.list.default"
  b=$(ss_store_fingerprint memstore_01TEST1)
  assert_ne "$a" "$b"
}

test_cred_state_cases() {
  load_lib
  local root="$HOME/r" dir
  mk_job "$root" jobA
  dir="$root/.claude/agents/jobA"
  # no service: applied
  assert_eq applied "$(ss_cred_state P jobA "$dir")"
  # one service, a vault in the lock file, an empty list: needs-credential
  mk_job "$root" jobB 'services:' '  - name: linear' '    hosts: [api.linear.app]'
  dir="$root/.claude/agents/jobB"
  mk_lock P jobB
  : > "$HOME/empty.jsonl"
  stub_ant_default beta:vaults:credentials.list "$HOME/empty.jsonl"
  assert_eq needs-credential "$(ss_cred_state P jobB "$dir")"
  assert_contains "$(stub_ant_argv beta:vaults:credentials.list 1)" '"--vault-id","vlt_01TEST1"'
  # the credential is set
  printf '{"id":"vcrd_01TEST1","display_name":"linear","type":"vault_credential"}\n' > "$HOME/set.jsonl"
  stub_ant_default beta:vaults:credentials.list "$HOME/set.jsonl"
  assert_eq applied "$(ss_cred_state P jobB "$dir")"
  # a credential of another service does not count
  printf '{"id":"vcrd_01TEST2","display_name":"other"}\n' > "$HOME/set.jsonl"
  stub_ant_default beta:vaults:credentials.list "$HOME/set.jsonl"
  assert_eq needs-credential "$(ss_cred_state P jobB "$dir")"
}

test_cred_state_no_vault_is_applied() {
  load_lib
  local root="$HOME/r"
  mk_job "$root" jobC 'services:' '  - name: linear' '    hosts: [api.linear.app]'
  assert_eq applied "$(ss_cred_state P jobC "$root/.claude/agents/jobC")"
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.list)"
}

test_cred_state_ant_failure_prints_nothing() {
  load_lib
  local root="$HOME/r" out rc=0
  mk_job "$root" jobB 'services:' '  - name: linear' '    hosts: [api.linear.app]'
  mk_lock P jobB
  stub_ant_reply beta:vaults:credentials.list - 5 <<< ''
  out=$(ss_cred_state P jobB "$root/.claude/agents/jobB") || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  # the same under pipefail set by the caller
  rc=0
  stub_ant_reply beta:vaults:credentials.list - 5 <<< ''
  out=$(set +o pipefail; ss_cred_state P jobB "$root/.claude/agents/jobB") || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
}

test_cred_state_unreadable_lead_prints_nothing() {
  load_lib
  local out rc=0
  mkdir -p "$HOME/x"
  printf -- '---\nno closing\n' > "$HOME/x/agent.md"
  out=$(ss_cred_state P j "$HOME/x") || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
}

test_fingerprint_ant_failure() {
  load_lib
  local out rc=0
  stub_ant_reply beta:memory-stores:memories.list - 5 <<< ''
  out=$(ss_store_fingerprint memstore_01TEST1) || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
}

test_cost_missing_path_is_error() {
  load_lib
  local rc=0 out
  out=$(ss_cost_cents '{"status":"idle"}') || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  rc=0
  out=$(ss_budget_cents '{"usage":{"list_cost":{"amount":"3"}}}') || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  rc=0
  ss_at_budget '{"usage":{"list_cost":{"amount":"3"}}}' || rc=$?
  assert_eq 2 "$rc"
  rc=0
  ss_at_budget '{"budget":{"max_list_cost":{"amount":"3"}}}' || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$(cat "$SS_LOG")" session-json-missing
}

test_store_by_name_finds_name_or_metadata() {
  load_lib
  {
    echo '{"id":"memstore_01TESTa","type":"memory_store","name":"cc-session-scribe/p/other","metadata":{},"archived_at":null}'
    echo '{"id":"memstore_01TESTb","type":"memory_store","name":"cc-session-scribe/p/j","metadata":{},"archived_at":"2026-11-01T00:00:00Z"}'
    echo '{"id":"memstore_01TESTc","type":"memory_store","name":"cc-session-scribe/p/j","metadata":{},"archived_at":null}'
  } | stub_ant_default beta:memory-stores.list -
  assert_eq memstore_01TESTc "$(ss_store_by_name p j)"
  echo '{"id":"memstore_01TESTd","type":"memory_store","name":"x","metadata":{"project":"p","job":"j"},"archived_at":null}' \
    | stub_ant_default beta:memory-stores.list -
  assert_eq memstore_01TESTd "$(ss_store_by_name p j)"
  # negative: no store of the pair prints nothing
  assert_eq '' "$(ss_store_by_name p k)"
}

test_store_by_name_list_error_fails() {
  load_lib
  stub_ant_reply beta:memory-stores.list - 1 <<< 'boom'
  assert_exit 1 ss_store_by_name p j
  # positive: the next call succeeds
  assert_exit 0 ss_store_by_name p j
}

# ss_export_key gives the key of ss_export_dir_rel and creates no dir.
test_export_key_matches_rel_and_creates_nothing() {
  load_lib
  local want
  want=$(ss_export_dir_rel P j)
  rm -rf "$SS_EXPORT_ROOT"
  assert_eq "$want" "$(ss_export_key P j)"
  assert_no_file "$SS_EXPORT_ROOT"
  assert_eq "$want" "$(ss_export_key P j)"
}

# A lock key starts with ./ or ../ (ant apply 2.14.0 refuses a bare key). An export root under
# the state dir of the project gives a path with no ../, so the key gets ./.
test_export_rel_under_state_dir_starts_dot() {
  SS_EXPORT_ROOT="$HOME/.cc-session-scribe/P/exp"
  load_lib
  assert_eq './exp/P/j' "$(ss_export_dir_rel P j)"
  assert_eq './exp/P/j' "$(ss_export_key P j)"
}

# Positive twin: the default form, outside the state dir, keeps its ../ start.
test_export_rel_outside_state_dir_starts_dotdot() {
  load_lib
  case "$(ss_export_dir_rel P j)" in ../*) ;; *) fail "no ../ start: $(ss_export_dir_rel P j)" ;; esac
  assert_eq "$(ss_export_dir_rel P j)" "$(ss_export_key P j)"
}

# The real platform ends an interrupted turn with session.status_idle end_turn (Task 25, E11).
# A user.interrupt after the last user.message makes the turn failed.
test_last_turn_failed_interrupt() {
  load_lib
  local f="$HOME/ev.jsonl"
  ev "$f" user.message agent.thread_message_sent user.interrupt idle:end_turn
  assert_exit 0 ss_last_turn_failed "$f" idle
  # an interrupt before the last message does not count
  ev "$f" user.message user.interrupt idle:end_turn user.message idle:end_turn
  assert_exit 1 ss_last_turn_failed "$f" idle
}

# Positive twin: the same turn with no interrupt is not failed.
test_last_turn_ok_without_interrupt() {
  load_lib
  local f="$HOME/ev.jsonl"
  ev "$f" user.message agent.thread_message_sent idle:end_turn
  assert_exit 1 ss_last_turn_failed "$f" idle
}

# --- An archived credential does not count (final fix wave item 20) ---

test_cred_state_ignores_archived_credential() {
  local root dir pid
  load_lib
  root="$HOME/r"
  mk_job "$root" jobB 'services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]'
  dir="$root/.claude/agents/jobB"
  pid=$(ss_encode "$(_ss_canon "$root")")
  mk_lockfile_for "$pid" jobB 1 vlt_01TEST1
  printf '{"id":"vcrd_01TEST1","display_name":"linear","archived_at":"2026-11-29T00:00:00Z"}\n' |
    stub_ant_default beta:vaults:credentials.list -
  assert_eq needs-credential "$(ss_cred_state "$pid" jobB "$dir")"
  # positive: a live credential counts
  printf '{"id":"vcrd_01TEST2","display_name":"linear","archived_at":null}\n' |
    stub_ant_default beta:vaults:credentials.list -
  assert_eq applied "$(ss_cred_state "$pid" jobB "$dir")"
}
