# Tests of scripts/send: the housekeeping, the checks, the rotation, the uploads, the session
# create, the message, --continue and the fork of the waiter.

send_r() { "$REPO/scripts/send" "$HOME/r" j "$@"; }
log_text() { cat "$SS_LOG" 2>/dev/null || true; }
msg_count() { stub_ant_count beta:sessions:events.send; }
# msg_text <n>: the text of message n.
msg_text() {
  stub_ant_argv beta:sessions:events.send "$1" |
    jq -r 'index("--event") as $i | .[$i + 1]' | jq -r '.content[0].text'
}
create_body() { stub_ant_stdin beta:sessions.create "${1:-1}"; }
man() { ss_manifest "$PID" j; }
# up_count [<state>]: the up lines of the manifest, with the state when given.
up_count() {
  [ -f "$(man)" ] || { echo 0; return 0; }
  awk -F'\t' -v s="${1:-}" '$1 == "up" && (s == "" || $9 == s)' "$(man)" | wc -l | tr -d ' '
}
sid_now() { ss_jobs_get "$PID" j | cut -f5; }
# with_lead <line>...: rewrite the lead of j with the extra frontmatter lines, and commit.
with_lead() {
  mk_job_files "$JD" "$@"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "lead change"
}
# mk_files <dir> <n>: n small files in the dir.
mk_files() {
  local i=0
  mkdir -p "$1"
  while [ "$i" -lt "$2" ]; do
    i=$((i + 1))
    printf 'f%s\n' "$i" > "$1/f$i.txt"
  done
}
# old_mtime <file>...: the file time two days ago.
old_mtime() {
  touch -t "$(ss_epoch_fmt $(($(ss_now) - 172800)) %Y%m%d%H%M)" "$@"
}
# key_line <key>: the line of the first ant call with the key in the stub log.
key_line() {
  jq -r '.key' "$STUB_ANT_LOG" | grep -nFx -- "$1" | head -n 1 | cut -d: -f1
}
wait_log() {
  wait_for_path "$HOME/.stub/wait.log"
  cat "$HOME/.stub/wait.log"
}

test_send_creates_session() {
  local b
  setup_send
  send_r scribe
  b=$(create_body)
  assert_contains "$b" 'amount: "2000"'
  assert_contains "$b" 'type: memory_store'
  assert_contains "$b" 'memory_store_id: memstore_01TEST1'
  assert_contains "$b" "title: $PID/j"
  assert_contains "$b" 'type: file'
  assert_not_contains "$b" vault_ids
  case "$(sid_now)" in sesn_01TEST*) ;; *) fail "session-id is [$(sid_now)]" ;; esac
}

test_send_scribe_header() {
  local t
  setup_send
  send_r scribe
  t=$(msg_text 1)
  assert_contains "$t" 'phase: scribe'
  assert_contains "$t" "date: $(ss_date)"
  assert_contains "$t" 'uploads:'
  assert_contains "$t" '  - /mnt/session/uploads/s1/'
  assert_contains "$t" 'New files are synced.'
  assert_not_contains "$t" cursor
  assert_not_contains "$t" 'trigger:'
  assert_not_contains "$t" 'note:'
}

# The header gives the UTC offset of the host, so that an agent reads the local date of an event.
test_send_header_utc_offset() {
  setup_send
  TZ=UTC-8 send_r scribe
  printf '%s\n' "$(msg_text 1)" | grep -qx 'utc-offset: +0800' || fail "no utc-offset line in [$(msg_text 1)]"
}

# A negative offset keeps its sign. Positive twin: test_send_header_utc_offset.
test_send_header_utc_offset_negative() {
  setup_send
  TZ=UTC+5 send_r scribe
  printf '%s\n' "$(msg_text 1)" | grep -qx 'utc-offset: -0500' || fail "no utc-offset line in [$(msg_text 1)]"
}

# history-days gives the line history-since: the local date that many days before the send date.
test_send_header_history_since() {
  setup_send
  with_lead 'history-days: 7'
  SS_FAKE_NOW=1764400000 TZ=UTC0 send_r scribe
  printf '%s\n' "$(msg_text 1)" | grep -qx 'history-since: 2025-11-22' || fail "no history-since line in [$(msg_text 1)]"
}

# A string value gives the same date. The line sits after utc-offset and before branch.
test_send_header_history_since_string_and_order() {
  local t
  setup_send
  with_lead 'history-days: "30"'
  SS_FAKE_NOW=1764400000 TZ=UTC0 send_r scribe
  t=$(msg_text 1)
  printf '%s\n' "$t" | grep -qx 'history-since: 2025-10-30' || fail "no history-since line in [$t]"
  assert_eq 'time utc-offset history-since branch' "$(printf '%s\n' "$t" | sed -n 's/^\(time\|utc-offset\|history-since\|branch\):.*/\1/p' | tr '\n' ' ' | sed 's/ $//')"
}

# The date is the local date of the send, also at 00:30 after a clock change of the zone.
test_send_header_history_since_across_dst() {
  [ -e /usr/share/zoneinfo/America/New_York ] || return 0
  setup_send
  with_lead 'history-days: 7'
  SS_FAKE_NOW=1773030600 TZ=America/New_York send_r scribe
  printf '%s\n' "$(msg_text 1)" | grep -qx 'history-since: 2026-03-02' || fail "no history-since line in [$(msg_text 1)]"
}

# With no history-days key the header has no history-since line. Positive twin: test_send_header_history_since.
test_send_header_no_history_since() {
  setup_send
  send_r scribe
  assert_not_contains "$(msg_text 1)" 'history-since'
  assert_contains "$(msg_text 1)" 'utc-offset: '
}

# The header names the checked-out branch of the project root.
test_send_header_branch() {
  setup_send
  git -C "$HOME/r" checkout -q -b topic
  send_r scribe
  assert_contains "$(msg_text 1)" "$(printf 'branch: topic\n')"
}

# A detached HEAD gives an empty value. Positive twin: test_send_header_branch.
test_send_header_branch_detached() {
  setup_send
  git -C "$HOME/r" checkout -q --detach
  send_r scribe
  printf '%s\n' "$(msg_text 1)" | grep -qx 'branch: ' || fail "no empty branch line in [$(msg_text 1)]"
}

test_send_dream_on_demand_note() {
  local t
  setup_send
  # the scribe send carries the transcript, so the dream send has no unread content
  send_r scribe
  send_r dream --trigger on-demand --note "test
note"
  t=$(msg_text 2)
  assert_contains "$t" 'phase: dream'
  assert_contains "$t" 'trigger: on-demand'
  assert_contains "$t" 'note: test note'
  assert_contains "$t" 'Run the dream of this job.'
}

