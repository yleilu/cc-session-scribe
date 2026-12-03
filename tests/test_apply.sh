# Tests of scripts/apply: the plan, --yes, --background, the rotation, the schedule entries
# and the orphan report. The recovery after a lost lock file is in test_recovery.sh.

SVC=('services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]')

apply_cmd() { "$REPO/scripts/apply" "$@"; }
row_col() { ss_jobs_get "$PID" j | cut -f"$1"; }
call_keys() { jq -sr '.[].key' "$STUB_ANT_LOG"; }

# recommit_job <extra lead line>...: rewrite the job files of j with the lines, and commit.
recommit_job() {
  mk_job_files "$JD" "$@"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "change job"
}

test_plan_runs_dry_run_with_named_files() {
  setup_apply
  apply_cmd j > "$HOME/out"
  assert_eq 1 "$(stub_ant_count apply)"
  local argv
  argv=$(stub_ant_argv apply 1)
  assert_contains "$argv" '"--dry-run"'
  assert_contains "$argv" '"--lock-file"'
  assert_contains "$argv" '"src/agent.md"'
  assert_contains "$argv" '"src/memory_store.yaml"'
  assert_not_contains "$argv" '--yes'
  assert_not_contains "$argv" '--force'
  assert_not_contains "$argv" '--prune'
  assert_contains "$(cat "$HOME/out")" 'created    agent_01TEST2'
}

test_plan_holds_no_lock_after_exit() {
  setup_apply
  apply_cmd j > /dev/null
  assert_exit 1 ss_lock_held "apply.$PID.j"
}

test_plan_waits_for_apply_lock() {
  setup_apply
  hold_lock "apply.$PID.j" 5
  local rc=0
  SS_LOCK_WAIT=0.1 apply_cmd j > /dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc"
  assert_eq 0 "$(stub_ant_count apply)"
}

test_plan_prints_yes_line() {
  setup_apply
  local out
  out=$(apply_cmd j)
  assert_contains "$out" "After the yes of the user, run: cd '$(_ss_canon "$HOME/r")' && '"
  assert_contains "$out" "scripts/apply' 'j' --yes"
}

test_plan_from_worktree_uses_main_project() {
  setup_apply
  git -C "$HOME/r" worktree add -q "$HOME/wt" -b wt
  cd "$HOME/wt"
  local out
  out=$(apply_cmd j)
  assert_contains "$(stub_ant_argv apply 1)" "\"--lock-file\",\"$(ss_lockfile "$PID")\""
  assert_contains "$out" "cd '$(_ss_canon "$HOME/r")' && "
}

test_unknown_job_fails() {
  setup_apply
  assert_exit 2 apply_cmd nope
  assert_eq 0 "$(stub_ant_count apply)"
}

test_yes_writes_applied_row() {
  setup_apply
  apply_cmd j --yes > /dev/null
  assert_eq applied "$(row_col 4)"
  assert_eq "$(ss_job_hash "$JD" git)" "$(row_col 2)"
  local argv
  argv=$(stub_ant_argv apply 1)
  assert_contains "$argv" '"--yes"'
  assert_contains "$argv" "\"--lock-file\",\"$(ss_lockfile "$PID")\""
  assert_not_contains "$argv" '--dry-run'
  assert_exit 1 ss_lock_held "apply.$PID.j"
}

test_yes_needs_credential() {
  setup_apply
  recommit_job "${SVC[@]}"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  : > "$HOME/empty.jsonl"
  stub_ant_default beta:vaults:credentials.list "$HOME/empty.jsonl"
  apply_cmd j --yes > /dev/null
  assert_eq needs-credential "$(row_col 4)"
}

test_yes_credential_set_is_applied() {
  setup_apply
  recommit_job "${SVC[@]}"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  printf '{"id":"vcrd_01TEST1","display_name":"linear"}\n' | stub_ant_default beta:vaults:credentials.list -
  apply_cmd j --yes > /dev/null
  assert_eq applied "$(row_col 4)"
}

test_yes_names_vault_yaml() {
  setup_apply
  recommit_job "${SVC[@]}"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  apply_cmd j --yes > /dev/null
  assert_contains "$(stub_ant_argv apply 1)" '"src/vault.yaml"'
}

