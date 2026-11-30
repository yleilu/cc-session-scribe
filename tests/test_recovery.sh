# Tests of the recovery after a lost lock file (ss_recover in scripts/apply) and its fallback.

SVC=('services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]')

apply_cmd() { "$REPO/scripts/apply" "$@"; }

# setup_lost: setup_apply, then the lock file of the project is gone.
setup_lost() {
  setup_apply
  rm -f "$(ss_lockfile "$PID")"
}

empty_lists() {
  : > "$HOME/empty.jsonl"
  local k
  for k in beta:agents.list beta:environments.list beta:memory-stores.list beta:vaults.list; do
    stub_ant_default "$k" "$HOME/empty.jsonl"
  done
}

test_recovery_finds_pieces_by_name() {
  setup_lost
  stub_lists_with_names "$PID" j
  local out ed
  out=$(apply_cmd j)
  assert_contains "$out" 'recovered agent agent_01TEST1'
  assert_contains "$out" 'recovered agent agent_01TEST2'
  assert_contains "$out" 'recovered environment env_01TEST1'
  assert_contains "$out" 'recovered memory_store memstore_01TEST1'
  assert_not_contains "$out" 'new agent'
  assert_no_file "$(ss_lockfile "$PID")"
  ed=$(ss_export_dir "$PID" j)
  assert_contains "$(stub_ant_argv apply 1)" "\"--lock-file\",\"$ed/claude-lock.json\""
  assert_eq agent_01TEST1 "$(jq -r '.resources["./src/agent.md"].id' "$ed/claude-lock.json")"
  assert_eq agent_01TEST2 "$(jq -r '.resources["./src/scribe/agent.md"].id' "$ed/claude-lock.json")"
}

test_recovery_none_found() {
  setup_lost
  empty_lists
  local out
  out=$(apply_cmd j)
  assert_contains "$out" 'new agent'
  assert_contains "$out" 'new environment'
  assert_contains "$out" 'new memory_store'
  assert_not_contains "$out" 'recovered'
  assert_eq 0 "$(jq '.resources | length' "$(ss_export_dir "$PID" j)/claude-lock.json")"
}

test_recovery_skips_archived_and_other_names() {
  setup_lost
  empty_lists
  {
    jq -nc --arg n "cc-session-scribe/$PID/j" '{id: "agent_01TEST7", name: $n, version: 1, archived_at: "2026-11-01T00:00:00Z"}'
    jq -nc --arg n "cc-session-scribe/$PID/jj" '{id: "agent_01TEST8", name: $n, version: 1, archived_at: null}'
  } | stub_ant_default beta:agents.list -
  local out
  out=$(apply_cmd j)
  assert_not_contains "$out" 'recovered agent'
  assert_contains "$out" 'new agent'
}

test_recovery_list_failure_stops() {
  setup_lost
  stub_lists_with_names "$PID" j
  stub_ant_reply beta:environments.list - 1 <<< 'boom'
  assert_exit 1 apply_cmd j
  assert_eq 0 "$(stub_ant_count apply)"
}

test_recovery_moves_lock_after_yes() {
  setup_lost
  stub_lists_with_names "$PID" j
  apply_cmd j --yes > /dev/null
  local lock ed k abs
  lock=$(ss_lockfile "$PID")
  assert_file "$lock"
  assert_contains "$(cat "$lock")" 'memstore_01TEST1'
  ed=$(ss_export_dir "$PID" j)
  [ "$(jq '.resources | length' "$lock")" -ge 4 ] || fail "few keys: $(cat "$lock")"
  while IFS= read -r k; do
    abs=$(cd "$(dirname "$lock")" && cd "$(dirname "$k")" && pwd -P)/$(basename "$k")
    assert_file "$abs"
    assert_contains "$abs" "$ed/"
  done < <(jq -r '.resources | keys[]' "$lock")
  assert_contains "$(stub_ant_argv apply 2)" '"--yes"'
  assert_contains "$(stub_ant_argv apply 2)" "\"--lock-file\",\"$lock\""
  assert_eq '' "$(ls -A "$(dirname "$lock")" | grep -v -e '^claude-lock.json$' -e '^jobs$' || true)"
}

test_recovery_vault_by_display_name() {
  setup_lost
  mk_job_files "$JD" "${SVC[@]}"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m svc
  stub_lists_with_names "$PID" j
  local out
  out=$(apply_cmd j)
  assert_contains "$out" 'recovered vault vlt_01TEST1'
}

test_recovery_vault_needs_metadata() {
  setup_lost
  mk_job_files "$JD" "${SVC[@]}"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m svc
  stub_lists_with_names "$PID" j
  jq -nc --arg n "cc-session-scribe/$PID/j" '{id: "vlt_01TEST1", display_name: $n, metadata: {}, archived_at: null}' |
    stub_ant_default beta:vaults.list -
  local out
  out=$(apply_cmd j)
  assert_contains "$out" 'new vault'
}

