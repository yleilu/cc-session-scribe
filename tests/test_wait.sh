# Tests of scripts/wait: the wait for the idle turn, the deny, the log lines, the bound, the
# collect under the sender lock, the advance warning, the next batch and the compaction rule.

wait_r() { "$REPO/scripts/wait" "$PID" "$HOME/r" j sesn_01TEST2 "$@"; }
log_text() { cat "$SS_LOG" 2>/dev/null || true; }
list_calls() { stub_ant_count beta:files.list; }
event_lists() { stub_ant_count beta:sessions:events.list; }
# events_plus <fixture> <json>...: the fixture with each JSON event added at the end.
events_plus() {
  local f
  f=$(fixture "$1")
  shift
  cat "$f"
  printf '%s\n' "$@"
}
# no_stream: the stream sees no event, so the merged events are the list.
no_stream() { stub_ant_default beta:sessions:events.stream - < /dev/null; }
ERROR_EVENT='{"error":{"message":"vault credential invalid","type":"unknown_error"},"id":"sevt_01TEST901","processed_at":"2026-11-28T17:00:00.000000Z","type":"session.error"}'

test_wait_collects_at_idle() {
  setup_wait
  wait_r dream - 0
  assert_eq 1 "$(list_calls)"
  assert_contains "$(log_text)" 'turn status=idle stop_reason=end_turn'
  assert_not_contains "$(log_text)" session-error
  assert_not_contains "$(log_text)" budget-reached
  assert_eq 0 "$(stub_ant_count beta:sessions:events.send)"
  assert_eq 1 "$(stub_ant_count beta:sessions:events.stream)"
}

test_wait_waits_for_unprocessed() {
  setup_wait
  no_stream
  stub_ant_reply beta:sessions:events.list "$(fixture events-unprocessed.jsonl)"
  wait_r dream - 0
  assert_eq 2 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
}

test_wait_denies_requires_action() {
  local ev
  setup_wait
  no_stream
  stub_ant_reply beta:sessions:events.list "$(fixture events-requires-action.jsonl)"
  wait_r dream - 0
  assert_eq 1 "$(stub_ant_count beta:sessions:events.send)"
  ev=$(stub_ant_argv beta:sessions:events.send 1 | jq -r 'index("--event") as $i | .[$i + 1]')
  assert_contains "$ev" 'type: user.tool_confirmation'
  assert_contains "$ev" 'tool_use_id: sevt_01TEST213'
  assert_contains "$ev" 'result: deny'
  assert_eq '"sesn_01TEST2"' "$(stub_ant_argv beta:sessions:events.send 1 | jq -c 'index("--session-id") as $i | .[$i + 1]')"
  # The wait went on after the deny, and the next idle turn was collected.
  assert_eq 2 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
}

test_wait_logs_errors() {
  setup_wait
  no_stream
  events_plus events-s2.jsonl "$ERROR_EVENT" | stub_ant_default beta:sessions:events.list -
  wait_r dream - 0
  assert_contains "$(log_text)" 'session-error message=vault credential invalid'
  assert_eq 1 "$(list_calls)"
}

test_wait_merges_stream_events() {
  setup_wait
  events_plus events-s2.jsonl "$ERROR_EVENT" | stub_ant_default beta:sessions:events.stream -
  wait_r dream - 0
  assert_contains "$(log_text)" 'session-error message=vault credential invalid'
  assert_eq 1 "$(grep -c session-error "$SS_LOG")"
}

test_wait_logs_budget_reached() {
  setup_wait
  no_stream
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  wait_r dream - 0
  assert_contains "$(log_text)" 'turn status=idle stop_reason=budget_reached'
  assert_contains "$(log_text)" budget-reached
}

test_wait_bound() {
  setup_wait
  no_stream
  SS_WAIT_BOUND_SECS=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-running.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-unprocessed.jsonl)"
  wait_r dream - 0
  assert_contains "$(log_text)" 'wait-bound status=running'
  assert_not_contains "$(log_text)" 'turn status='
  assert_eq 0 "$(list_calls)"
}

