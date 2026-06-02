#!/bin/bash
# recycle.sh — hygiene (M1). Reap idle worker windows, prune stale cursor lines,
# sweep stale locks and dispatch temp files. Safe to run anytime; the next
# qualifying Stop re-spawns cold and resumes from the (preserved) cursor.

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

# 3. Sweep stale locks and dispatch temp files.
find "$SS_LOCKS_DIR" -maxdepth 1 -type d -name '*.lockdir' -mmin +60 -exec rmdir {} \; 2>/dev/null || true
find "$(dirname "$SS_TMP_PREFIX")" -maxdepth 1 -name "$(basename "$SS_TMP_PREFIX")*" -mmin +120 -delete 2>/dev/null || true

ss_log "recycle: done"
