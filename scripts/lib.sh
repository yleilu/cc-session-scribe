#!/bin/bash
# lib.sh — shared helpers for cc-session-scribe.
# Sourced by hook.sh, hook-dispatcher.sh, recycle.sh, dream-trigger.sh. Ported
# from the proven session-scribe M1 lib with the redesign deltas (consolidated
# TSV state under one dir; plugin-root discovery; cc-session-scribe namespace).
# macOS bash 3.2 / BSD-safe; mkdir-based locks.
#
# M0 scope: plugin-root discovery, the consolidated state paths, logging, and
# the generic lock primitives. TSV cursors/watermarks helpers, diff extraction,
# and the headless ss_run_worker drive primitive (claude -p; no tmux) land in
# M1/M2.

# -uo pipefail only (NOT -e). lib.sh is SOURCED: an entry script that wants -e sets
# it itself BEFORE sourcing (hook.sh keeps its own -e). The
# long-running dispatchers (hook-dispatcher, dream-trigger, recycle) deliberately
# run WITHOUT -e so a single command-substitution failure — an absent SCRIBE_RESULT
# sentinel (the spec's fail-safe path), a lock timeout — doesn't abort the cycle and
# strand work. Setting -e here silently re-enabled it for them after sourcing.
set -uo pipefail

# --- Plugin-root discovery (Transform 1) ---
# The backgrounded dispatcher and the spawned `claude` worker do not reliably
# inherit ${CLAUDE_PLUGIN_ROOT}, so derive the plugin root from this file's path.
SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"

# --- Paths: one consolidated state dir, minimal line-oriented files ---
SS_STATE_DIR="${CC_SESSION_SCRIBE_DIR:-$HOME/.cc-session-scribe}"
SS_LOG="${SS_LOG:-$SS_STATE_DIR/log}"
SS_LOCKS_DIR="${SS_LOCKS_DIR:-$SS_STATE_DIR/locks}"
SS_STORE="${SS_STORE:-$SS_STATE_DIR/store}"
# Resolve the store to its REAL path when it exists. The store may be a symlink
# (e.g. relocated into an Obsidian vault outside ~/.claude). --add-dir and the
# worker's canonicalized write must agree, or claude treats the write as
# out-of-scope, prompts, and the driver denies a LEGITIMATE write — the artifact
# is lost while the turn still "completes" (watermark wrongly advanced). pwd -P
# canonicalizes; BSD-safe.
if [ -e "$SS_STORE" ]; then
  SS_STORE="$(cd "$SS_STORE" 2>/dev/null && pwd -P || printf '%s' "$SS_STORE")"
fi
SS_CURSORS="${SS_CURSORS:-$SS_STATE_DIR/cursors}"        # TSV: session  job  cursor  last-run-ts (M1)
SS_WATERMARKS="${SS_WATERMARKS:-$SS_STATE_DIR/watermarks}" # TSV: unit  job  committed_through  last_run  status (M2)
SS_UNITS="${SS_UNITS:-$SS_STATE_DIR/units}"             # TSV: unit  job  cwd  project_label  last_wrote_ts (M3 dirtiness; spec: overview.md "units" row)
SS_WORKER_SESSIONS="${SS_WORKER_SESSIONS:-$SS_STATE_DIR/worker-sessions}" # TSV: session  job  worker-session-id (3ST-8 warm resume)
SS_DISPATCHER="${SS_DISPATCHER:-$SS_PLUGIN_ROOT/scripts/hook-dispatcher.sh}"
# claude binary: prefer PATH (hook runs inside a claude session), fall back to
# the common install location (a backgrounded dispatcher shell may lack ~/.local/bin).
SS_CLAUDE_BIN="${SS_CLAUDE_BIN:-$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")}"
SS_TMP_PREFIX="${SS_TMP_PREFIX:-/tmp/cc-session-scribe-dispatch}"

# Scribe cadence default (5 user messages). The interval forms (<n>m/<n>h and the
# OR-interval branch of scribe-cadence) parse as legal but are NOT yet honored at
# runtime — time-gating is deferred M3 work; until then a cadence falls back to
# this count default. job-verify (M3) is where the "declared but not yet honored"
# honesty surfaces; the runtime threshold below stays silent (it runs on every Stop,
# so a WARN here would fire on every event for a spec-legal form).
SS_THRESHOLD="${SS_THRESHOLD:-5}"

# --- Logging ---
ss_log() {
  mkdir -p "$(dirname "$SS_LOG")" 2>/dev/null || true
  printf '[%s] %s\n' "$(date +'%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$SS_LOG"
}

# --- State dir bootstrap ---
ss_state_init() {
  mkdir -p "$SS_STATE_DIR" "$SS_LOCKS_DIR" "$SS_STORE" 2>/dev/null || true
}

# --- mkdir-based locking (portable; flock not on macOS by default) ---
# mkdir <lockdir> is atomic — success = lock held. The holder writes its PID into
# `<lockdir>/pid`, so a contender can tell a LIVE holder (long-running turn: a
# healthy dream cycle runs up to 480s, a scribe turn up to 240s) from a DEAD one
# (crashed dispatcher) and never STEAL a live lock.
#
# Reclaiming a STALE holder is a compare-and-swap, NOT a destroy-then-recreate.
# Destroy-then-recreate has a fatal TOCTOU: a racer decides "stale" from the pid it
# read, but the lock can be reclaimed+revived by someone else before the racer acts,
# so the racer then clobbers a now-LIVE lock → two holders. Instead, takeover is
# gated by an EXCLUSIVE `mkdir <lockdir>/claim`: only one racer wins the claim, and
# it RE-VERIFIES staleness under the claim before taking ownership in place. Teardown
# is `rm -rf` (the dir holds a pid file, so `rmdir` would fail and leak the lock).
# (SS_LOCK_STALE_SECS is retired — SS_LOCK_REAP_SECS replaces it.)
SS_LOCK_REAP_SECS="${SS_LOCK_REAP_SECS:-3600}"   # reboot / PID-reuse age ceiling. NOTE: `find
# -mmin` is minute-granular (the code uses SS_LOCK_REAP_SECS/60), so keep any override >=120s —
# a sub-120s value truncates toward 0 minutes and would reclaim near-fresh (live) locks.
SS_LOCK_TIMEOUT_SECS="${SS_LOCK_TIMEOUT_SECS:-30}"

