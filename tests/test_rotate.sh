# Tests of ss_rotate and ss_rotate_locked in scripts/lib-rotate.sh.

J=daily-journal

sid_now() { ss_jobs_get "$CP" "$J" | cut -f5; }
cost_now() { ss_jobs_get "$CP" "$J" | cut -f6; }
log_text() { cat "$SS_LOG"; }
# call_keys: the key of each ant call, one per line.
call_keys() { jq -sr '.[].key' "$STUB_ANT_LOG"; }

# add_up <resource-id>: one attached upload of sesn_01TEST2.
add_up() {
  ss_manifest_add "$CP" "$J" up "$HOME/$1" 10 h1 "file_$1" "copy_$1" "$1" sesn_01TEST2 attached
}

test_rotate_waits_then_collects_then_clears() {
  setup_collect
  stub_ant_reply beta:sessions.retrieve "$(fixture session-running.json)"
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_eq '' "$(sid_now)"
  assert_eq '' "$(cost_now)"
  assert_contains "$(log_text)" 'reason=idle'
  assert_contains "$(log_text)" 'waited='
  # the running poll, the idle poll and the cost read of the collect
  [ "$(stub_ant_count beta:sessions.retrieve)" -ge 3 ]
  assert_eq 1 "$(awk -F'\t' '$1 == "down"' "$(ss_manifest "$CP" "$J")" | wc -l | tr -d ' ')"
  assert_file "$CR/daily-journal/2026-11-29.md"
}

test_rotate_terminated_no_wait() {
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'reason=terminated'
  # one retrieve for the wait, one for the cost of the collect
  assert_eq 2 "$(stub_ant_count beta:sessions.retrieve)"
  assert_eq '' "$(sid_now)"
}

test_rotate_error_ends_wait() {
  setup_collect
  {
    echo '{"type":"user.message","id":"sevt_01E1","processed_at":null,"content":[]}'
    echo '{"type":"session.error","id":"sevt_01E2","processed_at":"2026-11-29T00:00:00Z"}'
  } | stub_ant_default beta:sessions:events.list -
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'reason=error'
  assert_eq '' "$(sid_now)"
}

test_rotate_unprocessed_without_error_keeps_waiting() {
  setup_collect
  echo '{"type":"user.message","id":"sevt_01E1","processed_at":null,"content":[]}' \
    | stub_ant_default beta:sessions:events.list -
  SS_WAIT_BOUND_SECS=1 ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'reason=bound'
}

test_rotate_bound_warns() {
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-running.json)"
  SS_WAIT_BOUND_SECS=1 ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'may be missed'
  assert_contains "$(log_text)" 'reason=bound'
  assert_eq '' "$(sid_now)"
}

test_rotate_deletes_each_attached() {
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  echo '{"type":"user.message","id":"sevt_01E1","processed_at":null,"content":[]}' \
    | stub_ant_default beta:sessions:events.list -
  add_up sesrsc_01A
  add_up sesrsc_01B
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_eq 2 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq '' "$(awk -F'\t' '$1 == "up" && $9 == "attached"' "$(ss_manifest "$CP" "$J")")"
}

test_rotate_never_archives() {
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  add_up sesrsc_01A
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" ' rotate waited='
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq 0 "$(call_keys | grep -c archive || true)"
  assert_eq 0 "$(stub_ant_count beta:sessions.delete)"
  assert_eq 0 "$(stub_ant_count sessions.delete)"
}

test_rotate_locked_waits_for_lock() {
  setup_collect
  hold_lock "send.$CP.$J" 1
  ss_rotate_locked "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" ' rotate waited='
  assert_eq '' "$(sid_now)"
  assert_eq no "$(ss_lock_held "send.$CP.$J" && echo yes || echo no)"
}

test_rotate_locked_gives_up_at_bound() {
  setup_collect
  hold_lock "send.$CP.$J" 3
  local rc=0
  SS_WAIT_BOUND_SECS=1 ss_rotate_locked "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(log_text)" 'rotate-skip reason=sender-lock'
  assert_eq sesn_01TEST2 "$(sid_now)"
}

test_rotate_defers_on_collect_ant_error() {
  setup_collect
  echo 1 > "$STUB_ANT_DIR/beta:files.list.default.exit"
  local rc=0
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$(log_text)" 'rotate-deferred reason=collect-failed'
  assert_eq sesn_01TEST2 "$(sid_now)"
}