test_wait_rescheduled_keeps_waiting() {
  setup_wait
  no_stream
  events_plus events-s2.jsonl '{"id":"sevt_01TEST902","processed_at":"2026-11-28T17:00:01.000000Z","type":"session.status_rescheduled"}' |
    stub_ant_reply beta:sessions:events.list -
  wait_r dream - 0
  assert_eq 2 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
}

test_wait_terminated_ends_wait() {
  setup_wait
  no_stream
  jq -c '.status = "terminated"' "$(fixture session-idle.json)" | stub_ant_default beta:sessions.retrieve -
  stub_ant_default beta:sessions:events.list "$(fixture events-unprocessed.jsonl)"
  wait_r dream - 0
  assert_contains "$(log_text)" 'turn status=terminated'
  assert_eq 1 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
}

test_wait_waits_for_sender_lock() {
  setup_wait
  hold_lock "send.$PID.j" 2
  wait_r dream - 0
  assert_eq 1 "$(list_calls)"
  assert_no_file "$SS_LOCKS_DIR/send.$PID.j"
}

# The lock wait has no bound: the holder keeps the lock longer than SS_WAIT_BOUND_SECS, and the
# waiter still collects after the release (overview -> Locks).
test_wait_lock_wait_outlasts_bound() {
  setup_wait
  SS_WAIT_BOUND_SECS=1
  hold_lock "send.$PID.j" 3
  wait_r dream - 0
  assert_eq 1 "$(list_calls)"
  assert_not_contains "$(log_text)" wait-skip
}

# A stale idle status of the retrieve, with only session.status_running after the processed
# message, is not the end of the turn. The idle of the earlier turn does not count.
test_wait_stale_idle_keeps_waiting() {
  setup_wait
  no_stream
  printf '%s\n' \
    '{"id":"sevt_01TEST220","processed_at":"2026-11-28T21:29:00.000000Z","stop_reason":{"type":"end_turn"},"type":"session.status_idle"}' \
    '{"content":[{"text":"phase: dream","type":"text"}],"id":"sevt_01TEST221","processed_at":"2026-11-28T21:30:00.100000Z","type":"user.message"}' \
    '{"id":"sevt_01TEST222","processed_at":"2026-11-28T21:30:00.200000Z","type":"session.status_running"}' |
    stub_ant_reply beta:sessions:events.list -
  wait_r dream - 0
  assert_eq 2 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
  assert_contains "$(log_text)" 'turn status=idle stop_reason=end_turn'
}

test_wait_failed_first_list_keeps_waiting() {
  setup_wait
  no_stream
  stub_ant_reply beta:sessions:events.list - 1 <<< '{"error":"overloaded"}'
  wait_r dream - 0
  assert_eq 2 "$(event_lists)"
  assert_eq 1 "$(list_calls)"
}

test_wait_error_message_one_line() {
  setup_wait
  no_stream
  events_plus events-s2.jsonl '{"error":{"message":"line one\nline two","type":"unknown_error"},"id":"sevt_01TEST903","processed_at":"2026-11-28T17:00:00.000000Z","type":"session.error"}' |
    stub_ant_default beta:sessions:events.list -
  wait_r dream - 0
  assert_contains "$(log_text)" 'session-error message=line one line two'
  assert_eq 1 "$(grep -c session-error "$SS_LOG")"
}

test_wait_advance_warning() {
  local fp
  setup_wait
  stub_ant_default beta:memory-stores:memories.list "$(fixture memories.jsonl)"
  fp=$(ss_store_fingerprint memstore_01TEST1)
  wait_r scribe "$fp" 0
  assert_contains "$(log_text)" 'WARN advance'
  assert_eq 0 "$(stub_ant_count beta:memory-stores:memories.retrieve)"
  assert_eq 2 "$(stub_ant_count beta:memory-stores:memories.list)"
}

test_wait_no_warning_when_store_changed() {
  setup_wait
  stub_ant_default beta:memory-stores:memories.list "$(fixture memories.jsonl)"
  wait_r scribe 0000000000000000000000000000000000000000000000000000000000000000 0
  assert_not_contains "$(log_text)" 'WARN advance'
  assert_eq 1 "$(stub_ant_count beta:memory-stores:memories.list)"
  # A send with no fingerprint (no upload, or a dream) makes no store list call.
  wait_r scribe - 0
  assert_eq 1 "$(stub_ant_count beta:memory-stores:memories.list)"
}