# ss_acquire_lock <lockdir> [<timeout-secs>] -> 0 held, 1 timeout/contended.
#   timeout 0 = TRY-ONCE (no blocking): return 0 if acquired/took-over, else 1
#   immediately on a LIVE holder. Used by the busy-drop turn lock and the GLOCK.
ss_acquire_lock() {
  local lockdir="$1"
  local timeout="${2:-$SS_LOCK_TIMEOUT_SECS}"
  local deadline=$(( $(date +%s) + timeout ))
  while :; do
    if mkdir "$lockdir" 2>/dev/null; then           # fresh — mkdir is exclusive
      printf '%s\n' "$$" > "$lockdir/pid" 2>/dev/null || true
      return 0
    fi
    if ss_lock_try_takeover "$lockdir"; then         # exists — take over iff stale
      return 0
    fi
    (( timeout == 0 )) && return 1  # try-once: live holder → give up immediately
    (( $(date +%s) >= deadline )) && return 1
    sleep 0.05
  done
}

# ss_lock_is_stale <lockdir> -> 0 stale (reclaimable), 1 live. Stale iff: holder PID
# dead; OR pid file missing AND dir older than ~1min (don't race a holder mid-init);
# OR dir older than the REAP ceiling (covers a reused PID after reboot).
ss_lock_is_stale() {
  local lockdir="$1" pid
  pid="$(cat "$lockdir/pid" 2>/dev/null || true)"
  if [[ "$pid" =~ ^[0-9]+$ ]]; then
    if kill -0 "$pid" 2>/dev/null; then
      [[ -n "$(find "$lockdir" -maxdepth 0 -mmin "+$((SS_LOCK_REAP_SECS / 60))" 2>/dev/null)" ]] && return 0
      return 1                                        # live holder
    fi
    return 0                                          # pid dead → stale
  fi
  [[ -n "$(find "$lockdir" -maxdepth 0 -mmin +1 2>/dev/null)" ]] && return 0
  return 1                                            # pidless but fresh → holder mid-init
}

# ss_lock_try_takeover <lockdir> -> 0 if WE now own a stale lock, 1 otherwise.
# Serialized by the exclusive claim subdir; re-verifies staleness under the claim so
# a holder that revived between the pre-check and the claim is never clobbered.
ss_lock_try_takeover() {
  local lockdir="$1"
  ss_lock_is_stale "$lockdir" || return 1             # cheap pre-check (skip live locks)
  # EXCLUSIVE takeover gate. A legitimate claim lives microseconds (no blocking call
  # between mkdir and rmdir below). If mkdir fails, a claim older than ~1min is a
  # crash-leak — a process SIGKILLed/power-lost mid-takeover — which would otherwise
  # wedge reclaim of this lock FOREVER (the gate never reopens). Reap it so the next
  # attempt can take over. This is the ONLY backstop for the GLOCK, which recycle.sh's
  # sweep deliberately excludes; for per-key locks it also beats recycle's 60min cadence.
  if ! mkdir "$lockdir/claim" 2>/dev/null; then
    [[ -n "$(find "$lockdir/claim" -maxdepth 0 -mmin +1 2>/dev/null)" ]] && rm -rf "$lockdir/claim" 2>/dev/null
    return 1
  fi
  if ss_lock_is_stale "$lockdir"; then                # re-check under the claim (TOCTOU close)
    printf '%s\n' "$$" > "$lockdir/pid" 2>/dev/null || true
    rmdir "$lockdir/claim" 2>/dev/null || true
    return 0
  fi
  rmdir "$lockdir/claim" 2>/dev/null || true          # revived under us — not ours
  return 1
}

# ss_release_lock <lockdir> — rm -rf (NOT rmdir): the dir now holds a pid file, so
# rmdir would fail on the non-empty dir and silently leak the lock.
ss_release_lock() {
  rm -rf "$1" 2>/dev/null || true
}

# ss_flock <key> <cmd>... — per-key lock for the duration of the command.
ss_flock() {
  local key="$1"; shift
  local lockdir="$SS_LOCKS_DIR/$key.lockdir"
  mkdir -p "$SS_LOCKS_DIR"
  if ! ss_acquire_lock "$lockdir"; then
    ss_log "ss_flock: timeout acquiring lock for key=$key"
    return 1
  fi
  local rc=0
  "$@" || rc=$?
  ss_release_lock "$lockdir"
  return $rc
}

# ============================================================================
# M1 additions — scribe multi-job: TSV cursors, diff, headless driving, discovery.
# ============================================================================

# --- cursors TSV: one line per (session, job): sid \t job \t cursor \t last_run_ts ---
# Read/write should be wrapped in ss_flock "cursors" by the caller.
ss_cursor_get() {
  local sid="$1" job="$2"
  [[ -f "$SS_CURSORS" ]] || { echo 0; return; }
  awk -F'\t' -v s="$sid" -v j="$job" \
    '$1==s && $2==j {print $3; f=1; exit} END{if(!f) print 0}' "$SS_CURSORS"
}

ss_cursor_set() {
  local sid="$1" job="$2" cursor="$3" ts="$4"
  ss_state_init
  local tmp; tmp="$(mktemp "${SS_CURSORS}.XXXXXX")"
  if [[ -f "$SS_CURSORS" ]]; then
    awk -F'\t' -v s="$sid" -v j="$job" '!($1==s && $2==j)' "$SS_CURSORS" > "$tmp"
  fi
  printf '%s\t%s\t%s\t%s\n' "$sid" "$job" "$cursor" "$ts" >> "$tmp"
  mv "$tmp" "$SS_CURSORS"
}

# --- worker-sessions TSV: one line per (session, job): sid \t job \t worker_session_id ---
# The per-(observed-session, job) resumable Claude session UUID a warm scribe --resumes.
# Minted on the first turn (passed as --session-id), reused via --resume, re-minted on a
# missing-session fallback. Persisted ONLY after a clean completion (see ss_run_worker), so a
# half-minted id never strands a resume into a nonexistent session. Wrap in ss_flock "worker-sessions".
ss_worker_session_get() {
  local sid="$1" job="$2"
  [[ -f "$SS_WORKER_SESSIONS" ]] || return 0
  awk -F'\t' -v s="$sid" -v j="$job" '$1==s && $2==j {print $3; exit}' "$SS_WORKER_SESSIONS"
}

