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
if ss_tmux_run_turn "$WINDOW" "$DISPATCH_FILE" "$SS_SCRIBE_TURN_TIMEOUT"; then
  ss_log "dispatch: done job=$JOB session=$SID window=$WINDOW"
  # Dirtiness signal (M3): read the worker's self-reported SCRIBE_RESULT sentinel
  # from the pane — it is the worker's ONLY proof it actually ran. The driver can
  # false-report `done` on a LOST PASTE (the diff never landed, but a transient
  # repaint tripped the start gate), and such a worker emits NO sentinel. So a
  # present `wrote`/`noop` is trusted; an ABSENT sentinel is SUSPECT — retry the
  # turn ONCE (re-paste from the still-present dispatch file; the worker is warm +
  # idle, so a second paste usually lands AND recovers the diff), and if it is STILL
  # absent, do NOT touch units (touching would manufacture phantom dirtiness for
  # output that never existed). Lenient grep (markdown may mangle the line); last match.
  RESULT="$(ss_tmux_capture "$WINDOW" | grep -oE 'SCRIBE_RESULT[: =]+(wrote|noop)' | tail -1)"
  if [[ -z "$RESULT" ]]; then
    ss_log "dispatch: SUSPECT no SCRIBE_RESULT job=$JOB session=$SID — retrying once (paste may be lost)"
    if ss_tmux_run_turn "$WINDOW" "$DISPATCH_FILE" "$SS_SCRIBE_TURN_TIMEOUT"; then
      RESULT="$(ss_tmux_capture "$WINDOW" | grep -oE 'SCRIBE_RESULT[: =]+(wrote|noop)' | tail -1)"
    fi
  fi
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
    # Still no sentinel after a retry: the worker produced no proof-of-run (paste
    # genuinely lost, or it died mid-turn). Do NOT touch units. The observation is
    # dropped (the cursor advanced at dispatch, S5) — logged so the gap is visible.
    ss_log "dispatch: ABORTED job=$JOB session=$SID — no SCRIBE_RESULT after retry; units NOT touched (observation dropped)"
  fi
else
  ss_log "dispatch: TIMEOUT job=$JOB session=$SID window=$WINDOW"
fi
rm -f "$DISPATCH_FILE"
exit 0
