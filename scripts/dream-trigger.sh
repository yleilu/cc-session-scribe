#!/bin/bash
# dream-trigger.sh — the dream cycle (M3, 3ST-8). Platform-agnostic entry point:
# invoke DIRECTLY (the "forced cycle") or from launchd (macOS) / systemd-timer|cron
# (Linux). Global lock (skip if a cycle is running); the due-check reads the
# `units` dirtiness registry (ss_units_dirty) — the framework's SOLE dirtiness
# source, NEVER a store scan; drive a FRESH dream worker per dirty (unit, job)
# within its --add-dir allowlist; advance the watermark ONLY on success — where
# success means the worker's bare DREAM_RESULT: wrote|noop sentinel was detected —
# to the unit's frontier. No framework git/merge — the worker just writes.
#
# Drives the worker HEADLESS via ss_run_worker (claude -p, no tmux/pane/send-keys).
# Dream is always COLD (no --resume): cycles are hours apart, past the 1-hour cache
# TTL, so there is nothing to reuse — every turn mints a throwaway session whose id
# is discarded. The session-establishing flags (--add-dir … --permission-mode …
# --disallowed-tools …) are passed every dispatch (always a mint). Completion = the
# worker's bare DREAM_RESULT: wrote|noop read from --output-format json .result.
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