ss_worker_session_set() {
  local sid="$1" job="$2" wsid="$3"
  ss_state_init
  local tmp; tmp="$(mktemp "${SS_WORKER_SESSIONS}.XXXXXX")"
  [[ -f "$SS_WORKER_SESSIONS" ]] && awk -F'\t' -v s="$sid" -v j="$job" '!($1==s && $2==j)' "$SS_WORKER_SESSIONS" > "$tmp"
  printf '%s\t%s\t%s\n' "$sid" "$job" "$wsid" >> "$tmp"
  mv "$tmp" "$SS_WORKER_SESSIONS"
}

# --- Count new USER messages in JSONL since cursor (user-only — decision S4) ---
ss_count_new_user_msgs() {
  local jsonl="$1" cursor="$2" total
  total=$(awk 'END{print NR}' "$jsonl")
  if (( cursor >= total )); then echo 0; return; fi
  sed -n "$((cursor + 1)),${total}p" "$jsonl" \
    | jq -r 'select(.type == "user") | "u"' 2>/dev/null \
    | wc -l | tr -d ' ' || true
}

# --- Transcript line count (cursor unit = JSONL line offset, awk NR) ---
ss_transcript_lines() { awk 'END{print NR}' "$1"; }

# --- Extract diff text (user + assistant text only), capped ---
ss_extract_diff() {
  local jsonl="$1" from="$2" to="$3" cap="${4:-$SS_DIFF_CAP}"
  local full
  full="$( sed -n "$((from + 1)),${to}p" "$jsonl" \
    | jq -r 'select(.type == "user" or .type == "assistant") |
        if .message.content then
          "[" + .type + "] " + (
            if (.message.content | type) == "string" then .message.content
            elif (.message.content | type) == "array" then
              [.message.content[] | select(.type == "text") | .text] | join("\n")
            else "" end
          )
        else empty end' 2>/dev/null )"
  # Cap WITH a visible marker: plain `head -c` silently dropped the over-cap tail and the
  # cursor advances regardless, so a contract author could not tell it saw only a prefix.
  # (head -c keeps the OLDEST bytes; the newest tail of this turn's content is what's dropped.)
  if (( $(printf '%s' "$full" | wc -c | tr -d ' ') > cap )); then
    printf '%s\n[diff truncated to %d bytes — newer content this turn omitted; raise SS_DIFF_CAP]\n' \
      "$( printf '%s' "$full" | head -c "$cap" )" "$cap"
  else
    printf '%s' "$full"
  fi
}

# Scribe HARD CAP (seconds): the ABSOLUTE ceiling on one scribe turn — the upper bound a
# FOREVER-PROGRESSING turn (continuous output, no sentinel) is allowed before the watchdog
# cancels it as `over-budget` (3ST-11). It is NOT the everyday turn budget any more: a
# slow-but-WORKING turn that keeps streaming runs to completion; only the IDLE watchdog
# (SS_SCRIBE_IDLE_TIMEOUT, below) kills a genuinely STALLED turn. A COLD first turn (model
# spin-up + reading the diff) can run ~2.5min; the old elapsed-only 150 spuriously TIMEOUT'd a
# worker that HAD already written + emitted its sentinel, losing the dirtiness signal (and the
# cursor had advanced, so that diff was never re-sent). Default 240 (matches the dream cadence).
SS_SCRIBE_TURN_TIMEOUT="${SS_SCRIBE_TURN_TIMEOUT:-240}"
# Dream HARD CAP (seconds), env-tunable: the ABSOLUTE ceiling on one dream turn (a
# forever-progressing turn → `over-budget`; 3ST-11). The everyday bound is the IDLE watchdog
# (SS_DREAM_IDLE_TIMEOUT) — a heavy dream (an allow-bash doc-updater reading several docs, a long
# sub-agent gap) keeps streaming and runs to completion; only a STALLED turn is killed. If a turn is
# cancelled the framework records the outcome class, does NOT advance the watermark, and
# re-dispatches the (idempotent) unit next cycle. Measured (decision: raise default): doc-updater's
# dream front-loads research then writes; 240 -> 480 -> 900. 480 still timed out on a doc-heavy unit
# whose worker re-read its WHOLE note history (3ST-9); the real fix is strict since_epoch windowing
# in the dream contract (read only the new window), and 900s (15m) is generous headroom for a
# heavy-but-windowed batch. A light dream finishes early (goes idle the moment it's done), so the
# larger cap never slows it.
SS_DREAM_TURN_TIMEOUT="${SS_DREAM_TURN_TIMEOUT:-900}"
# IDLE watchdog (seconds), per phase (3ST-11): the turn is cancelled (`class=hang`) when there has
# been NO progress for longer than this. The progress signal is the stream itself — any token-level
# delta from --output-format stream-json --verbose --include-partial-messages refreshes a 0-byte
# progress file's mtime; an api_retry / rate_limit_event event also counts as ALIVE (the CLI is
# handling a transient error, not hung). Defaults are PROVISIONAL starting points (VM-tuned in a
# later phase): scribe 90s; dream 300s (a silent sub-agent gap dominates the dream idle budget).
SS_SCRIBE_IDLE_TIMEOUT="${SS_SCRIBE_IDLE_TIMEOUT:-90}"
SS_DREAM_IDLE_TIMEOUT="${SS_DREAM_IDLE_TIMEOUT:-300}"
# CLI internal-retry alive-signal (3ST-11): the CLI retries its own transient API errors
# (429/529/timeout) with exp backoff (docs: up to ~10x, API_TIMEOUT_MS=600000 ≈ 600s). While it
# retries it emits api_retry/rate_limit_event events that count as PROGRESS (alive), so the IDLE
# watchdog won't fire on a CLI that is actively retrying. C3 option B1: the hard cap is UNCHANGED —
# it still fires at SS_*_TURN_TIMEOUT — but if a cancel (idle OR hard-cap) fires WHILE the api_retry
# flag is fresh (a transient error was in flight within the idle window), the turn is classified
# `transient-api` (retryable) instead of hang/over-budget. (SS_CLI_RETRY_BUDGET is RETIRED — the
# over-running budget-timer variant it powered is gone; classification is now a cancel-time check.)
# Class-gated retry cap (3ST-11): the MAX number of fresh-mint retries the dispatcher attempts for a
# retryable class (hang / transient-api). over-budget / genuine-error never retry. Paired with the
# per-phase total-time guard below — the spec wants BOTH an attempt cap AND a wall-clock backstop.
SS_RETRY_MAX="${SS_RETRY_MAX:-2}"
# Retry total-time guard (seconds, 3ST-11): the wall-clock backstop on the WHOLE retry sequence (the
# first drive + every class-gated retry). Once cumulative elapsed since the first drive exceeds this,
# the dispatcher stops retrying even if SS_RETRY_MAX is not yet hit — so a unit can't tie up its
# per-(session,job) / dream lock far beyond intent under sustained overload. ~2x the respective hard
# cap (scribe 240 -> 480, dream 900 -> 1800), both well under the 3600s lock-reap ceiling. PROVISIONAL
# starting points — VM-tunable alongside the idle/hard-cap defaults.
SS_SCRIBE_RETRY_TOTAL="${SS_SCRIBE_RETRY_TOTAL:-480}"
SS_DREAM_RETRY_TOTAL="${SS_DREAM_RETRY_TOTAL:-1800}"
# Scribe diff byte cap: the per-dispatch transcript slice handed to a worker is capped at
# this many bytes; an over-cap slice is truncated WITH a visible marker (ss_extract_diff),
# so a contract can tell it received a prefix rather than the full window.
SS_DIFF_CAP="${SS_DIFF_CAP:-4000}"

