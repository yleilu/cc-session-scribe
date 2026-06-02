#!/bin/bash
# hook-dispatcher.sh — backgrounded per-(session,job) scribe dispatch (M1).
# Args: <sid> <job> <worker> <project> <cwd> <manifest> <dispatch_file>
#
# Resolves the deterministic window; spawns the worker cold (full allowlist at
# spawn) if absent or resumes it warm; pastes the diff; then drives the turn,
# DENYING any out-of-allowlist permission prompt so the worker never stalls.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

SID="$1"; JOB="$2"; WORKER="$3"; PROJECT="$4"; CWD="$5"; MANIFEST="$6"; DISPATCH_FILE="$7"

WINDOW="$(ss_window_name "$WORKER" "$SID")"
GRAIN="$(ss_scribe_grain_dir "$JOB" "$PROJECT" "$SID")"
ss_tmux_ensure_session

if ss_tmux_has_window "$WINDOW"; then
  KIND="warm"
else
  KIND="cold"
  ADD_DIR="$(ss_build_add_dir_args "$GRAIN" "$CWD" "$MANIFEST")"
  # no-Bash clamp by default; lifted ONLY by an explicit allow-bash: true opt-in.
  if [[ "$(ss_frontmatter_value "$MANIFEST" allow-bash)" == "true" ]]; then
    export SS_DISALLOW_BASH=0
    ss_log "dispatch: allow-bash=true job=$JOB (Bash clamp LIFTED by opt-in)"
  else
    export SS_DISALLOW_BASH=1
  fi
  # shellcheck disable=SC2086
  "$SCRIPT_DIR/spawn-worker.sh" "$WINDOW" "$WORKER" "$CWD" $ADD_DIR
fi

# Hand the worker its diff slice (cold first turn or warm resume — same paste).
ss_tmux_send_file "$WINDOW" "$DISPATCH_FILE"
rm -f "$DISPATCH_FILE"
ss_log "dispatch: sent job=$JOB session=$SID kind=$KIND window=$WINDOW"

# Drive: let the turn start, then poll. An out-of-allowlist write raises a
# permission dialog -> deny it (Escape) so the worker continues; ready = done.
sleep 4
DEADLINE=$(( $(date +%s) + 150 ))
while (( $(date +%s) < DEADLINE )); do
  if ss_tmux_is_perm_dialog "$WINDOW"; then
    tmux send-keys -t "$SS_TMUX_SESSION:$WINDOW" Escape 2>/dev/null || true
    ss_log "dispatch: denied off-script prompt job=$JOB window=$WINDOW"
    sleep 1
    continue
  fi
  if ss_tmux_capture "$WINDOW" | grep -qE "$SS_READY_PATTERN"; then
    ss_log "dispatch: done job=$JOB session=$SID window=$WINDOW"
    exit 0
  fi
  sleep 0.5
done
ss_log "dispatch: TIMEOUT job=$JOB session=$SID window=$WINDOW"
exit 0