test_send_no_change_no_message() {
  local n
  setup_send
  send_r scribe
  n=$(up_count)
  [ "$n" -ge 1 ] || fail "no up line after the first send"
  send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_eq "$n" "$(up_count)"
  assert_contains "$(log_text)" 'reason=no-change'
}

test_send_dream_no_change_still_sends() {
  local t
  setup_send
  send_r scribe
  send_r dream
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" 'uploads: []'
  assert_contains "$t" 'Run the dream of this job.'
  assert_not_contains "$t" 'synced'
}

test_send_resend_after_failed_turn() {
  local t
  setup_send
  send_r scribe
  # no upload of the session is still attached
  awk -F'\t' -v OFS='\t' '$1 == "up" { $9 = "released" } { print }' "$(man)" > "$(man).new" && mv "$(man).new" "$(man)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  send_r scribe
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" 'No new files are synced.'
  assert_contains "$t" 'uploads: []'
}

test_send_skips_not_applied() {
  setup_send
  ss_jobs_set "$PID" j state=asked
  send_r scribe
  assert_eq 0 "$(stub_ant_count files.upload)"
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=state'
}

test_send_session_at_budget_skips() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1 "reset-month=$(ss_month)"
  stub_ant_default beta:sessions.retrieve "$(fixture session-budget-reached.json)"
  send_r scribe
  assert_eq 0 "$(stub_ant_count files.upload)"
  assert_eq 0 "$(msg_count)"
  assert_eq 0 "$(stub_ant_count beta:sessions.update)"
  assert_contains "$(log_text)" 'reason=session-budget'
}

test_send_job_monthly_budget_skips() {
  setup_send
  with_lead 'monthly-budget-usd: 1'
  # positive: under the budget, the send goes out
  ss_ledger_add "$(ss_month)" "$PID" j 50
  send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_not_contains "$(log_text)" 'reason=monthly-budget'
  # negative: at the budget, nothing goes out
  ss_ledger_add "$(ss_month)" "$PID" j 100
  echo more >> "$CCD/s1.jsonl"
  send_r dream
  assert_eq 1 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=monthly-budget'
}

test_send_total_cap_skips() {
  local ups
  setup_send
  printf 'monthly-cap-usd: 1\n' > "$SS_CONFIG"
  # positive: under the cap, a dream send goes out (as the flush message of the new transcript)
  send_r dream
  assert_eq 1 "$(msg_count)"
  ups=$(stub_ant_count files.upload)
  ss_ledger_add "$(ss_month)" X y 200
  send_r dream
  assert_eq 1 "$(msg_count)"
  assert_eq "$ups" "$(stub_ant_count files.upload)"
  assert_contains "$(log_text)" 'reason=monthly-cap'
}

test_send_monthly_reset_raises_budget() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  stub_ant_default beta:sessions.retrieve "$(fixture session-budget-reached.json)"
  send_r scribe
  assert_eq 1 "$(stub_ant_count beta:sessions.update)"
  assert_contains "$(stub_ant_argv beta:sessions.update 1)" 'amount: \"2004\"'
  assert_contains "$(stub_ant_argv beta:sessions.update 1)" '"--session-id","sesn_01TEST1"'
}

test_send_reset_runs_before_collect() {
  local u l
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  stub_ant_default beta:sessions.retrieve "$(fixture session-budget-reached.json)"
  send_r dream
  # the collect added the cost growth of 4 cents to the ledger
  assert_eq 4 "$(ss_ledger_sum "$(ss_month)" "$PID" j)"
  u=$(key_line beta:sessions.update)
  l=$(key_line beta:files.list)
  [ -n "$u" ] && [ -n "$l" ] || fail "update [$u] or files list [$l] missing"
  [ "$u" -lt "$l" ] || fail "the update (call $u) comes after the files list (call $l)"
}

test_send_lock_held_keeps_dispatch() {
  setup_send
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s1)"
  hold_lock "send.$PID.j" 3
  SS_LOCK_WAIT=1 send_r scribe --cc-session s1 --lines 10
  assert_eq 0 "$(cat "$(dispatch_file "$PID" j s1)")"
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
}

test_send_apply_lock_releases() {
  setup_send
  hold_lock "apply.$PID.j" 3
  SS_LOCK_WAIT=1 send_r scribe
  assert_contains "$(log_text)" 'reason=apply-lock'
  assert_eq 0 "$(msg_count)"
  if ss_lock_held "send.$PID.j"; then fail "the sender lock is still held"; fi
}

test_send_rotates_terminated() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TESTold
  stub_ant_default beta:sessions.retrieve "$(fixture session-s2.json)"
  send_r scribe
  assert_contains "$(log_text)" 'reason=terminated'
  assert_eq 1 "$(stub_ant_count beta:sessions.create)"
  assert_eq 1 "$(msg_count)"
  assert_ne sesn_01TESTold "$(sid_now)"
}

# threads_with <n>: a threads list with the primary thread and n child threads.
threads_with() {
  local i=0
  echo '{"type":"session_thread","id":"sthr_01TEST0","parent_thread_id":null}'
  while [ "$i" -lt "$1" ]; do
    i=$((i + 1))
    printf '{"type":"session_thread","id":"sthr_01TEST%s","parent_thread_id":"sthr_01TEST0"}\n' "$i"
  done
}

test_send_rotates_at_thread_limit() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TESTold
  # positive: 21 child threads keep the session
  threads_with 21 | stub_ant_default beta:sessions:threads.list -
  send_r scribe --cc-session s1 --lines 10
  assert_not_contains "$(log_text)" " j rotate "
  assert_eq 0 "$(stub_ant_count beta:sessions.create)"
  threads_with 22 | stub_ant_default beta:sessions:threads.list -
  echo more >> "$CCD/s1.jsonl"
  send_r scribe --cc-session s1 --lines 11
  assert_contains "$(log_text)" " j rotate "
  assert_eq 1 "$(stub_ant_count beta:sessions.create)"
}

test_send_no_rotation_at_400_attached() {
  local i=0 m
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  m=$(man)
  mkdir -p "$(dirname "$m")"
  while [ "$i" -lt 400 ]; do
    i=$((i + 1))
    printf 'up\t%s/x%s\t1\th\tfile_01TESTa%s\tfile_01TESTb%s\tsesrsc_01TESTa%s\tsesn_01TEST1\tattached\n' \
      "$HOME" "$i" "$i" "$i" "$i" >> "$m"
  done
  send_r scribe --cc-session s1 --lines 10
  assert_not_contains "$(log_text)" " j rotate"
  assert_eq 1 "$(msg_count)"
  assert_eq 402 "$(up_count attached)"
}