# ss_uuid — RFC-ish UUID for --session-id minting (uuidgen if present, else /dev/urandom; BSD-safe).
ss_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then uuidgen | tr 'A-Z' 'a-z'; return; fi
  local h; h="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -dc 'a-f0-9')"
  printf '%s-%s-%s-%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"
}

# ss_mtime <file> — the file's modification time in EPOCH SECONDS, portable across platforms.
# BSD/macOS (the live dev-Mac) uses `stat -f %m`; GNU/Linux (the test VM) uses `stat -c %Y`.
# Detected ONCE via uname and cached in SS_STAT_FLAVOR so the watchdog poll loop (3ST-11) reads
# the 0-byte progress file's mtime cheaply each tick. Prints nothing on a missing file (the caller
# defaults it), so it never crashes the -uo-pipefail watchdog.
SS_STAT_FLAVOR="${SS_STAT_FLAVOR:-$( [ "$(uname)" = "Darwin" ] && echo bsd || echo gnu )}"
ss_mtime() {
  if [ "$SS_STAT_FLAVOR" = "bsd" ]; then stat -f %m "$1" 2>/dev/null
  else stat -c %Y "$1" 2>/dev/null; fi
}

# ss_run_worker — THE headless drive primitive (shared by scribe + dream).
# Args:  <worker-agent> <cwd> <dispatch_file> <sentinel_token> <hard_cap_secs> <idle_secs> <resume_id> <mode> <clamp_args...>
#   <sentinel_token>  = SCRIBE_RESULT | DREAM_RESULT (bare; NO nonce).
#   <hard_cap_secs>   = the ABSOLUTE ceiling (SS_*_TURN_TIMEOUT, demoted to the hard cap) — a
#                       forever-progressing turn is cancelled here as `over-budget`.
#   <idle_secs>       = the IDLE watchdog window (SS_*_IDLE_TIMEOUT) — cancel on no-progress as `hang`.
#   <resume_id>       = a worker-session-id to --resume, OR "" to mint cold (dream always "").
#   <mode>            = acceptEdits | bypassPermissions (per allow-bash; selected by caller).
#   <clamp_args...>   = the SESSION-ESTABLISHING enforcement flags: --add-dir … --disallowed-tools …
#                       Re-passed on EVERY turn (mint AND resume): they are process-level enforcement,
#                       NOT stored in the session, so a bare --resume loses the --add-dir write boundary
#                       (VM Gate 2 — an out-of-scope write SUCCEEDED). Re-passing the IDENTICAL flags
#                       restores the boundary AND keeps the cache (scribe.md → re-pass-every-turn).
# Behavior (3ST-11): run `claude -p "<dispatch>" --output-format stream-json --verbose
# --include-partial-messages` headless. Its stdout is piped through a DISCARD-FILTER that (a) ticks a
# 0-byte progress file's mtime per stream line (the watchdog's progress signal), (b) flags an api_retry
# transient (api_retry ONLY — rate_limit_event is normal status, alive but not a retry), (c) retains ONLY the final `type:result` line. A portable bash watchdog
# polls the progress mtime and cancels (process-GROUP kill, no GNU `timeout`) on: idle > idle_secs
# (`hang`); elapsed > hard_cap (`over-budget`). C3 option B1: a cancel (idle OR hard-cap) fired while
# the CLI is ACTIVELY retrying a transient error (the api_retry flag is fresh) is reclassified
# `transient-api` (retryable) — the hard cap itself is UNCHANGED, only the class differs. The parse
# reads the retained type:result event (.is_error/.result/.session_id).
# Echoes to STDOUT exactly one line: "<rc>\t<minted_id>\t<wrote|noop|>\t<class>" where
#   rc        = 0 iff class==success (exit 0 AND .is_error==false AND the bare sentinel matched .result).
#   minted_id = the fresh UUID this call generated for a mint, else "" (a --resume turn re-uses caller's id).
#   wrote|noop= the parsed sentinel value (empty unless success). The CALLER persists minted_id ONLY on success.
#   class     = success | genuine-error | transient-api | hang | over-budget (caller does class-gated retry).
# Diagnostics (per-spawn model/version LOG, denials count, .session_id mismatch, class+reason) go to
# ss_log, never to stdout; on a non-success class a short stderr tail is logged before cleanup.
ss_run_worker() {
  local worker="$1" cwd="$2" dispatch="$3" token="$4" max="$5" idle_secs="$6" resume_id="$7" mode="$8"; shift 8
  local clamp_args=( "$@" )                       # --add-dir … --disallowed-tools … (re-passed EVERY turn)
  [[ -d "$cwd" ]] || cwd="$HOME"

  # Build argv as an ARRAY (no string interpolation): the dispatch rides in the positional -p prompt
  # and may carry shell metacharacters / a literal SCRIBE_RESULT line; an array passes it as one argv
  # element so nothing is re-evaluated and the diff can never break the invocation. The prompt is read
  # from the dispatch FILE via "$(cat …)" so embedded newlines/quotes/$ survive intact.
  local minted_id="" prompt; prompt="$(cat "$dispatch")"
  # Session-establishing ENFORCEMENT flags (--permission-mode + the --add-dir/--disallowed-tools
  # clamp) are re-passed on EVERY turn — mint AND resume. They are process-level, NOT stored in the
  # session, so a bare resume reverts to the no-deny default and an out-of-scope write SUCCEEDS
  # (VM-verified, 3ST-8 Gate 2). Re-passing the IDENTICAL flags restores the deny-boundary every
  # turn WITHOUT changing the cached prompt prefix (the prompt content is already in the resumed
  # session), so the 1h cache still fires (VM-verified: resume-with-flags => cache_read>0,
  # input_tokens~=2). The stream flags --output-format stream-json --verbose
  # --include-partial-messages join this CONSTANT re-passed set (3ST-11) — passed identically on mint
  # AND resume — so they never perturb the cached prefix. Only --session-id vs --resume differs.
  local argv=( "$SS_CLAUDE_BIN" -p "$prompt" --agent "$worker" \
    --output-format stream-json --verbose --include-partial-messages \
    --permission-mode "$mode" ${clamp_args[@]+"${clamp_args[@]}"} )
  if [[ -n "$resume_id" ]]; then
    argv+=( --resume "$resume_id" )
  else
    minted_id="$(ss_uuid)"
    argv+=( --session-id "$minted_id" )
  fi

  ss_log "run: worker=$worker mode=$mode $([[ -n "$resume_id" ]] && echo "resume=${resume_id:0:8}" || echo "mint=${minted_id:0:8}") cwd=$cwd"

  # --- Run headless in its OWN process group; idle+hard-cap watchdog kills the GROUP on cancel ---
  # Per-turn scratch: $out.prog = the 0-byte PROGRESS file (mtime ticks per stream line; never grows);
  # $out.res = the RETAINED final type:result line (a few KB); $out.retry = a 0-byte flag that exists
  # iff the CLI has emitted an api_retry (its mtime tracks the latest one; rate_limit_event is NOT a retry);
  # $out.err = the --verbose stderr (per-turn errfile, NOT $SS_LOG — --verbose is chatty (I4)).
  local out; out="$(mktemp "${SS_TMP_PREFIX}.out.XXXXXX")"
  local prog="$out.prog" res="$out.res" retry="$out.retry" errf="$out.err" verdict="$out.verdict" started="$out.started"
  : >"$prog"; : >"$res"; rm -f "$retry" "$verdict" "$started"
  local KILLCLASS=""               # set by the watchdog iff it cancels (hang|over-budget|transient-api)
  local exitcode=1
  # The child runs in a NEW process group so a cancelled -p child (and any sub-agent it spawned)
  # cannot survive to write after the kill. `set -m` (job control) puts the backgrounded PIPELINE in
  # its own pgid. We resolve the GROUP id explicitly (a pipeline's pgid is its FIRST element's PID,
  # but $! is the LAST), then signal the whole group via the negative pgid (kill -SIG -"$pgid").
  # `wait "$child"` on a backgrounded PIPELINE honours pipefail, so it returns claude's REAL exit
  # (not the while-read tail's 0) — 143 on a kill. bash 3.2 / BSD + Linux safe.
  #
  # The watchdog runs in a FOREGROUND subshell that hands its verdict back via a FILE ($out.verdict),
  # NOT a `$( … )` capture. bash 3.2 has a RUNTIME parser bug — `bash -n` reports it valid, but a
  # `case` inside a backgrounded pipeline inside `$( ( … ) )` aborts at runtime with "syntax error:
  # unexpected end of file" (the `)` of a `case` arm confuses the old cmdsubst parser). The discard
  # filter NEEDS the case, so we never wrap this subshell in `$()`; the verdict file sidesteps it.
  #
  # SINGLE-killer poll loop (no separate racing watchdog subshell): the killer fires exactly once,
  # from inside the loop, ONLY while `kill -0 "$child"` confirms the child is still alive — then it
  # breaks and reaps. A delayed/backgrounded watchdog that kills AFTER the parent reaps is unsafe:
  # the PID/pgid is recycled the instant it's reaped (a parse helper — jq/grep — can land there), so a
  # deferred kill would nuke an innocent group. Polling keeps the kill and the liveness check race-free.
  #
  # NB: do NOT bracket this in `set +e` / `set -e` — lib.sh runs `-uo pipefail` (NEVER `-e`; see the
  # header), and an empty-result `grep -oE` below legitimately exits 1; re-enabling `-e` here would
  # let that (and pipefail) abort the whole dispatcher on every noop/cancel/failure turn.
  ( set -m
    CC_SESSION_SCRIBE_WORKER=1 ENABLE_PROMPT_CACHING_1H=1 "${argv[@]}" 2>"$errf" \
      | while IFS= read -r line; do
          : >"$prog"; : >"$started"                        # progress tick (mtime, 0 bytes) + first-line-seen marker
          case "$line" in
            *'"subtype":"api_retry"'*) : >"$retry" ;;  # the CLI is actively RETRYING a transient error (api_retry ONLY — a rate_limit_event is normal status: it ticks $prog/$started above for liveness, but is NOT a retry signal, so it must not set $retry/transient-api)
            *'"type":"result"'*)                                     printf '%s' "$line" >"$res" ;;
          esac
        done &
    child=$!
    pgid="$(ps -o pgid= -p "$child" 2>/dev/null | tr -d ' ')"; [ -n "$pgid" ] || pgid="$child"
    t0="$(date +%s)"; killclass=""
    prog0="$(ss_mtime "$prog")"; [ -n "$prog0" ] || prog0="$t0"   # entry mtime (no stream line yet)
    while kill -0 "$child" 2>/dev/null; do
      sleep 5
      now="$(date +%s)"
      mtime="$(ss_mtime "$prog")"; [ -n "$mtime" ] || mtime="$prog0"
      # C3 option B1: a CLI actively retrying a transient error — the retry flag is FRESH (touched
      # within ~the idle window) — reclassifies the cancel as `transient-api` (retryable) instead of
      # the default hang/over-budget. The hard cap is UNCHANGED: it still fires at its value; only
      # the CLASS at cancel time differs when a fresh api_retry is in flight.
      fresh_retry=0
      if [[ -f "$retry" ]]; then
        rmt="$(ss_mtime "$retry")"; [ -n "$rmt" ] || rmt="$now"
        (( now - rmt < idle_secs )) && fresh_retry=1
      fi
      # Cold-start grace: arm the idle clock only once the FIRST stream line has arrived ($started
      # exists — the filter creates it on line 1), not at $t0. Until then only the hard cap applies, so
      # a legitimate cold model spin-up (no stream line yet) is never false-killed as `hang`. Uses
      # $started EXISTENCE, NOT a second-granularity `mtime > prog0` compare — that raced when the first
      # line landed in the same wall-clock second as $prog0 (3ST-11 VM gate b: hang -> over-budget).
      if [[ -f "$started" ]] && (( now - mtime >= idle_secs )); then
        (( fresh_retry )) && killclass=transient-api || killclass=hang; break
      fi
      if (( now - t0 >= max )); then
        (( fresh_retry )) && killclass=transient-api || killclass=over-budget; break
      fi
    done
    if [[ -n "$killclass" ]]; then
      kill -TERM -"$pgid" 2>/dev/null              # ABORT the whole group (child + any sub-agents)
      sleep 2
      kill -KILL -"$pgid" 2>/dev/null              # child still alive here (we never reaped it yet)
    fi
    wait "$child"; rc=$?                            # pipefail => claude's REAL exit (143 on a kill)
    printf '%s\t%s' "$killclass" "$rc" >"$verdict" # hand the watchdog verdict back via a FILE (above)
  ) 2>/dev/null                                    # suppress `set -m` job-control notices ([1]+ Done / Terminated)
  if [[ -s "$verdict" ]]; then
    local vline; vline="$(cat "$verdict" 2>/dev/null || true)"
    KILLCLASS="${vline%%	*}"
    exitcode="${vline##*	}"
  fi
  [[ "$exitcode" =~ ^[0-9]+$ ]] || exitcode=1

  # --- Parse the outcome from the RETAINED final type:result event (C1) ---
  local is_err result session_id denials ver
  if [[ -s "$res" ]]; then
    # NB: NOT `.is_error // true` — jq's `//` treats a literal `false` as empty and would fall
    # through to `true`, reporting EVERY clean turn (is_error:false) as an error. Default to true
    # ONLY when the key is absent/null (missing/garbage JSON ⇒ assume error).
    is_err="$(jq -r 'if .is_error == null then true else .is_error end' "$res" 2>/dev/null || echo true)"
    result="$(jq -r '.result // ""' "$res" 2>/dev/null || echo "")"
    session_id="$(jq -r '.session_id // ""' "$res" 2>/dev/null || echo "")"
    # Diagnostics carried on the run: line (I2): denials = out-of-scope --add-dir write attempts (the
    # only per-turn visibility into the V5 deny-boundary, safety-critical for the public repo); model
    # = the per-spawn claude version/model (the version LOG the framework keeps for diagnostics, never
    # a gate). Both are recovered from the SAME retained result event — additive to class=/reason=.
    denials="$(jq -r '(.permission_denials | length) // 0' "$res" 2>/dev/null || echo 0)"
    ver="$(jq -r '.model // ""' "$res" 2>/dev/null || echo "")"
  else
    is_err=true; result=""; session_id=""; denials=0; ver=""  # no result event (crash / cancel mid-stream)
  fi
  # .session_id mismatch on a resume is log-only diagnostic (resume preserves it; never a gate).
  if [[ -n "$resume_id" && -n "$session_id" && "$session_id" != "$resume_id" ]]; then
    ss_log "run: WARN resumed=${resume_id:0:8} but .session_id=${session_id:0:8} (diagnostic only)"
  fi

  # Lenient sentinel match over .result text (last match wins). Spec adopts the lenient rule, NOT
  # strict last-physical-line equality (a chatty final message may trail prose after the sentinel).
  local hit; hit="$(printf '%s' "$result" | grep -oE "${token}[: =]+(wrote|noop)" | tail -1 || true)"
  local val=""; case "$hit" in *wrote*) val=wrote ;; *noop*) val=noop ;; esac

  # --- Classify (KILLCLASS wins) -> success | genuine-error | transient-api | hang | over-budget ---
  local class reason
  if [[ -n "$KILLCLASS" ]]; then
    class="$KILLCLASS"
    case "$class" in
      hang)          reason="idle>${idle_secs}s" ;;
      over-budget)   reason="elapsed>${max}s" ;;
      transient-api) reason="cancel-during-api_retry" ;;  # C3 B1: cancelled while the CLI was actively retrying
      *)             reason="watchdog" ;;
    esac
  elif [[ "$exitcode" -eq 0 && "$is_err" == "false" && -n "$val" ]]; then
    class=success; reason="$val"
  elif [[ "$is_err" == "true" && -f "$retry" ]] && jq -e '((.subtype? // "") | tostring) + " " + ((.result? // "") | tostring) | test("rate_limit|overloaded|api_error")' "$res" >/dev/null 2>&1; then
    # transient-api ONLY when an api_retry was actually seen ([[ -f "$retry" ]]) AND the result text
    # names a transient subtype — so a job whose .result merely MENTIONS "api_error" (e.g. a scribe
    # observing a session that discussed API errors) is not mis-classified transient-api (M1). The
    # `| tostring` coercion avoids a jq exit-5 string+non-string concat on a non-string .result.
    class=transient-api; reason="result-error(transient)"
  elif [[ -f "$retry" ]]; then
    class=transient-api; reason="api_retry-seen"
  else
    class=genuine-error
    if [[ "$exitcode" -ne 0 ]]; then reason="exit=$exitcode"
    elif [[ "$is_err" == "true" ]]; then reason="is_error"
    else reason="no-sentinel"; fi
  fi

  ss_log "run: exit=$exitcode is_error=${is_err} class=$class reason=$reason denials=$denials model=$ver session_id=${session_id:0:8}"

  # M2: on a NON-success class, salvage a short tail of the per-turn --verbose stderr so the FAILURE
  # reason survives (the errfile is otherwise discarded below). --verbose is chatty, so we keep it off
  # the shared log on SUCCESS but tail the last bytes on any failure to explain the cancel/error.
  if [[ "$class" != success && -s "$errf" ]]; then
    ss_log "run: errfile tail (class=$class): $(tail -c 500 "$errf" 2>/dev/null | tr '\n' ' ')"
  fi

  rm -f "$out" "$prog" "$res" "$retry" "$errf" "$verdict" "$started"
  local rc=1; [[ "$class" == success ]] && rc=0
  printf '%s\t%s\t%s\t%s\n' "$rc" "$minted_id" "$val" "$class"
}

