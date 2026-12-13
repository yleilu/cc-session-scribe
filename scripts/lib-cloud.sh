#!/usr/bin/env bash
# lib-cloud.sh: the ant wrapper, export dir, lock-file reads, session facts and credential state.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Cloud pieces, Budgets and the ledger,
# docs/specs/scribe.md -> A failed turn, The advance check, docs/specs/job-agent.md -> Credentials.
# bash 3.2: no associative arrays and no bash 4 array builtins.

# --- The ant wrapper ---
# Limits (overview -> Send and collect). Provisional, not measured: a normal
# call ends in seconds, so a call that runs 300 seconds is stuck. An upload and an apply move
# more data, so they get the long limit.
SS_ANT_TIMEOUT="${SS_ANT_TIMEOUT:-300}"
SS_ANT_TIMEOUT_LONG="${SS_ANT_TIMEOUT_LONG:-1800}"
# The wait between TERM and KILL. Provisional, not measured.
SS_ANT_KILL_GRACE="${SS_ANT_KILL_GRACE:-5}"
# The step of the watcher sleep, in seconds. A test sets a unique value to name the watcher.
SS_ANT_TICK="${SS_ANT_TICK:-1}"

# _ss_ant_limit <args...>: the limit in seconds for the call. "files upload", "files download" and "apply" are long.
_ss_ant_limit() {
  case "${1:-} ${2:-}" in
    "files upload" | "files download" | "apply "*) printf '%s\n' "$SS_ANT_TIMEOUT_LONG" ;;
    *) printf '%s\n' "$SS_ANT_TIMEOUT" ;;
  esac
}

# _ss_ant_alive <pid>: true while the process runs. A zombie that nobody reaped counts as gone.
_ss_ant_alive() {
  case "$(ps -o stat= -p "$1" 2>/dev/null)" in Z* | '') return 1 ;; esac
}

# _ss_ant_watch <ant-pid> <flag-file> <limit>: wait the limit, then stop the ant child. It writes
# the flag first, so the caller knows that the limit ended the call. It signals the child only while
# the child is a live child of the caller: a reaped PID that another process reuses is never hit.
# The watcher sleeps in steps of SS_ANT_TICK (1 second), with no trap and no wait on a signal, so
# the TERM of the caller always ends it at once (bash 3.2 can defer a trap while wait starts).
_ss_ant_watch() {
  local cpid="$1" flag="$2" limit="$3" parent='' n=0
  while [ "$n" -lt "$limit" ]; do sleep "$SS_ANT_TICK"; n=$((n + 1)); done
  # The PPID of a plain sh child is this watcher, so its ps line gives the caller.
  sh -c 'ps -o ppid= -p $PPID' > "$flag.parent"
  read -r parent < "$flag.parent"
  [ "$(ps -o ppid= -p "$cpid" 2>/dev/null | tr -d ' ')" = "$parent" ] && _ss_ant_alive "$cpid" || exit 0
  echo 1 > "$flag"
  kill -TERM "$cpid" 2>/dev/null
  n=0
  while [ "$n" -lt "$SS_ANT_KILL_GRACE" ] && _ss_ant_alive "$cpid"; do sleep "$SS_ANT_TICK"; n=$((n + 1)); done
  ! _ss_ant_alive "$cpid" || kill -KILL "$cpid" 2>/dev/null
  exit 0
}

# _ss_ant_stop <signal-number>: the handler of INT, TERM and HUP while a call runs. A background job
# of a script ignores INT, so a Ctrl-C reaches ant only through this handler. It stops the watcher,
# sends TERM to ant, sends KILL after SS_ANT_KILL_GRACE seconds, reaps both, removes the files,
# restores the traps of the caller and exits with 128 plus the signal number, as a shell does.
# It waits only for its own two PIDs: the shell can hold other children, for example the event stream.
_ss_ant_stop() {
  local sig="$1" n=0
  [ -z "${_SS_ANT_WPID:-}" ] || kill -TERM "$_SS_ANT_WPID" 2>/dev/null
  if [ -n "${_SS_ANT_CPID:-}" ]; then
    kill -TERM "$_SS_ANT_CPID" 2>/dev/null
    # A zombie answers kill -0, so the poll reads the process state.
    while _ss_ant_alive "$_SS_ANT_CPID" && [ "$n" -lt $((SS_ANT_KILL_GRACE * 10)) ]; do
      sleep 0.1
      n=$((n + 1))
    done
    ! _ss_ant_alive "$_SS_ANT_CPID" || kill -KILL "$_SS_ANT_CPID" 2>/dev/null
    wait "$_SS_ANT_CPID" 2>/dev/null
  fi
  [ -z "${_SS_ANT_WPID:-}" ] || wait "$_SS_ANT_WPID" 2>/dev/null
  rm -f "$_SS_ANT_FLAG" "$_SS_ANT_FLAG.parent" "$_SS_ANT_FLAG.traps"
  eval "$_SS_ANT_TRAPS"
  exit $((128 + sig))
}