# send_600: a sync path with 600 new files, then one scribe send.
send_600() {
  setup_send
  with_lead 'sync: ["~/data"]'
  mk_files "$HOME/data" 600
  send_r scribe
}

test_send_batches_600_files() {
  send_600
  # 500 slots minus the margin of 20
  assert_eq 480 "$(up_count attached)"
  assert_eq 480 "$(stub_ant_count files.upload)"
  case "$(wait_log)" in *" 1") ;; *) fail "the waiter argv does not end with 1: $(wait_log)" ;; esac
}

test_send_continue_sends_scribe_batch() {
  local lists t m
  send_600
  m=$(man)
  awk -F'\t' -v OFS='\t' '$1 == "up" { $9 = "released" } { print }' "$m" > "$m.new" && mv "$m.new" "$m"
  lists=$(stub_ant_count beta:files.list)
  send_r dream --continue
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" 'phase: scribe'
  assert_contains "$t" 'New files are synced.'
  assert_not_contains "$t" 'Run the dream of this job.'
  # 600 files, the bundle and the transcript make 602 items. The first batch took 480.
  assert_eq 122 "$(printf '%s\n' "$t" | grep -c '^  - /mnt/session/uploads/')"
  assert_eq "$lists" "$(stub_ant_count beta:files.list)"
  assert_eq 122 "$(up_count attached)"
}

test_send_continue_no_item_no_message() {
  setup_send
  send_r scribe
  send_r scribe --continue
  assert_eq 1 "$(msg_count)"
  assert_eq 0 "$(stub_ant_count beta:files.list)"
}

test_send_attach_failure_cleans_up() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  stub_ant_reply beta:sessions:resources.add "$(fixture resource-add.json)"
  stub_ant_reply beta:sessions:resources.add "$(fixture resource-add.json)" 1
  send_r scribe
  assert_eq 2 "$(stub_ant_count beta:sessions:resources.add)"
  assert_eq 0 "$(msg_count)"
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq "$(stub_ant_count files.upload)" "$(stub_ant_count files.delete)"
  assert_eq 0 "$(up_count)"
  assert_contains "$(log_text)" 'step=attach'
}

test_send_message_failure_cleans_up() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s1)"
  stub_ant_reply beta:sessions:events.send - 1 <<< '{}'
  send_r scribe --cc-session s1 --lines 10
  assert_eq 2 "$(stub_ant_count beta:sessions:resources.add)"
  assert_eq 2 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq "$(stub_ant_count files.upload)" "$(stub_ant_count files.delete)"
  assert_eq 0 "$(up_count)"
  assert_eq 0 "$(cat "$(dispatch_file "$PID" j s1)")"
  assert_no_file "$HOME/.stub/wait.log"
}

test_send_deletes_workspace_file_and_sets_expiry() {
  setup_send
  send_r scribe
  assert_contains "$(stub_ant_argv files.upload 1)" '"--expires-in-seconds","86400"'
  assert_eq "$(stub_ant_count files.upload)" "$(stub_ant_count files.delete)"
  printf '{"type":"user","message":{"role":"user","content":"line 11"}}\n' >> "$CCD/s1.jsonl"
  send_r scribe
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.add)"
  assert_eq "$(stub_ant_count files.upload)" "$(stub_ant_count files.delete)"
  assert_eq 2 "$(msg_count)"
}

test_send_ids_from_responses() {
  local line n
  setup_send
  send_r scribe
  line=$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/' "$(man)")
  [ -n "$line" ] || fail "no up line of the transcript"
  assert_eq file_01TEST1 "$(printf '%s\n' "$line" | cut -f5)"
  n=$(printf '%s\n' "$line" | cut -f7)
  n=${n#sesrsc_01TESTc}
  assert_eq "file_01TESTc$n" "$(printf '%s\n' "$line" | cut -f6)"
  assert_eq "sesrsc_01TESTc$n" "$(printf '%s\n' "$line" | cut -f7)"
  assert_eq "$(sid_now)" "$(printf '%s\n' "$line" | cut -f8)"
  assert_eq attached "$(printf '%s\n' "$line" | cut -f9)"
}

test_send_writes_dispatch_after_message() {
  setup_send
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s1)"
  send_r scribe --cc-session s1 --lines 10
  assert_eq 1 "$(msg_count)"
  assert_eq 10 "$(cat "$(dispatch_file "$PID" j s1)")"
}

test_send_dispatch_cleanup() {
  local s2 s3
  setup_send
  mk_transcript "$CCD/s2.jsonl" 3
  mk_transcript "$CCD/s3.jsonl" 4
  s2=$(wc -c < "$CCD/s2.jsonl" | tr -d ' ')
  s3=$(head -n 3 "$CCD/s3.jsonl" | wc -c | tr -d ' ')
  ss_manifest_add "$PID" j up "$CCD/s2.jsonl.part-0" "$s2" h file_01TESTx - sesrsc_01TESTx sesn_01TESTold released
  ss_manifest_add "$PID" j up "$CCD/s3.jsonl.part-0" "$s3" h file_01TESTy - sesrsc_01TESTy sesn_01TESTold released
  old_mtime "$CCD/s2.jsonl" "$CCD/s3.jsonl"
  for s in s1 s2 s3; do printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j "$s")"; done
  send_r scribe
  assert_no_file "$(dispatch_file "$PID" j s2)"
  assert_file "$(dispatch_file "$PID" j s3)"
  send_r scribe
  assert_no_file "$(dispatch_file "$PID" j s3)"
  # positive: s1 is covered but not ended, so its file stays
  assert_file "$(dispatch_file "$PID" j s1)"
}

test_send_dispatch_cleanup_partial_last_line() {
  local s4
  setup_send
  mk_transcript "$CCD/s4.jsonl" 3
  s4=$(wc -c < "$CCD/s4.jsonl" | tr -d ' ')
  printf '{"type":"us' >> "$CCD/s4.jsonl"
  ss_manifest_add "$PID" j up "$CCD/s4.jsonl.part-0" "$s4" h file_01TESTx - sesrsc_01TESTx sesn_01TESTold released
  old_mtime "$CCD/s4.jsonl"
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s4)"
  send_r scribe
  assert_no_file "$(dispatch_file "$PID" j s4)"
}

