#!/bin/bash
# hook-dispatcher.sh — backgrounded per-(session,job) scribe dispatch (M1).
# Args: <sid> <job> <worker> <project> <cwd> <manifest> <dispatch_file> <nonce>
#
# Resolves the deterministic window; spawns the worker COLD (full allowlist at
# spawn) per dispatch and kills it after the turn; pastes the diff; then drives the
# turn by WAITING for the worker's nonce-bearing SCRIBE_RESULT(<nonce>) completion
# sentinel, DENYING any out-of-allowlist permission prompt so the worker never stalls.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

SID="$1"; JOB="$2"; WORKER="$3"; PROJECT="$4"; CWD="$5"; MANIFEST="$6"; DISPATCH_FILE="$7"; NONCE="${8:-}"
# A stale dispatcher nohup'd by an OLD hook.sh (a cross-version reinstall window) or a
# manual invocation may omit the nonce; log + exit 0 rather than die under `set -u`.
[[ -n "$NONCE" ]] || { ss_log "dispatch: ABORT missing nonce job=${JOB:-?} session=${SID:-?} (stale dispatcher?)"; exit 0; }

WINDOW="$(ss_window_name "$WORKER" "$SID")"
SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
SUBTREE="$(ss_scribe_subtree_dir "$PROJECT" "$SCOPE")"

# Per-window TURN LOCK — held across the WHOLE drive (spawn + every paste + the
# SUSPECT retry + the units touch), released in a trap on any exit. Acquired
# TRY-ONCE (timeout 0): a second dispatcher for the same window (a Stop firing
# while a turn is still running on a live worker) finds the LIVE holder, logs
# DROPPED and exits 0 WITHOUT spawning, driving, or pasting — the running worker is
# never interrupted mid-turn. Safe because the cursor advanced at dispatch (S5), so
# a dropped dispatch leaves no gap. A DEAD holder PID (crashed prior dispatcher) is
# reclaimed by the PID-aware primitive, so a healthy 240s turn is never stolen.
mkdir -p "$SS_LOCKS_DIR" 2>/dev/null || true
TURN_LOCK="$SS_LOCKS_DIR/turn-${WINDOW}.lockdir"
if ! ss_acquire_lock "$TURN_LOCK" 0; then
  ss_log "dispatch: DROPPED (busy worker) job=$JOB session=$SID window=$WINDOW"
  exit 0
fi
# Set the cleanup trap ONLY after the lock is held. It kills the worker window
# post-turn (success or abort — workers are now cold + fresh per dispatch) and
# removes the dispatch temp. CRITICAL: it must be set AFTER the try-once acquire so
# a DROPPED second dispatcher (which exits 0 above, before this line) never kills
# the LIVE holder's window or deletes a file it doesn't own.
trap 'ss_tmux_kill_window "$WINDOW"; rm -f "$DISPATCH_FILE"; ss_release_lock "$TURN_LOCK"' EXIT

ss_tmux_ensure_session

# Clamps + allowlist computed ONCE (always cold now — no warm/cold branch).
# Bash clamp for the SCRIBE phase: lifted ONLY when allow-bash is exactly `true`
# (the whole-job grant). `allow-bash: dream` lifts the dream spawn only — the
# scribe worker stays acceptEdits + Bash-clamped (job-agent.md → allow-bash
# per-phase). Any other value (absent/false) clamps.
if [[ "$(ss_frontmatter_value "$MANIFEST" allow-bash)" == "true" ]]; then
  export SS_DISALLOW_BASH=0
  ss_log "dispatch: allow-bash=true job=$JOB (Bash clamp LIFTED by opt-in)"
else
  export SS_DISALLOW_BASH=1
fi
# Spawn-tool clamp: clamp (=1) when the worker's agent file has NO explicit
# `tools:` key; leave it (=0) when it does (claude's native strict allowlist
# governs the listed case — a helper-orchestrating worker that lists Agent keeps
# it). job-agent.md → spawn-tool clamp.
if ss_worker_has_tools_key "$WORKER"; then
  export SS_DISALLOW_SPAWN_TOOL=0
else
  export SS_DISALLOW_SPAWN_TOOL=1
