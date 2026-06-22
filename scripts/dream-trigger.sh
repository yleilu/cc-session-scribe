#!/bin/bash
# dream-trigger.sh — the dream cycle (M3). Platform-agnostic entry point: invoke
# DIRECTLY (the "forced cycle") or from launchd (macOS) / systemd-timer|cron
# (Linux). Global lock (skip if a cycle is running); the due-check reads the
# `units` dirtiness registry (ss_units_dirty) — the framework's SOLE dirtiness
# source, NEVER a store scan; spawn a FRESH dream worker per dirty (unit, job)
# within its --add-dir allowlist; advance the watermark ONLY on success — where
# success now means the worker's nonce-bearing DREAM_RESULT(<nonce>) sentinel was
# detected — to the unit's frontier. No framework git/merge — the worker just writes.
#
# Optional arg: a job name to restrict the cycle to (force-run one job).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"
ss_state_init

# Global lock — TRY-ONCE (timeout 0): a tick skips IMMEDIATELY when a cycle is live
# (its holder PID answers kill -0). A crashed prior cycle's lock (dead PID) is
# reclaimed by the PID-aware primitive, so a stale lock never wedges the schedule.
# recycle.sh does NOT sweep this lock — it lives one level ABOVE $SS_LOCKS_DIR.
GLOCK="$SS_STATE_DIR/dream.lockdir"
if ! ss_acquire_lock "$GLOCK" 0; then
  ss_log "dream: a cycle is already running; skip"
  exit 0
fi
trap 'ss_release_lock "$GLOCK"' EXIT

NOW_ISO="$(date +'%Y-%m-%dT%H:%M:%S%z')"
DATE="$(date +%Y-%m-%d)"
ONLY_JOB="${1:-}"
ss_tmux_ensure_session

# Resolve a job's (mode, manifest) from the job registry. The units registry
# carries only the job NAME; ss_list_jobs maps name → mode + manifest path so we
# can resolve the dream worker, scope, allow-bash and declared dirs.
# Buffer ss_list_jobs ONCE and read it via a here-string: piping it into an
# `awk … exit` SIGPIPEs the producer mid-stream, which under `pipefail` (this
# script runs `set -uo pipefail`, no `-e`) surfaces a broken-pipe failure on the
# first dirty unit. Buffer once and read via here-string to avoid it.
SS_JOBS_BUF="$(ss_list_jobs)"
JOB_MODE()     { awk -F'\t' -v j="$1" '$1==j {print $2; exit}' <<< "$SS_JOBS_BUF"; }
JOB_MANIFEST() { awk -F'\t' -v j="$1" '$1==j {print $3; exit}' <<< "$SS_JOBS_BUF"; }

