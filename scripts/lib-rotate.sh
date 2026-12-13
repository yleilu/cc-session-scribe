#!/usr/bin/env bash
# lib-rotate.sh: the rotation of the job session. Sourced by lib.sh. Serves docs/specs/dream.md ->
# Session lifecycle and rotation, step 3. It uses the collect and the release of lib-collect.sh.
# bash 3.2: no associative arrays and no bash 4 array builtins.

# --- Rotation (dream -> Session lifecycle and rotation, step 3) ---
# _ss_rotate_check <sid>: prints the reason when the wait can end. Prints nothing while the
# old session can still change. Reasons: idle, terminated, error, gone (the API reports the
# session as not found) and retrieve-failed (any other retrieve failure).
_ss_rotate_check() {
  local json status ev out=''
  if ! json=$(ss_session_json "$1" 2>&1); then
    case "$json" in
      *not_found*) echo gone ;;
      *) echo retrieve-failed ;;
    esac
    return 0
  fi
  status=$(ss_session_status "$json") || { echo retrieve-failed; return 0; }
  if [ "$status" = terminated ] || printf '%s' "$json" | jq -e '.archived_at != null' >/dev/null 2>&1; then
    echo terminated
    return 0
  fi
  [ "$status" != running ] || return 0
  ev=$(mktemp "${TMPDIR:-/tmp}/ss-events.XXXXXX") || return 0
  if ss_events "$1" > "$ev"; then
    if [ "$status" = idle ] && ss_all_processed "$ev"; then
      out=idle
    elif ss_last_turn_failed "$ev" "$status"; then
      out=error
    fi
  fi
  rm -f "$ev"
  [ -z "$out" ] || echo "$out"
}

# ss_rotate <project-id> <job> <project-root> <old-sid>: the caller holds the sender lock.
# Waits for the turn of the old session (up to SS_WAIT_BOUND_SECS), collects one time,
# deletes each remaining resource, then clears session-id, last-cost, rotate-pending and
# rotate-fails.
# Exit: 0 cleared. 2 deferred after an ant error (nothing cleared, log rotate-deferred, the
# next send runs the rotation again). The SS_ROTATE_MAX_TRIES-th deferral of one session clears
# it anyway, with a WARN line, so that one error that always repeats never stops the job pair.
# 3 cleared, but a write-back or manifest step had an error (the notice holds it). A session that is not found counts as terminated and skips
# collect and release. Any other retrieve failure ends the wait at once and defers.
ss_rotate() {
  local pid="$1" job="$2" root="$3" sid="$4" start reason waited rc=0 deferred=''
  start=$(ss_now)
  while :; do
    reason=$(_ss_rotate_check "$sid")
    [ -z "$reason" ] || break
    if [ $(($(ss_now) - start)) -ge "$SS_WAIT_BOUND_SECS" ]; then
      reason=bound
      break
    fi
    sleep "$SS_POLL_SECS"
  done
  waited=$(($(ss_now) - start))
  if [ "$reason" = retrieve-failed ]; then
    _ss_rotate_defer "$pid" "$job" "$sid" retrieve "$waited" || return 2
    return 0
  fi
  if [ "$reason" = gone ]; then
    reason=terminated
    ss_log "$pid" "$job" rotate-session-gone "session=$sid"
  else
    ss_collect "$pid" "$job" "$root" "$sid" >/dev/null || rc=3
    [ "${SS_COLLECT_ANT_ERR:-0}" = 0 ] || deferred=collect
    ss_release_all "$pid" "$job" "$sid" >/dev/null || deferred="${deferred:-release}"
  fi
  if [ -z "$deferred" ] && ! ss_jobs_set "$pid" "$job" session-id= last-cost= rotate-pending= rotate-fails=; then
    deferred=clear
  fi
  if [ -n "$deferred" ]; then
    _ss_rotate_defer "$pid" "$job" "$sid" "$deferred" "$waited" || return 2
    return 0
  fi
  ss_log "$pid" "$job" rotate "waited=$waited reason=$reason"
  if [ "$reason" = bound ]; then
    ss_log "$pid" "$job" WARN 'outputs and cost written after the clear may be missed'
  fi
  return "$rc"
}

# _ss_rotate_defer <project-id> <job> <sid> <reason> <waited>: count one deferral. Exit 1 while
# the count is under SS_ROTATE_MAX_TRIES. At the limit, clear the session with a WARN line and a
# notice line.
_ss_rotate_defer() {
  local n
  n=$(ss_jobs_get "$1" "$2" | cut -f8)
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  n=$((n + 1))
  ss_log "$1" "$2" rotate-deferred "reason=$4-failed waited=$5" "tries=$n"
  if [ "$n" -lt "$SS_ROTATE_MAX_TRIES" ]; then
    ss_jobs_set "$1" "$2" "rotate-fails=$n" || true
    return 1
  fi
  ss_jobs_set "$1" "$2" session-id= last-cost= rotate-pending= rotate-fails= || return 1
  ss_log "$1" "$2" WARN "rotation cleared after $n failed tries: outputs, cost and uploads of $3 may be missed"
  ss_notice "$1" "$2" "rotation of $3 cleared after $n failed tries: outputs, cost and uploads of that session may be missed"
  ss_log "$1" "$2" rotate "waited=$5 reason=$4-failed-$n"
}

# ss_rotate_locked <project-id> <job> <project-root> <sid>: takes the sender lock (waits up to
# SS_WAIT_BOUND_SECS), runs ss_rotate, drops the lock. Exit 1 when the lock is not held,
# else the exit of ss_rotate (0, 2 or 3).
ss_rotate_locked() {
  local lock="send.$1.$2" rc=0
  if ! ss_lock_take "$lock" "$SS_WAIT_BOUND_SECS"; then
    ss_log "$1" "$2" rotate-skip reason=sender-lock
    return 1
  fi
  ss_rotate "$@" || rc=$?
  ss_lock_drop "$lock"
  return "$rc"
}