test_yes_installs_two_entries() {
  setup_apply
  recommit_job 'scribe-cadence: 2h' 'dream-schedule: "08:00"'
  apply_cmd j --yes > /dev/null
  assert_eq 2 "$("$REPO/scripts/schedule" list "$PID" j | wc -l | tr -d ' ')"
}

test_yes_one_entry_for_count_cadence() {
  setup_apply
  recommit_job 'scribe-cadence: 5msg' 'dream-schedule: "08:00"'
  apply_cmd j --yes > /dev/null
  local l
  l=$("$REPO/scripts/schedule" list "$PID" j)
  assert_eq 1 "$(printf '%s\n' "$l" | wc -l | tr -d ' ')"
  assert_eq dream "$(printf '%s\n' "$l" | cut -f1)"
}

test_yes_no_dream_schedule_removes_entry() {
  setup_apply
  "$REPO/scripts/schedule" install "$PID" j dream 08:00 "$HOME/r"
  apply_cmd j --yes > /dev/null
  assert_eq '' "$("$REPO/scripts/schedule" list "$PID" j)"
}

test_failure_keeps_row() {
  setup_apply
  ss_jobs_set "$PID" j job-hash=old state=applied
  stub_ant_reply apply - 1 <<< 'boom'
  assert_exit 1 apply_cmd j --yes
  assert_eq old "$(row_col 2)"
  assert_contains "$(cat "$SS_LOG")" 'boom'
}

test_refusal_no_force() {
  setup_apply
  stub_ant_reply apply - 1 <<< 'Error: src/agent.md changed outside this config'
  local out rc=0
  out=$(apply_cmd j --yes 2>&1) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" 'ant apply refused: Error: src/agent.md changed outside this config'
  assert_eq 1 "$(stub_ant_count apply)"
  assert_not_contains "$(stub_ant_argv apply 1)" '--force'
}

# stub_rotation: the replies that end the wait of ss_rotate at once.
stub_rotation() {
  ss_jobs_set "$PID" j state=applied session-id=sesn_01TEST2 last-cost=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
}

test_new_version_rotates() {
  setup_apply
  stub_rotation
  stub_lock_bump "$PID" j 2
  apply_cmd j --yes > /dev/null
  assert_eq '' "$(row_col 5)"
  assert_contains "$(cat "$SS_LOG")" ' rotate '
}

test_same_version_no_rotation() {
  setup_apply
  stub_rotation
  apply_cmd j --yes > /dev/null
  assert_eq sesn_01TEST2 "$(row_col 5)"
  assert_eq 0 "$(stub_ant_count beta:sessions.retrieve)"
}

test_skill_missing_keeps_row() {
  setup_apply
  recommit_job 'skills: [nope]'
  ss_jobs_set "$PID" j job-hash=old state=applied
  local out rc=0
  out=$(apply_cmd j --yes 2>&1) || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$out" 'a declared skill does not resolve (see the log)'
  assert_contains "$(cat "$SS_LOG")" 'skill-missing name=nope'
  assert_eq old "$(row_col 2)"
  assert_eq 0 "$(stub_ant_count apply)"
}

test_orphan_report_never_deletes() {
  setup_apply
  stub_lists_with_names "$PID" j
  cp "$STUB_ANT_DIR/beta:agents.list.default" "$HOME/agents.jsonl"
  jq -nc --arg p "$PID" '{id: "agent_01TEST99", name: "old", metadata: {project: $p, job: "j"}, archived_at: null}' >> "$HOME/agents.jsonl"
  jq -nc '{id: "agent_01TEST98", name: "other", metadata: {project: "x", job: "j"}, archived_at: null}' >> "$HOME/agents.jsonl"
  stub_ant_default beta:agents.list "$HOME/agents.jsonl"
  local out
  out=$(apply_cmd j --yes)
  assert_contains "$out" 'orphan agent agent_01TEST99 old'
  assert_not_contains "$out" 'agent_01TEST98'
  assert_not_contains "$out" 'orphan agent agent_01TEST1 '
  assert_not_contains "$out" 'orphan memory_store'
  assert_not_contains "$(call_keys)" 'archive'
  assert_not_contains "$(call_keys)" 'delete'
}

