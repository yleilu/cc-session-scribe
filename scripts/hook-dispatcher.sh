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
SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
SUBTREE="$(ss_scribe_subtree_dir "$PROJECT" "$SCOPE")"
ss_tmux_ensure_session

if ss_tmux_has_window "$WINDOW"; then
  KIND="warm"
else
  KIND="cold"
  ADD_DIR="$(ss_build_add_dir_args "$SUBTREE" "$CWD" "$MANIFEST")"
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

# Hand the worker its diff slice (cold first turn or warm resume) and drive the
# turn to completion (busy-state handshake), denying any out-of-allowlist prompt.
ss_log "dispatch: sending job=$JOB session=$SID kind=$KIND window=$WINDOW"
if ss_tmux_run_turn "$WINDOW" "$DISPATCH_FILE" 150; then
  ss_log "dispatch: done job=$JOB session=$SID window=$WINDOW"
else
  ss_log "dispatch: TIMEOUT job=$JOB session=$SID window=$WINDOW"
fi
rm -f "$DISPATCH_FILE"
exit 0