# _ss_ant_run <args...>: run ant under a wall-clock limit, with the stdin of the caller. macOS has
# no GNU time-limit command, so a watcher stops the call. Exit 124 and one ant-timeout line when the
# limit ends the call. Any other nonzero exit logs ant-error. The call sets temporary INT, TERM and
# HUP traps, and restores the traps of the caller at the end. bash 3.2.
_ss_ant_run() {
  local rc=0 limit
  limit=$(_ss_ant_limit "$@")
  _SS_ANT_FLAG=$(mktemp "${TMPDIR:-/tmp}/ss-ant-timeout.XXXXXX") || return 1
  _SS_ANT_CPID='' _SS_ANT_WPID=''
  # trap -p writes to a file: a command substitution can show no trap of the caller in bash 3.2.
  trap -p INT TERM HUP > "$_SS_ANT_FLAG.traps"
  _SS_ANT_TRAPS="trap - INT TERM HUP; $(cat "$_SS_ANT_FLAG.traps")"
  trap '_ss_ant_stop 2' INT
  trap '_ss_ant_stop 15' TERM
  trap '_ss_ant_stop 1' HUP
  # <&0 keeps the stdin: a background command of a script otherwise gets /dev/null.
  ant "$@" <&0 &
  _SS_ANT_CPID=$!
  # The watcher writes nothing. Its streams are closed, so a tick sleep that outlives it holds no pipe.
  _ss_ant_watch "$_SS_ANT_CPID" "$_SS_ANT_FLAG" "$limit" > /dev/null 2>&1 &
  _SS_ANT_WPID=$!
  wait "$_SS_ANT_CPID" || rc=$?
  kill -TERM "$_SS_ANT_WPID" 2>/dev/null
  wait "$_SS_ANT_WPID" 2>/dev/null || true
  if [ -s "$_SS_ANT_FLAG" ]; then
    rc=124
    ss_log - - ant-timeout "cmd=${1:-} ${2:-} secs=$limit"
  elif [ "$rc" != 0 ]; then
    ss_log - - ant-error "cmd=${1:-} ${2:-} rc=$rc"
  fi
  rm -f "$_SS_ANT_FLAG" "$_SS_ANT_FLAG.parent" "$_SS_ANT_FLAG.traps"
  eval "$_SS_ANT_TRAPS"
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

# ss_export_dir <project-id> <job>: one fixed dir for each job pair. The export root gets mode 0700.
ss_export_dir() {
  local root
  [ -d "$SS_EXPORT_ROOT" ] || (umask 077 && mkdir -p "$SS_EXPORT_ROOT") || return 1
  root=$(_ss_canon_mk "$SS_EXPORT_ROOT") || return 1
  _ss_canon_mk "$root/$1/$2"
}

# ss_export_dir_rel <project-id> <job>: the export dir relative to $SS_STATE_DIR/<project-id>/.
# This is the form of a key of the lock file.
ss_export_dir_rel() {
  local abs base
  abs=$(ss_export_dir "$1" "$2") || return 1
  base=$(_ss_canon_mk "$SS_STATE_DIR/$1") || return 1
  ss_lock_key "$(ss_rel_path "$abs" "$base")"
}

# ss_export_key <project-id> <job>: the same value as ss_export_dir_rel, but it creates no dir.
# A missing dir counts with the canonical path of its nearest existing parent.
ss_export_key() {
  local abs base
  abs=$(_ss_canon_any "$SS_EXPORT_ROOT") || return 1
  base=$(_ss_canon_any "$SS_STATE_DIR/$1") || return 1
  ss_lock_key "$(ss_rel_path "$abs/$1/$2" "$base")"
}

# ss_lock_key <rel-path>: the lock-key form of a relative path. ant 2.14.0 refuses a lock key
# that does not start with ./, ../ or https://, so a path with no ../ start gets ./.
ss_lock_key() {
  case $1 in ../* | ./*) printf '%s\n' "$1" ;; *) printf './%s\n' "$1" ;; esac
}

# _ss_canon_any <path>: the canonical path. For a missing path: the canonical path of the
# nearest existing parent, then the rest.
_ss_canon_any() {
  local p="$1" rest=''
  while [ ! -d "$p" ]; do
    [ "$p" != / ] && [ -n "$p" ] || return 1
    rest="/${p##*/}$rest"
    p=$(dirname "$p")
  done
  p=$(cd "$p" && pwd -P) || return 1
  printf '%s\n' "${p%/}$rest"
}