test_send_dream_collects_first() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  # positive: a hook send collects nothing
  send_r scribe --cc-session s1 --lines 10
  assert_eq 0 "$(stub_ant_count beta:files.list)"
  send_r dream
  [ "$(stub_ant_count beta:files.list)" -ge 1 ] || fail "the dream send listed no files"
  # the dream message is the last call of its key
  [ "$(key_line beta:files.list)" -lt "$(jq -r '.key' "$STUB_ANT_LOG" | grep -nFx beta:sessions:events.send | tail -n 1 | cut -d: -f1)" ] \
    || fail "the collect does not come before the dream message"
}

test_send_forks_waiter_with_args() {
  setup_send
  send_r scribe
  assert_contains "$(wait_log)" "$PID $(_ss_canon "$HOME/r") j sesn_01TEST"
  assert_contains "$(wait_log)" " scribe "
}

test_send_loop_stdin_safe() {
  setup_send
  with_lead 'sync: ["~/data"]'
  mk_files "$HOME/data" 30
  send_r scribe
  assert_eq 30 "$(awk -F'\t' -v p="$HOME/data/" '$1 == "up" && index($2, p) == 1' "$(man)" | wc -l | tr -d ' ')"
}

test_send_never_runs_ant_apply() {
  local n
  setup_send
  n=$(stub_ant_count apply)
  [ "$n" -ge 1 ] || fail "the setup ran no apply"
  send_r scribe
  send_r dream
  assert_eq 2 "$(msg_count)"
  assert_eq "$n" "$(stub_ant_count apply)"
}

test_send_vault_ids_with_service() {
  setup_send
  with_lead 'services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]'
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  ss_jobs_set "$PID" j state=applied
  send_r scribe
  assert_contains "$(create_body)" 'vault_ids: [vlt_01TEST1'
}

test_send_no_slots_dream_sends_with_more() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  # negative: a scribe send with no free slot and an ok last turn sends nothing
  SS_RESOURCE_MARGIN=500 send_r scribe --cc-session s1 --lines 10
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=no-slots'
  SS_RESOURCE_MARGIN=500 send_r dream
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" 'uploads: []'
  assert_contains "$(msg_text 1)" 'Run the dream of this job.'
  case "$(wait_log)" in *" dream - 1") ;; *) fail "waiter argv: $(wait_log)" ;; esac
}

test_send_no_slots_resend_after_failed_turn() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  SS_RESOURCE_MARGIN=500 send_r scribe --cc-session s1 --lines 10
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" 'No new files are synced.'
  case "$(wait_log)" in *" scribe - 1") ;; *) fail "waiter argv: $(wait_log)" ;; esac
}

test_send_part_with_long_tail_uploads() {
  local len f
  setup_send
  len=$(wc -c < "$CCD/s1.jsonl" | tr -d ' ')
  # a partial last line of 200 KiB: the plan cuts before it, the file holds much more
  head -c 204800 /dev/zero | tr '\0' 'x' >> "$CCD/s1.jsonl"
  send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_eq "$len" "$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/ { print $3 }' "$(man)")"
  f=$(ls "$HOME/.stub/uploads/"*-s1.jsonl.part-0)
  assert_eq "$len" "$(wc -c < "$f" | tr -d ' ')"
}

test_send_redacts_transcript_upload() {
  local f
  setup_send
  printf '{"type":"user","message":{"content":"key sk-ant-abcdefghijklmnop"}}\n' >> "$CCD/s1.jsonl"
  send_r scribe
  f=$(ls "$HOME/.stub/uploads/"*-s1.jsonl.part-0)
  assert_contains "$(cat "$f")" '[REDACTED]'
  assert_not_contains "$(cat "$f")" 'sk-ant-abcdefghijklmnop'
  # positive: the other lines go up unchanged
  assert_contains "$(cat "$f")" '"line 10"'
}

test_send_upload_failure_mid_batch() {
  setup_send
  stub_ant_reply files.upload "$(fixture file-upload.json)"
  stub_ant_reply files.upload "$(fixture file-upload.json)" 1
  send_r scribe
  assert_eq 2 "$(stub_ant_count files.upload)"
  assert_eq 0 "$(stub_ant_count beta:sessions.create)"
  assert_eq 0 "$(stub_ant_count beta:sessions:resources.add)"
  assert_eq 0 "$(msg_count)"
  assert_eq 0 "$(up_count)"
  # the one upload that succeeded is deleted
  assert_eq 1 "$(stub_ant_count files.delete)"
  assert_contains "$(log_text)" 'step=upload'
}

test_send_dispatch_without_transcript_removed() {
  setup_send
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j gone1)"
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s1)"
  send_r scribe
  assert_no_file "$(dispatch_file "$PID" j gone1)"
  assert_contains "$(log_text)" 'reason=no-transcript'
  # positive: a session with a live transcript keeps its file
  assert_file "$(dispatch_file "$PID" j s1)"
}

# --- Line-local redaction of a transcript (final fix wave item 2) ---

test_send_transcript_lone_begin_uploads_all_lines() {
  local f n
  setup_send
  printf '%s\n' '{"type":"user","message":{"content":"-----BEGIN PRIVATE KEY-----MIIE"}}' >> "$CCD/s1.jsonl"
  printf '%s\n' '{"n":1}' '{"n":2}' '{"n":3}' >> "$CCD/s1.jsonl"
  send_r scribe
  f=$(ls "$HOME/.stub/uploads/"*-s1.jsonl.part-0)
  assert_eq 14 "$(wc -l < "$f" | tr -d ' ')"
  assert_eq '{"type":"user","message":{"content":"[REDACTED]' "$(sed -n 11p "$f")"
  assert_not_contains "$(cat "$f")" MIIE
  for n in 1 2 3 4 5 6 7 8 9 10 12 13 14; do
    sed -n "${n}p" "$f" | jq -e . >/dev/null || fail "line $n is not valid JSON"
  done
}

test_send_dispatch_kept_until_tail_after_lone_begin_uploads() {
  local s5
  setup_send
  mk_transcript "$CCD/s5.jsonl" 3
  s5=$(wc -c < "$CCD/s5.jsonl" | tr -d ' ')
  printf '%s\n' '{"k":"-----BEGIN PRIVATE KEY-----' '{"n":1}' >> "$CCD/s5.jsonl"
  ss_manifest_add "$PID" j up "$CCD/s5.jsonl.part-0" "$s5" h file_01TESTx - sesrsc_01TESTx sesn_01TESTold released
  old_mtime "$CCD/s5.jsonl"
  printf '0\n' | ss_atomic_write "$(dispatch_file "$PID" j s5)"
  send_r scribe
  assert_file "$(dispatch_file "$PID" j s5)"
  # positive: a manifest that covers the whole transcript removes the file
  ss_manifest_add "$PID" j up "$CCD/s5.jsonl.part-$s5" $(( $(wc -c < "$CCD/s5.jsonl" | tr -d ' ') - s5 )) h file_01TESTy - sesrsc_01TESTy sesn_01TESTold released
  send_r scribe
  assert_no_file "$(dispatch_file "$PID" j s5)"
}