# attach_one: one attached upload of sesn_01TEST2 in the manifest.
attach_one() {
  ss_manifest_add "$PID" j up s1/s1.jsonl.part-0 10 h1 file_01TEST7 file_01TESTc1 sesrsc_01TEST1 sesn_01TEST2 attached
}

test_wait_forks_next_batch() {
  setup_wait
  attach_one
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  wait_r dream - 1
  wait_for_path "$HOME/.stub/send.log"
  assert_eq "$HOME/r j scribe --continue" "$(cat "$HOME/.stub/send.log")"
  assert_eq empty "$(cat "$HOME/.stub/send.stdin")"
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
}

test_wait_no_fork_without_more_or_freed_slots() {
  setup_wait
  attach_one
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  # more=0: the release frees a slot, but the sync list has nothing left.
  wait_r dream - 0
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
  # more=1: no attached upload is left, so no slot is freed.
  wait_r dream - 1
  assert_no_file "$HOME/.stub/send.log"
}

test_wait_month_boundary() {
  local next
  setup_wait
  ss_jobs_set "$PID" j last-cost=0
  next=$(date_epoch_next_month)
  SS_FAKE_NOW=$next
  export SS_FAKE_NOW
  wait_r dream - 0
  assert_eq 3 "$(ss_ledger_sum "$(ss_epoch_fmt "$next" %Y-%m)" "$PID" j)"
  assert_eq 0 "$(ss_ledger_sum "$(ss_epoch_fmt $((next - 86400)) %Y-%m)" "$PID" j)"
  assert_eq 00:00:10 "$(ss_epoch_fmt "$next" %H:%M:%S)"
  assert_eq 01 "$(ss_epoch_fmt "$next" %d)"
}

test_wait_rotated_session_writes_no_cost() {
  setup_wait
  ss_jobs_set "$PID" j session-id=sesn_01TEST9 last-cost=0
  wait_r dream - 0
  assert_eq 0 "$(ss_ledger_sum "$(ss_month)" "$PID" j)"
  assert_eq 1 "$(list_calls)"
}

test_wait_writeback_error_to_notice() {
  local n
  setup_wait
  n="$SS_STATE_DIR/$PID/j/notice"
  jq -c 'if .downloadable then .filename = "other--x.md" else . end' "$(fixture files-scope-journal.jsonl)" |
    stub_ant_default beta:files.list -
  wait_r dream - 0
  assert_file "$n"
  assert_lines 1 "$n"
  assert_contains "$(cat "$n")" 'other--x.md'
}

test_no_compaction_field() {
  local args before
  setup_wait
  mk_job_files "$JD" 'compact-after-dream: true' 'compact-at: 50%'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "compaction keys"
  # the dream send has no unread content: a scribe send carried the transcript
  "$REPO/scripts/send" "$HOME/r" j scribe
  rm -f "$HOME/.stub/wait.log" "$STUB_ANT_LOG"
  "$REPO/scripts/send" "$HOME/r" j dream
  wait_for_path "$HOME/.stub/wait.log"
  args=$(cat "$HOME/.stub/wait.log")
  before=$(list_calls)
  # shellcheck disable=SC2086
  "$REPO/scripts/wait" $args
  # Positive control: the dream turn went out and was collected.
  assert_eq 1 "$(stub_ant_count beta:sessions:events.send)"
  assert_eq $((before + 1)) "$(list_calls)"
  assert_eq 0 "$(stub_ant_count beta:sessions:threads.archive)"
  assert_eq 0 "$(jq -r '.key, .argv[]' "$STUB_ANT_LOG" | grep -ci compact)"
  assert_not_contains "$(stub_ant_argv beta:sessions:events.send 1)" compact
}

# stub_open_stream: a wrapper first on PATH keeps the event stream open, the same as the real
# ant. It writes its PID to $HOME/.stub/stream.pid.
stub_open_stream() {
  mkdir -p "$HOME/.stub/bin"
  cat > "$HOME/.stub/bin/ant" <<'EOS'
#!/usr/bin/env bash
case " $* " in *" beta:sessions:events stream "*)
  echo $$ > "$HOME/.stub/stream.pid"
  exec sleep 60 ;;
