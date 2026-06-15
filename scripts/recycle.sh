#!/bin/bash
# recycle.sh — hygiene (M1/M3). Reap idle worker windows, prune stale cursor lines
# and fully-consumed units rows, sweep stale locks and dispatch temp files. Safe to
# run anytime; the next qualifying Stop re-spawns cold and resumes from the cursor.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

NOW=$(date +%s)
IDLE_KILL_SECS="${SS_IDLE_KILL_SECS:-43200}"   # 12h
CURSOR_PRUNE_SECS="${SS_CURSOR_PRUNE_SECS:-604800}" # 7d

# 1. Reap worker windows idle > 12h (window-kill keeps the cursor — safe).
if tmux has-session -t "$SS_TMUX_SESSION" 2>/dev/null; then
  while IFS=$'\t' read -r win act; do
    [[ "$win" == "main" || -z "$act" ]] && continue
    if (( NOW - act > IDLE_KILL_SECS )); then
      ss_tmux_kill_window "$win"
      ss_log "recycle: killed idle window=$win"
    fi
  done < <(tmux list-windows -t "$SS_TMUX_SESSION" -F "#W"$'\t'"#{window_activity}" 2>/dev/null)
fi

# 2. Prune cursor lines whose last-run is older than 7d (dead sessions; dream
#    idempotency is the backstop against any replay duplicate — decision S11).
if [[ -f "$SS_CURSORS" ]]; then
  CUTOFF=$(( NOW - CURSOR_PRUNE_SECS ))
  tmp="$(mktemp "${SS_CURSORS}.XXXXXX")"
  awk -F'\t' -v c="$CUTOFF" '($4+0) >= c' "$SS_CURSORS" > "$tmp" && mv "$tmp" "$SS_CURSORS"
fi

# 2b. Prune `units` rows that are BOTH fully-consumed (last_wrote_ts <= the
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

# 3. Sweep stale locks and dispatch temp files. Lockdirs now hold a `pid` file, so
#    sweep with `rm -rf` (NOT rmdir, which fails on the non-empty dir and silently
#    no-ops). This sweeps only $SS_LOCKS_DIR (per-key locks); the dream GLOCK lives
#    at $SS_STATE_DIR/dream.lockdir, one level ABOVE this dir, and is NOT swept here
#    (it is reclaimed by the PID-aware lock primitive, not by age).
find "$SS_LOCKS_DIR" -maxdepth 1 -type d -name '*.lockdir' -mmin +60 -exec rm -rf {} \; 2>/dev/null || true
find "$(dirname "$SS_TMP_PREFIX")" -maxdepth 1 -name "$(basename "$SS_TMP_PREFIX")*" -mmin +120 -delete 2>/dev/null || true

ss_log "recycle: done"
