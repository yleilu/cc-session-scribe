#!/usr/bin/env bash
# lib-cloud.sh: the ant wrapper, export dir, lock-file reads, session facts and credential state.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Cloud pieces, Budgets and the ledger,
# docs/specs/scribe.md -> A failed turn, The advance check, docs/specs/job-agent.md -> Credentials.
# bash 3.2: no associative arrays, no mapfile.

# --- The ant wrapper ---
# _ss_ant_run <args...>: run ant, keep the stdin of the caller. Log a nonzero exit.
_ss_ant_run() {
  local rc=0
  ant "$@" || rc=$?
  [ "$rc" = 0 ] || ss_log - - ant-error "cmd=${1:-} ${2:-} rc=$rc"
  return "$rc"
}

# ss_ant <args...>: ant with stdin closed, so a loop input is never read as a request body.
ss_ant() {
  _ss_ant_run "$@" </dev/null
}

# ss_ant_body <args...>: ant with the stdin of the caller, for a request body.
ss_ant_body() {
  _ss_ant_run "$@"
}

# ss_ant_list <args...>: a list call that returns each row, as JSONL.
ss_ant_list() {
  ss_ant "$@" --max-items -1 --format jsonl
}

# --- Export dir (D14) ---
# _ss_canon_mk <dir>: create the dir and print its canonical path.
_ss_canon_mk() {
  mkdir -p "$1" && (cd "$1" && pwd -P)
}

# ss_export_dir <project-id> <job>: one fixed dir for each job pair.
ss_export_dir() {
  local root
  root=$(_ss_canon_mk "$SS_EXPORT_ROOT") || return 1
  _ss_canon_mk "$root/$1/$2"
}