# orphan_lists: the lists of the job pair, plus one extra piece of each kind.
orphan_lists() {
  stub_lists_with_names "$PID" j
  local k f m
  m=$(jq -nc --arg p "$PID" '{project: $p, job: "j"}')
  for k in beta:environments.list:env_01TEST9 beta:memory-stores.list:memstore_01TEST9 beta:vaults.list:vlt_01TEST9; do
    f="$HOME/${k%%:*}"
    cp "$STUB_ANT_DIR/${k%:*}.default" "$f"
    jq -nc --arg id "${k##*:}" --argjson m "$m" '{id: $id, name: "old", metadata: $m, archived_at: null}' >> "$f"
    stub_ant_default "${k%:*}" "$f"
  done
}

test_orphan_report_covers_each_kind() {
  setup_apply
  orphan_lists
  jq -nc --arg p "$PID" '{id: "skill_01TEST9", display_title: "s", metadata: {project: $p, job: "j"}, archived_at: null}' |
    stub_ant_default beta:skills.list -
  local out
  out=$(apply_cmd j --yes)
  assert_contains "$out" 'orphan environment env_01TEST9 old'
  assert_contains "$out" 'orphan memory_store memstore_01TEST9 old'
  assert_contains "$out" 'orphan vault vlt_01TEST9 old'
  assert_contains "$out" 'orphan skill skill_01TEST9 s'
  assert_not_contains "$out" 'orphan environment env_01TEST1'
  assert_contains "$(stub_ant_argv beta:skills.list 1)" '"--source","custom"'
  assert_eq '["beta:environments","list","--max-items","-1","--format","jsonl"]' "$(stub_ant_argv beta:environments.list 1)"
}

test_orphan_report_skips_kind_without_metadata() {
  setup_apply
  orphan_lists
  printf '{"id":"skill_01TEST9","display_title":"s"}\n' | stub_ant_default beta:skills.list -
  local out
  out=$(apply_cmd j --yes)
  assert_not_contains "$out" 'orphan skill'
  assert_contains "$(cat "$SS_LOG")" 'orphan-report-skip kind=skill reason=no-metadata'
  assert_contains "$out" 'orphan vault vlt_01TEST9'
}

test_orphan_report_never_names_kept_store() {
  setup_apply
  local lock k
  lock=$(ss_lockfile "$PID")
  k="$(ss_export_dir_rel "$PID" j)/src/memory_store.yaml"
  jq --arg k "$k" 'del(.resources[$k])' "$lock" > "$lock.new" && mv "$lock.new" "$lock"
  orphan_lists
  local out
  out=$(apply_cmd j --yes)
  assert_not_contains "$out" 'orphan memory_store memstore_01TEST1'
  assert_contains "$out" 'orphan memory_store memstore_01TEST9'
}

test_credential_list_failure_keeps_state() {
  setup_apply
  recommit_job "${SVC[@]}"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  ss_jobs_set "$PID" j job-hash=old state=applied
  stub_ant_default beta:vaults:credentials.list - <<< 'boom'
  printf '5\n' > "$STUB_ANT_DIR/beta:vaults:credentials.list.default.exit"
  apply_cmd j --yes > /dev/null 2>&1
  assert_eq applied "$(row_col 4)"
  assert_ne old "$(row_col 2)"
  assert_contains "$(cat "$SS_LOG")" 'credential list failed'
}

test_credential_list_failure_first_apply_needs_credential() {
  setup_apply
  recommit_job "${SVC[@]}"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  stub_ant_default beta:vaults:credentials.list - <<< 'boom'
  printf '5\n' > "$STUB_ANT_DIR/beta:vaults:credentials.list.default.exit"
  apply_cmd j --yes > /dev/null 2>&1
  assert_eq needs-credential "$(row_col 4)"
}

test_background_applies() {
  setup_apply
  local out
  out=$(apply_cmd --background "$HOME/r" j)
  assert_eq '' "$out"
  assert_eq 1 "$(stub_ant_count apply)"
  assert_contains "$(stub_ant_argv apply 1)" '"--yes"'
  assert_eq applied "$(row_col 4)"
}