test_recovery_no_fallback_when_unchanged() {
  setup_lost
  stub_lists_with_names "$PID" j
  stub_ant_reply apply "$(fixture apply-dry-run-unchanged.txt)"
  local out
  out=$(apply_cmd j)
  assert_not_contains "$out" 'recovery fallback'
  assert_eq 1 "$(stub_ant_count apply)"
}

test_recovery_fallback_store_only() {
  setup_lost
  stub_lists_with_names "$PID" j
  stub_ant_reply apply "$(fixture apply-dry-run-new.txt)"
  local out
  out=$(apply_cmd j)
  assert_contains "$out" 'recovery fallback: only the memory store is kept'
  assert_eq 2 "$(stub_ant_count apply)"
  assert_contains "$(stub_ant_argv apply 1)" 'memory_store.yaml'
  assert_not_contains "$(stub_ant_argv apply 2)" 'memory_store.yaml'
  assert_contains "$(stub_ant_argv apply 2)" '"--dry-run"'
  assert_eq 0 "$(jq '.resources | length' "$(ss_export_dir "$PID" j)/claude-lock.json")"
}

test_recovery_fallback_after_yes() {
  setup_lost
  stub_lists_with_names "$PID" j
  stub_ant_reply apply "$(fixture apply-dry-run-new.txt)"
  apply_cmd j --yes > /dev/null
  assert_eq 2 "$(stub_ant_count apply)"
  assert_contains "$(stub_ant_argv apply 2)" '"--yes"'
  assert_not_contains "$(stub_ant_argv apply 2)" 'memory_store.yaml'
  assert_eq 0 "$(jq '.resources | length' "$(ss_lockfile "$PID")")"
}

# drop_store_entry: the lock file of the project loses the memory store of j.
drop_store_entry() {
  local lock k
  lock=$(ss_lockfile "$PID")
  k="$(ss_export_dir_rel "$PID" j)/src/memory_store.yaml"
  jq --arg k "$k" 'del(.resources[$k])' "$lock" > "$lock.new" && mv "$lock.new" "$lock"
}

# The lock file holds no store of the job, and the cloud holds one: the apply must not create
# a second store.
test_store_in_cloud_leaves_store_out() {
  setup_apply
  drop_store_entry
  stub_lists_with_names "$PID" j
  apply_cmd j --yes > /dev/null
  assert_not_contains "$(stub_ant_argv apply 1)" 'memory_store.yaml'
  assert_contains "$(stub_ant_argv apply 1)" '"src/agent.md"'
}

test_store_in_cloud_leaves_store_out_of_plan() {
  setup_apply
  drop_store_entry
  stub_lists_with_names "$PID" j
  apply_cmd j > /dev/null
  assert_contains "$(stub_ant_argv apply 1)" '"--dry-run"'
  assert_not_contains "$(stub_ant_argv apply 1)" 'memory_store.yaml'
}

# The agents exist, the store create failed: no store in the lock file or in the cloud.
test_agents_without_store_creates_store() {
  setup_apply
  drop_store_entry
  empty_lists
  apply_cmd j --yes > /dev/null
  assert_contains "$(stub_ant_argv apply 1)" '"src/memory_store.yaml"'
}

test_store_list_failure_stops() {
  setup_apply
  drop_store_entry
  stub_ant_reply beta:memory-stores.list - 1 <<< 'boom'
  assert_exit 1 apply_cmd j --yes
  assert_eq 0 "$(stub_ant_count apply)"
}

test_fallback_then_failed_yes_no_second_store() {
  setup_lost
  stub_lists_with_names "$PID" j
  stub_ant_reply apply "$(fixture apply-dry-run-new.txt)"
  stub_ant_reply apply - 1 <<< 'boom'
  assert_exit 1 apply_cmd j --yes
  # The fallback lock file holds no lead of j, so the second run takes the recovery again
  # (per job trigger): a dry run, then the apply. The dry run plans the same creates as in the
  # first run, so the fallback applies again and the store stays out.
  stub_ant_reply apply "$(fixture apply-dry-run-new.txt)"
  apply_cmd j --yes > /dev/null
  assert_eq 4 "$(stub_ant_count apply)"
  assert_contains "$(stub_ant_argv apply 4)" '"--yes"'
  assert_not_contains "$(stub_ant_argv apply 4)" 'memory_store.yaml'
}

test_fallback_without_found_store_names_store() {
  setup_lost
  stub_lists_with_names "$PID" j
  : > "$HOME/empty.jsonl"
  stub_ant_default beta:memory-stores.list "$HOME/empty.jsonl"
  stub_ant_reply apply "$(fixture apply-dry-run-new.txt)"
  apply_cmd j --yes > /dev/null
  assert_contains "$(stub_ant_argv apply 2)" '"src/memory_store.yaml"'
}