# ss_export_dir_rel <project-id> <job>: the export dir relative to $SS_STATE_DIR/<project-id>/.
# This is the form of a key of the lock file.
ss_export_dir_rel() {
  local abs base i=0 n rel='' a b
  abs=$(ss_export_dir "$1" "$2") || return 1
  base=$(_ss_canon_mk "$SS_STATE_DIR/$1") || return 1
  # Split both paths at "/", drop the common leading parts, then climb and descend.
  local IFS=/
  set -f
  a=($abs)
  b=($base)
  set +f
  IFS=$' \t\n'
  n=${#a[@]}
  [ "${#b[@]}" -ge "$n" ] || n=${#b[@]}
  while [ "$i" -lt "$n" ] && [ "${a[$i]:-}" = "${b[$i]:-}" ]; do i=$((i + 1)); done
  local j=$i
  while [ "$j" -lt "${#b[@]}" ]; do rel="$rel../"; j=$((j + 1)); done
  j=$i
  while [ "$j" -lt "${#a[@]}" ]; do rel="$rel${a[$j]}/"; j=$((j + 1)); done
  printf '%s\n' "${rel%/}"
}

# --- Lock file ---
ss_lockfile() {
  printf '%s\n' "$SS_STATE_DIR/$1/claude-lock.json"
}

# ss_lock_ids <project-id> <job>: the cloud IDs of one job pair, as JSON.
# {"lead","helpers":{<helper>:id},"environment","memory_store","vault","versions":{<file>:n}}
# Only the keys under the export dir of the job pair count. A missing lock file gives nulls.
ss_lock_ids() {
  local lock rel
  lock=$(ss_lockfile "$1")
  rel=$(ss_export_dir_rel "$1" "$2") || return 1
  if [ ! -f "$lock" ]; then
    printf '%s\n' '{"lead":null,"helpers":{},"environment":null,"memory_store":null,"vault":null,"versions":{}}'
    return 0
  fi
  jq -c --arg p "$rel/" '
    [.resources | to_entries[] | select(.key | startswith($p))
      | {file: (.key | ltrimstr($p)), kind: .value.kind, id: .value.id, version: .value.version}] as $r
    | {lead: ([$r[] | select(.kind == "agent" and (.file | test("^src/agent\\.md$"))) | .id][0]),
       helpers: ([$r[] | select(.kind == "agent" and (.file | test("^src/[^/]+/agent\\.md$")))
                  | {key: (.file | split("/")[1]), value: .id}] | from_entries),
       environment: ([$r[] | select(.kind == "environment") | .id][0]),
       memory_store: ([$r[] | select(.kind == "memory_store") | .id][0]),
       vault: ([$r[] | select(.kind == "vault") | .id][0]),
       versions: ([$r[] | select(.kind == "agent") | {key: .file, value: (.version | tonumber)}] | from_entries)}
  ' "$lock"
}

# --- Session facts ---
# ss_session_json <sid>: the retrieve JSON.
ss_session_json() {
  ss_ant beta:sessions retrieve --session-id "$1" --format json
}

ss_session_status() {
  printf '%s' "$1" | jq -r '.status'
}

# ss_cost_cents <json>: the list cost so far, in cents.
ss_cost_cents() {
  printf '%s' "$1" | jq -r '.usage.list_cost.amount'
}

# ss_budget_cents <json>: the budget limit, in cents.
ss_budget_cents() {
  printf '%s' "$1" | jq -r '.budget.max_list_cost.amount'
}

# ss_at_budget <json>: exit 0 when the cost is at or above the budget.
ss_at_budget() {
  printf '%s' "$1" | jq -e '(.usage.list_cost.amount | tonumber) >= (.budget.max_list_cost.amount | tonumber)' >/dev/null
}

# ss_child_threads <sid>: the count of threads other than the primary thread.
ss_child_threads() {
  local rows
  rows=$(ss_ant_list beta:sessions:threads list --session-id "$1") || return 1
  printf '%s\n' "$rows" | jq -s '[.[] | select(.parent_thread_id != null)] | length'
}

# ss_events <sid>: the event list as JSONL.
ss_events() {
  ss_ant_list beta:sessions:events list --session-id "$1"
}

# ss_last_turn_failed <events-file>: exit 0 when the last turn failed (D12).
# The last session.status_idle has a stop reason outside SS_OK_STOP_REASONS,
# or a session.error comes after the last user.message.
ss_last_turn_failed() {
  jq -sre --arg ok " $SS_OK_STOP_REASONS " '
    (map(.type) | rindex("user.message")) as $u
    | ([.[] | select(.type == "session.status_idle")] | last) as $idle
    | (($idle != null and ($ok | contains(" " + ($idle.stop_reason.type // "") + " ") | not))
       or ($u != null and ([.[$u:][] | select(.type == "session.error")] | length) > 0))
  ' "$1" >/dev/null
}

# ss_all_processed <events-file>: exit 0 when each user.message has a processed_at.
ss_all_processed() {
  jq -se '[.[] | select(.type == "user.message" and .processed_at == null)] | length == 0' "$1" >/dev/null
}

# ss_store_fingerprint <store-id>: one hash over the memory paths and their content_sha256.
# It reads the list only: no --view, no memory retrieve (scribe intent 8).
ss_store_fingerprint() {
  local rows
  rows=$(ss_ant_list beta:memory-stores:memories list --memory-store-id "$1" --path-prefix /) || return 1
  printf '%s\n' "$rows" | jq -r 'select(.path != null) | "\(.path) \(.content_sha256)"' | LC_ALL=C sort | ss_hash
}

# --- Credential state ---
# ss_cred_state <project-id> <job> <job-dir>: prints applied or needs-credential.
ss_cred_state() {
  local names vault creds name
  names=$(ss_fm_json "$3/agent.md" | jq -r '(.services // [])[] | .name') || return $?
  vault=$(ss_lock_ids "$1" "$2" | jq -r '.vault // empty')
  if [ -z "$names" ] || [ -z "$vault" ]; then
    echo applied
    return 0
  fi
  creds=$(ss_ant_list beta:vaults:credentials list --vault-id "$vault" | jq -r '.display_name // empty') || return 1
  while IFS= read -r name; do
    printf '%s\n' "$creds" | grep -Fxq -- "$name" || {
      echo needs-credential
      return 0
    }
  done <<< "$names"
  echo applied
}