test_background_without_lock_file_does_nothing() {
  setup_apply
  rm -f "$(ss_lockfile "$PID")"
  stub_lists_with_names "$PID" j
  apply_cmd --background "$HOME/r" j
  assert_eq 0 "$(stub_ant_count apply)"
  assert_eq 0 "$(stub_ant_count beta:agents.list)"
  assert_contains "$(cat "$SS_LOG")" 'apply-skip reason=no-lead'
}

# --- A failed rotation sets the rotate-pending marker (final fix wave item 8) ---

test_failed_rotation_sets_rotate_pending() {
  setup_apply
  stub_rotation
  stub_lock_bump "$PID" j 2
  hold_lock "send.$PID.j" 3
  SS_WAIT_BOUND_SECS=0.3 apply_cmd j --yes > /dev/null 2>&1
  assert_eq sesn_01TEST2 "$(row_col 5)"
  assert_eq 1 "$(row_col 7)"
}

# --- One project file lock around ant apply (final fix wave item 9) ---

# stub_slow_apply: each "ant apply --yes" reads the lock file, waits 1 s, then writes it with
# the key ./marker-<job> added. Two applies with no lock between them lose one key.
stub_slow_apply() {
  local w="$HOME/.stub/bin/ant"
  mkdir -p "$HOME/.stub/bin"
  cat > "$w" <<EOS
#!/usr/bin/env bash
rc=0; "$REPO/tests/stub/ant" "\$@" || rc=\$?
case " \$* " in *" --yes "*) ;; *) exit "\$rc" ;; esac
prev='' lock=''
for a in "\$@"; do [ "\$prev" = --lock-file ] && lock=\$a; prev=\$a; done
old=\$(cat "\$lock")
sleep 1
printf '%s\n' "\$old" | jq --arg k "./marker-\${PWD##*/}" '.resources[\$k] = {kind: "x", id: "x"}' > "\$lock.new" && mv "\$lock.new" "\$lock"
exit "\$rc"
EOS
  chmod +x "$w"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

test_parallel_applies_keep_both_jobs() {
  setup_apply
  mk_job "$HOME/r" k
  mk_applied_row "$PID" k "$HOME/r/.claude/agents/k"
  stub_slow_apply
  apply_cmd j --yes > /dev/null 2>&1 &
  apply_cmd k --yes > /dev/null 2>&1 &
  wait
  assert_eq x "$(jq -r '.resources["./marker-j"].id' "$(ss_lockfile "$PID")")"
  assert_eq x "$(jq -r '.resources["./marker-k"].id' "$(ss_lockfile "$PID")")"
}

# --- The hashes come from export time (final fix wave item 19) ---

# stub_commit_during_apply: each "ant apply --yes" commits a change of the lead of j.
stub_commit_during_apply() {
  local w="$HOME/.stub/bin/ant"
  mkdir -p "$HOME/.stub/bin"
  cat > "$w" <<EOS
#!/usr/bin/env bash
rc=0; "$REPO/tests/stub/ant" "\$@" || rc=\$?
case " \$* " in *" --yes "*)
  printf 'late change\n' >> "$HOME/r/.claude/agents/j/agent.md"
  git -C "$HOME/r" commit -q -am late ;;
esac
exit "\$rc"
EOS
  chmod +x "$w"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

test_yes_records_hash_of_export_time() {
  local before
  setup_apply
  before=$(ss_job_hash "$JD" git)
  stub_commit_during_apply
  apply_cmd j --yes > /dev/null
  assert_eq "$before" "$(row_col 2)"
  # positive: the commit changed the hash, so the hook sees a change
  assert_ne "$before" "$(ss_job_hash "$JD" git)"
}

# --- The skill hash comes from before the skill copy (owner fix wave item 4) ---

# stub_skill_change_during_copy: the first cp of a SKILL.md changes the source skill first.
stub_skill_change_during_copy() {
  local w="$HOME/.stub/bin/cp" real
  real=$(command -v cp)
  mkdir -p "$HOME/.stub/bin"
  cat > "$w" <<EOS
#!/usr/bin/env bash
case "\$1" in */SKILL.md)
  if [ ! -e "$HOME/.stub/cp-done" ]; then
    : > "$HOME/.stub/cp-done"
    printf 'late change\n' >> "\$1"
  fi ;;
esac
exec "$real" "\$@"
EOS
  chmod +x "$w"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

