#!/bin/bash
# hook-dispatcher.sh — backgrounded per-(session,job) scribe dispatch (3ST-8).
# Args: <sid> <job> <worker> <project> <cwd> <manifest> <dispatch_file>
#
# Drives the worker HEADLESS via ss_run_worker (claude -p, no tmux/pane/send-keys):
# resumes the pair's WARM Claude session (--resume <worker-session-id>), or mints a
# fresh one (--session-id <uuid>) on the first turn. Completion = the worker's bare
# SCRIBE_RESULT: wrote|noop read from the process's --output-format json .result.
# The worker-session-id is read/minted/persisted INSIDE the held per-(session,job)
# turn lock so two near-simultaneous first turns can't double-mint. The session-
# establishing flags (--add-dir … --permission-mode … --disallowed-tools …) are
# re-passed on EVERY turn (mint AND resume): they are process-level enforcement, lost
# on a bare --resume (VM Gate 2 — an out-of-scope write SUCCEEDED), so re-asserting them
# every turn holds the write boundary while keeping the cache. units is touched ONLY on `wrote`.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

SID="$1"; JOB="$2"; WORKER="$3"; PROJECT="$4"; CWD="$5"; MANIFEST="$6"; DISPATCH_FILE="$7"

SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
SUBTREE="$(ss_scribe_subtree_dir "$PROJECT" "$SCOPE")"

# Per-(session,job) TURN LOCK — held across the WHOLE drive (the worker-session-id
# lookup/mint/persist + the headless run + the SUSPECT retry + the units touch),
# released in a trap on any exit. Keyed off a SANITIZED (session, job) identity (the
# session UUID is safe, but the job name may carry chars illegal in a path), NOT a
# window name (there is no window under the headless transport). Acquired TRY-ONCE
# (timeout 0): a second dispatcher for the same pair (a Stop firing while a turn is
# still running) finds the LIVE holder, logs DROPPED and exits 0 WITHOUT spawning or
# driving — the running worker is never interrupted mid-turn. Safe because the cursor
# advanced at dispatch (S5), so a dropped dispatch leaves no gap. A DEAD holder PID
# (crashed prior dispatcher) is reclaimed by the PID-aware primitive, so a healthy
# 240s turn is never stolen.
mkdir -p "$SS_LOCKS_DIR" 2>/dev/null || true
# Sanitize EACH component separately (strip hyphens too), then join with a single '-'.
# A combined `printf '%s-%s' | tr -c '...-' '_'` keeps hyphens, so (sid=a, job=b-c) and
# (sid=a-b, job=c) would collide onto one lock — and job names DO contain hyphens
# (doc-updater, daily-journal) while session ids are hyphenated UUIDs. The single '-' is
# now the only hyphen, an unambiguous boundary.
SAFE_SID="$(printf '%s' "$SID" | tr -c 'A-Za-z0-9_' '_')"
SAFE_JOB="$(printf '%s' "$JOB" | tr -c 'A-Za-z0-9_' '_')"
SAFE_KEY="${SAFE_SID}-${SAFE_JOB}"
TURN_LOCK="$SS_LOCKS_DIR/turn-${SAFE_KEY}.lockdir"
if ! ss_acquire_lock "$TURN_LOCK" 0; then
  ss_log "dispatch: DROPPED (busy worker) job=$JOB session=$SID"
  exit 0
fi
# Set the cleanup trap ONLY after the lock is held: remove the dispatch temp + release
# the lock. There is NO window to kill under the headless transport (ss_run_worker owns
# and reaps its own child process group). CRITICAL: set AFTER the try-once acquire so a
# DROPPED second dispatcher (which exits 0 above, before this line) never deletes a file
# it doesn't own or releases a lock it never held.
trap 'rm -f "$DISPATCH_FILE"; ss_release_lock "$TURN_LOCK"' EXIT

# --- Session-establishing flags (mint-only) -------------------------------------
# Permission MODE + clamp keyed on the allow-bash opt-in for the SCRIBE phase. Lifted
# ONLY when allow-bash is exactly `true` (the whole-job grant); `allow-bash: dream`
# lifts the dream spawn only — the scribe worker stays acceptEdits + Bash-clamped
# (job-agent.md → allow-bash per-phase). Any other value (absent/false) clamps.
#   default      — acceptEdits (--add-dir IS the write boundary, V5) + --disallowed-tools Bash.
#   allow-bash   — bypassPermissions (acceptEdits won't auto-approve Bash; each command
#                  would otherwise stall a headless worker with no TTY to answer).
if [[ "$(ss_frontmatter_value "$MANIFEST" allow-bash)" == "true" ]]; then
  MODE=bypassPermissions; CLAMP=()
  ss_log "dispatch: allow-bash=true job=$JOB (Bash clamp LIFTED by opt-in)"
