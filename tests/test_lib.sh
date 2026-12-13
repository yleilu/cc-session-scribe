# Tests of scripts/lib.sh: paths, time, log, locks, TSV files, ledger.

test_plugin_root_without_env() {
  unset SS_PLUGIN_ROOT CLAUDE_PLUGIN_ROOT
  load_lib
  assert_eq "$REPO" "$SS_PLUGIN_ROOT"
}

test_state_dir_under_home() {
  load_lib
  assert_eq "$HOME/.cc-session-scribe" "$SS_STATE_DIR"
  assert_eq "$SS_STATE_DIR/log" "$SS_LOG"
  assert_eq "$SS_STATE_DIR/ledger" "$SS_LEDGER"
  assert_eq "$SS_STATE_DIR/config" "$SS_CONFIG"
  assert_eq "$SS_STATE_DIR/locks" "$SS_LOCKS_DIR"
}

test_epoch_fmt() {
  load_lib
  assert_eq 1970 "$(TZ=UTC0 ss_epoch_fmt 0 %Y)"
  assert_eq '2025-11-29 07:06' "$(TZ=UTC0 ss_epoch_fmt 1764400000 '%Y-%m-%d %H:%M')"
}

test_fake_now_month() {
  load_lib
  export SS_FAKE_NOW=1764400000 TZ=UTC0
  assert_eq 2025-11 "$(ss_month)"
  assert_eq 2025-11-29 "$(ss_date)"
  assert_eq 07:06 "$(ss_hhmm)"
  assert_eq 1764400000 "$(ss_now)"
  # positive: without the override, the clock is live
  unset SS_FAKE_NOW
  [ "$(ss_now)" -gt 1764400000 ] || fail "ss_now is not the live clock"
}

test_log_line_form() {
  load_lib
  SS_FAKE_NOW=1764400000 TZ=UTC0 ss_log P1 job send ok=1 n=2
  ss_log - - skip reason=budget
  assert_lines 2 "$SS_LOG"
  assert_contains "$(sed -n 1p "$SS_LOG")" '2025-11-29T07:06:40+0000 P1 job send ok=1 n=2'
  assert_contains "$(sed -n 2p "$SS_LOG")" ' - - skip reason=budget'
}

test_lock_stale_pid_taken() {
  load_lib
  mkdir -p "$SS_LOCKS_DIR/a"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/a/pid"
  ss_lock_take a 1
  case "$(cat "$SS_LOCKS_DIR/a/pid")" in
    "$(ss_mypid) "*) ;;
    *) fail "the PID file does not start with this PID: $(cat "$SS_LOCKS_DIR/a/pid")" ;;
  esac
  # positive: the lock is now held by a live holder
  ss_lock_held a
  ss_lock_drop a
  assert_no_file "$SS_LOCKS_DIR/a"
}

test_lock_live_holder_blocks() {
  load_lib
  hold_lock a 3
  assert_exit 1 ss_lock_take a 1
  ss_lock_held a
  # positive: another lock name is free
  ss_lock_take b 1
}

test_lock_start_time_mismatch_is_stale() {
  load_lib
  hold_lock a 3
  # same PID, other start time: the PID was reused, so the holder is not alive
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(cut -d' ' -f1 "$SS_LOCKS_DIR/a/pid")" > "$SS_LOCKS_DIR/a/pid"
  ss_lock_take a 1
}

test_lock_no_pid_file_age() {
  load_lib
  mkdir -p "$SS_LOCKS_DIR/old" "$SS_LOCKS_DIR/new"
  touch -t 202001010000 "$SS_LOCKS_DIR/old"
  ss_lock_take old 1
  assert_exit 1 ss_lock_take new 1
}

