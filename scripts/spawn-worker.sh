#!/bin/bash
# spawn-worker.sh — spawn a warm interactive worker in the cc-session-scribe
# tmux session. Args: <window> <worker-agent> <cwd> [<--add-dir DIR>...]
#
# The full allowlist is granted at spawn (decision S12=A) via --add-dir; the
# permission MODE depends on the allow-bash opt-in (set by the dispatcher from the
# manifest). CC_SESSION_SCRIBE_WORKER=1 marks the session so the Stop hook
# self-excludes it.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

WINDOW="$1"; WORKER="$2"; CWD="$3"; shift 3
ADD_DIR_ARGS="$*"   # pre-formatted: --add-dir X --add-dir Y

ss_tmux_ensure_session
[[ -d "$CWD" ]] || CWD="$HOME"

# Permission MODE keyed on the allow-bash opt-in:
#   default (safe-write, no opt-in) — acceptEdits + the Bash clamp (--disallowed-tools
#     Bash) so no shell exists. claude v2.1.161 acceptEdits regressed to prompt even on
#     in-scope --add-dir writes, so we pass a generated --settings allow-list (Write/Edit
#     per granted dir) that auto-approves in-scope writes; an OUT-of-allowlist write still
#     prompts and the driver denies it, so --add-dir stays the write boundary.
#   allow-bash: true — the user's explicit trusted-shell grant. acceptEdits does NOT
#     auto-approve Bash commands (each hits a prompt the driver would deny), so run in
#     bypassPermissions: in-scope git/Bash never stalls. bypassPermissions does NOT honour
#     --add-dir (the job is effectively unconfined; its SAFE-MODE + the host sandbox bound
#     the rest).
if [[ "${SS_DISALLOW_BASH:-1}" == "0" ]]; then
  PERM="bypassPermissions"; CLAMP=""; SETTINGS=""
else
  PERM="acceptEdits"; CLAMP="--disallowed-tools Bash"
  SETTINGS="--settings $(ss_gen_allow_settings "$ADD_DIR_ARGS")"
fi
CMD="CC_SESSION_SCRIBE_WORKER=1 '$SS_CLAUDE_BIN' --agent '$WORKER' --permission-mode $PERM $ADD_DIR_ARGS $CLAMP $SETTINGS"

# Create the worker window robustly. Two hazards:
#   1) TARGET FORM: target the session as "<sess>:" (trailing colon), NOT bare
#      "<sess>". With tmux-resurrect/continuum reserving indices on a shared
#      server, the bare form mis-resolves the insert index ("create window
#      failed: index N in use") even with no real conflict; "<sess>:" picks a
#      genuinely-free index.
#   2) CONCURRENCY: on a single Stop, hook.sh forks one dispatcher PER due job in
#      parallel, which can still race on the next free index. Hold a brief lock
#      around new-window (released before the slow wait-for-ready, so workers
#      still initialize concurrently); retry as a backstop if the lock lapses.
SPAWN_LOCK="$SS_LOCKS_DIR/tmux-spawn.lockdir"
ss_acquire_lock "$SPAWN_LOCK" 30 || ss_log "spawn: WARN no spawn lock window=$WINDOW (continuing)"
spawn_tries=0
until tmux new-window -t "${SS_TMUX_SESSION}:" -n "$WINDOW" -c "$CWD" "$CMD" 2>/dev/null; do
  spawn_tries=$((spawn_tries + 1))
  if (( spawn_tries >= 20 )); then
    ss_release_lock "$SPAWN_LOCK"
    ss_log "spawn: ERROR new-window failed after $spawn_tries tries window=$WINDOW"
    exit 1
  fi
  sleep 0.3
done
ss_release_lock "$SPAWN_LOCK"
ss_log "spawn: window=$WINDOW worker=$WORKER cwd=$CWD"

# Wait for the worker to be FULLY initialized (the permission-mode footer painted
# — "accept edits on" or "bypass permissions on"), not just a transient startup
# `❯`, then settle briefly — so the caller's first paste lands on a ready input.
if ss_tmux_wait_for "$WINDOW" "$SS_SPAWN_READY_PATTERN" 90; then
  sleep 2
  ss_log "spawn: ready window=$WINDOW"
else
  ss_log "spawn: WARN not-ready window=$WINDOW (continuing)"
fi