test_yes_records_skill_hash_before_skill_copy() {
  local before
  setup_apply
  mkdir -p "$HOME/.claude/skills/s"
  printf 'v1\n' > "$HOME/.claude/skills/s/SKILL.md"
  recommit_job 'skills: [s]'
  before=$(ss_skill_hash "$HOME/r" '{"skills":["s"]}')
  stub_skill_change_during_copy
  apply_cmd j --yes > /dev/null
  [ -e "$HOME/.stub/cp-done" ] || fail "the stub cp did not run"
  assert_eq "$before" "$(row_col 3)"
  # positive: the change during the copy changed the hash, so the hook sees a change
  assert_ne "$before" "$(ss_skill_hash "$HOME/r" '{"skills":["s"]}')"
}

# --- Lock entries of an earlier export root (owner fix wave item 7) ---

# add_old_root_keys <job>: a copy of each entry of the job pair under an earlier export root
# (the same IDs, version 1), and one entry of a different job under that root.
add_old_root_keys() {
  local lock rel
  lock=$(ss_lockfile "$PID")
  rel=$(ss_export_dir_rel "$PID" "$1")
  jq --arg p "$rel/" --arg o "../../../../tmp/old-root/export/$PID/$1/" --arg k "../../../../tmp/old-root/export/$PID/k/src/agent.md" '
    .resources += ([.resources | to_entries[] | select(.key | startswith($p))
      | {key: ($o + (.key | ltrimstr($p))), value: (.value + (if .value.kind == "agent" then {version: "1"} else {} end))}] | from_entries)
    | .resources[$k] = {kind: "agent", id: "agent_01TESTk", version: "1"}' "$lock" > "$lock.new" && mv "$lock.new" "$lock"
}

test_apply_drops_old_root_keys_of_job() {
  local lock
  setup_apply
  add_old_root_keys j
  lock=$(ss_lockfile "$PID")
  assert_ne 0 "$(jq '[.resources | keys[] | select(contains("old-root/export/'"$PID"'/j/"))] | length' "$lock")"
  apply_cmd j --yes > /dev/null
  assert_eq 0 "$(jq '[.resources | keys[] | select(contains("old-root/export/'"$PID"'/j/"))] | length' "$lock")"
  # positive: the entries of the current root and of a different job stay
  assert_ne null "$(jq -r --arg k "$(ss_export_dir_rel "$PID" j)/src/agent.md" '.resources[$k].id' "$lock")"
  assert_eq agent_01TESTk "$(jq -r '.resources["../../../../tmp/old-root/export/'"$PID"'/k/src/agent.md"].id' "$lock")"
  assert_contains "$(cat "$SS_LOG")" 'lock-stale-keys'
}

test_plan_drops_old_root_keys_of_job() {
  setup_apply
  add_old_root_keys j
  apply_cmd j > /dev/null
  assert_eq 0 "$(jq '[.resources | keys[] | select(contains("old-root/export/'"$PID"'/j/"))] | length' "$(ss_lockfile "$PID")")"
}

test_refusal_writes_notice_with_next_step() {
  setup_apply
  stub_ant_reply apply - 1 <<< 'ant apply refused: update agent_01TEST1 ! edited outside this config'
  assert_exit 1 apply_cmd j --yes
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'changed outside this lock file'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'claude-lock.json'
  # positive: a different failure writes no such notice
  rm -f "$SS_STATE_DIR/$PID/j/notice"
  stub_ant_reply apply - 1 <<< 'boom'
  assert_exit 1 apply_cmd j --yes
  assert_eq '' "$(grep -F 'outside this lock file' "$SS_STATE_DIR/$PID/j/notice" 2>/dev/null || true)"
}

# --- Printed commands quote the job name (final fix wave item 18) ---

test_plan_yes_line_quotes_job() {
  setup_apply
  assert_contains "$(apply_cmd j)" "apply' 'j' --yes"
}

# --- No API key: one login-shell run, then a notice or an error, never an ant call ---