test_lock_pid_is_subshell_pid() {
  load_lib
  local held
  # a holder that ends with no ss_lock_drop: the PID file names that holder, not an ancestor
  ( ss_lock_take a 1 ) || fail "the holder did not take the lock"
  held=$(cut -d' ' -f1 "$SS_LOCKS_DIR/a/pid")
  assert_exit 1 kill -0 "$held"
  ss_lock_take a 1
  assert_eq "$(ss_mypid)" "$(cut -d' ' -f1 "$SS_LOCKS_DIR/a/pid")"
  # positive: a live holder keeps its lock against the same call
  hold_lock b 3
  assert_exit 1 ss_lock_take b 1
}

test_with_lock_runs_and_releases() {
  load_lib
  ss_with_lock a 1 touch "$HOME/ran"
  assert_file "$HOME/ran"
  assert_no_file "$SS_LOCKS_DIR/a"
  assert_exit 3 ss_with_lock a 1 sh -c 'exit 3'
  assert_no_file "$SS_LOCKS_DIR/a"
  hold_lock b 3
  assert_exit 1 ss_with_lock b 1 touch "$HOME/ran2"
  assert_no_file "$HOME/ran2"
}

test_atomic_write() {
  load_lib
  printf 'one\n' | ss_atomic_write "$HOME/d/f"
  assert_eq one "$(cat "$HOME/d/f")"
  printf 'two\n' | ss_atomic_write "$HOME/d/f"
  assert_eq two "$(cat "$HOME/d/f")"
  assert_eq 1 "$(ls -A "$HOME/d" | wc -l | tr -d ' ')" "no temp file is left"
}

test_jobs_set_wait_gives_up() {
  load_lib
  hold_lock file.jobs.P 2
  assert_exit 1 ss_jobs_set --wait 0.05 P j state=asked
  assert_no_file "$SS_STATE_DIR/P/jobs"
  # positive: with no holder the same call writes the row
  while ss_lock_held file.jobs.P; do sleep 0.05; done
  ss_jobs_set --wait 0.05 P j state=asked
  assert_eq asked "$(ss_jobs_get P j | cut -f4)"
}

test_tsv_update_failed_cmd_keeps_file() {
  load_lib
  printf 'a\tb\n' > "$HOME/f"
  assert_exit 1 ss_tsv_update "$HOME/f" file.x 1 false
  assert_eq "$(printf 'a\tb')" "$(cat "$HOME/f")"
  assert_no_file "$SS_LOCKS_DIR/file.x"
  # positive: a command that succeeds replaces the file
  ss_tsv_update "$HOME/f" file.x 1 sed 's/a/z/'
  assert_eq "$(printf 'z\tb')" "$(cat "$HOME/f")"
  # missing file: the command reads an empty stdin
  ss_tsv_update "$HOME/g" - 1 sh -c 'cat; echo new'
  assert_eq new "$(cat "$HOME/g")"
}

test_tsv_update_path_with_tab_refused() {
  load_lib
  assert_exit 1 ss_tsv_update "$HOME/a$(printf '\t')b" - 1 cat
  assert_lines 1 "$SS_LOG"
}

test_jobs_parallel_writes_keep_rows() {
  load_lib
  local i
  for i in $(seq 1 20); do
    ss_jobs_set P "job$i" state=applied "session-id=s$i" &
  done
  wait
  assert_lines 20 "$SS_STATE_DIR/P/jobs"
  assert_eq 0 "$(awk -F'\t' 'NF != 9' "$SS_STATE_DIR/P/jobs" | wc -l | tr -d ' ')" "rows with other than 9 fields"
  assert_eq s7 "$(ss_jobs_get P job7 | cut -f5)"
}

