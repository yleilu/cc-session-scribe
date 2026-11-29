# Tests of the VM tools under tests/vm/ that run with the stub ant: the spend guard.

GUARD="$REPO/tests/vm/spend-guard.sh"

# guard <budget>: the guard with the sessions file $HOME/sessions. Sets G_OUT and G_RC.
guard() {
  G_RC=0
  G_OUT=$(E2E_SESSIONS="$HOME/sessions" E2E_CAP_USD=15 E2E_BEFORE_USD=0 bash "$GUARD" "$1" 2>&1) || G_RC=$?
}

test_spend_guard_counts_gone_session() {
  printf '%s\n' sesn_01TEST1 > "$HOME/sessions"
  printf '{"id":"sesn_01TEST1","usage":{"list_cost":{"amount":"250"}}}\n' | stub_ant_reply beta:sessions.retrieve -
  guard 1
  assert_eq 0 "$G_RC"
  assert_contains "$G_OUT" 'spent=2.50'
  # the session is gone now: its last known cost still counts
  stub_ant_reply beta:sessions.retrieve - 1 <<< 'Error: 404 not_found_error'
  guard 1
  assert_eq 0 "$G_RC"
  assert_contains "$G_OUT" 'spent=2.50'
}

test_spend_guard_gone_session_with_no_cost_is_unknown() {
  printf '%s\n' sesn_01TEST2 > "$HOME/sessions"
  stub_ant_reply beta:sessions.retrieve - 1 <<< 'Error: 404 not_found_error'
  guard 1
  assert_eq 2 "$G_RC"
}
