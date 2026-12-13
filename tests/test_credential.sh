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

test_from_env_empty_name_fails() {
  setup_cred
  assert_exit 2 cred_cmd set j linear --from-env '' < /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
}

# bad_ant: an ant that echoes its request body to stderr and fails, as a server error can.
bad_ant() {
  mkdir -p "$HOME/.stub/bin"
  {
    echo '#!/usr/bin/env bash'
    echo 'case "$*" in *credentials*create*|*credentials*update*) echo "bad request: $(cat)" >&2; exit 1 ;; esac'
    printf 'exec %q "$@"\n' "$REPO/tests/stub/ant"
  } > "$HOME/.stub/bin/ant"
  chmod +x "$HOME/.stub/bin/ant"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

test_failure_redacts_secret() {
  setup_cred
  bad_ant
  local out err rc=0
  out=$(printf '%s' "$SECRET" | cred_cmd set j linear 2> "$HOME/err") || rc=$?
  err=$(cat "$HOME/err")
  assert_eq 1 "$rc"
  assert_not_contains "$out" "$SECRET"
  assert_not_contains "$err" "$SECRET"
  assert_not_contains "$(cat "$SS_LOG")" "$SECRET"
  assert_contains "$err" 'bad request:'
  assert_contains "$err" '[REDACTED]'
}

test_failure_redacts_oauth_values() {
  setup_cred
  mk_job_files "$JD" 'services:' '  - name: linear' '    mcp: https://mcp.linear.app/mcp' '    credential: mcp_oauth'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "oauth"
  bad_ant
  local err rc=0
  printf '{"access_token":"%s"}' "$SECRET" | cred_cmd set j linear > /dev/null 2> "$HOME/err" || rc=$?
  err=$(cat "$HOME/err")
  assert_eq 1 "$rc"
  assert_not_contains "$err" "$SECRET"
  assert_contains "$err" '[REDACTED]'
}

# existing_cred <secret_name> <mcp url>: the credential list holds one credential of the vault.
existing_cred() {
  jq -nc --arg n "$1" --arg u "$2" '{id: "vcrd_01TEST9", archived_at: null, display_name: "linear",
    auth: (if $n != "" then {type: "environment_variable", secret_name: $n} else {type: "static_bearer", mcp_server_url: $u} end)}' |
    stub_ant_default beta:vaults:credentials.list -
}

test_replace_updates_env_credential() {
  setup_cred
  existing_cred LINEAR_API_KEY ''
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
  assert_eq 1 "$(stub_ant_count beta:vaults:credentials.update)"
  local argv body
  argv=$(stub_ant_argv beta:vaults:credentials.update 1)
  body=$(stub_ant_stdin beta:vaults:credentials.update 1)
  assert_contains "$argv" '"vcrd_01TEST9"'
  assert_not_contains "$argv" "$SECRET"
  assert_eq "environment_variable $SECRET api.linear.app" \
    "$(printf '%s' "$body" | jq -r '.auth | "\(.type) \(.secret_value) \(.networking.allowed_hosts | join(","))"')"
  assert_eq applied "$(row_col 4)"
}

test_replace_updates_bearer_by_mcp_url() {
  setup_cred
  mk_job_files "$JD" 'services:' '  - name: linear' '    mcp: https://mcp.linear.app/mcp' '    credential: static_bearer'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "bearer"
  existing_cred '' https://mcp.linear.app/mcp
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.create)"
  assert_eq "static_bearer $SECRET" \
    "$(stub_ant_stdin beta:vaults:credentials.update 1 | jq -r '.auth | "\(.type) \(.token)"')"
}

test_replace_other_secret_name_creates() {
  setup_cred
  existing_cred OTHER_KEY ''
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq 1 "$(stub_ant_count beta:vaults:credentials.create)"
  assert_eq 0 "$(stub_ant_count beta:vaults:credentials.update)"
}

test_replace_rotates_live_session() {
  setup_cred
  existing_cred LINEAR_API_KEY ''
  ss_jobs_set "$PID" j session-id=sesn_01TEST2 last-cost=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null
  assert_eq '' "$(row_col 5)"
}

test_update_failure_keeps_state() {
  setup_cred
  existing_cred LINEAR_API_KEY ''
  stub_ant_reply beta:vaults:credentials.update "$(fixture credential-create.json)" 1
  local rc=0
  printf '%s' "$SECRET" | cred_cmd set j linear > /dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc"
  assert_eq needs-credential "$(row_col 4)"
}

# --- A failed rotation sets the rotate-pending marker (final fix wave item 8) ---

test_failed_rotation_sets_rotate_pending() {
  setup_cred
  ss_jobs_set "$PID" j state=needs-credential session-id=sesn_01TEST2 last-cost=1
  hold_lock "send.$PID.j" 3
  printf '%s' "$SECRET" | SS_WAIT_BOUND_SECS=0.3 cred_cmd set j linear > /dev/null 2>&1
  assert_eq sesn_01TEST2 "$(row_col 5)"
  assert_eq 1 "$(row_col 7)"
}