test_jobs_empty_field_kept() {
  load_lib
  ss_jobs_set P j state=asked
  local row
  row=$(ss_jobs_get P j)
  assert_eq asked "$(printf '%s\n' "$row" | cut -f4)"
  assert_eq "" "$(printf '%s\n' "$row" | cut -f5)"
  assert_eq 9 "$(printf '%s\n' "$row" | awk -F'\t' '{print NF}')"
  # a later set of one column keeps the other columns, empty ones included
  ss_jobs_set P j last-cost=40
  row=$(ss_jobs_get P j)
  assert_eq asked "$(printf '%s\n' "$row" | cut -f4)"
  assert_eq 40 "$(printf '%s\n' "$row" | cut -f6)"
  assert_eq 9 "$(printf '%s\n' "$row" | awk -F'\t' '{print NF}')"
  # a value can be cleared
  ss_jobs_set P j state=
  assert_eq "" "$(ss_jobs_get P j | cut -f4)"
}

test_jobs_get_del_list() {
  load_lib
  assert_exit 1 ss_jobs_get P nope
  ss_jobs_set P a state=applied
  ss_jobs_set P b state=applied
  assert_eq "a b" "$(ss_jobs_list P | tr '\n' ' ' | sed 's/ $//')"
  ss_jobs_del P a
  assert_exit 1 ss_jobs_get P a
  ss_jobs_get P b >/dev/null
  # a job named like a number does not match another number
  ss_jobs_set P 1 state=x
  ss_jobs_set P 01 state=y
  assert_eq x "$(ss_jobs_get P 1 | cut -f4)"
  assert_eq y "$(ss_jobs_get P 01 | cut -f4)"
}

test_tsv_value_with_tab_refused() {
  load_lib
  assert_exit 1 ss_jobs_set P j state="$(printf 'a\tb')"
  assert_lines 1 "$SS_LOG"
  assert_no_file "$SS_STATE_DIR/P/jobs"
  assert_exit 1 ss_jobs_set P j state="$(printf 'a\nb')"
  assert_exit 1 ss_jobs_set P j nocolumn=x
  # positive: a clean value is written
  ss_jobs_set P j state=ok
  assert_eq ok "$(ss_jobs_get P j | cut -f4)"
}

test_ledger_month_sum() {
  load_lib
  ss_ledger_add 2026-11 P a 120
  ss_ledger_add 2026-11 P a 30
  ss_ledger_add 2026-11 P b 5
  ss_ledger_add 2026-10 P a 999
  assert_eq 150 "$(ss_ledger_sum 2026-11 P a)"
  assert_eq 155 "$(ss_ledger_sum 2026-11)"
  assert_eq 0 "$(ss_ledger_sum 2026-12)"
  ss_ledger_has 2026-11 P a
  assert_exit 1 ss_ledger_has 2026-11 P c
  assert_exit 1 ss_ledger_add 2026-11 P a abc
}

test_usd_to_cents() {
  load_lib
  assert_eq 2000 "$(ss_usd_to_cents 20)"
  assert_eq 50 "$(ss_usd_to_cents 0.5)"
  assert_eq 123 "$(ss_usd_to_cents 1.234)"
  assert_eq 5 "$(ss_usd_to_cents 0.05)"
  assert_exit 1 ss_usd_to_cents abc
  assert_exit 1 ss_usd_to_cents ''
  assert_exit 1 ss_usd_to_cents -1
  assert_eq '"2000"' "$(ss_cents_amount 2000)"
}

test_config_default_cap() {
  load_lib
  assert_eq 150 "$(ss_config_get monthly-cap-usd 150)"
  mkdir -p "$SS_STATE_DIR"
  printf 'other: 1\nmonthly-cap-usd: 90\n' > "$SS_CONFIG"
  assert_eq 90 "$(ss_config_get monthly-cap-usd 150)"
  assert_eq 7 "$(ss_config_get absent-key 7)"
}

test_hash_hex_only() {
  load_lib
  assert_eq ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad "$(printf abc | ss_hash)"
}