# --- Job discovery: scan ~/.claude/agents/ for cc-session-scribe-tagged jobs ---
# Prints one TSV line per job: job_name \t mode(single|multi) \t manifest_path
SS_AGENTS_DIR="${SS_AGENTS_DIR:-$HOME/.claude/agents}"

ss_frontmatter_value() {
  # ss_frontmatter_value <file> <key> — value of `key:` in the YAML frontmatter.
  local file="$1" key="$2"
  awk -v k="$key" '
    /^---[[:space:]]*$/ { c++; if (c>=2) exit; next }
    c==1 {
      line=$0
      if (line ~ "^[[:space:]]*" k "[[:space:]]*:") {
        sub("^[[:space:]]*" k "[[:space:]]*:[[:space:]]*", "", line)
        sub(/[[:space:]]+#.*$/, "", line)
        gsub(/^["'\''[:space:]]+|["'\''[:space:]]+$/, "", line)
        print line; exit
      }
    }' "$file" 2>/dev/null
}

ss_list_jobs() {
  [[ -d "$SS_AGENTS_DIR" ]] || return 0
  local f name
  # single-file jobs: ~/.claude/agents/*.md
  for f in "$SS_AGENTS_DIR"/*.md; do
    [[ -f "$f" ]] || continue
    name="$(ss_frontmatter_value "$f" "cc-session-scribe")"
    [[ -n "$name" ]] && printf '%s\tsingle\t%s\n' "$name" "$f"
  done
  # multi-agent jobs: ~/.claude/agents/<job>/main.md
  for f in "$SS_AGENTS_DIR"/*/main.md; do
    [[ -f "$f" ]] || continue
    name="$(ss_frontmatter_value "$f" "cc-session-scribe")"
    [[ -n "$name" ]] && printf '%s\tmulti\t%s\n' "$name" "$f"
  done
}

# ss_agent_registered <name> — path of the agent file declaring `name: <name>`,
# or empty if none. Minimal job-verify: an unregistered worker would silently
# run as the DEFAULT agent (job-agent gotcha), so the hook skips it.
ss_agent_registered() {
  local name="$1"
  grep -rlE "^name:[[:space:]]*${name}[[:space:]]*$" "$SS_AGENTS_DIR" --include='*.md' 2>/dev/null | head -1
}

# ss_scribe_worker <job> <mode> — the registered agent name for the scribe phase.
# single → the job name itself; multi → <job>--scribe (must be registered).
ss_scribe_worker() {
  local job="$1" mode="$2"
  if [[ "$mode" == "multi" ]]; then printf '%s--scribe' "$job"; else printf '%s' "$job"; fi
}

# ss_dream_worker <job> <mode> — the registered agent for the dream phase.
ss_dream_worker() {
  local job="$1" mode="$2"
  if [[ "$mode" == "multi" ]]; then printf '%s--dream' "$job"; else printf '%s' "$job"; fi
}

# ss_worker_has_tools_key <worker-name> -> 0 if the worker's agent file declares an
# explicit `tools:` frontmatter key, 1 otherwise. Drives the spawn-tool clamp
# decision in the caller (job-agent.md → spawn-tool clamp): a worker WITH a tools:
# list is bounded by claude's native strict allowlist (the spawn tool is kept iff
# listed) and must NOT be framework-clamped — else a helper-orchestrating worker
# like insight-observer's dream (which lists Agent) would break. A worker with NO
# tools: list gets the spawn tool clamped (Task/Agent) so it can't dispatch a
# sub-agent. The file is resolved by `name:` via ss_agent_registered (single-mode
# worker = the job file; multi-mode role = <job>--scribe.md / <job>--dream.md).
ss_worker_has_tools_key() {
  local worker="$1" file
  file="$(ss_agent_registered "$worker")"
  [[ -n "$file" ]] || return 1
  # Test for the KEY's PRESENCE, not a non-empty value — a YAML block-list
  #   tools:
  #     - Agent
  # leaves the `tools:` line itself empty, so a value test would miss it and
  # wrongly clamp a worker that DOES list the spawn tool. Match the key line in
  # the first frontmatter block, regardless of inline `[..]` or block form.
  awk '
    /^---[[:space:]]*$/ { c++; if (c>=2) exit; next }
    c==1 && /^[[:space:]]*tools[[:space:]]*:/ { found=1; exit }
    END { exit(found ? 0 : 1) }
  ' "$file" 2>/dev/null
}

# --- watermarks TSV: unit \t job \t committed_through \t last_run_ts \t status ---
# Wrap in ss_flock "watermarks". committed_through is the epoch FRONTIER — the max
# last_wrote_ts the dream has consumed for this (unit, job). The due-check is the
# UNITS registry (ss_units_dirty: last_wrote_ts > committed_through), NOT a store
# mtime scan — the framework never lists or stats the store.
ss_wm_get() {
  local unit="$1" job="$2"
  [[ -f "$SS_WATERMARKS" ]] || { echo 0; return; }
  awk -F'\t' -v u="$unit" -v j="$job" \
    '$1==u && $2==j {print ($3==""?0:$3); f=1; exit} END{if(!f) print 0}' "$SS_WATERMARKS"
}

ss_wm_set() {
  local unit="$1" job="$2" ct="$3" last="$4" status="$5"
  ss_state_init
  local tmp; tmp="$(mktemp "${SS_WATERMARKS}.XXXXXX")"
  [[ -f "$SS_WATERMARKS" ]] && awk -F'\t' -v u="$unit" -v j="$job" '!($1==u && $2==j)' "$SS_WATERMARKS" > "$tmp"
  printf '%s\t%s\t%s\t%s\t%s\n' "$unit" "$job" "$ct" "$last" "$status" >> "$tmp"
  mv "$tmp" "$SS_WATERMARKS"
}

# --- units TSV: unit \t job \t cwd \t project_label \t last_wrote_ts (M3 dirtiness) ---
# The framework's SOLE dirtiness source: a scribe `wrote` signal touches the
# (unit, job) row; the dream reads due rows from here and NEVER scans the store
# (the old ss_newest_mtime store scan is gone). One row per (unit, job): cwd,
# project_label and last_wrote_ts are overwritten to the latest on each touch, so
# a global job's repeated __all__ touches collapse to one row whose ts is the
# latest = the frontier. (spec: overview.md "units" row, job-agent.md units para.)

# ss_units_touch <unit> <job> <cwd> <project_label> <ts> — atomic upsert of the
# (unit, job) row (replace the matching line or append). Mirrors ss_wm_set's
# temp-file + mv rewrite idiom; wrap in ss_flock "units" by the caller.
ss_units_touch() {
  local unit="$1" job="$2" cwd="$3" label="$4" ts="$5"
  ss_state_init
  local tmp; tmp="$(mktemp "${SS_UNITS}.XXXXXX")"
  [[ -f "$SS_UNITS" ]] && awk -F'\t' -v u="$unit" -v j="$job" '!($1==u && $2==j)' "$SS_UNITS" > "$tmp"
  printf '%s\t%s\t%s\t%s\t%s\n' "$unit" "$job" "$cwd" "$label" "$ts" >> "$tmp"
  mv "$tmp" "$SS_UNITS"
}

# ss_units_dirty — echo the DUE rows. For each units line, look up the (unit, job)
# watermark's committed_through (absent ⇒ 0); emit
#   unit \t job \t cwd \t project_label \t frontier
# where last_wrote_ts > committed_through and frontier = last_wrote_ts. Global
# touches are pre-collapsed to one __all__ row by the dispatcher, so no scope-aware
# folding is needed here. (spec: dream.md due-check, job-agent.md units para.)
ss_units_dirty() {
  [[ -f "$SS_UNITS" ]] || return 0
  local unit job cwd label ts ct
  while IFS=$'\t' read -r unit job cwd label ts; do
    [[ -z "$unit" || -z "$job" ]] && continue
    [[ "$ts" =~ ^[0-9]+$ ]] || continue
    ct="$(ss_flock watermarks ss_wm_get "$unit" "$job")"
    [[ "$ct" =~ ^[0-9]+$ ]] || ct=0
    if (( ts > ct )); then
      printf '%s\t%s\t%s\t%s\t%s\n' "$unit" "$job" "$cwd" "$label" "$ts"
    fi
  done < "$SS_UNITS"
}

# ss_job_cadence_threshold <manifest> — the <n> from scribe-cadence (default 5).
ss_job_cadence_threshold() {
  local v; v="$(ss_frontmatter_value "$1" "scribe-cadence")"
  v="${v%%msg*}"; v="${v%% *}"
  [[ "$v" =~ ^[0-9]+$ ]] && echo "$v" || echo "$SS_THRESHOLD"
}

# --- Allowlist (decision S12=A): the full set, granted via --add-dir AT SPAWN ---
# Defaults: the store SUBTREE (<store>/<project>, or <store>/_global for a
# scope: global job) + the session's project dir (cwd). Plus the job's unioned
# `dirs` (with <project> resolved). Echoes ready-to-use --add-dir args.
# (spec: job-agent.md -> Output & write-scope; overview.md store row.)
# ss_scribe_subtree_dir <project> <scope> — the store SUBTREE the framework grants
# by default at spawn: <store>/<project> per-project, or <store>/_global for a
# scope: global job. The framework forms ONLY this prefix; everything below it —
# including the recommended <date>/<session>/<job>.md leaf — is the contract's own
# CONVENTION (the framework never forms or checks a leaf name).
ss_scribe_subtree_dir() {
  local project="$1" scope="$2"
  if [[ "$scope" == "global" ]]; then printf '%s/_global' "$SS_STORE"
  else printf '%s/%s' "$SS_STORE" "$project"; fi
}

# ss_dirs_add_args <manifest> <project_cwd> — extra declared `dirs` as --add-dir
# args (<project> resolved to cwd, ~ expanded). The `dirs` frontmatter is a
# YAML/JSON-ish list; we strip brackets/quotes and split on commas.
ss_dirs_add_args() {
  local manifest="$1" project_cwd="$2"
  local dirs; dirs="$(ss_frontmatter_value "$manifest" "dirs")"
  [[ -z "$dirs" ]] && return 0
  # Strip the YAML list brackets and quotes. (NB: a glob bracket class can't carry
  # a hex escape — the old `[\[\]\"\x27]` matched the literal chars x,2,7 and
  # silently corrupted any dir containing them — so strip each delimiter on its own.)
  dirs="${dirs//[/}"; dirs="${dirs//]/}"; dirs="${dirs//\"/}"; dirs="${dirs//\'/}"
  local d
  for d in ${dirs//,/ }; do
    d="${d/<project>/$project_cwd}"
    d="${d/#\~/$HOME}"
    # A declared dir may use a glob suffix to mean "this whole subtree" (the spec's
    # canonical form, e.g. `~/.claude/**`). --add-dir takes a plain directory and
    # already grants it recursively, so strip a trailing /** or /* (and any
    # trailing /) — otherwise the literal glob path doesn't exist and the subtree
    # is never granted, so the worker's in-scope writes get denied.
    case "$d" in
      */\*\*) d="${d%/\*\*}" ;;
      */\*)   d="${d%/\*}" ;;
    esac
    d="${d%/}"
    [[ -n "$d" ]] && printf -- '--add-dir %s ' "$d"
  done
}

