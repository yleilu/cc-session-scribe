#!/bin/bash
# lib.sh — shared helpers for cc-session-scribe.
# Sourced by hook.sh, hook-dispatcher.sh, recycle.sh, spawn-worker.sh,
# dream-trigger.sh. Ported from the proven session-scribe M1 lib with the
# redesign deltas (consolidated TSV state under one dir; plugin-root discovery;
# cc-session-scribe namespace). macOS bash 3.2 / BSD-safe; mkdir-based locks.
#
# M0 scope: plugin-root discovery, the consolidated state paths, logging, and
# the generic lock primitives. TSV cursors/watermarks helpers, tmux driving,
# and diff extraction land in M1/M2.

set -euo pipefail

# --- Plugin-root discovery (Transform 1) ---
# The backgrounded dispatcher and the spawned `claude` worker do not reliably
# inherit ${CLAUDE_PLUGIN_ROOT}, so derive the plugin root from this file's path.
SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"

# --- Paths: one consolidated state dir, minimal line-oriented files ---
SS_STATE_DIR="${CC_SESSION_SCRIBE_DIR:-$HOME/.cc-session-scribe}"
SS_LOG="${SS_LOG:-$SS_STATE_DIR/log}"
SS_LOCKS_DIR="${SS_LOCKS_DIR:-$SS_STATE_DIR/locks}"
SS_STORE="${SS_STORE:-$SS_STATE_DIR/store}"
SS_CURSORS="${SS_CURSORS:-$SS_STATE_DIR/cursors}"        # TSV: session  job  cursor  last-run-ts (M1)
SS_WATERMARKS="${SS_WATERMARKS:-$SS_STATE_DIR/watermarks}" # TSV: unit  job  committed_through  last_run  status (M2)
SS_TMUX_SESSION="${SS_TMUX_SESSION:-cc-session-scribe}"
SS_DISPATCHER="${SS_DISPATCHER:-$SS_PLUGIN_ROOT/scripts/hook-dispatcher.sh}"
SS_TMP_PREFIX="${SS_TMP_PREFIX:-/tmp/cc-session-scribe-dispatch}"

# Scribe cadence default (5 user messages); the interval form lands in M1.
SS_THRESHOLD="${SS_THRESHOLD:-5}"

# Worker-ready detection (M1 driving).
SS_READY_TIMEOUT="${SS_READY_TIMEOUT:-60}"
SS_READY_PATTERN="${SS_READY_PATTERN:-(-- INSERT --|❯ )}"

# --- Logging ---
ss_log() {
  mkdir -p "$(dirname "$SS_LOG")" 2>/dev/null || true
  printf '[%s] %s\n' "$(date +'%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$SS_LOG"
}

# --- State dir bootstrap ---
ss_state_init() {
  mkdir -p "$SS_STATE_DIR" "$SS_LOCKS_DIR" "$SS_STORE" 2>/dev/null || true
}

# --- mkdir-based locking (portable; flock not on macOS by default) ---
# mkdir <dir> is atomic. Success = lock held. Release = rmdir. Stale lock
# (older than SS_LOCK_STALE_SECS) is treated as an orphan and reclaimed.
SS_LOCK_STALE_SECS="${SS_LOCK_STALE_SECS:-60}"
SS_LOCK_TIMEOUT_SECS="${SS_LOCK_TIMEOUT_SECS:-30}"

# ss_acquire_lock <lockdir> [<timeout-secs>] -> 0 held, 1 timeout
ss_acquire_lock() {
  local lockdir="$1"
  local timeout="${2:-$SS_LOCK_TIMEOUT_SECS}"
  local deadline=$(( $(date +%s) + timeout ))
  while (( $(date +%s) < deadline )); do
    if mkdir "$lockdir" 2>/dev/null; then
      return 0
    fi
    if [[ -d "$lockdir" ]] && \
       [[ -n "$(find "$lockdir" -maxdepth 0 -mmin "+$((SS_LOCK_STALE_SECS / 60))" 2>/dev/null)" ]]; then
      rmdir "$lockdir" 2>/dev/null || true
      continue
    fi
    sleep 0.05
  done
  return 1
}

# ss_release_lock <lockdir>
ss_release_lock() {
  rmdir "$1" 2>/dev/null || true
}

# ss_flock <key> <cmd>... — per-key lock for the duration of the command.
ss_flock() {
  local key="$1"; shift
  local lockdir="$SS_LOCKS_DIR/$key.lockdir"
  mkdir -p "$SS_LOCKS_DIR"
  if ! ss_acquire_lock "$lockdir"; then
    ss_log "ss_flock: timeout acquiring lock for key=$key"
    return 1
  fi
  local rc=0
  "$@" || rc=$?
  ss_release_lock "$lockdir"
  return $rc
}