test_value_tables() {
  load_lib
  assert_eq 20 "$SS_RESOURCE_MARGIN"
  assert_eq 22 "$SS_THREAD_ROTATE_AT"
  assert_eq 86400 "$SS_UPLOAD_EXPIRY_SECS"
  assert_eq 10 "$SS_LOCK_WAIT"
  assert_eq 2400 "$SS_DREAM_LOCK_WAIT"
  assert_eq 0.05 "$SS_HOOK_FILE_LOCK_WAIT"
  assert_eq 250 "$SS_HOOK_MAX_MS"
  assert_eq 523239424 "$SS_UPLOAD_MAX"
  assert_eq 1800 "$SS_WAIT_BOUND_SECS"
  assert_eq end_turn "$SS_OK_STOP_REASONS"
  assert_eq 0 "$SS_LIST_RETRY_SLEEP" "the runner value wins"
}

test_no_forbidden_forms_in_lib() {
  local f hits
  f="$REPO/scripts/lib.sh"
  hits=$(grep -nE 'date +-[rdj]|stat +-|sed +-i|BASHPID|find .*-printf|readlink +-f|grep +-P|xargs +-r|timeout ' "$f" | grep -v 'ss-platform-probe' || true)
  assert_eq "" "$hits"
  # positive: the probe lines carry the tag
  [ "$(grep -c 'ss-platform-probe' "$f")" -ge 3 ] || fail "probe lines lost their tag"
}

# --- The export root and the modes (final fix wave item 3) ---

test_export_root_under_state_dir_mode_0700() {
  local d
  unset SS_EXPORT_ROOT
  TMPDIR="$HOME/tmp-a"
  mkdir -p "$TMPDIR"
  load_lib
  assert_eq "$SS_STATE_DIR/export" "$SS_EXPORT_ROOT"
  d=$(ss_export_dir P j)
  assert_eq "$(cd "$SS_STATE_DIR" && pwd -P)/export/P/j" "$d"
  assert_eq drwx------ "$(ls -ld "$SS_STATE_DIR/export" | cut -c1-10)"
  assert_eq drwx------ "$(ls -ld "$SS_STATE_DIR" | cut -c1-10)"
  # the lock key does not change with TMPDIR
  assert_eq ../export/P/j "$(ss_export_dir_rel P j)"
  assert_eq ../export/P/j "$(TMPDIR="$HOME/tmp-b" ss_export_key P j)"
}

# --- Lock contention (final fix wave item 25) ---

# _contend <name> <i>: take the lock, mark the critical part, count one, drop the lock. A second
# holder at the same time finds the mark and records an overlap.
_contend() {
  ss_lock_take "$1" 20 || { echo "no-take $2" >> "$HOME/overlap"; return 0; }
  mkdir "$HOME/inside" 2>/dev/null || echo "overlap $2" >> "$HOME/overlap"
  n=$(cat "$HOME/count")
  sleep "${CONTEND_SLEEP:-0.05}"
  echo $((n + 1)) > "$HOME/count"
  rmdir "$HOME/inside"
  ss_lock_drop "$1"
}

test_lock_contention_many_takers() {
  local i
  load_lib
  echo 0 > "$HOME/count"
  : > "$HOME/overlap"
  for i in 1 2 3 4 5 6 7 8; do _contend c "$i" & done
  wait
  assert_eq '' "$(cat "$HOME/overlap")"
  assert_eq 8 "$(cat "$HOME/count")"
  assert_no_file "$SS_LOCKS_DIR/c"
}

# Holders that exit at once after the drop: a contender can read a live PID with no start time
# (the holder exits between kill -0 and ps). A takeover must never write into a lock dir that a
# new holder made in that time.
test_lock_no_double_hold_when_holders_exit() {
  local r i
  load_lib
  : > "$HOME/overlap"
  for r in 1 2 3 4 5 6; do
    echo 0 > "$HOME/count"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do ( _contend x "$r.$i" ) & done
    wait
    [ "$(cat "$HOME/count")" = 16 ] || echo "lost round $r: $(cat "$HOME/count")" >> "$HOME/overlap"
  done
  assert_eq '' "$(cat "$HOME/overlap")"
}