esac
exec "$REPO/tests/stub/ant" "$@"
EOS
  chmod +x "$HOME/.stub/bin/ant"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

# assert_dead <pid>: the process ends within 2 s (40 tries of 0.05 s).
assert_dead() {
  local n=0
  while kill -0 "$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -gt 40 ]; then kill "$1"; fail "the stream process $1 is still open"; fi
    sleep 0.05
  done
}

test_wait_kills_stream() {
  local p
  setup_wait
  stub_open_stream
  wait_r dream - 0
  wait_for_path "$HOME/.stub/stream.pid"
  p=$(cat "$HOME/.stub/stream.pid")
  assert_dead "$p"
  assert_eq 1 "$(list_calls)"
  # The stop of the stream is normal, so it logs no ant error.
  assert_not_contains "$(log_text)" ant-error
}

test_wait_bound_kills_stream() {
  local p
  setup_wait
  stub_open_stream
  SS_WAIT_BOUND_SECS=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-running.json)"
  wait_r dream - 0
  wait_for_path "$HOME/.stub/stream.pid"
  p=$(cat "$HOME/.stub/stream.pid")
  assert_dead "$p"
  assert_contains "$(log_text)" 'wait-bound status=running'
}

# --- The lock loop sleeps between failed takes (final fix wave item 12) ---

test_wait_lock_loop_sleeps() {
  local w="$HOME/.stub/bin/sleep" p
  setup_wait
  mkdir -p "$HOME/.stub/bin"
  printf '#!/bin/sh\necho "$1" >> "$HOME/.stub/sleep.log"\nexec /bin/sleep "$@"\n' > "$w"
  chmod +x "$w"
  # a file at the locks dir makes each lock take fail at once
  rm -rf "$SS_LOCKS_DIR"
  : > "$SS_LOCKS_DIR"
  PATH="$HOME/.stub/bin:$PATH" SS_POLL_SECS=0.2 "$REPO/scripts/wait" "$PID" "$HOME/r" j sesn_01TEST2 dream - 0 &
  p=$!
  wait_for_path "$HOME/.stub/sleep.log"
  n=0
  while [ "$(grep -c '^0.2$' "$HOME/.stub/sleep.log")" -lt 2 ]; do
    n=$((n + 1)); [ "$n" -le 100 ] || break; /bin/sleep 0.05
  done
  kill "$p" 2>/dev/null || true
  wait "$p" 2>/dev/null || true
  [ "$(grep -c '^0.2$' "$HOME/.stub/sleep.log")" -ge 2 ] || fail "the lock loop did not sleep"
  assert_eq 1 "$(stub_ant_count beta:sessions.retrieve)"
}

# --- The dream that follows a flush (dream -> The flush) ---

# rec_send: the sends that the waiter forks go to record-send.
rec_send() {
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
}
# log_line <text>: the number of the first log line that holds the text, else 0.
log_line() { grep -nF -- "$1" "$SS_LOG" | head -n 1 | cut -d: -f1 | grep . || echo 0; }

# After the scribe turn is done and collected, the waiter starts the dream send one time. The
# chained send has --after-flush, so it never flushes again.
test_wait_then_dream_after_turn() {
  setup_wait
  rec_send
  wait_r scribe - 0 --then-dream
  wait_for_path "$HOME/.stub/send.log"
  assert_eq "$HOME/r j dream --after-flush" "$(cat "$HOME/.stub/send.log")"
  assert_eq empty "$(cat "$HOME/.stub/send.stdin")"
  assert_eq 1 "$(list_calls)"
  assert_contains "$(log_text)" 'dream-chain after=done'
  # the order: the turn, then the collect, then the dream
  [ "$(log_line 'turn status=idle')" -gt 0 ] || fail "no turn line"
  [ "$(log_line 'turn status=idle')" -lt "$(log_line dream-chain)" ] || fail "the dream starts before the turn line"
  assert_eq 0 "$(stub_ant_count beta:sessions:events.send)"
}

