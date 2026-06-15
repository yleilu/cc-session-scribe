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
#   default (no opt-in) — acceptEdits auto-approves in-scope file edits, and Bash
#     is clamped OFF entirely (--disallowed-tools Bash) so no Bash-command prompt
#     can arise; an out-of-allowlist file write still prompts and the driver denies.
#     Under acceptEdits, --add-dir IS the write boundary (V5).
#   allow-bash (true/dream phase) — the user's explicit trusted-shell grant.
#     acceptEdits does NOT auto-approve Bash (each command hits a safety prompt the
#     driver would deny), so run in bypassPermissions: in-scope git/Bash never
#     stalls. NOTE: under bypassPermissions, --add-dir does NOT bound writes
#     (verified 2026-06-03 — a bypass worker wrote outside every granted dir; V5).
#     So a bypass worker is unconfined by --add-dir; the contract's own SAFE-MODE
#     discipline is the only bound — there is no framework write sandbox here.
#
# Spawn-tool clamp (job-agent.md → spawn-tool clamp): when SS_DISALLOW_SPAWN_TOOL=1
# (the caller found the worker has NO explicit `tools:` key) disallow the sub-agent
# spawn tool too. The live tool name varies by claude version (Task vs Agent), so
# disallow BOTH names — naming only one would no-op on a build using the other. A
# worker WITH a tools: list is governed by claude's native strict allowlist and is
# NOT clamped here (so a helper-orchestrating worker that lists Agent keeps it).
if [[ "${SS_DISALLOW_BASH:-1}" == "0" ]]; then
  PERM="bypassPermissions"; CLAMP=""
else
  PERM="acceptEdits"; CLAMP="--disallowed-tools Bash"
fi
if [[ "${SS_DISALLOW_SPAWN_TOOL:-0}" == "1" ]]; then
  if [[ -n "$CLAMP" ]]; then CLAMP="$CLAMP Task Agent"
  else CLAMP="--disallowed-tools Task Agent"; fi
fi
CMD="CC_SESSION_SCRIBE_WORKER=1 '$SS_CLAUDE_BIN' --agent '$WORKER' --permission-mode $PERM $ADD_DIR_ARGS $CLAMP"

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
if ss_tmux_wait_for "$WINDOW" "$SS_SPAWN_READY_PATTERN" "$SS_SPAWN_TIMEOUT"; then
  sleep 2
  ss_log "spawn: ready window=$WINDOW"
  # Version guard: the driving heuristics are claude-version-sensitive (lib.sh). Read
  # the running version off the ready pane (no extra subprocess) and log it; warn if it
  # has drifted from the tested set, so a silent auto-update is visible, not mysterious.
  # `|| true`: a no-match grep exits 1, and under `set -euo pipefail` that would
  # ABORT this script at the assignment — skipping the WARN below — so guard it.
  VER="$(ss_tmux_capture "$WINDOW" | grep -oE 'Claude Code v[0-9]+\.[0-9]+\.[0-9]+' | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')" || true
  if [[ -z "$VER" ]]; then
    ss_log "spawn: WARN could not read claude version from pane window=$WINDOW"
  elif [[ " $SS_CLAUDE_VERSIONS_OK " == *" $VER "* ]]; then
    ss_log "spawn: claude v$VER window=$WINDOW"
  else
    ss_log "spawn: WARN claude v$VER NOT in tested set [$SS_CLAUDE_VERSIONS_OK] — driving heuristics may need recalibration; window=$WINDOW"
  fi
else
  ss_log "spawn: WARN not-ready window=$WINDOW (continuing)"
fi