test_lock_contention_two_stale_takeovers() {
  local i
  load_lib
  echo 0 > "$HOME/count"
  : > "$HOME/overlap"
  mkdir -p "$SS_LOCKS_DIR/s"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  for i in 1 2; do _contend s "$i" & done
  wait
  assert_eq '' "$(cat "$HOME/overlap")"
  assert_eq 2 "$(cat "$HOME/count")"
  assert_no_file "$SS_LOCKS_DIR/s.claim"
}

# --- Claims name their claimer, and a publish never lands in a different dir (owner fix wave
# item 2). SS_TEST_LOCK_HOOK=<point>:<secs> pauses at a point and writes the marker .at.<point>.

# live_line: a live background sleeper, as a PID file line.
live_line() {
  local p
  ( sleep 6 ) >/dev/null 2>&1 &
  p=$!
  printf "%s %s\n" "$p" "$(_ss_lstart "$p")"
}

# (a) A claimer stalls inside the claim, and its claim looks old. No contender takes it by age.
test_lock_stalled_claimer_keeps_claim() {
  load_lib
  echo 0 > "$HOME/count"
  : > "$HOME/overlap"
  mkdir -p "$SS_LOCKS_DIR/s"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  ( SS_TEST_LOCK_HOOK=claim-held:2 _contend s 1 ) &
  wait_for_path "$SS_LOCKS_DIR/.at.claim-held"
  case "$(cat "$SS_LOCKS_DIR/s.claim/pid")" in
    [0-9]*' '*) ;;
    *) fail "the claim names no claimer: $(cat "$SS_LOCKS_DIR/s.claim/pid")" ;;
  esac
  touch -t 202001010000 "$SS_LOCKS_DIR/s.claim"
  _contend s 2
  wait
  assert_eq '' "$(cat "$HOME/overlap")"
  assert_eq 2 "$(cat "$HOME/count")"
  assert_no_file "$SS_LOCKS_DIR/s.claim"
}

# positive: a claim of a dead claimer is stale at once, with no age rule
test_lock_dead_claimer_claim_removed() {
  load_lib
  mkdir -p "$SS_LOCKS_DIR/s" "$SS_LOCKS_DIR/s.claim"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s.claim/pid"
  ss_lock_take s 2
  assert_eq "$(ss_mypid)" "$(cut -d' ' -f1 "$SS_LOCKS_DIR/s/pid")"
  assert_no_file "$SS_LOCKS_DIR/s.claim"
}

# A claim with no PID file: kept while it is young, removed when older than 60 s.
test_lock_claim_with_no_pid_file_age() {
  load_lib
  mkdir -p "$SS_LOCKS_DIR/s" "$SS_LOCKS_DIR/s.claim"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  assert_exit 1 ss_lock_take s 0.3
  [ -d "$SS_LOCKS_DIR/s.claim" ] || fail "a young claim with no PID file was removed"
  # positive: an old one goes
  touch -t 202001010000 "$SS_LOCKS_DIR/s.claim"
  ss_lock_take s 2
}

# (b) A contender reads a stale claim and stalls. Meanwhile a fresh claim replaces it. The stale
# removal must not remove the fresh claim.
test_lock_stale_claim_removal_spares_fresh_claim() {
  local line
  load_lib
  mkdir -p "$SS_LOCKS_DIR/s" "$SS_LOCKS_DIR/s.claim"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s.claim/pid"
  ( SS_TEST_LOCK_HOOK=remove-stale:1 ss_lock_take s 0 ) &
  wait_for_path "$SS_LOCKS_DIR/.at.remove-stale"
  line=$(live_line)
  rm -rf "$SS_LOCKS_DIR/s.claim"
  mkdir "$SS_LOCKS_DIR/s.claim"
  printf '%s\n' "$line" > "$SS_LOCKS_DIR/s.claim/pid"
  wait
  assert_eq "$line" "$(cat "$SS_LOCKS_DIR/s.claim/pid" 2>/dev/null)"
  # positive: the stale lock itself stays until the live claimer ends
  [ -d "$SS_LOCKS_DIR/s" ] || fail "the lock went away under a live claim of a different process"
}

