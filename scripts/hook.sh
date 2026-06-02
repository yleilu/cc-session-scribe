#!/bin/bash
# hook.sh — Stop-hook front-end. Fast path only (<100ms); always exits 0
# (never blocks the user's turn). Reads the Stop payload (JSON: session_id,
# transcript_path, cwd) from stdin.
#
# M0 scope: self-exclusion + a heartbeat to the log, proving the plugin's hook
# installs and fires. The diff/gate and the backgrounded dispatch land in M1.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

# Self-exclusion (first thing): never observe our own worker sessions, which are
# spawned with CC_SESSION_SCRIBE_WORKER=1. Prevents the observation feedback loop.
if [[ "${CC_SESSION_SCRIBE_WORKER:-}" == "1" ]]; then
  exit 0
fi

PAYLOAD="$(cat)"
SESSION_ID="$(printf '%s' "$PAYLOAD" | jq -r '.session_id // empty' 2>/dev/null || true)"
TRANSCRIPT_PATH="$(printf '%s' "$PAYLOAD" | jq -r '.transcript_path // empty' 2>/dev/null || true)"
CWD="$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty' 2>/dev/null || true)"

[[ -z "$SESSION_ID" ]] && exit 0

# Derive project (re-derived each dispatch; never persisted).
PROJECT="$(basename "$CWD" 2>/dev/null || echo unknown)"
[[ "$CWD" == "$HOME/.claude"* ]] && PROJECT="dot-claude"

ss_state_init
ss_log "hook: heartbeat session=$SESSION_ID project=$PROJECT transcript=${TRANSCRIPT_PATH:-none} (M0 skeleton — no dispatch yet)"
exit 0
