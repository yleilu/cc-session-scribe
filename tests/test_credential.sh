# Tests of scripts/credential: the secret on stdin or from a local variable, the vault
# credential body, the job state and the rotation of a live session.

SECRET=TESTSECRET123
cred_cmd() { "$REPO/scripts/credential" "$@"; }
row_col() { ss_jobs_get "$PID" j | cut -f"$1"; }

test_secret_on_stdin_not_argv() {
  setup_cred
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq 1 "$(stub_ant_count beta:vaults:credentials.create)"
  assert_not_contains "$(stub_ant_argv beta:vaults:credentials.create 1)" "$SECRET"
  assert_contains "$(stub_ant_stdin beta:vaults:credentials.create 1)" "$SECRET"
  assert_contains "$(stub_ant_argv beta:vaults:credentials.create 1)" '"vlt_01TEST1"'
}

test_body_of_env_form() {
  setup_cred
  printf '%s\n' "$SECRET" | cred_cmd set j linear > /dev/null
  local body
  body=$(stub_ant_stdin beta:vaults:credentials.create 1)
  assert_eq linear "$(printf '%s' "$body" | jq -r .display_name)"
  assert_eq 'linear j' "$(printf '%s' "$body" | jq -r '.metadata | "\(.service) \(.job)"')"
  assert_eq 'environment_variable LINEAR_API_KEY limited api.linear.app' \
    "$(printf '%s' "$body" | jq -r '.auth | "\(.type) \(.secret_name) \(.networking.type) \(.networking.allowed_hosts | join(","))"')"
  assert_eq "$SECRET" "$(printf '%s' "$body" | jq -r .auth.secret_value)"
}

test_from_env() {
  setup_cred
  LIN=$SECRET cred_cmd set j linear --from-env LIN < /dev/null > /dev/null
  local body
  body=$(stub_ant_stdin beta:vaults:credentials.create 1)
  assert_contains "$body" "$SECRET"
  assert_eq LINEAR_API_KEY "$(printf '%s' "$body" | jq -r .auth.secret_name)"
  assert_not_contains "$(stub_ant_argv beta:vaults:credentials.create 1)" "$SECRET"
}

test_from_env_unset_fails() {
  setup_cred
  assert_exit 2 cred_cmd set j linear --from-env NOPE_UNSET < /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
}

test_sets_applied_when_all_set() {
  setup_cred
  printf '{"display_name":"linear"}\n' | stub_ant_default beta:vaults:credentials.list -
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq applied "$(row_col 4)"
}

test_stays_needs_credential_when_one_missing() {
  setup_cred
  printf '{"display_name":"other"}\n' | stub_ant_default beta:vaults:credentials.list -
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq needs-credential "$(row_col 4)"
}

test_rotates_live_session() {
  setup_cred
  ss_jobs_set "$PID" j state=needs-credential session-id=sesn_01TEST2 last-cost=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq '' "$(row_col 5)"
  assert_contains "$(cat "$SS_LOG")" ' rotate '
}

test_no_rotation_without_session() {
  setup_cred
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq 0 "$(stub_ant_count beta:sessions.retrieve)"
}

test_unknown_service_fails() {
  setup_cred
  assert_exit 2 cred_cmd set j github < /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
}

test_unknown_job_fails() {
  setup_cred
  assert_exit 2 cred_cmd set nope linear < /dev/null
}

test_no_vault_fails() {
  setup_cred
  mk_lockfile_for "$PID" j 1 -
  assert_exit 2 bash -c "printf x | '$REPO/scripts/credential' set j linear"
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
}

test_empty_secret_fails() {
  setup_cred
  assert_exit 2 cred_cmd set j linear < /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
}

test_create_failure_keeps_state() {
  setup_cred
  stub_ant_reply beta:vaults:credentials.create "$(fixture credential-create.json)" 1
  local rc=0
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc"
  assert_eq needs-credential "$(row_col 4)"
}

test_mcp_oauth_body() {
  setup_cred
  mk_job_files "$JD" 'services:' '  - name: linear' '    mcp: https://mcp.linear.app/mcp' '    credential: mcp_oauth'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "oauth"
  printf '{"access_token":"%s","refresh":{"token_endpoint":"https://x.invalid/t"}}' "$SECRET" | cred_cmd set j linear > /dev/null
  local body
  body=$(stub_ant_stdin beta:vaults:credentials.create 1)
  assert_eq 'mcp_oauth https://mcp.linear.app/mcp' "$(printf '%s' "$body" | jq -r '.auth | "\(.type) \(.mcp_server_url)"')"
  assert_eq "$SECRET" "$(printf '%s' "$body" | jq -r .auth.access_token)"
  assert_not_contains "$(stub_ant_argv beta:vaults:credentials.create 1)" "$SECRET"
}

test_static_bearer_body() {
  setup_cred
  mk_job_files "$JD" 'services:' '  - name: linear' '    mcp: https://mcp.linear.app/mcp' '    credential: static_bearer'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "bearer"
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  local body
  body=$(stub_ant_stdin beta:vaults:credentials.create 1)
  assert_eq "static_bearer https://mcp.linear.app/mcp $SECRET" \
    "$(printf '%s' "$body" | jq -r '.auth | "\(.type) \(.mcp_server_url) \(.token)"')"
}

test_secret_in_no_file() {
  setup_cred
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  local hits
  hits=$(grep -rl "$SECRET" "$SS_STATE_DIR" "$SS_EXPORT_ROOT" "$JD" 2>/dev/null || true)
  assert_eq '' "$hits"
  assert_not_contains "$(cat "$SS_LOG")" "$SECRET"
}

test_secret_not_in_output() {
  setup_cred
  local out
  out=$(printf '%s' "$SECRET" | cred_cmd set j linear 2>&1)
  assert_not_contains "$out" "$SECRET"
}