# A contender that stalls before its lock dir appears never writes into the dir of a new holder.
test_lock_publish_never_writes_into_other_dir() {
  local line rc=0 q
  load_lib
  ( SS_TEST_LOCK_HOOK=publish:1 ss_lock_take p 0 ) &
  q=$!
  wait_for_path "$SS_LOCKS_DIR/.at.publish"
  hold_lock p 3
  line=$(cat "$SS_LOCKS_DIR/p/pid")
  wait "$q" || rc=$?
  assert_eq 1 "$rc"
  assert_eq "$line" "$(cat "$SS_LOCKS_DIR/p/pid")"
  assert_eq pid "$(ls -A "$SS_LOCKS_DIR/p")"
  # positive: with no holder, the publish takes the lock
  ( SS_TEST_LOCK_HOOK=publish:0 ss_lock_take q 0 ) || fail "the publish did not take a free lock"
}

# --- Fix round 1: a put that lost its dir, the owner check of a drop, an own claim ---

# Important 1: A checks that L is free, W publishes L, A's mv nests into L, W drops L (and the
# nested dir with it), A resumes. A must not report the lock as held.
test_lock_put_never_holds_a_removed_dir() {
  local q rc=0 line
  load_lib
  ( SS_TEST_LOCK_HOOK='put-checked:2 put-moved:2' ss_lock_take l 0 ) &
  q=$!
  wait_for_path "$SS_LOCKS_DIR/.at.put-checked"
  line=$(live_line)
  mkdir "$SS_LOCKS_DIR/l"
  printf '%s\n' "$line" > "$SS_LOCKS_DIR/l/pid"
  wait_for_path "$SS_LOCKS_DIR/.at.put-moved"
  rm -rf "$SS_LOCKS_DIR/l"
  wait "$q" || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$SS_LOCKS_DIR/l"
  # positive: with no other holder, the same steps take the lock
  rm -f "$SS_LOCKS_DIR"/.at.*
  ( SS_TEST_LOCK_HOOK='put-checked:0 put-moved:0' ss_lock_take m 0 ) || fail "a free lock was not taken"
}

# A drop removes only the own lock.
test_lock_drop_keeps_lock_of_other_holder() {
  load_lib
  hold_lock o 3
  ss_lock_drop o
  ss_lock_held o || fail "a drop removed the lock of a different live holder"
  # positive: the own lock goes
  ss_lock_take p 1
  ss_lock_drop p
  assert_no_file "$SS_LOCKS_DIR/p"
}

# Minor 1: a claim that holds the own PID line is the own claim, not a block.
test_lock_own_put_back_claim_is_own() {
  load_lib
  mkdir -p "$SS_LOCKS_DIR/s" "$SS_LOCKS_DIR/s.claim"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/s/pid"
  printf '%s %s\n' "$(ss_mypid)" "$(_ss_lstart "$(ss_mypid)")" > "$SS_LOCKS_DIR/s.claim/pid"
  ss_lock_take s 1 || fail "the own claim blocked the takeover"
  assert_no_file "$SS_LOCKS_DIR/s.claim"
  # positive: a claim of a different live process still blocks
  ss_lock_drop s
  mkdir -p "$SS_LOCKS_DIR/t" "$SS_LOCKS_DIR/t.claim"
  printf '%s Thu Jan  1 00:00:00 1970\n' "$(dead_pid)" > "$SS_LOCKS_DIR/t/pid"
  live_line > "$SS_LOCKS_DIR/t.claim/pid"
  assert_exit 1 ss_lock_take t 0.3
}
