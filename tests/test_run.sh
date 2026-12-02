# Tests of scripts/run and commands/run.md: the on-demand command that runs one scribe or one
# dream at once (docs/specs/overview.md -> Plugin command).

run_r() { "$REPO/scripts/run" "$@"; }
sent_log() { cat "$HOME/.stub/send.log" 2>/dev/null || true; }

test_run_rejects_other_phase() {
  local rc=0 err
  setup_run
  err=$(run_r j review 2>&1) || rc=$?
  assert_eq 2 "$rc"
  assert_contains "$err" 'usage: /cc-session-scribe:run <job> scribe|dream [note]'
  assert_eq 0 "$(stub_ant_count beta:sessions:events.send)"
  # positive: the phase scribe goes through
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  run_r j scribe
  assert_contains "$(sent_log)" 'j scribe'
}

test_run_dream_on_demand_note() {
  setup_run
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  run_r j dream test note
  assert_contains "$(sent_log)" "$HOME/r j dream --trigger on-demand --note test note"
}

test_run_note_is_one_argument() {
  local argc
  setup_run
  # A recorder that counts its argv, so that a split note shows.
  SS_SEND_CMD="$HOME/count-send"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$#" > "$HOME/argc"\n' > "$SS_SEND_CMD"
  chmod +x "$SS_SEND_CMD"
  export SS_SEND_CMD
  run_r j dream 'a; $(touch "$HOME/pwned") b'
  argc=$(cat "$HOME/argc")
  assert_eq 7 "$argc"
  [ ! -e "$HOME/pwned" ] || fail 'the note ran as a command'
}

test_run_scribe_note_and_no_trigger() {
  setup_run
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  run_r j scribe look at the build
  assert_contains "$(sent_log)" "j scribe --note look at the build"
  assert_not_contains "$(sent_log)" on-demand
  : > "$HOME/.stub/send.log"
  run_r j scribe
  assert_not_contains "$(sent_log)" --note
}

test_run_unknown_job() {
  local rc=0
  setup_run
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  run_r nope scribe 2>/dev/null || rc=$?
  assert_eq 2 "$rc"
  assert_eq '' "$(sent_log)"
  # positive: the known job goes through
  run_r j scribe
  assert_contains "$(sent_log)" 'j scribe'
}

test_run_cap_reached_no_message() {
  setup_run
  printf 'monthly-cap-usd: 1\n' > "$SS_CONFIG"
  ss_ledger_add "$(ss_month)" X y 200
  run_r j dream
  assert_eq 0 "$(stub_ant_count beta:sessions:events.send)"
  assert_contains "$(cat "$SS_LOG")" 'reason=monthly-cap'
  # positive: with no cap row, the same command sends the message. The new transcript goes first
  # as a scribe message (dream -> The flush).
  rm -f "$SS_CONFIG"
  run_r j dream
  assert_eq 2 "$(stub_ant_count beta:sessions:events.send)"
}

test_run_rejects_bad_job_word() {
  local rc=0
  setup_run
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  run_r 'j;touch x' scribe 2>/dev/null || rc=$?
  assert_eq 2 "$rc"
  rc=0
  run_r 'j k' scribe 2>/dev/null || rc=$?
  assert_eq 2 "$rc"
  assert_eq '' "$(sent_log)"
  # positive: a plain job word goes through
  run_r j scribe
  assert_contains "$(sent_log)" 'j scribe'
}

test_run_root_is_the_job_row_root() {
  local root
  setup_run
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  export SS_SEND_CMD
  root=$(ss_job_set "$HOME/r" | awk -F'\t' '$1 == "j" { print $3; exit }')
  [ -n "$root" ] || fail 'no job row'
  mkdir -p "$HOME/r/sub/deep"
  cd "$HOME/r/sub/deep" || return 1
  run_r j scribe
  assert_contains "$(sent_log)" "$root j scribe"
}

test_command_file() {
  local f="$REPO/commands/run.md" fm
  [ -f "$f" ] || fail 'commands/run.md is missing'
  fm=$(awk 'NR == 1 && $0 == "---" { in_fm = 1; next } in_fm && $0 == "---" { exit } in_fm' "$f")
  assert_contains "$fm" 'description:'
  assert_contains "$fm" 'argument-hint: <job> scribe|dream [note]'
  assert_not_contains "$fm" 'name:'
  assert_contains "$(cat "$f")" '${CLAUDE_PLUGIN_ROOT}/scripts/run'
  assert_contains "$(cat "$f")" '^[A-Za-z0-9._-]+$'
  assert_contains "$(cat "$f")" 'exactly `scribe` or `dream`'
  assert_contains "$(cat "$f")" 'single quotes'
  assert_contains "$(cat "$f")" "'\\''"
}