# parse_drive_result <line> — split ss_run_worker's "<rc>\t<minted>\t<val>\t<class>" into the
# globals RC / MINTED / VAL / CLASS. MUST NOT use `IFS=$'\t' read` here: TAB is an IFS-WHITESPACE
# char, so `read` COLLAPSES adjacent tabs of a noop/abort line ("0\t\tnoop\tclass", "1\t\t\tclass")
# and would shift fields. Parameter-expansion split preserves every empty field. Dream
# always mints cold, so MINTED is discarded (no worker-session-id is persisted).
parse_drive_result() {
  local line="$1" rest tab=$'\t'
  RC="${line%%${tab}*}";     rest="${line#*${tab}}"
  MINTED="${rest%%${tab}*}";  rest="${rest#*${tab}}"
  VAL="${rest%%${tab}*}";     CLASS="${rest#*${tab}}"
}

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

  JMODE="$(JOB_MODE "$JOB")"
  MANIFEST="$(JOB_MANIFEST "$JOB")"
  [[ -z "$JMODE" || -z "$MANIFEST" ]] && { ss_log "dream: skip unit=$UNIT job=$JOB (job not registered)"; continue; }
  WORKER="$(ss_dream_worker "$JOB" "$JMODE")"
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

  # Sanitize the unit for the SIG filename: a per-project unit is the cwd (slashes)
  # — raw in the SIG path it forms a nonexistent nested dir and the `> "$SIG"` write
  # aborts the cycle. (No tmux window under the headless transport; ss_run_worker owns
  # its own child process group.)
  SAFE_UNIT="$(printf '%s' "$UNIT" | tr -c 'A-Za-z0-9_-' '_')"

  ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "running"

  # --- Session-establishing flags (dream is always a COLD mint) -------------------
  # Permission MODE + Bash clamp for the DREAM phase: lifted (bypassPermissions) when
  # allow-bash is `true` (whole job) OR `dream` (the dream spawn only) — acceptEdits
  # won't auto-approve Bash, and each command would otherwise stall a headless worker
  # with no TTY to answer. Any other value (absent/false) clamps + acceptEdits
  # (--add-dir IS the write boundary, V5). (job-agent.md → allow-bash per-phase.)
  AB="$(ss_frontmatter_value "$MANIFEST" allow-bash)"
  if [[ "$AB" == "true" || "$AB" == "dream" ]]; then
    MODE=bypassPermissions; CLAMP=(); ss_log "dream: allow-bash=$AB job=$JOB (Bash clamp LIFTED)"
  else
    MODE=acceptEdits; CLAMP=(--disallowed-tools Bash)
  fi
  # Spawn-tool clamp: clamp the sub-agent spawn tool when the worker's agent file has
  # NO explicit `tools:` key; leave it when it does (claude's native strict allowlist
  # governs — e.g. insight-observer--dream lists Agent to orchestrate its reviewer).
  # The live tool name varies by claude version (Task vs Agent), so disallow BOTH.
  if ! ss_worker_has_tools_key "$WORKER"; then
    if [[ ${#CLAMP[@]} -gt 0 ]]; then CLAMP=(--disallowed-tools Bash Task Agent)
    else CLAMP=(--disallowed-tools Task Agent); fi
  fi
  # ADD_DIR (assembled above: store subtree + project cwd + declared dirs) echoes
  # "--add-dir X --add-dir Y "; split into an array so each path is its own argv
  # element. MINT_FLAGS = the full session-establishing envelope passed every dispatch
  # (dream is always cold, so always a mint).
  ADD_DIR_ARR=()
  # Intentional word-split: ADD_DIR is "--add-dir X --add-dir Y " and we want each
  # token as its own argv element (the deliberate --add-dir X --add-dir Y split).
  read -r -a ADD_DIR_ARR <<< "$ADD_DIR"
  # Guard the possibly-empty CLAMP for bash 3.2 (macOS, the live dev-Mac): under
  # `set -u` a bare "${CLAMP[@]}" aborts when CLAMP=() (allow-bash dream/true + an
  # explicit tools: key). ADD_DIR_ARR is always non-empty (--add-dir $SUBTREE seeds it).
  MINT_FLAGS=( "${ADD_DIR_ARR[@]}" ${CLAMP[@]+"${CLAMP[@]}"} )

  # Dream dispatch header carries COMPONENTS (never a resolved output path): the
  # worker composes its dream-out and Globs its scribe output windowed by
  # since_epoch (= the current committed_through). store: is the bare base. The worker
  # ends its turn with a bare DREAM_RESULT: wrote|noop. Created BEFORE driving so the
  # retry loop can re-send it.
  SIG="$(printf '%s.dream.%s.%s.%s.txt' "$SS_TMP_PREFIX" "$JOB" "$SAFE_UNIT" "$$")"
  {
    printf '[dream job:%s project:%s cwd:%s date:%s store:%s scope:%s since_epoch:%s]\n' \
      "$JOB" "$PROJECT_LABEL" "$CWD" "$DATE" "$SS_STORE" "${SCOPE:-project}" "$WM"
    printf 'Glob your scribe output windowed by since_epoch and act per your dream workflow.\n'
  } > "$SIG"
  ss_log "dream: dispatched job=$JOB unit=$UNIT worker=$WORKER wm=$WM frontier=$FRONTIER"

  # Drive COLD via ss_run_worker (no --resume), bounded by the IDLE watchdog
  # (SS_DREAM_IDLE_TIMEOUT) AND the HARD CAP (SS_DREAM_TURN_TIMEOUT, demoted to the ceiling).
  # RC=0 (class=success) = the bare DREAM_RESULT sentinel was read from the final type:result
  # event. The wrote|noop VAL comes from ss_run_worker's return — no second capture. MINTED is
  # discarded (dream never persists a worker-session-id; the throwaway session is past the TTL).
  #
  # Class-gated retry (3ST-11), layered ABOVE the CLI's own internal retry. Dream is ALWAYS a
  # fresh cold mint, so every retry is fresh anyway:
  #   - transient-api | hang        -> bounded fresh retry (SS_RETRY_MAX EXTRA attempts).
  #   - over-budget | genuine-error -> ABORT (no retry).
  # GLOCK heartbeat fires BEFORE every attempt: a single turn can now run to the full hard cap and
  # the retry loop chains several, so refresh the lock's mtime each attempt to keep the long backlog
  # cycle from aging past SS_LOCK_REAP_SECS (a single hard cap << the reap ceiling, so one touch per
  # attempt bounds the gap safely).
  # Total-time guard (I3): record the wall-clock start before the first drive; the retry loop also
  # breaks once cumulative elapsed exceeds SS_DREAM_RETRY_TOTAL even if SS_RETRY_MAX is not yet hit
  # (the spec wants BOTH an attempt cap and a total-time guard), so a unit can't tie up the cycle far
  # past intent under sustained overload.
  RC=1; VAL=""; CLASS=""
  attempt=0
  RETRY_T0="$(date +%s)"
  while :; do
    touch "$GLOCK" 2>/dev/null || true
    parse_drive_result "$(ss_run_worker "$WORKER" "$PROJ_CWD" "$SIG" DREAM_RESULT "$SS_DREAM_TURN_TIMEOUT" "$SS_DREAM_IDLE_TIMEOUT" "" "$MODE" "${MINT_FLAGS[@]}")"
    [[ "$RC" == 0 ]] && break
    if [[ ( "$CLASS" == "transient-api" || "$CLASS" == "hang" ) && "$attempt" -lt "$SS_RETRY_MAX" ]]; then
      if (( $(date +%s) - RETRY_T0 >= SS_DREAM_RETRY_TOTAL )); then
        ss_log "dream: retry total-time guard hit (${SS_DREAM_RETRY_TOTAL}s) job=$JOB unit=$UNIT class=$CLASS — stop retrying"
        break
      fi
      attempt=$(( attempt + 1 ))
      ss_log "dream: SUSPECT job=$JOB unit=$UNIT class=$CLASS — fresh retry $attempt/$SS_RETRY_MAX"
      continue
    fi
    [[ "$CLASS" == "over-budget" || "$CLASS" == "genuine-error" ]] && ss_log "dream: no retry for class=$CLASS job=$JOB unit=$UNIT"
    break
  done
  rm -f "$SIG"

  if [[ "$RC" == 0 ]]; then
    # Advance the watermark to the frontier ONLY on success → clears dirtiness
    # (a second cycle finds last_wrote_ts <= committed_through = not due).
    ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$FRONTIER" "$NOW_ISO" "idle"
    ss_log "dream: done job=$JOB unit=$UNIT watermark ${WM}->${FRONTIER} (DREAM_RESULT: ${VAL})"
  else
    # Crash-safety: leave committed_through unchanged so the unit stays dirty and
    # is re-processed next cycle (advance-only-on-success). No DREAM_RESULT after the
    # retry (non-zero exit, .is_error, timeout, or an absent sentinel).
    ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "idle"
    ss_log "dream: ABORTED job=$JOB unit=$UNIT class=${CLASS:-?} (watermark NOT advanced, re-process next cycle)"
  fi
done < <(ss_units_dirty)

ss_log "dream: cycle complete"
