#!/bin/bash
# recycle.sh — hygiene (M1/M3). Prune stale cursor lines and fully-consumed units
# rows, sweep stale locks and dispatch temp files. Safe to run anytime; the next
# qualifying Stop re-spawns cold and resumes from the cursor.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

NOW=$(date +%s)
CURSOR_PRUNE_SECS="${SS_CURSOR_PRUNE_SECS:-604800}" # 7d

# 1. Prune cursor lines whose last-run is older than 7d (dead sessions; dream
#    idempotency is the backstop against any replay duplicate — decision S11).
if [[ -f "$SS_CURSORS" ]]; then
  CUTOFF=$(( NOW - CURSOR_PRUNE_SECS ))
  tmp="$(mktemp "${SS_CURSORS}.XXXXXX")"
  awk -F'\t' -v c="$CUTOFF" '($4+0) >= c' "$SS_CURSORS" > "$tmp" && mv "$tmp" "$SS_CURSORS"
fi

# 1b. Prune `units` rows that are BOTH fully-consumed (last_wrote_ts <= the
#     (unit,job) committed_through in watermarks) AND old (> 7d). Never drop a
#     still-dirty unit, or the dream loses the signal (spec: overview.md units row).
if [[ -f "$SS_UNITS" ]]; then
  CUTOFF=$(( NOW - CURSOR_PRUNE_SECS ))
  WM_FILE="$SS_WATERMARKS"; [[ -f "$WM_FILE" ]] || WM_FILE=/dev/null
  tmp="$(mktemp "${SS_UNITS}.XXXXXX")"
  awk -F'\t' -v c="$CUTOFF" '
    FNR==NR { wm[$1 FS $2] = ($3+0); next }
    { ct = wm[$1 FS $2] + 0; lw = $5 + 0; if (lw > ct || lw >= c) print }
  ' "$WM_FILE" "$SS_UNITS" > "$tmp" && mv "$tmp" "$SS_UNITS"
fi

# 1c. Worker-sessions hygiene (3ST-8): (a) drop rows whose (session,job) cursor is gone — a dead
#     session has nothing left to replay, so its stored worker-session-id is stale; and (b)
#     independently sweep orphaned worker-sessions rows whose cursor was already pruned. A missing
#     session degrades to a cold mint (correctness-neutral), but the TSV would leak unbounded without
#     this. The (post-prune) cursors file is the authority for live (session,job) pairs; a single pass
#     covers both (a) and (b) — any worker-sessions row whose (session,job) is not in the surviving
#     cursors is dropped, whether the cursor was just pruned in step 1 or never existed (spec:
#     scribe.md "recycle.sh ... drops that pair's stale worker-session-id ... plus sweeping").
if [[ -f "$SS_WORKER_SESSIONS" ]]; then
  CURS="$SS_CURSORS"; [[ -f "$CURS" ]] || CURS=/dev/null
  tmp="$(mktemp "${SS_WORKER_SESSIONS}.XXXXXX")"
  awk -F'\t' '
    FNR==NR { live[$1 FS $2] = 1; next }   # cursors: (session,job) pairs still alive after step 1
    ($1 FS $2) in live { print }           # keep only worker-sessions rows whose cursor survives
  ' "$CURS" "$SS_WORKER_SESSIONS" > "$tmp" && mv "$tmp" "$SS_WORKER_SESSIONS"
fi

# 2. Sweep stale locks and dispatch temp files. Lockdirs now hold a `pid` file, so
#    sweep with `rm -rf` (NOT rmdir, which fails on the non-empty dir and silently
#    no-ops). This sweeps only $SS_LOCKS_DIR (per-key locks); the dream GLOCK lives
#    at $SS_STATE_DIR/dream.lockdir, one level ABOVE this dir, and is NOT swept here
#    (it is reclaimed by the PID-aware lock primitive, not by age).
find "$SS_LOCKS_DIR" -maxdepth 1 -type d -name '*.lockdir' -mmin +60 -exec rm -rf {} \; 2>/dev/null || true
find "$(dirname "$SS_TMP_PREFIX")" -maxdepth 1 -name "$(basename "$SS_TMP_PREFIX")*" -mmin +120 -delete 2>/dev/null || true

ss_log "recycle: done"