# ss_job_dirs_add_args <manifest> <project_cwd> — the job's `dirs` UNIONED across
# all its agent files (spec: job-agent.md — `dirs` is session-wide, not per-agent),
# deduped. A multi-mode job's manifest is `<job>/main.md`; union every `*.md` in
# that folder. A single-mode manifest is the one file. Without this, a `dirs`
# declared on a role file (e.g. insight-observer/dream.md) would never be granted.
ss_job_dirs_add_args() {
  local manifest="$1" project_cwd="$2"
  local files=() f
  if [[ "$(basename "$manifest")" == "main.md" ]]; then
    for f in "$(dirname "$manifest")"/*.md; do [[ -f "$f" ]] && files+=("$f"); done
  fi
  [[ ${#files[@]} -eq 0 ]] && files=("$manifest")
  for f in "${files[@]}"; do
    ss_dirs_add_args "$f" "$project_cwd"
  done | awk '{ for (i=1; i<=NF; i+=2) if ($i=="--add-dir" && !seen[$(i+1)]++) printf "--add-dir %s ", $(i+1) }'
}

ss_build_add_dir_args() {
  # ss_build_add_dir_args <scope_dir> <project_cwd> <manifest>  (scribe)
  # <scope_dir> is the granted store subtree (ss_scribe_subtree_dir): <store>/<project>
  # or <store>/_global. Granted + the project-root (cwd) + the contract's declared `dirs`.
  local scope_dir="$1" project_cwd="$2" manifest="$3"
  mkdir -p "$scope_dir" 2>/dev/null || true
  printf -- '--add-dir %s ' "$scope_dir"
  [[ -n "$project_cwd" && -d "$project_cwd" ]] && printf -- '--add-dir %s ' "$project_cwd"
  ss_job_dirs_add_args "$manifest" "$project_cwd"
}
