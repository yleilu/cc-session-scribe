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
  # Dirtiness signal (M3): the turn drove to completion, so read the worker's
  # self-reported SCRIBE_RESULT sentinel from the pane and touch the units
  # registry on a `wrote`. We touch ONLY on the done path (a TIMEOUT'd turn never
  # confirmed it finished writing — leaving it un-touched lets the SAME diff be
  # re-sent next cadence, so no signal is lost). Lenient grep (markdown may have
  # mangled the line); take the LAST match. noop ⇒ skip; wrote OR no/unparsed
  # match ⇒ touch (fail-safe: over-dirty is harmless, under-dirty strands output).
  RESULT="$(ss_tmux_capture "$WINDOW" | grep -oE 'SCRIBE_RESULT[: =]+(wrote|noop)' | tail -1)"
  if [[ "$RESULT" == *noop* ]]; then
    ss_log "dispatch: noop job=$JOB session=$SID (no units touch)"
  else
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
  fi
else
  ss_log "dispatch: TIMEOUT job=$JOB session=$SID window=$WINDOW"
fi
rm -f "$DISPATCH_FILE"
exit 0
