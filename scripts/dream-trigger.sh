#!/bin/bash
# dream-trigger.sh — the dream cycle (M2). Platform-agnostic entry point: invoke
# DIRECTLY (the "forced cycle") or from launchd (macOS) / systemd-timer|cron
# (Linux). Global lock (skip if a cycle is running); per-(unit,job) due-check by
# comparing the store subtree's newest mtime to the watermark; spawn a FRESH
# dream worker per dirty unit within its --add-dir allowlist; advance the
# watermark ONLY on success. No framework git/merge — the worker just writes.
#
# Optional arg: a job name to restrict the cycle to (force-run one job).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"
ss_state_init

GLOCK="$SS_STATE_DIR/dream.lockdir"
if ! ss_acquire_lock "$GLOCK" 5; then
  ss_log "dream: a cycle is already running; skip"
  exit 0
fi
trap 'ss_release_lock "$GLOCK"' EXIT

NOW_ISO="$(date +'%Y-%m-%dT%H:%M:%S%z')"
ONLY_JOB="${1:-}"
ss_tmux_ensure_session

while IFS=$'\t' read -r JOB MODE MANIFEST; do
  [[ -z "$JOB" ]] && continue
  [[ -n "$ONLY_JOB" && "$JOB" != "$ONLY_JOB" ]] && continue
  WORKER="$(ss_dream_worker "$JOB" "$MODE")"
  [[ -z "$(ss_agent_registered "$WORKER")" ]] && { ss_log "dream: skip job=$JOB (no dream worker $WORKER)"; continue; }
  SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
  JOBSTORE="$SS_STORE/$JOB"
  [[ -d "$JOBSTORE" ]] || { ss_log "dream: skip job=$JOB (no store output yet)"; continue; }

  # Units: per-project (default) = each project dir under the job store; or a
  # single __all__ for scope: global.
  if [[ "$SCOPE" == "global" ]]; then UNITS="__all__"; else UNITS="$(ls -1 "$JOBSTORE" 2>/dev/null)"; fi

  for UNIT in $UNITS; do
    if [[ "$SCOPE" == "global" ]]; then SUBTREE="$JOBSTORE"; else SUBTREE="$JOBSTORE/$UNIT"; fi
    [[ -d "$SUBTREE" ]] || continue

    WM="$(ss_flock watermarks ss_wm_get "$UNIT" "$JOB")"
    NEWEST="$(ss_newest_mtime "$SUBTREE")"
    if (( NEWEST <= WM )); then
      ss_log "dream: skip job=$JOB unit=$UNIT (no new output past watermark)"
      continue
    fi
    # dream-schedule due-check (clock/interval, bash-3.2 date math) is a
    # plan-phase detail; the forced/direct cycle runs all dirty units.

    # Allowlist (granted at spawn): the store subtree (read the output + write
    # store-based reports) + the project dir from .project (so project-writing
    # jobs edit in place) + the job's declared `dirs`.
    ADD_DIR="--add-dir $SUBTREE "
    PROJ_CWD="$HOME"
    if [[ "$SCOPE" != "global" && -f "$JOBSTORE/$UNIT/.project" ]]; then
      P="$(cat "$JOBSTORE/$UNIT/.project" 2>/dev/null)"
      [[ -n "$P" && -d "$P" ]] && { ADD_DIR+="--add-dir $P "; PROJ_CWD="$P"; }
    fi
    ADD_DIR+="$(ss_dirs_add_args "$MANIFEST" "$PROJ_CWD")"

    WINDOW="dream-${WORKER}-$(printf '%s' "$UNIT" | tr -c 'A-Za-z0-9_-' '_')"
    ss_tmux_kill_window "$WINDOW"   # fresh, never warm

    ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "running"

    if [[ "$(ss_frontmatter_value "$MANIFEST" allow-bash)" == "true" ]]; then
      export SS_DISALLOW_BASH=0; ss_log "dream: allow-bash=true job=$JOB (clamp lifted)"
    else
      export SS_DISALLOW_BASH=1
    fi
    # shellcheck disable=SC2086
    "$SCRIPT_DIR/spawn-worker.sh" "$WINDOW" "$WORKER" "$PROJ_CWD" $ADD_DIR

    SIG="$(printf '%s.dream.%s.%s.%s.txt' "$SS_TMP_PREFIX" "$JOB" "$UNIT" "$$")"
    {
      printf '[dream job:%s unit:%s store:%s since_epoch:%s]\n' "$JOB" "$UNIT" "$SUBTREE" "$WM"
      printf 'Read the new scribe output under the store dir above and act per your dream workflow.\n'
    } > "$SIG"
    ss_tmux_send_file "$WINDOW" "$SIG"
    rm -f "$SIG"
    ss_log "dream: dispatched job=$JOB unit=$UNIT worker=$WORKER wm=$WM newest=$NEWEST"

    OK=0
    ss_tmux_drive_turn "$WINDOW" 200 && OK=1

    if (( OK == 1 )); then
      ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$NEWEST" "$NOW_ISO" "idle"
      ss_log "dream: done job=$JOB unit=$UNIT watermark ${WM}->${NEWEST}"
    else
      ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "idle"
      ss_log "dream: TIMEOUT job=$JOB unit=$UNIT (watermark NOT advanced, re-process next cycle)"
    fi
    ss_tmux_kill_window "$WINDOW"
  done
done < <(ss_list_jobs)

ss_log "dream: cycle complete"