test_rotate_defers_on_release_ant_error() {
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  add_up sesrsc_01A
  echo '{}' | stub_ant_default beta:sessions:resources.delete -
  echo 1 > "$STUB_ANT_DIR/beta:sessions:resources.delete.default.exit"
  local rc=0
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$(log_text)" 'rotate-deferred reason=release-failed'
  assert_eq sesn_01TEST2 "$(sid_now)"
}

test_rotate_clears_after_write_back_error() {
  setup_collect
  mkdir -p "$CR"
  printf 'x' > "$CR/daily-journal"   # a file where the copy needs a directory
  local rc=0
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 3 "$rc"
  assert_not_contains "$(log_text)" 'rotate-deferred'
  assert_contains "$(log_text)" ' rotate waited='
  assert_eq '' "$(sid_now)"
  assert_file "$SS_STATE_DIR/$CP/$J/notice"
}

test_rotate_error_while_running_keeps_waiting() {
  setup_collect
  stub_ant_reply beta:sessions.retrieve "$(fixture session-running.json)"
  stub_ant_reply beta:sessions.retrieve "$(fixture session-running.json)"
  {
    echo '{"type":"user.message","id":"sevt_01E1","processed_at":"2026-11-29T00:00:00Z","content":[]}'
    echo '{"type":"session.error","id":"sevt_01E2","processed_at":"2026-11-29T00:00:01Z"}'
  } | stub_ant_default beta:sessions:events.list -
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'reason=idle'
  # two running polls, the idle poll and the cost read
  [ "$(stub_ant_count beta:sessions.retrieve)" -ge 4 ]
}

test_rotate_not_found_counts_as_terminated() {
  setup_collect
  echo '{"type":"error","error":{"type":"not_found_error","message":"Session not found"}}' \
    | stub_ant_default beta:sessions.retrieve -
  echo 1 > "$STUB_ANT_DIR/beta:sessions.retrieve.default.exit"
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2
  assert_contains "$(log_text)" 'reason=terminated'
  assert_eq '' "$(sid_now)"
  assert_eq 1 "$(stub_ant_count beta:sessions.retrieve)"
}

test_rotate_retrieve_failure_defers_at_once() {
  setup_collect
  echo '{"type":"error","error":{"type":"api_error"}}' | stub_ant_default beta:sessions.retrieve -
  echo 1 > "$STUB_ANT_DIR/beta:sessions.retrieve.default.exit"
  local rc=0
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$(log_text)" 'rotate-deferred reason=retrieve-failed'
  assert_eq sesn_01TEST2 "$(sid_now)"
  assert_eq 1 "$(stub_ant_count beta:sessions.retrieve)"
}

test_rotate_locked_returns_the_rotate_exit() {
  setup_collect
  echo 1 > "$STUB_ANT_DIR/beta:files.list.default.exit"
  local rc=0
  ss_rotate_locked "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 2 "$rc"
  assert_eq no "$(ss_lock_held "send.$CP.$J" && echo yes || echo no)"
}

# --- The deferral cap (final fix wave item 7) ---

test_rotate_clears_after_three_deferrals() {
  local rc i
  setup_collect
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  add_up sesrsc_01A
  echo boom | stub_ant_default beta:sessions:resources.delete -
  echo 1 > "$STUB_ANT_DIR/beta:sessions:resources.delete.default.exit"
  for i in 1 2; do
    rc=0
    ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
    assert_eq 2 "$rc" "try $i"
    assert_eq sesn_01TEST2 "$(sid_now)"
    [ ! -s "$SS_STATE_DIR/$CP/$J/notice" ] || fail "a notice line before the third try"
  done
  rc=0
  ss_rotate "$CP" "$J" "$CR" sesn_01TEST2 || rc=$?
  assert_eq 0 "$rc"
  assert_eq '' "$(sid_now)"
  assert_contains "$(log_text)" 'WARN rotation cleared after 3 failed tries'
  assert_contains "$(cat "$SS_STATE_DIR/$CP/$J/notice")" 'rotation of sesn_01TEST2 cleared after 3 failed tries'
  assert_eq '' "$(ss_jobs_get "$CP" "$J" | cut -f8)"
}
