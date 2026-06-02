#!/bin/bash
# spawn-worker.sh — spawn a warm interactive worker in the cc-session-scribe
# tmux session. Args: <window> <worker-agent> <cwd> [<--add-dir DIR>...]
#
# The full allowlist is granted at spawn (decision S12=A): acceptEdits +
# --add-dir <allowlist> auto-approve in-scope writes; --disallowed-tools Bash
# clamps the shell regardless of the agent file; CC_SESSION_SCRIBE_WORKER=1
# marks the session so the Stop hook self-excludes it.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

WINDOW="$1"; WORKER="$2"; CWD="$3"; shift 3
ADD_DIR_ARGS="$*"   # pre-formatted: --add-dir X --add-dir Y

ss_tmux_ensure_session
[[ -d "$CWD" ]] || CWD="$HOME"

# Bash clamp on by default (structural no-Bash guard); lifted only when the
# dispatcher set SS_DISALLOW_BASH=0 from an explicit allow-bash: true opt-in.
CLAMP="--disallowed-tools Bash"
[[ "${SS_DISALLOW_BASH:-1}" == "0" ]] && CLAMP=""
CMD="CC_SESSION_SCRIBE_WORKER=1 '$SS_CLAUDE_BIN' --agent '$WORKER' --permission-mode acceptEdits $ADD_DIR_ARGS $CLAMP"
tmux new-window -t "$SS_TMUX_SESSION" -n "$WINDOW" -c "$CWD" "$CMD"
ss_log "spawn: window=$WINDOW worker=$WORKER cwd=$CWD"

# Wait for the worker to be FULLY initialized (the acceptEdits footer painted),
# not just a transient startup `❯`, then settle briefly — so the caller's first
# paste lands on a ready input and isn't dropped.
if ss_tmux_wait_for "$WINDOW" "$SS_SPAWN_READY_PATTERN" 90; then
  sleep 2
  ss_log "spawn: ready window=$WINDOW"
else
  ss_log "spawn: WARN not-ready window=$WINDOW (continuing)"
fi