# With no marker, the waiter starts no dream. Positive twin: test_wait_then_dream_after_turn.
test_wait_no_marker_no_dream() {
  setup_wait
  rec_send
  wait_r scribe - 0
  assert_no_file "$HOME/.stub/send.log"
  assert_not_contains "$(log_text)" dream-chain
}

# An on-demand dream keeps its trigger and its note on the chained send.
test_wait_then_dream_keeps_trigger_and_note() {
  setup_wait
  rec_send
  wait_r scribe - 0 --then-dream --trigger on-demand --note 'a b'
  wait_for_path "$HOME/.stub/send.log"
  assert_eq "$HOME/r j dream --after-flush --trigger on-demand --note a b" "$(cat "$HOME/.stub/send.log")"
}

# A failed scribe turn still gets its dream, one time, with a log line.
test_wait_then_dream_after_failed_turn() {
  setup_wait
  no_stream
  rec_send
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  wait_r scribe - 0 --then-dream
  wait_for_path "$HOME/.stub/send.log"
  assert_eq 1 "$(wc -l < "$HOME/.stub/send.log" | tr -d ' ')"
  assert_contains "$(log_text)" 'dream-chain after=failed'
}

# At the bound, the waiter collects nothing, but it still starts the dream one time.
test_wait_then_dream_at_bound() {
  setup_wait
  no_stream
  rec_send
  SS_WAIT_BOUND_SECS=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-running.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-unprocessed.jsonl)"
  wait_r scribe - 0 --then-dream
  wait_for_path "$HOME/.stub/send.log"
  assert_eq "$HOME/r j dream --after-flush" "$(cat "$HOME/.stub/send.log")"
  assert_contains "$(log_text)" 'wait-bound status=running'
  assert_contains "$(log_text)" 'dream-chain after=bound'
  assert_eq 0 "$(list_calls)"
}

# A session that is gone still gets its dream. The dream send then rotates.
test_wait_then_dream_when_session_gone() {
  setup_wait
  no_stream
  rec_send
  # the real ant writes the error to stderr: a wrapper first on PATH does the same
  mkdir -p "$HOME/.stub/bin"
  cat > "$HOME/.stub/bin/ant" <<'EOS'
#!/usr/bin/env bash
case " $* " in *" beta:sessions retrieve "*)
  echo 'Error: 404 {"type":"error","error":{"type":"not_found_error"}}' >&2
  exit 1 ;;
esac
exec "$REPO/tests/stub/ant" "$@"
EOS
  chmod +x "$HOME/.stub/bin/ant"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
  wait_r scribe - 0 --then-dream
  wait_for_path "$HOME/.stub/send.log"
  assert_contains "$(log_text)" 'reason=session-gone'
  assert_contains "$(log_text)" 'dream-chain after=session-gone'
}

# With more batches, the dream send takes the place of the next scribe batch: the dream send
# uploads the next batch itself. So only one send follows.
test_wait_then_dream_replaces_next_batch() {
  setup_wait
  attach_one
  rec_send
  wait_r scribe - 1 --then-dream
  wait_for_path "$HOME/.stub/send.log"
  assert_eq "$HOME/r j dream --after-flush" "$(cat "$HOME/.stub/send.log")"
  assert_not_contains "$(log_text)" next-batch
}

# The waiter does not wait for the chained send. The send outlives the waiter, as under launchd
# with AbandonProcessGroup.
test_wait_chained_send_outlives_waiter() {
  setup_wait
  cat > "$HOME/slow-send" <<'EOS'
#!/usr/bin/env bash
: > "$HOME/send.started"
until [ -f "$HOME/send.release" ]; do sleep 0.05; done
: > "$HOME/send.done"
EOS
  chmod +x "$HOME/slow-send"
  SS_SEND_CMD="$HOME/slow-send"
  export SS_SEND_CMD
  wait_r scribe - 0 --then-dream
  wait_for_path "$HOME/send.started"
  assert_no_file "$HOME/send.done"
  : > "$HOME/send.release"
  wait_for_path "$HOME/send.done"
}

# A bad extra argument is a usage error.
test_wait_rejects_bad_extra_argument() {
  local rc=0
  setup_wait
  wait_r scribe - 0 --then-dreams 2>/dev/null || rc=$?
  assert_eq 2 "$rc"
}