# ss_rel_path <abs> <base>: the path of <abs> relative to the dir <base>. Both are canonical.
ss_rel_path() {
  local i=0 n rel='' a b
  # Split both paths at "/", drop the common leading parts, then climb and descend.
  local IFS=/
  set -f
  a=($1)
  b=($2)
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

# _ss_amount <json> <path-name> <jq-path>: a cents amount. A missing path is an error.
_ss_amount() {
  local v
  v=$(printf '%s' "$1" | jq -er "$3 | select(. != null) | tonumber") || {
    ss_log - - session-json-missing "path=$2"
    return 1
  }
  printf '%s\n' "$v"
}

# ss_cost_cents <json>: the list cost so far, in cents.
ss_cost_cents() {
  _ss_amount "$1" usage.list_cost.amount .usage.list_cost.amount
}

# ss_budget_cents <json>: the budget limit, in cents.
ss_budget_cents() {
  _ss_amount "$1" budget.max_list_cost.amount .budget.max_list_cost.amount
}

# ss_at_budget <json>: exit 0 when the cost is at or above the budget. Exit 2 on a missing path.
ss_at_budget() {
  local c b
  c=$(ss_cost_cents "$1") || return 2
  b=$(ss_budget_cents "$1") || return 2
  [ "$c" -ge "$b" ]
}

# ss_budget_stop <project-id> <job> <keys-json> <session-json|"">: the budget checks of the sender
# (overview -> Budgets and the ledger): the session budget, the monthly budget of the job pair and
# the monthly cap. An empty session JSON skips the session check. Exit 0 when no budget stops a
# send. Exit 1 with the reason on stdout: session-budget, session-read, bad-monthly-budget,
# monthly-budget, bad-monthly-cap or monthly-cap.
ss_budget_stop() {
  local rc=0 month mb cap
  if [ -n "$4" ]; then
    ss_at_budget "$4" || rc=$?
    case $rc in
      0) echo session-budget; return 1 ;;
      1) ;;
      *) echo session-read; return 1 ;;
    esac
  fi
  month=$(ss_month)
  mb=$(printf '%s' "$3" | jq -r '."monthly-budget-usd" // empty')
  if [ -n "$mb" ]; then
    mb=$(ss_usd_to_cents "$mb") || { echo bad-monthly-budget; return 1; }
    [ "$(ss_ledger_sum "$month" "$1" "$2")" -lt "$mb" ] || { echo monthly-budget; return 1; }
  fi
  cap=$(ss_usd_to_cents "$(ss_config_get monthly-cap-usd "$SS_MONTHLY_CAP_USD")") || { echo bad-monthly-cap; return 1; }
  [ "$(ss_ledger_sum "$month")" -lt "$cap" ] || { echo monthly-cap; return 1; }
}

# ss_child_threads <sid>: the count of threads other than the primary thread. An archived thread
# does not count (dream -> Session lifecycle and rotation).
ss_child_threads() {
  local rows
  rows=$(ss_ant_list beta:sessions:threads list --session-id "$1") || return 1
  printf '%s\n' "$rows" | jq -s '[.[] | select(.parent_thread_id != null and .archived_at == null)] | length'
}