test_recovery_yes_without_state_dir() {
  setup_lost
  rm -rf "${SS_STATE_DIR:?}/$PID"
  stub_lists_with_names "$PID" j
  apply_cmd j --yes > /dev/null
  assert_file "$(ss_lockfile "$PID")"
}

test_new_job_names_store() {
  setup_apply
  local lock
  lock=$(ss_lockfile "$PID")
  jq '.resources = {}' "$lock" > "$lock.new" && mv "$lock.new" "$lock"
  apply_cmd j --yes > /dev/null
  assert_contains "$(stub_ant_argv apply 1)" '"src/memory_store.yaml"'
}

# The recovery trigger is per job: a lock file that another job wrote again, with no lead of
# job b, makes "apply b" recover b. The entries of j stay in the lock file.
test_recovery_per_job_when_lock_lacks_lead() {
  setup_apply
  mk_job "$HOME/r" b
  stub_lists_with_names "$PID" b
  local out lock relj relb
  out=$(apply_cmd b)
  assert_contains "$out" 'recovered agent agent_01TEST1'
  apply_cmd b --yes > /dev/null
  lock=$(ss_lockfile "$PID")
  relj=$(ss_export_dir_rel "$PID" j)
  relb=$(ss_export_dir_rel "$PID" b)
  assert_ne null "$(jq -r --arg k "$relj/src/agent.md" '.resources[$k].id' "$lock")"
  assert_eq agent_01TEST1 "$(jq -r --arg k "$relb/src/agent.md" '.resources[$k].id' "$lock")"
}

# Positive twin: a lock file that holds the lead of j gives no recovery for j.
test_recovery_not_run_when_lock_holds_lead() {
  setup_apply
  stub_lists_with_names "$PID" j
  local out
  out=$(apply_cmd j)
  assert_not_contains "$out" 'recovered'
  assert_eq 0 "$(stub_ant_count beta:agents.list)"
}

# A lock file that jq cannot read stays as it is: the merge writes no empty lock file.
test_recovery_merge_keeps_unreadable_lock() {
  setup_apply
  mk_job "$HOME/r" b
  stub_lists_with_names "$PID" b
  printf 'not json\n' > "$(ss_lockfile "$PID")"
  assert_exit 1 apply_cmd b --yes
  assert_eq 'not json' "$(cat "$(ss_lockfile "$PID")")"
}

# An export root under the state dir: the recovered keys of the project lock start with ./,
# and a later apply finds the lead (no second recovery).
test_recovery_keys_dot_with_export_under_state_dir() {
  setup_lost
  SS_EXPORT_ROOT="$SS_STATE_DIR/$PID/exp"
  export SS_EXPORT_ROOT
  stub_lists_with_names "$PID" j
  apply_cmd j --yes > /dev/null || fail "apply --yes failed"
  local lock k
  lock=$(ss_lockfile "$PID")
  for k in $(jq -r '.resources | keys[]' "$lock"); do
    case $k in ./*) ;; *) fail "bare key $k" ;; esac
  done
  assert_eq agent_01TEST1 "$(jq -r '.resources["./exp/'"$PID"'/j/src/agent.md"].id' "$lock")"
  assert_not_contains "$(apply_cmd j)" 'recovered'
}

# --- Old-root keys of the job pair go at the merge (owner fix wave item 7) ---

test_recovery_merge_drops_old_root_keys() {
  local lock rel
  setup_apply
  stub_lists_with_names "$PID" j
  lock=$(ss_lockfile "$PID")
  rel=$(ss_export_dir_rel "$PID" j)
  # the lock file holds the job pair only under an earlier export root, and a different job
  jq --arg p "$rel/" --arg o "../../../../tmp/old-root/export/$PID/j/" '
    .resources = ([.resources | to_entries[] | select(.key | startswith($p))
      | {key: ($o + (.key | ltrimstr($p))), value: .value}] | from_entries)
    | .resources["./other/k/src/agent.md"] = {kind: "agent", id: "agent_01TESTk", version: "1"}' "$lock" > "$lock.new"
  mv "$lock.new" "$lock"
  apply_cmd j --yes > /dev/null
  assert_eq 0 "$(jq '[.resources | keys[] | select(contains("old-root"))] | length' "$lock")"
  # positive: the recovered entries of the current root and the different job are there
  assert_eq agent_01TEST1 "$(jq -r --arg k "$rel/src/agent.md" '.resources[$k].id' "$lock")"
  assert_eq agent_01TESTk "$(jq -r '.resources["./other/k/src/agent.md"].id' "$lock")"
}
