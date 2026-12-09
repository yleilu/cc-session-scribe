# Tests of scripts/lib-compact.sh: the thread list of the compaction step and the handoff message.
# Serves docs/specs/dream.md -> Compaction.

# thread_row <id> <parent|null> <agent-name> [archived-at]: one row of the thread list.
thread_row() {
  jq -nc --arg id "$1" --arg p "$2" --arg n "$3" --arg a "${4:-}" '{type: "session_thread", id: $id,
    agent: {name: $n}, parent_thread_id: (if $p == "null" then null else $p end),
    status: (if $a == "" then "idle" else "terminated" end), archived_at: (if $a == "" then null else $a end)}'
}

# threads_lead_scribe_dream: the primary thread, a live scribe thread, a live dream thread and an
# archived scribe thread.
threads_lead_scribe_dream() {
  {
    thread_row sthr_01TESTL null cc-session-scribe/p/j
    thread_row sthr_01TESTS sthr_01TESTL cc-session-scribe/p/j/scribe
    thread_row sthr_01TESTD sthr_01TESTL cc-session-scribe/p/j/dream
    thread_row sthr_01TESTA sthr_01TESTL cc-session-scribe/p/j/scribe 2026-12-09T10:12:47.333503Z
  } | stub_ant_default beta:sessions:threads.list -
}

# size_reply <tokens>: one thread events reply whose last model request holds <tokens>.
size_reply() {
  printf '{"id":"sevt_01TEST1","type":"span.model_request_end","model_usage":{"input_tokens":%s,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}\n' "$1" |
    stub_ant_reply beta:sessions:threads:events.list -
}

# A helper at its threshold is in the list. A helper under its threshold is not.
test_plan_helper_at_threshold() {
  load_lib
  threads_lead_scribe_dream
  size_reply 20000
  size_reply 100
  assert_eq "scribe${SS_TAB}sthr_01TESTS${SS_TAB}20000" \
    "$(ss_compact_plan sesn_01TEST2 '{"scribe":"20000","dream":"80000"}')"
  # Only the two named live threads cost an events call: never the archived one.
  assert_eq 2 "$(stub_ant_count beta:sessions:threads:events.list)"
  assert_not_contains "$(jq -c 'select(.key == "beta:sessions:threads:events.list") | .argv' "$STUB_ANT_LOG")" sthr_01TESTA
}

# Under each threshold, the list is empty.
test_plan_under_threshold_empty() {
  load_lib
  threads_lead_scribe_dream
  size_reply 19999
  assert_eq '' "$(ss_compact_plan sesn_01TEST2 '{"scribe":"20000"}')"
  assert_eq 1 "$(stub_ant_count beta:sessions:threads:events.list)"
}

# The lead at its threshold puts the lead and each helper with a live thread in the list.
test_plan_lead_lists_each_live_helper() {
  load_lib
  threads_lead_scribe_dream
  size_reply 150000
  assert_eq "lead${SS_TAB}sthr_01TESTL${SS_TAB}150000${SS_NL}scribe${SS_TAB}sthr_01TESTS${SS_TAB}-${SS_NL}dream${SS_TAB}sthr_01TESTD${SS_TAB}-" \
    "$(ss_compact_plan sesn_01TEST2 '{"lead":"150000"}')"
  assert_contains "$(stub_ant_argv beta:sessions:threads:events.list 1)" sthr_01TESTL
}

# An archived thread does not count for the size: the only scribe thread over the threshold is
# archived, so the list is empty.
test_plan_archived_thread_no_size() {
  load_lib
  {
    thread_row sthr_01TESTL null cc-session-scribe/p/j
    thread_row sthr_01TESTA sthr_01TESTL cc-session-scribe/p/j/scribe 2026-12-09T10:12:47.333503Z
  } | stub_ant_default beta:sessions:threads.list -
  size_reply 90000
  assert_eq '' "$(ss_compact_plan sesn_01TEST2 '{"scribe":"20000"}')"
  assert_eq 0 "$(stub_ant_count beta:sessions:threads:events.list)"
}

# A failed thread list or a failed events list is an error.
test_plan_list_error() {
  load_lib
  echo '{"error":"overloaded"}' | stub_ant_reply beta:sessions:threads.list - 1
  assert_exit 1 ss_compact_plan sesn_01TEST2 '{"scribe":"20000"}'
  threads_lead_scribe_dream
  echo '{"error":"overloaded"}' | stub_ant_reply beta:sessions:threads:events.list - 1
  assert_exit 1 ss_compact_plan sesn_01TEST2 '{"scribe":"20000"}'
}

# The handoff message: phase, date, time and utc-offset as in a scribe message, then threads,
# then the text. Each name appears one time.
test_handoff_message() {
  local m
  load_lib
  SS_FAKE_NOW=$(date +%s)
  m=$(printf 'lead\tsthr_01TESTL\t150000\nscribe\tsthr_01TESTS\t-\nscribe\tsthr_01TESTT\t-\n' | ss_handoff_message)
  assert_eq 'phase: handoff' "$(printf '%s\n' "$m" | sed -n 1p)"
  assert_eq "date: $(ss_date)" "$(printf '%s\n' "$m" | sed -n 2p)"
  assert_eq "time: $(ss_hhmm)" "$(printf '%s\n' "$m" | sed -n 3p)"
  assert_eq "utc-offset: $(ss_utc_offset)" "$(printf '%s\n' "$m" | sed -n 4p)"
  assert_eq 'threads: [lead, scribe]' "$(printf '%s\n' "$m" | sed -n 5p)"
  assert_eq '' "$(printf '%s\n' "$m" | sed -n 6p)"
  assert_contains "$m" 'handoff note'
  assert_not_contains "$m" uploads
}