# --- The resend lists the attached uploads of a failed turn (final fix wave item 6) ---

test_send_resend_lists_attached_uploads_of_failed_turn() {
  local t m
  setup_send
  send_r scribe
  m=$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/ { print $10 }' "$(man)")
  case "$m" in /s[0-9]*/transcript/*) ;; *) fail "the manifest holds no mount path: [$m]" ;; esac
  # the turn failed (an interrupt before the lead copied the uploads)
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  send_r scribe
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" "  - /mnt/session/uploads$m"
  assert_not_contains "$t" 'uploads: []'
  # the uploads stay attached until a good turn, and that turn releases them
  assert_eq "$(up_count)" "$(up_count attached)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  ss_release_turn "$PID" j "$(sid_now)" > /dev/null
  assert_eq 0 "$(up_count attached)"
}

# --- A dream after a failed scribe turn lists the attached uploads (owner fix wave item 1) ---

test_send_dream_after_failed_turn_lists_attached_uploads() {
  local t m
  setup_send
  send_r scribe
  m=$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/ { print $10 }' "$(man)")
  [ -n "$m" ] || fail "the manifest holds no mount path"
  # the scribe turn failed before the lead copied the parts
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  send_r dream
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" 'phase: dream'
  assert_contains "$t" "  - /mnt/session/uploads$m"
  assert_contains "$t" 'The last turn failed.'
  # the collect of the dream send released nothing, because the last turn failed
  assert_eq "$(up_count)" "$(up_count attached)"
  # the dream turn that lists the parts succeeds, and only then the release frees them
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  ss_release_turn "$PID" j "$(sid_now)" > /dev/null
  assert_eq 0 "$(up_count attached)"
  # the next scribe send lists only the new part: the dream turn listed the old parts
  printf '%s\n' '{"n":1}' >> "$CCD/s1.jsonl"
  send_r scribe
  assert_eq 3 "$(msg_count)"
  t=$(msg_text 3)
  assert_contains "$t" 'phase: scribe'
  assert_not_contains "$t" "/mnt/session/uploads$m"
  assert_not_contains "$t" 'The last turn failed.'
  case "$t" in *"/transcript/"*"s1.jsonl.part-"*) ;; *) fail "the scribe send lists no new part: $t" ;; esac
  # no part of the transcript is lost: the old parts were in a listed message of a good turn
  assert_eq "$(wc -c < "$CCD/s1.jsonl" | tr -d ' ')" "$(_uploaded_end)"
}

# _uploaded_end: the offset plus the size of the last part of s1.jsonl in the manifest.
_uploaded_end() {
  awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-[0-9]+$/ { o = $2; sub(/.*\.part-/, "", o); if (o + $3 > u) u = o + $3 } END { print u + 0 }' "$(man)"
}

test_send_dream_after_good_turn_lists_no_old_uploads() {
  local t m
  setup_send
  send_r scribe
  m=$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/ { print $10 }' "$(man)")
  [ -n "$m" ] || fail "the manifest holds no mount path"
  # positive: the scribe turn succeeded, so the dream lists no old upload
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  ss_release_turn "$PID" j "$(sid_now)" > /dev/null
  send_r dream
  t=$(msg_text 2)
  assert_not_contains "$t" "/mnt/session/uploads$m"
  assert_not_contains "$t" 'The last turn failed.'
}

test_send_after_good_turn_lists_only_new_uploads() {
  local t m
  setup_send
  send_r scribe
  m=$(awk -F'\t' '$1 == "up" && $2 ~ /s1\.jsonl\.part-0$/ { print $10 }' "$(man)")
  [ -n "$m" ] || fail "the manifest holds no mount path"
  printf '%s\n' '{"n":1}' >> "$CCD/s1.jsonl"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  send_r scribe
  t=$(msg_text 2)
  assert_not_contains "$t" "/mnt/session/uploads$m"
  assert_contains "$t" '/mnt/session/uploads/s3/transcript/'
}

# --- Rotation marker of a failed apply or credential rotation (final fix wave item 8) ---

test_send_rotates_when_rotate_pending() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TESTold rotate-pending=1
  send_r scribe
  assert_contains "$(log_text)" ' rotate '
  assert_eq sesn_01TEST1 "$(sid_now)"
  assert_eq '' "$(ss_jobs_get "$PID" j | cut -f7)"
  # positive: no marker, no rotation
  printf '%s\n' '{"n":1}' >> "$CCD/s1.jsonl"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  send_r scribe
  assert_eq 1 "$(grep -c ' rotate ' "$SS_LOG")"
}

# --- The monthly reset keys on a reset record (final fix wave item 10) ---

test_send_reset_after_turn_crosses_month() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  # the waiter of a turn that crossed midnight wrote the first ledger row of the new month
  ss_ledger_add "$(ss_month)" "$PID" j 5
  stub_ant_default beta:sessions.retrieve "$(fixture session-budget-reached.json)"
  send_r scribe
  assert_eq 1 "$(stub_ant_count beta:sessions.update)"
  assert_eq "$(ss_month)" "$(ss_jobs_get "$PID" j | cut -f9)"
  # positive: the second send of the month makes no second reset
  send_r scribe
  assert_eq 1 "$(stub_ant_count beta:sessions.update)"
}

# --- A failed write of session-id fails the send (final fix wave item 11) ---

test_send_session_id_write_failure_fails_send() {
  setup_send
  hold_lock "file.jobs.$PID" 3
  SS_LOCK_WAIT=0.3 send_r scribe
  assert_eq 1 "$(stub_ant_count beta:sessions.create)"
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'step=session-id'
  assert_eq 0 "$(stub_ant_count beta:sessions.archive)"
  assert_eq 0 "$(up_count attached)"
  # positive: with the lock free, the next send writes session-id and sends
  while ss_lock_held "file.jobs.$PID"; do sleep 0.05; done
  send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_ne '' "$(sid_now)"
}

# --- An orphan row for a resource that the send could not delete (final fix wave item 13) ---

test_send_fail_records_orphan_resource() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  stub_ant_reply beta:sessions:resources.add "$(fixture resource-add.json)"
  stub_ant_reply beta:sessions:resources.add "$(fixture resource-add.json)" 1
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'boom'
  send_r scribe
  assert_eq 0 "$(msg_count)"
  assert_eq 1 "$(up_count orphan)"
  # the rotation releases the orphan
  ss_release_all "$PID" j sesn_01TEST1 > /dev/null
  assert_eq 0 "$(up_count orphan)"
  assert_eq 1 "$(up_count released)"
}

# --- Orphan rows of a session that jobs never holds (owner fix wave item 5) ---

test_send_releases_orphans_of_other_sessions() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  # a failed write of session-id left an orphan row of a session that jobs never held
  ss_manifest_add "$PID" j up - 10 - file_01TESTo file_01TESTc sesrsc_01TESTo sesn_01TESTlost orphan
  send_r scribe --cc-session s1 --lines 10
  assert_eq 1 "$(msg_count)"
  assert_eq 1 "$(jq -s '[.[] | select(.key == "beta:sessions:resources.delete") | select(tostring | contains("sesn_01TESTlost")) | select(tostring | contains("sesrsc_01TESTo"))] | length' "$STUB_ANT_LOG")"
  assert_eq released "$(awk -F'\t' '$7 == "sesrsc_01TESTo" { print $9 }' "$(man)")"
  assert_eq 0 "$(up_count orphan)"
  assert_eq 0 "$(stub_ant_count beta:sessions.archive)"
}

test_send_failed_send_keeps_orphans_of_other_sessions() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  ss_manifest_add "$PID" j up - 10 - file_01TESTo file_01TESTc sesrsc_01TESTo sesn_01TESTlost orphan
  # positive: a send whose message fails deletes no orphan of a different session
  stub_ant_reply beta:sessions:events.send - 1 <<< '{}'
  send_r scribe
  assert_eq 0 "$(jq -s '[.[] | select(.key == "beta:sessions:resources.delete") | select(tostring | contains("sesn_01TESTlost"))] | length' "$STUB_ANT_LOG")"
  assert_eq orphan "$(awk -F'\t' '$7 == "sesrsc_01TESTo" { print $9 }' "$(man)")"
}

# --- No API key: a notice line, no send (final fix wave item 21) ---

login_env_count() { grep -c ' send-login-env' "$SS_LOG" 2>/dev/null || true; }

test_send_no_api_key_writes_notice() {
  setup_send
  fake_login_shell ':'
  ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 0 "$(msg_count)"
  assert_eq 0 "$(stub_ant_count files.upload)"
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'login shell found no ANTHROPIC_API_KEY'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" '~/.zshenv'
  assert_contains "$(log_text)" 'reason=no-api-key'
  # positive: with the key, the send goes out
  send_r scribe
  assert_eq 1 "$(msg_count)"
}

test_send_login_shell_supplies_key() {
  setup_send
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_eq 1 "$(shell_calls)"
  assert_eq 1 "$(login_env_count)"
  assert_contains "$(cat "$HOME/fake-shell.calls")" '-lc'
  assert_not_contains "$(log_text)" 'reason=no-api-key'
}

test_send_login_shell_without_key_runs_once() {
  setup_send
  fake_login_shell ':'
  ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 0 "$(msg_count)"
  assert_eq 1 "$(shell_calls)"
  assert_eq 1 "$(login_env_count)"
  assert_eq 1 "$(grep -c 'reason=no-api-key' "$SS_LOG")"
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'login shell found no ANTHROPIC_API_KEY'
}

test_send_login_env_guard_stops_rerun() {
  setup_send
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' SS_LOGIN_ENV=1 send_r scribe
  assert_eq 0 "$(shell_calls)"
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=no-api-key'
  # positive: a key in the environment never starts the login shell
  send_r scribe
  assert_eq 0 "$(shell_calls)"
  assert_eq 1 "$(msg_count)"
}

test_send_login_shell_keeps_arguments() {
  setup_send
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' send_r scribe --note "a b \"c\" 'd'"
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" "a b \"c\" 'd'"
}

test_send_non_posix_shell_skips_with_notice() {
  setup_send
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  mv "$HOME/zsh" "$HOME/fish"
  SHELL="$HOME/fish"
  ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 0 "$(shell_calls)"
  assert_eq 0 "$(login_env_count)"
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=no-api-key'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'no login shell ran'
  # positive: a POSIX name runs the login shell
  mv "$HOME/fish" "$HOME/zsh"
  SHELL="$HOME/zsh"
  ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 1 "$(shell_calls)"
  assert_eq 1 "$(msg_count)"
}

test_send_login_shell_gets_no_stdin() {
  setup_send
  fake_login_shell 'cat > "$HOME/fake-shell.stdin"; export ANTHROPIC_API_KEY=from-profile'
  printf 'typed\n' | ANTHROPIC_API_KEY='' send_r scribe
  assert_eq 1 "$(msg_count)"
  assert_eq 0 "$(wc -c < "$HOME/fake-shell.stdin" | tr -d ' ')"
}

test_send_preset_guard_notice_says_no_login_shell() {
  setup_send
  fake_login_shell ':'
  ANTHROPIC_API_KEY='' SS_LOGIN_ENV=1 send_r scribe
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'no login shell ran'
}

# --- SS_PATH: the PATH that the schedule entry recorded ---

# mk_ant_wrap: a dir with an ant that marks its run, then runs the ant that setup_send put on PATH.
mk_ant_wrap() {
  mkdir -p "$HOME/sspathbin"
  printf '#!/bin/sh\n: > "%s/ant-wrap.ran"\nexec "%s/.stub/bin/ant" "$@"\n' "$HOME" "$HOME" > "$HOME/sspathbin/ant"
  chmod +x "$HOME/sspathbin/ant"
}

test_send_prepends_ss_path() {
  setup_send
  mk_ant_wrap
  SS_PATH="$HOME/sspathbin" send_r scribe
  assert_file "$HOME/ant-wrap.ran"
  assert_eq 1 "$(msg_count)"
}

test_send_without_ss_path_leaves_path() {
  setup_send
  mk_ant_wrap
  send_r scribe
  assert_no_file "$HOME/ant-wrap.ran"
  assert_eq 1 "$(msg_count)"
}

test_send_ss_path_survives_login_shell_reorder() {
  setup_send
  mk_ant_wrap
  # The profile drops the dir from PATH, like path_helper can reorder it.
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile; PATH=$(printf %s "$PATH" | tr : "\n" | grep -vxF "$HOME/sspathbin" | paste -sd: -)'
  ANTHROPIC_API_KEY='' SS_PATH="$HOME/sspathbin" send_r scribe
  assert_eq 1 "$(shell_calls)"
  assert_file "$HOME/ant-wrap.ran"
}

# --- A dream send first scribes each unread message (dream-flush) ---

# dline <cc-session> <lines> <unread>: write the dispatch line of the session, with the byte
# count of the first <lines> lines of its transcript.
dline() {
  local b
  b=$(head -n "$2" "$CCD/$1.jsonl" | wc -c | tr -d ' ')
  printf '%s %s %s\n' "$2" "$b" "$3" | ss_atomic_write "$(dispatch_file "$PID" j "$1")"
}
# dfull <cc-session>: the dispatch line of a transcript that a send carried up to its end.
dfull() {
  printf '%s %s 0' "$(wc -l < "$CCD/$1.jsonl" | tr -d ' ')" "$(wc -c < "$CCD/$1.jsonl" | tr -d ' ')"
}

# Two sessions, each below the count of the cadence: the dream send sends only one scribe message
# with the new transcript parts, one message for the turn. The waiter gets the dream-follows
# marker. Both dispatch files show unread 0.
test_send_dream_flushes_unread_of_two_sessions() {
  local t
  setup_send
  mk_transcript "$CCD/s2.jsonl" 9
  dline s1 10 4
  dline s2 9 3
  send_r dream
  assert_eq 1 "$(msg_count)"
  t=$(msg_text 1)
  assert_contains "$t" 'phase: scribe'
  assert_contains "$t" 'New files are synced.'
  assert_not_contains "$t" 'Run the dream'
  case "$t" in *"/transcript/"*"s1.jsonl.part-0"*) ;; *) fail "no s1 part in the scribe message: $t" ;; esac
  case "$t" in *"/transcript/"*"s2.jsonl.part-0"*) ;; *) fail "no s2 part in the scribe message: $t" ;; esac
  assert_eq "$(dfull s1)" "$(cat "$(dispatch_file "$PID" j s1)")"
  assert_eq "$(dfull s2)" "$(cat "$(dispatch_file "$PID" j s2)")"
  assert_contains "$(log_text)" 'flush cc-sessions=2'
  case "$(wait_log)" in *" scribe "*" 0 --then-dream") ;; *) fail "waiter argv: $(wait_log)" ;; esac
  # the flush is a scribe send, so the waiter runs the advance check
  case "$(wait_log)" in *" scribe - 0 "*) fail "no fingerprint: $(wait_log)" ;; esac
}

# An on-demand dream keeps its trigger and its note for the chained dream. The scribe message has
# neither line.
test_send_on_demand_flush_passes_trigger_and_note() {
  local t
  setup_send
  dline s1 10 4
  send_r dream --trigger on-demand --note 'a b'
  assert_eq 1 "$(msg_count)"
  t=$(msg_text 1)
  assert_contains "$t" 'phase: scribe'
  assert_not_contains "$t" 'trigger:'
  assert_not_contains "$t" 'note:'
  case "$(wait_log)" in *" --then-dream --trigger on-demand --note a b") ;; *) fail "waiter argv: $(wait_log)" ;; esac
}

# The chained dream send never flushes: it sends the dream message also with unread content, and
# its waiter gets no marker. So the chain has no loop. Positive twin:
# test_send_dream_flushes_unread_of_two_sessions.
test_send_chained_dream_never_flushes() {
  local t
  setup_send
  dline s1 10 4
  send_r dream --after-flush --trigger on-demand --note n1
  assert_eq 1 "$(msg_count)"
  t=$(msg_text 1)
  assert_contains "$t" 'phase: dream'
  assert_contains "$t" 'trigger: on-demand'
  assert_contains "$t" 'note: n1'
  assert_not_contains "$(log_text)" 'flush '
  assert_not_contains "$(wait_log)" 'then-dream'
}

# --after-flush is a flag of a dream send only. Positive twin: test_send_chained_dream_never_flushes.
test_send_after_flush_needs_dream() {
  local rc=0
  setup_send
  send_r scribe --after-flush 2>/dev/null || rc=$?
  assert_eq 2 "$rc"
}

# No unread content: the dream send sends only the dream message. Positive twin:
# test_send_dream_flushes_unread_of_two_sessions.
test_send_dream_no_unread_sends_only_dream() {
  setup_send
  send_r scribe
  dline s1 10 0
  send_r dream
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" 'phase: dream'
  assert_not_contains "$(log_text)" 'flush '
  assert_eq "10 $(wc -c < "$CCD/s1.jsonl" | tr -d ' ') 0" "$(cat "$(dispatch_file "$PID" j s1)")"
  assert_not_contains "$(wait_log)" 'then-dream'
}

# An unread count of prompts that an earlier send already uploaded is no unread content: a scribe
# message carried those lines. Positive twin: test_send_dream_flushes_unread_of_two_sessions.
test_send_dream_unread_of_uploaded_lines_no_flush() {
  setup_send
  send_r scribe
  dline s1 10 4
  send_r dream
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" 'phase: dream'
  assert_not_contains "$(log_text)" 'flush '
}

# A time-form cadence: the hook counts no prompt, so the new transcript lines of the upload are
# the unread content.
test_send_dream_time_form_flushes_new_lines() {
  setup_send
  with_lead 'scribe-cadence: 30m'
  printf '0 0 0\n' | ss_atomic_write "$(dispatch_file "$PID" j s1)"
  send_r dream
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" 'phase: scribe'
  assert_contains "$(wait_log)" '--then-dream'
  assert_eq "$(dfull s1)" "$(cat "$(dispatch_file "$PID" j s1)")"
}

# scribe-cadence off: the job wants no scribe message, so the dream send sends only the dream
# message. Positive twin: test_send_dream_time_form_flushes_new_lines.
test_send_dream_cadence_off_no_flush() {
  setup_send
  with_lead 'scribe-cadence: off'
  send_r dream
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" 'phase: dream'
  assert_not_contains "$(log_text)" 'flush '
}

# A hook after the flush does not count the flushed prompts again. Positive: the prompts after
# the flush make the job due.
test_send_dream_flush_then_hook_counts_only_new_prompts() {
  setup_send
  dline s1 10 4
  send_r dream
  assert_eq 1 "$(msg_count)"
  SS_SEND_CMD="$REPO/tests/stub/record-send" SS_APPLY_CMD="$REPO/tests/stub/record-apply"
  export SS_SEND_CMD SS_APPLY_CMD
  mk_transcript "$HOME/extra" 4
  cat "$HOME/extra" >> "$CCD/s1.jsonl"
  stop_event "$HOME/r" s1 "$CCD/s1.jsonl" | "$REPO/scripts/hook.sh" > /dev/null
  assert_no_file "$HOME/.stub/send.log"
  assert_eq "14 $(wc -c < "$CCD/s1.jsonl" | tr -d ' ') 4" "$(cat "$(dispatch_file "$PID" j s1)")"
  # positive: one more prompt reaches the count of 5
  mk_transcript "$HOME/extra" 1
  cat "$HOME/extra" >> "$CCD/s1.jsonl"
  stop_event "$HOME/r" s1 "$CCD/s1.jsonl" | "$REPO/scripts/hook.sh" > /dev/null
  wait_for_path "$HOME/.stub/send.log"
  assert_contains "$(cat "$HOME/.stub/send.log")" 'scribe --cc-session s1 --lines 15'
}

# The scribe message fails: the send sends no dream on top of the unsent content. It removes the
# uploads, keeps each dispatch line and forks no waiter, so no dream follows.
test_send_dream_flush_failure_sends_no_dream() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST1
  dline s1 10 4
  stub_ant_reply beta:sessions:events.send - 1 <<< '{}'
  send_r dream
  assert_eq 1 "$(msg_count)"
  assert_contains "$(msg_text 1)" 'phase: scribe'
  assert_contains "$(log_text)" 'dream-skipped reason=flush-failed'
  assert_contains "$(log_text)" 'send-failed step=message'
  assert_eq "$(stub_ant_count beta:sessions:resources.add)" "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq 0 "$(up_count)"
  assert_eq "10 $(head -n 10 "$CCD/s1.jsonl" | wc -c | tr -d ' ') 4" "$(cat "$(dispatch_file "$PID" j s1)")"
  assert_no_file "$HOME/.stub/wait.log"
}

# --- Fix round 2: the chained dream ---

# Prompts that arrive during the flush scribe turn: the chained dream uploads no transcript part, so
# those lines stay past the uploaded end, and the next dream flushes them. Other kinds still go.
test_send_after_flush_dream_uploads_no_transcript() {
  local end t
  setup_send
  send_r scribe
  end=$(wc -c < "$CCD/s1.jsonl" | tr -d ' ')
  mk_transcript "$HOME/extra" 3
  cat "$HOME/extra" >> "$CCD/s1.jsonl"
  dline s1 13 3
  git -C "$HOME/r" commit -q --allow-empty -m 'new commit'
  send_r dream --after-flush
  assert_eq 2 "$(msg_count)"
  t=$(msg_text 2)
  assert_contains "$t" 'phase: dream'
  assert_not_contains "$t" '/transcript/'
  assert_contains "$t" '/bundle/'
  assert_eq "$end" "$(ss_uploaded_end "$(man)" "$CCD/s1.jsonl")"
  # the next dream sees the lines that no scribe message carried, and flushes them
  send_r dream
  assert_eq 3 "$(msg_count)"
  t=$(msg_text 3)
  assert_contains "$t" 'phase: scribe'
  case "$t" in *"/transcript/"*"s1.jsonl.part-$end"*) ;; *) fail "no new s1 part in the flush: $t" ;; esac
}

# A normal dream send of the same state uploads the transcript part. Positive twin of
# test_send_after_flush_dream_uploads_no_transcript.
test_send_scribe_after_flush_lines_uploads_transcript() {
  setup_send
  send_r scribe
  mk_transcript "$HOME/extra" 3
  cat "$HOME/extra" >> "$CCD/s1.jsonl"
  send_r scribe
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" '/transcript/'
}

# A scheduled dream send and each chained (--after-flush) dream send wait for a busy sender lock
# up to SS_DREAM_LOCK_WAIT. A direct on-demand dream does not.
test_send_after_flush_waits_longer_for_lock() {
  setup_send
  send_r scribe
  hold_lock "send.$PID.j" 3
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r dream --after-flush
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" 'phase: dream'
  assert_not_contains "$(log_text)" 'reason=sender-lock'
}

test_send_scheduled_dream_waits_for_lock() {
  setup_send
  send_r scribe
  hold_lock "send.$PID.j" 3
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r dream
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" 'phase: dream'
  assert_not_contains "$(log_text)" 'reason=sender-lock'
  assert_no_file "$SS_STATE_DIR/$PID/j/notice"
}

# The wait has a bound: at its end, the send skips with the usual log line and a notice line.
# Negative twin of test_send_scheduled_dream_waits_for_lock.
test_send_scheduled_dream_lock_wait_bound_writes_notice() {
  setup_send
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=1 send_r dream
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'The dream did not start, because a different process held the sender lock for more than 1 s.'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'Run /cc-session-scribe:run j dream to start it now.'
}

test_send_after_flush_lock_wait_bound() {
  setup_send
  send_r scribe
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=1 send_r dream --after-flush
  assert_eq 1 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
}

# The chained dream starts in the background, so it waits long also with an on-demand trigger.
test_send_after_flush_on_demand_waits_for_lock() {
  setup_send
  send_r scribe
  hold_lock "send.$PID.j" 3
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r dream --after-flush --trigger on-demand
  assert_eq 2 "$(msg_count)"
  assert_contains "$(msg_text 2)" 'phase: dream'
  assert_not_contains "$(log_text)" 'reason=sender-lock'
}

test_send_after_flush_on_demand_lock_wait_bound_writes_notice() {
  setup_send
  send_r scribe
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=1 send_r dream --after-flush --trigger on-demand
  assert_eq 1 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'The dream did not start,'
}

# The notice does not depend on the two wait values differing.
test_send_dream_lock_wait_equal_to_short_wait_still_notifies() {
  setup_send
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=1 SS_DREAM_LOCK_WAIT=1 send_r dream
  assert_eq 0 "$(msg_count)"
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'The dream did not start,'
}

# An on-demand dream keeps the short wait and writes no notice: the user sees the skip.
test_send_on_demand_dream_keeps_short_lock_wait() {
  setup_send
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r dream --trigger on-demand
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
  assert_no_file "$SS_STATE_DIR/$PID/j/notice"
}

# A scribe send and a --continue send keep the short wait, and write no notice.
test_send_scribe_keeps_short_lock_wait() {
  setup_send
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r scribe
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
  assert_no_file "$SS_STATE_DIR/$PID/j/notice"
}

test_send_continue_dream_keeps_short_lock_wait() {
  setup_send
  hold_lock "send.$PID.j" 4
  SS_LOCK_WAIT=0 SS_DREAM_LOCK_WAIT=30 send_r dream --continue
  assert_eq 0 "$(msg_count)"
  assert_contains "$(log_text)" 'reason=sender-lock'
  assert_no_file "$SS_STATE_DIR/$PID/j/notice"
}