fi
ADD_DIR="$(ss_build_add_dir_args "$SUBTREE" "$CWD" "$MANIFEST")"

# The driver waits for the worker's OWN turn's completion sentinel: the
# nonce-bearing SCRIBE_RESULT(<nonce>). A fresh nonce can't appear in the pasted
# diff, a stale turn, or mid-turn narration — so the match is this turn's real
# completion, not an echoed/stale one.
SENTINEL_RE='SCRIBE_RESULT\('"$NONCE"'\)[: =]+(wrote|noop)'

# spawn_and_drive — kill any prior window, spawn a fresh COLD worker, paste the
# diff and drive to the sentinel. Returns ss_tmux_run_turn's status (0 sentinel
# seen, 1 timed out). Used twice: the first attempt and the SUSPECT retry.
spawn_and_drive() {
  ss_tmux_kill_window "$WINDOW"
  # shellcheck disable=SC2086
  "$SCRIPT_DIR/spawn-worker.sh" "$WINDOW" "$WORKER" "$CWD" $ADD_DIR
  ss_tmux_run_turn "$WINDOW" "$DISPATCH_FILE" "$SENTINEL_RE" "$SS_SCRIBE_TURN_TIMEOUT"
}

ss_log "dispatch: sending job=$JOB session=$SID window=$WINDOW"
OK=0
if spawn_and_drive; then
  OK=1
else
  # No SCRIBE_RESULT within the budget: a paste may have been lost, or the worker
  # died mid-turn. Retry ONCE with a fresh cold respawn (the dispatch file is still
  # present). Cold-uniform: there is no warm worker to re-paste into.
  ss_log "dispatch: SUSPECT no SCRIBE_RESULT job=$JOB session=$SID — retry once (fresh cold respawn)"
  spawn_and_drive && OK=1
fi

if (( OK == 1 )); then
  ss_log "dispatch: done job=$JOB session=$SID window=$WINDOW"
  # The sentinel matched: re-capture the pane to read wrote/noop (the nonce-bearing
  # last match). Lenient grep (markdown may mangle the line); last match.
  RESULT="$(ss_tmux_capture "$WINDOW" | grep -oE "$SENTINEL_RE" | tail -1)"
  if [[ "$RESULT" == *noop* ]]; then
    ss_log "dispatch: noop job=$JOB session=$SID (no units touch)"
  elif [[ "$RESULT" == *wrote* ]]; then
    # __all__ for a global job's dirtiness key; resolved cwd otherwise. cwd is
    # ALWAYS the real (pwd -P) session cwd so even a global unit records which
    # project produced the signal.
    RESOLVED_CWD="$( (cd "$CWD" 2>/dev/null && pwd -P) || printf '%s' "$CWD" )"
    if [[ "$SCOPE" == "global" ]]; then UNIT="__all__"; else UNIT="$RESOLVED_CWD"; fi
    TS="$(date +%s)"
    # A lock timeout must never abort the dispatch — log and continue.
    if ss_flock units ss_units_touch "$UNIT" "$JOB" "$RESOLVED_CWD" "$PROJECT" "$TS"; then
      ss_log "dispatch: wrote job=$JOB session=$SID unit=$UNIT ts=$TS (units touched)"
    else
      ss_log "dispatch: units touch FAILED (lock) job=$JOB session=$SID unit=$UNIT (dirtiness may lag)"
    fi
  else
    # OK but the sentinel value didn't parse as wrote|noop (e.g. it scrolled off the
    # captured pane before the re-read). Conservative: touch nothing, but log the gap.
    ss_log "dispatch: WARN job=$JOB session=$SID — SCRIBE_RESULT matched but value unparseable; units NOT touched"
  fi
else
  # No sentinel after the retry: the worker produced no proof-of-run (paste lost,
  # died mid-turn, or never printed its sentinel). Do NOT touch units (touching
  # would manufacture phantom dirtiness). The observation is dropped (the cursor
  # advanced at dispatch, S5) — logged so the gap is visible.
  ss_log "dispatch: ABORTED job=$JOB session=$SID — no SCRIBE_RESULT after retry; units NOT touched (observation dropped)"
fi
exit 0