else
  MODE=acceptEdits; CLAMP=(--disallowed-tools Bash)
fi
# Spawn-tool clamp: clamp the sub-agent spawn tool when the worker's agent file has NO
# explicit `tools:` key; leave it when it does (claude's native strict allowlist
# governs — a helper-orchestrating worker that lists Agent keeps it). job-agent.md →
# spawn-tool clamp. The live tool name varies by claude version (Task vs Agent), so
# disallow BOTH names — naming only one would no-op on a build using the other.
if ! ss_worker_has_tools_key "$WORKER"; then
  if [[ ${#CLAMP[@]} -gt 0 ]]; then CLAMP=(--disallowed-tools Bash Task Agent)
  else CLAMP=(--disallowed-tools Task Agent); fi
fi
# Full allowlist via --add-dir (decision S12=A): the store SUBTREE + the project cwd +
# the contract's declared dirs. ss_build_add_dir_args echoes "--add-dir X --add-dir Y ";
# split into an array so each path is its own argv element for ss_run_worker.
ADD_DIR_ARR=()
read -r -a ADD_DIR_ARR <<< "$(ss_build_add_dir_args "$SUBTREE" "$CWD" "$MANIFEST")"
# Guard the possibly-empty CLAMP for bash 3.2 (macOS, the live dev-Mac): under `set -u`
# a bare "${CLAMP[@]}" aborts when CLAMP=() (allow-bash=true). ADD_DIR_ARR is always
# non-empty (--add-dir $SUBTREE seeds it). Mirrors dream-trigger.sh.
MINT_FLAGS=( "${ADD_DIR_ARR[@]}" ${CLAMP[@]+"${CLAMP[@]}"} )

# --- Drive: warm-resume lifecycle ------------------------------------------------
# drive <resume_id> — run ONE headless turn. Re-pass the session-establishing MINT_FLAGS on
# EVERY turn (mint AND resume): the --add-dir/--permission-mode/--disallowed-tools deny-boundary
# is process-level, lost on a bare resume (VM Gate 2 — an out-of-scope write SUCCEEDED there).
# Re-passing the IDENTICAL flags restores it and keeps the 1h cache (they do not change the cached
# prefix — VM-verified: resume-with-flags => cache_read>0). Only the resume-id ($6) differs. Echoes
# ss_run_worker's "<rc>\t<minted_id>\t<wrote|noop|>\t<class>" line.
drive() {
  local resume="$1"
  if [[ -n "$resume" ]]; then
    ss_run_worker "$WORKER" "$CWD" "$DISPATCH_FILE" SCRIBE_RESULT "$SS_SCRIBE_TURN_TIMEOUT" "$SS_SCRIBE_IDLE_TIMEOUT" "$resume" "$MODE" "${MINT_FLAGS[@]}"
  else
    ss_run_worker "$WORKER" "$CWD" "$DISPATCH_FILE" SCRIBE_RESULT "$SS_SCRIBE_TURN_TIMEOUT" "$SS_SCRIBE_IDLE_TIMEOUT" "" "$MODE" "${MINT_FLAGS[@]}"
  fi
}

# parse_drive_result <line> — split ss_run_worker's "<rc>\t<minted>\t<val>\t<class>" into the
# globals RC / MINTED / VAL / CLASS. MUST NOT use `IFS=$'\t' read` here: TAB is an IFS-WHITESPACE
# char, so `read` COLLAPSES the two adjacent tabs of a resume/abort line ("0\t\tval\tclass")
# and would shift the value into MINTED — overwriting the stored worker-session-id and
# breaking the persist gate. Parameter-expansion split preserves every empty field.
parse_drive_result() {
  local line="$1" rest tab=$'\t'
  RC="${line%%${tab}*}";     rest="${line#*${tab}}"
  MINTED="${rest%%${tab}*}";  rest="${rest#*${tab}}"
  VAL="${rest%%${tab}*}";     CLASS="${rest#*${tab}}"
}

# Read the pair's warm worker-session-id under the held turn lock (an empty value =
# no warm session → mint cold). The ss_flock "worker-sessions" sub-lock serializes
# only the TSV read/write; the per-(session,job) turn lock above is what prevents two
# first turns from racing a double-mint.
WSID="$(ss_flock worker-sessions ss_worker_session_get "$SID" "$JOB")"

ss_log "dispatch: sending job=$JOB session=$SID $([[ -n "$WSID" ]] && echo "resume=${WSID:0:8}" || echo "mint")"
# Total-time guard (I3): record the wall-clock start BEFORE the first drive. The retry loops below
# break once cumulative elapsed exceeds SS_SCRIBE_RETRY_TOTAL even if SS_RETRY_MAX is not yet hit —
# the spec wants BOTH an attempt cap and a total-time guard so a unit can't hold its turn lock far
# past intent under sustained overload.
RETRY_T0="$(date +%s)"
parse_drive_result "$(drive "$WSID")"

# --- Class-gated retry (3ST-11), layered ABOVE the CLI's own internal retry ---------------------
# ss_run_worker classifies every turn: success | genuine-error | transient-api | hang | over-budget.
#   - transient-api | hang        -> fresh-MINT retry, bounded by SS_RETRY_MAX (drop the resume id;
#                                    a hung/exhausted session is abandoned).
#   - over-budget | genuine-error -> ABORT, no retry.
# EXCEPTION (resume-fallback, I1): the FIRST turn was a --resume that came back genuine-error — the
# stored session is likely missing/pruned. Fall back to ONE cold-mint drive (the existing self-heal),
# even though genuine-error normally aborts; that fallback then enters the normal class-gated retry
# loop below (up to SS_RETRY_MAX, bounded by the total-time guard) if it returns a retryable class.
# A further genuine-error on the fresh mint is a real failure and aborts.
if [[ "$RC" != 0 && -n "$WSID" && "$CLASS" == "genuine-error" ]]; then
  ss_log "dispatch: SUSPECT resume failed job=$JOB session=$SID class=$CLASS — fallback cold mint + retry once"
  parse_drive_result "$(drive "")"
fi
# Bounded fresh-mint retry for the retryable classes. SS_RETRY_MAX caps the EXTRA attempts (the
# first drive above is not counted) AND a wall-clock total-time guard (SS_SCRIBE_RETRY_TOTAL) bounds
# the whole sequence. Each retry is a fresh cold mint (resume dropped).
attempt=0
while [[ "$RC" != 0 && ( "$CLASS" == "transient-api" || "$CLASS" == "hang" ) && "$attempt" -lt "$SS_RETRY_MAX" ]]; do
  if (( $(date +%s) - RETRY_T0 >= SS_SCRIBE_RETRY_TOTAL )); then
    ss_log "dispatch: retry total-time guard hit (${SS_SCRIBE_RETRY_TOTAL}s) job=$JOB session=$SID class=$CLASS — stop retrying"
    break
  fi
  attempt=$(( attempt + 1 ))
  ss_log "dispatch: SUSPECT job=$JOB session=$SID class=$CLASS — fresh-mint retry $attempt/$SS_RETRY_MAX"
  parse_drive_result "$(drive "")"
done
if [[ "$RC" != 0 && ( "$CLASS" == "over-budget" || "$CLASS" == "genuine-error" ) ]]; then
  ss_log "dispatch: no retry for class=$CLASS job=$JOB session=$SID"
fi

# Persist the minted worker-session-id ONLY after a clean completion (a half-minted id
# must never strand a future resume into a nonexistent session). A clean RESUME keeps
# the existing WSID (MINTED is empty — nothing to write). Done under the held turn lock.
if [[ "$RC" == 0 && -n "$MINTED" ]]; then
  ss_flock worker-sessions ss_worker_session_set "$SID" "$JOB" "$MINTED"
fi

# --- wrote|noop → units (from ss_run_worker's parsed value; no second capture) ---
if [[ "$RC" == 0 && "$VAL" == wrote ]]; then
  ss_log "dispatch: done job=$JOB session=$SID (SCRIBE_RESULT: wrote)"
  # __all__ for a global job's dirtiness key; resolved cwd otherwise. cwd is ALWAYS the
  # real (pwd -P) session cwd so even a global unit records which project produced it.
  RESOLVED_CWD="$( (cd "$CWD" 2>/dev/null && pwd -P) || printf '%s' "$CWD" )"
  if [[ "$SCOPE" == "global" ]]; then UNIT="__all__"; else UNIT="$RESOLVED_CWD"; fi
  TS="$(date +%s)"
  # A lock timeout must never abort the dispatch — log and continue.
  if ss_flock units ss_units_touch "$UNIT" "$JOB" "$RESOLVED_CWD" "$PROJECT" "$TS"; then
    ss_log "dispatch: wrote job=$JOB session=$SID unit=$UNIT ts=$TS (units touched)"
  else
    ss_log "dispatch: units touch FAILED (lock) job=$JOB session=$SID unit=$UNIT (dirtiness may lag)"
  fi
elif [[ "$RC" == 0 && "$VAL" == noop ]]; then
  ss_log "dispatch: noop job=$JOB session=$SID (no units touch)"
else
  # No clean SCRIBE_RESULT after the retry (non-zero exit, .is_error, timeout, or an
  # absent sentinel): the worker produced no proof-of-run. Do NOT touch units (touching
  # would manufacture phantom dirtiness). The observation is dropped (the cursor
  # advanced at dispatch, S5) — logged so the gap is visible.
  ss_log "dispatch: ABORTED job=$JOB session=$SID class=${CLASS:-?} — no SCRIBE_RESULT after retry; units NOT touched (observation dropped)"
fi
exit 0