# Drive off the units dirtiness registry: each due row is a (unit, job) whose
# last_wrote_ts (the frontier) exceeds its committed_through watermark. No store
# scan, no .project marker, no JOBSTORE math — the registry carries cwd + label.
while IFS=$'\t' read -r UNIT JOB CWD PROJECT_LABEL FRONTIER; do
  [[ -z "$UNIT" || -z "$JOB" ]] && continue
  [[ -n "$ONLY_JOB" && "$JOB" != "$ONLY_JOB" ]] && continue

  # Heartbeat the GLOCK: refresh its mtime each unit so a long backlog cycle (many
  # units × up to SS_DREAM_TURN_TIMEOUT each) never ages past SS_LOCK_REAP_SECS and
  # gets reclaimed by a concurrent tick. The REAP ceiling then only fires on a
  # genuinely stuck/dead holder (no progress for the whole ceiling), not a healthy
  # long run. PID-liveness still gives fast reclaim for the common crash case.
  touch "$GLOCK" 2>/dev/null || true

  MODE="$(JOB_MODE "$JOB")"
  MANIFEST="$(JOB_MANIFEST "$JOB")"
  [[ -z "$MODE" || -z "$MANIFEST" ]] && { ss_log "dream: skip unit=$UNIT job=$JOB (job not registered)"; continue; }
  WORKER="$(ss_dream_worker "$JOB" "$MODE")"
  [[ -z "$(ss_agent_registered "$WORKER")" ]] && { ss_log "dream: skip job=$JOB (no dream worker $WORKER)"; continue; }
  SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"

  # since_epoch = the unit's CURRENT committed_through (absent ⇒ 0); the worker
  # windows its own output by this. FRONTIER (from ss_units_dirty) is what we
  # advance the watermark TO, on success only.
  WM="$(ss_flock watermarks ss_wm_get "$UNIT" "$JOB")"
  [[ "$WM" =~ ^[0-9]+$ ]] || WM=0

  # Grant (at spawn): the store SUBTREE composed from the project_label + scope —
  # <store>/<project> per-project, or <store>/_global for a global job. For a
  # non-global unit also grant the project-root (the registry cwd) so the dream can
  # write into the project repo; a global unit gets NO project-root. Then append
  # the job's declared `dirs` (resolved against the unit cwd).
  SUBTREE="$(ss_scribe_subtree_dir "$PROJECT_LABEL" "$SCOPE")"
  mkdir -p "$SUBTREE" 2>/dev/null || true
  ADD_DIR="--add-dir $SUBTREE "
  PROJ_CWD="$HOME"
  if [[ "$SCOPE" != "global" && -n "$CWD" && -d "$CWD" ]]; then
    ADD_DIR+="--add-dir $CWD "; PROJ_CWD="$CWD"
  fi
  ADD_DIR+="$(ss_job_dirs_add_args "$MANIFEST" "$PROJ_CWD")"

  # Sanitize the unit for the window name AND the SIG filename: a per-project unit
  # is the cwd (slashes) — raw in the SIG path it forms a nonexistent nested dir
  # and the `> "$SIG"` write aborts the cycle.
  SAFE_UNIT="$(printf '%s' "$UNIT" | tr -c 'A-Za-z0-9_-' '_')"
  WINDOW="dream-${WORKER}-${SAFE_UNIT}"

  # Per-turn nonce: the worker echoes it inside DREAM_RESULT(<nonce>) and the driver
  # waits for THAT line, so it can't match a stale/echoed sentinel. The dream pane is
  # always fresh (cold), but the nonce keeps the match version-independent and robust.
  NONCE="$(ss_nonce)"
  SENTINEL_RE='DREAM_RESULT\('"$NONCE"'\)[: =]+(wrote|noop)'

  ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "running"

  # Bash clamp for the DREAM phase: lifted when allow-bash is `true` (whole job) OR
  # `dream` (the dream spawn only). Any other value (absent/false) clamps.
  # (job-agent.md → allow-bash per-phase.)
  AB="$(ss_frontmatter_value "$MANIFEST" allow-bash)"
  if [[ "$AB" == "true" || "$AB" == "dream" ]]; then
    export SS_DISALLOW_BASH=0; ss_log "dream: allow-bash=$AB job=$JOB (clamp lifted)"
  else
    export SS_DISALLOW_BASH=1
  fi
  # Spawn-tool clamp: clamp (=1) when the dream worker has NO explicit `tools:` key;
  # leave it (=0) when it does (native strict allowlist governs — e.g.
  # insight-observer--dream lists Agent to orchestrate its reviewer).
  if ss_worker_has_tools_key "$WORKER"; then
    export SS_DISALLOW_SPAWN_TOOL=0
  else
    export SS_DISALLOW_SPAWN_TOOL=1
  fi

  # Dream dispatch header carries COMPONENTS (never a resolved output path): the
  # worker composes its dream-out and Globs its scribe output windowed by
  # since_epoch (= the current committed_through). store: is the bare base. nonce: is
  # the per-turn token the worker echoes inside DREAM_RESULT(<nonce>). Created BEFORE
  # driving so the retry loop can re-paste it.
  SIG="$(printf '%s.dream.%s.%s.%s.txt' "$SS_TMP_PREFIX" "$JOB" "$SAFE_UNIT" "$$")"
  {
    printf '[dream job:%s project:%s cwd:%s date:%s store:%s scope:%s since_epoch:%s nonce:%s]\n' \
      "$JOB" "$PROJECT_LABEL" "$CWD" "$DATE" "$SS_STORE" "${SCOPE:-project}" "$WM" "$NONCE"
    printf 'Glob your scribe output windowed by since_epoch and act per your dream workflow.\n'
  } > "$SIG"
  ss_log "dream: dispatched job=$JOB unit=$UNIT worker=$WORKER wm=$WM frontier=$FRONTIER"

  # Drive to the nonce-bearing DREAM_RESULT sentinel; retry ONCE with a fresh cold
  # respawn on a miss (paste lost / worker died mid-turn). OK = sentinel detected.
  OK=0
  for attempt in 1 2; do
    touch "$GLOCK" 2>/dev/null || true   # heartbeat per attempt: the retry doubles a
    ss_tmux_kill_window "$WINDOW"         # unit's max wall time — keep the GLOCK fresh
    # shellcheck disable=SC2086
    "$SCRIPT_DIR/spawn-worker.sh" "$WINDOW" "$WORKER" "$PROJ_CWD" $ADD_DIR
    if ss_tmux_run_turn "$WINDOW" "$SIG" "$SENTINEL_RE" "$SS_DREAM_TURN_TIMEOUT"; then OK=1; break; fi
    [[ "$attempt" == 1 ]] && ss_log "dream: SUSPECT no DREAM_RESULT job=$JOB unit=$UNIT — retry once"
  done
  rm -f "$SIG"

  # DREAM_RESULT is now the PRIMARY, watermark-GATING signal: OK (run_turn success =
  # DREAM_RESULT detected) is what advances the watermark below. Re-capture the
  # nonce-bearing value here only for the LOG line; an OK turn has it, an aborted one
  # logs "absent". Lenient grep; last match.
  DRESULT="$(ss_tmux_capture "$WINDOW" | grep -oE "$SENTINEL_RE" | tail -1)"
  if [[ -n "$DRESULT" ]]; then
    ss_log "dream: DREAM_RESULT job=$JOB unit=$UNIT ($DRESULT)"
  else
    ss_log "dream: DREAM_RESULT job=$JOB unit=$UNIT (absent)"
  fi

  if (( OK == 1 )); then
    # Advance the watermark to the frontier ONLY on success → clears dirtiness
    # (a second cycle finds last_wrote_ts <= committed_through = not due).
    ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$FRONTIER" "$NOW_ISO" "idle"
    ss_log "dream: done job=$JOB unit=$UNIT watermark ${WM}->${FRONTIER}"
  else
    # Crash-safety: leave committed_through unchanged so the unit stays dirty and
    # is re-processed next cycle (advance-only-on-success).
    ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "idle"
    ss_log "dream: TIMEOUT job=$JOB unit=$UNIT (watermark NOT advanced, re-process next cycle)"
  fi
  ss_tmux_kill_window "$WINDOW"
done < <(ss_units_dirty)

ss_log "dream: cycle complete"