# ss_thread_size <sid> <thread-id>: the context size of the thread, in tokens (dream ->
# Compaction): input_tokens, cache_creation_input_tokens and cache_read_input_tokens of the last
# span.model_request_end of the thread, added. 0 when the thread has no model request.
ss_thread_size() {
  local rows
  rows=$(ss_ant_list beta:sessions:threads:events list --session-id "$1" --thread-id "$2") || return 1
  printf '%s\n' "$rows" | jq -s '[.[] | select(type == "object" and .type == "span.model_request_end")]
    | last | (.model_usage // {}) as $u
    | ($u.input_tokens // 0) + ($u.cache_creation_input_tokens // 0) + ($u.cache_read_input_tokens // 0)'
}

# ss_thread_archive <sid> <thread-id>: archive one thread of the session.
ss_thread_archive() {
  ss_ant beta:sessions:threads archive --session-id "$1" --thread-id "$2" --format json >/dev/null
}

# ss_events <sid>: the event list as JSONL.
ss_events() {
  ss_ant_list beta:sessions:events list --session-id "$1"
}

# ss_last_turn_failed <events-file> [<session-status>]: exit 0 when the last turn failed (D12).
# Only the events after the last user.message count. When a session.status_idle follows it,
# the turn failed when the last such idle has a stop reason outside SS_OK_STOP_REASONS.
# A session.error before an ok idle does not count. With no idle after the message, the turn
# is still running, and it failed only on a session.error while the status is not "running".
# A user.interrupt after the message makes the turn failed: the API ends an interrupted turn with
# the stop reason end_turn (seen on the real platform, Task 25 E11).
ss_last_turn_failed() {
  jq -sre --arg ok " $SS_OK_STOP_REASONS " --arg st "${2:-}" '
    (map(.type) | rindex("user.message")) as $u
    | if $u == null then false else
        .[$u:] as $t
        | ([$t[] | select(.type == "session.status_idle")] | last) as $idle
        | if any($t[]; .type == "user.interrupt") then true
          elif $idle != null
          then ($ok | contains(" " + ($idle.stop_reason.type // "") + " ") | not)
          else ($st != "running" and ([$t[] | select(.type == "session.error")] | length) > 0)
          end
      end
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
  local lines
  rows=$(ss_ant_list beta:memory-stores:memories list --memory-store-id "$1" --path-prefix /) || return 1
  lines=$(printf '%s\n' "$rows" | jq -r 'select(.path != null) | "\(.path) \(.content_sha256)"') || return 1
  lines=$(printf '%s\n' "$lines" | LC_ALL=C sort) || return 1
  printf '%s\n' "$lines" | ss_hash
}

# ss_store_by_name <project-id> <job>: the ID of the live memory store of the job pair in the
# cloud, by its name or its metadata (D15). Empty when none. Exit 1 on a list error.
ss_store_by_name() {
  local rows
  rows=$(ss_ant_list beta:memory-stores list) || return 1
  printf '%s\n' "$rows" | jq -sr --arg n "cc-session-scribe/$1/$2" --arg p "$1" --arg j "$2" '
    map(select(type == "object" and .archived_at == null
      and (.name == $n or (.metadata.project == $p and .metadata.job == $j)))) | first | .id // empty'
}

# --- Credential state ---
# ss_cred_state <project-id> <job> <job-dir>: prints applied or needs-credential.
ss_cred_state() {
  local fm names vault ids rows creds name
  fm=$(ss_fm_json "$3/agent.md") || return $?
  names=$(printf '%s\n' "$fm" | jq -r '(.services // [])[] | .name') || return 1
  ids=$(ss_lock_ids "$1" "$2") || return 1
  vault=$(printf '%s\n' "$ids" | jq -r '.vault // empty') || return 1
  if [ -z "$names" ] || [ -z "$vault" ]; then
    echo applied
    return 0
  fi
  rows=$(ss_ant_list beta:vaults:credentials list --vault-id "$vault") || return 1
  creds=$(printf '%s\n' "$rows" | jq -r 'select(type == "object" and .archived_at == null) | .display_name // empty') || return 1
  while IFS= read -r name; do
    printf '%s\n' "$creds" | grep -Fxq -- "$name" || {
      echo needs-credential
      return 0
    }
  done <<< "$names"
  echo applied
}