apply_login_count() { grep -c ' apply-login-env' "$SS_LOG" 2>/dev/null || true; }
stub_key_log() {
  # the stub ant records its environment key in no file, so a wrapper marks the key it saw
  mkdir -p "$HOME/keybin"
  printf '#!/bin/sh\nprintf "%%s\\n" "${ANTHROPIC_API_KEY:-}" >> "%s/ant-key.log"\nexec "%s/tests/stub/ant" "$@"\n' "$HOME" "$REPO" > "$HOME/keybin/ant"
  chmod +x "$HOME/keybin/ant"
  PATH="$HOME/keybin:$PATH"
  export PATH
}

test_background_login_shell_supplies_key() {
  setup_apply
  stub_key_log
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' apply_cmd --background "$HOME/r" j
  assert_eq 1 "$(shell_calls)"
  assert_eq 1 "$(apply_login_count)"
  assert_eq 1 "$(stub_ant_count apply)"
  assert_contains "$(cat "$HOME/ant-key.log")" 'from-profile'
  assert_eq applied "$(row_col 4)"
  assert_not_contains "$(cat "$SS_LOG")" 'from-profile'
}

test_background_no_key_writes_notice_and_keeps_row() {
  setup_apply
  fake_login_shell ':'
  ss_jobs_set "$PID" j state=asked
  ANTHROPIC_API_KEY='' apply_cmd --background "$HOME/r" j || true
  assert_eq 0 "$(stub_ant_count apply)"
  assert_eq 1 "$(apply_login_count)"
  assert_eq 1 "$(wc -l < "$SS_STATE_DIR/$PID/j/notice" | tr -d ' ')"
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'login shell found no ANTHROPIC_API_KEY'
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" '~/.zshenv'
  assert_contains "$(cat "$SS_LOG")" 'reason=no-api-key'
  assert_eq asked "$(row_col 4)"
  # positive: with a key in the environment, the same call applies
  ANTHROPIC_API_KEY=k apply_cmd --background "$HOME/r" j
  assert_eq 1 "$(stub_ant_count apply)"
}

test_foreground_no_key_names_cause_and_exits_1() {
  setup_apply
  fake_login_shell ':'
  local rc=0
  ANTHROPIC_API_KEY='' apply_cmd j --yes > /dev/null 2> "$HOME/err" || rc=$?
  assert_eq 1 "$rc"
  assert_eq 0 "$(stub_ant_count apply)"
  assert_contains "$(cat "$HOME/err")" 'ANTHROPIC_API_KEY'
  # the plan form needs the key too
  rc=0
  ANTHROPIC_API_KEY='' apply_cmd j > /dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc"
  assert_eq 0 "$(stub_ant_count apply)"
  # positive: with a key, the plan runs
  ANTHROPIC_API_KEY=k apply_cmd j > /dev/null
  assert_eq 1 "$(stub_ant_count apply)"
}

test_foreground_login_shell_supplies_key() {
  setup_apply
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' apply_cmd j --yes > /dev/null
  assert_eq 1 "$(shell_calls)"
  assert_eq 1 "$(stub_ant_count apply)"
}

test_apply_login_env_guard_stops_rerun() {
  setup_apply
  fake_login_shell 'export ANTHROPIC_API_KEY=from-profile'
  ANTHROPIC_API_KEY='' SS_LOGIN_ENV=1 apply_cmd --background "$HOME/r" j || true
  assert_eq 0 "$(shell_calls)"
  assert_eq 0 "$(stub_ant_count apply)"
  assert_contains "$(cat "$SS_STATE_DIR/$PID/j/notice")" 'no login shell ran'
  # positive: a key in the environment never starts the login shell
  apply_cmd --background "$HOME/r" j
  assert_eq 0 "$(shell_calls)"
  assert_eq 1 "$(stub_ant_count apply)"
}

test_apply_login_shell_gets_no_stdin_and_keeps_arguments() {
  setup_apply
  fake_login_shell 'cat > "$HOME/fake-shell.stdin"; export ANTHROPIC_API_KEY=from-profile'
  printf 'typed\n' | ANTHROPIC_API_KEY='' apply_cmd j --yes > "$HOME/out"
  assert_eq 0 "$(wc -c < "$HOME/fake-shell.stdin" | tr -d ' ')"
  assert_eq 1 "$(stub_ant_count apply)"
  assert_contains "$(stub_ant_argv apply 1)" '"--yes"'
  assert_contains "$(cat "$HOME/out")" 'created'
}
