#!/bin/bash
# hook.sh — Stop-hook front-end (M1). Fast path; always exits 0 (never blocks
# the user's turn). Discovers jobs, gates each per its own (session,job) cursor +
# cadence, and forks one dispatcher per DUE job with that job's diff slice.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

# Self-exclusion: never observe our own worker sessions.
[[ "${CC_SESSION_SCRIBE_WORKER:-}" == "1" ]] && exit 0

PAYLOAD="$(cat)"
SESSION_ID="$(printf '%s' "$PAYLOAD" | jq -r '.session_id // empty' 2>/dev/null || true)"
TRANSCRIPT_PATH="$(printf '%s' "$PAYLOAD" | jq -r '.transcript_path // empty' 2>/dev/null || true)"
CWD="$(printf '%s' "$PAYLOAD" | jq -r '.cwd // empty' 2>/dev/null || true)"

[[ -z "$SESSION_ID" || -z "$TRANSCRIPT_PATH" ]] && exit 0
[[ -f "$TRANSCRIPT_PATH" ]] || exit 0

PROJECT="$(basename "$CWD" 2>/dev/null || echo unknown)"
[[ "$CWD" == "$HOME/.claude"* ]] && PROJECT="dot-claude"

ss_state_init
CURRENT="$(ss_transcript_lines "$TRANSCRIPT_PATH")"
NOW_TS="$(date +%s)"

# Read the transcript once; hand each DUE job its slice since ITS OWN cursor.
while IFS=$'\t' read -r JOB MODE MANIFEST; do
  [[ -z "$JOB" ]] && continue
  WORKER="$(ss_scribe_worker "$JOB" "$MODE")"
  # job-verify: skip a job whose scribe worker agent isn't registered (it would
  # otherwise silently run as the default agent).
  if [[ -z "$(ss_agent_registered "$WORKER")" ]]; then
    ss_log "hook: skip job=$JOB reason=worker-not-registered worker=$WORKER"
    continue
  fi
  THRESH="$(ss_job_cadence_threshold "$MANIFEST")"

  CURSOR="$(ss_flock cursors ss_cursor_get "$SESSION_ID" "$JOB")"
  COUNT="$(ss_count_new_user_msgs "$TRANSCRIPT_PATH" "$CURSOR")"
  if (( COUNT < THRESH )); then
    ss_log "hook: skip job=$JOB session=$SESSION_ID count=$COUNT thresh=$THRESH"
    continue
  fi

  GRAIN="$(ss_scribe_grain_dir "$JOB" "$PROJECT" "$SESSION_ID")"
  mkdir -p "$GRAIN" 2>/dev/null || true
  # Record the project's absolute path once, so the COLD dream trigger can grant
  # the project dir later (it has only the project basename from the partition).
  PROJ_DIR_MARK="$SS_STORE/$JOB/$PROJECT/.project"
  [[ -n "$CWD" && ! -f "$PROJ_DIR_MARK" ]] && printf '%s\n' "$CWD" > "$PROJ_DIR_MARK" 2>/dev/null || true
  DISPATCH_FILE="$(printf '%s.%s.%s.%s.%s.txt' "$SS_TMP_PREFIX" "$SESSION_ID" "$JOB" "$NOW_TS" "$$")"
  {
    printf '[scribe diff session:%s job:%s project:%s cursor:%d->%d store:%s]\n' \
      "$SESSION_ID" "$JOB" "$PROJECT" "$CURSOR" "$CURRENT" "$GRAIN"
    ss_extract_diff "$TRANSCRIPT_PATH" "$CURSOR" "$CURRENT" 4000
  } > "$DISPATCH_FILE"

  # Advance the cursor AT DISPATCH (decision S5: lossy-by-design sampling, not
  # coupled to worker success; dream is the crash-safe ledger, scribe is not).
  ss_flock cursors ss_cursor_set "$SESSION_ID" "$JOB" "$CURRENT" "$NOW_TS"

  ss_log "hook: dispatch job=$JOB session=$SESSION_ID cursor=${CURSOR}->${CURRENT}"
  nohup "$SS_DISPATCHER" "$SESSION_ID" "$JOB" "$WORKER" "$PROJECT" "$CWD" "$MANIFEST" "$DISPATCH_FILE" \
    >> "$SS_LOG" 2>&1 &
  disown
done < <(ss_list_jobs)

exit 0
