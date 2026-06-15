#!/bin/bash
# lib.sh — shared helpers for cc-session-scribe.
# Sourced by hook.sh, hook-dispatcher.sh, recycle.sh, spawn-worker.sh,
# dream-trigger.sh. Ported from the proven session-scribe M1 lib with the
# redesign deltas (consolidated TSV state under one dir; plugin-root discovery;
# cc-session-scribe namespace). macOS bash 3.2 / BSD-safe; mkdir-based locks.
#
# M0 scope: plugin-root discovery, the consolidated state paths, logging, and
# the generic lock primitives. TSV cursors/watermarks helpers, tmux driving,
# and diff extraction land in M1/M2.

# -uo pipefail only (NOT -e). lib.sh is SOURCED: an entry script that wants -e sets
# it itself BEFORE sourcing (hook.sh, spawn-worker.sh keep their own -e). The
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
SS_TMUX_SESSION="${SS_TMUX_SESSION:-cc-session-scribe}"
SS_DISPATCHER="${SS_DISPATCHER:-$SS_PLUGIN_ROOT/scripts/hook-dispatcher.sh}"
# claude binary: prefer PATH (hook runs inside a claude session), fall back to
# the common install location (tmux's spawned shell may lack ~/.local/bin).
SS_CLAUDE_BIN="${SS_CLAUDE_BIN:-$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")}"
SS_TMP_PREFIX="${SS_TMP_PREFIX:-/tmp/cc-session-scribe-dispatch}"

# Scribe cadence default (5 user messages). The interval forms (<n>m/<n>h and the
# OR-interval branch of scribe-cadence) parse as legal but are NOT yet honored at
# runtime — time-gating is deferred M3 work; until then a cadence falls back to
# this count default. job-verify (M3) is where the "declared but not yet honored"
# honesty surfaces; the runtime threshold below stays silent (it runs on every Stop,
# so a WARN here would fire on every event for a spec-legal form).
SS_THRESHOLD="${SS_THRESHOLD:-5}"

# Worker-ready detection (M1 driving).
SS_READY_TIMEOUT="${SS_READY_TIMEOUT:-60}"
# Ready prompt is a bare `❯` (capture-pane -J strips the trailing space, so do
# NOT require one). Safe because the drive loop checks the permission dialog
# (`❯ 1.`) FIRST, and worker dirs are pre-trusted (no trust-dialog `❯`).
SS_READY_PATTERN="${SS_READY_PATTERN:-(-- INSERT --|❯)}"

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
# M1 additions — scribe multi-job: TSV cursors, diff, tmux driving, discovery.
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

# --- Deterministic tmux window name (decision S14): <worker>-<first8(sid)> ---
# The live tmux server is the worker->window map; spawn and resume compute this
# identically, so a mismatch degrades to a (correct) cold re-spawn.
ss_window_name() {
  local worker="$1" sid="$2"
  printf '%s-%s' "$worker" "${sid:0:8}"
}

ss_tmux_ensure_session() {
  tmux has-session -t "$SS_TMUX_SESSION" 2>/dev/null && return 0
  # Tolerate a concurrent create: on a single Stop, hook.sh forks one dispatcher
  # per due job in parallel, so several may reach here at once — the loser's
  # new-session errors harmlessly rather than aborting the spawn.
  if tmux new-session -d -s "$SS_TMUX_SESSION" -n main 2>/dev/null; then
    ss_log "tmux: created session $SS_TMUX_SESSION"
  fi
}

ss_tmux_has_window() {
  tmux list-windows -t "$SS_TMUX_SESSION" -F '#W' 2>/dev/null | grep -qFx "$1"
}

ss_tmux_kill_window() {
  tmux kill-window -t "${SS_TMUX_SESSION}:$1" 2>/dev/null || true
}

ss_tmux_capture() {
  tmux capture-pane -t "${SS_TMUX_SESSION}:$1" -p -J 2>/dev/null
}

# Wait for the ready prompt. Dirs are pre-trusted so the only bottom-line `❯`
# is the real input prompt (not the trust dialog — see CLAUDE.md gotcha).
ss_tmux_wait_ready() {
  local name="$1" timeout="${2:-$SS_READY_TIMEOUT}"
  local deadline=$(( $(date +%s) + timeout ))
  while (( $(date +%s) < deadline )); do
    ss_tmux_capture "$name" | grep -qE "$SS_READY_PATTERN" && return 0
    sleep 0.5
  done
  return 1
}

# A worker is fully initialized (input-ready, not just showing a transient `❯`
# during startup) once the permission-mode footer is painted. spawn-worker waits
# for THIS before the first paste — a bare `❯` matches too early and the paste is
# lost. Match either footer: "accept edits on" (default jobs) or "bypass
# permissions on" (allow-bash jobs run in bypassPermissions — see spawn-worker).
SS_SPAWN_READY_PATTERN="${SS_SPAWN_READY_PATTERN:-(accept edits on|bypass permissions on)}"
# Cold-spawn ready-wait (seconds), tunable: the worker TUI's first paint is slow
# over SSH / under load, so raise this for VM/remote runs (e.g. SS_SPAWN_TIMEOUT=180).
SS_SPAWN_TIMEOUT="${SS_SPAWN_TIMEOUT:-90}"
# Scribe turn budget (seconds): how long the dispatcher drives ONE scribe turn
# before giving up. A COLD first turn (model spin-up + reading the diff) can run
# ~2.5min; the old hardcoded 150 spuriously TIMEOUT'd a worker that HAD already
# written + emitted its sentinel, losing the dirtiness signal (and the cursor had
# advanced, so that diff was never re-sent). Default 240 (matches the dream turn).
SS_SCRIBE_TURN_TIMEOUT="${SS_SCRIBE_TURN_TIMEOUT:-240}"
# Dream turn budget (seconds), env-tunable mirror of the scribe budget. A heavy dream (an
# allow-bash doc-updater reading several docs, rendering proposed copies, and diffing them)
# can legitimately run long; if it's killed mid-turn the framework records TIMEOUT, does NOT
# advance the watermark, and re-dispatches the (idempotent) unit every cycle forever.
# Measured (decision: raise default): doc-updater's dream front-loads ~150s of research then
# needs ~90-150s to write, so the old 240 killed it before it wrote ANYTHING. Default 480 (8m)
# gives heavy dreams headroom; a light dream still finishes early (it goes quiescent the moment
# it's idle, well under the cap), so the larger budget never slows the light path.
SS_DREAM_TURN_TIMEOUT="${SS_DREAM_TURN_TIMEOUT:-480}"
# Scribe diff byte cap: the per-dispatch transcript slice handed to a worker is capped at
# this many bytes; an over-cap slice is truncated WITH a visible marker (ss_extract_diff),
# so a contract can tell it received a prefix rather than the full window.
SS_DIFF_CAP="${SS_DIFF_CAP:-4000}"
# Claude versions the worker-driving heuristics (ready-pattern, pane-activity
# quiescence, start-gate) have been validated against. spawn-worker logs the running
# version per cold spawn and WARNS on drift, so a silent claude auto-update that could
# regress driving is visible in the log instead of failing mysteriously.
SS_CLAUDE_VERSIONS_OK="${SS_CLAUDE_VERSIONS_OK:-2.1.145 2.1.161 2.1.170 2.1.173 2.1.153}"

# ss_tmux_wait_for <window> <pattern> [<timeout>] — generic pane-pattern wait.
ss_tmux_wait_for() {
  local name="$1" pat="$2" timeout="${3:-$SS_READY_TIMEOUT}"
  local deadline=$(( $(date +%s) + timeout ))
  while (( $(date +%s) < deadline )); do
    ss_tmux_capture "$name" | grep -qE "$pat" && return 0
    sleep 0.5
  done
  return 1
}

# Send a line then Enter. The 1s gap lets the TUI consume the literal text before
# Enter is treated as submit (0.1s is unreliable on a fresh spawn).
ss_tmux_send_line() {
  local name="$1" line="$2"
  tmux send-keys -t "${SS_TMUX_SESSION}:${name}" -l -- "$line"
  sleep 1
  tmux send-keys -t "${SS_TMUX_SESSION}:${name}" Enter
}

# Send multi-line content (a diff) as a single paste, then submit. Pasting
# avoids per-line Enter mis-submits that `send-keys -l` would cause.
ss_tmux_send_file() {
  local name="$1" file="$2"
  tmux load-buffer -b ss-diff "$file" 2>/dev/null || return 1
  tmux paste-buffer -t "${SS_TMUX_SESSION}:${name}" -b ss-diff -d 2>/dev/null || true
  sleep 1
  tmux send-keys -t "${SS_TMUX_SESSION}:${name}" Enter
}

# --- Permission-dialog signature (out-of-allowlist write → the driver denies) ---
# A permission/confirm dialog shows a numbered "❯ 1." choice list with a
# "Do you want to" / "allow" prompt; the ready prompt has none of that.
SS_PERM_DIALOG_PATTERN="${SS_PERM_DIALOG_PATTERN:-(Do you want|❯ 1\.|allow all edits)}"
ss_tmux_is_perm_dialog() {
  ss_tmux_capture "$1" | grep -qE "$SS_PERM_DIALOG_PATTERN"
}

# --- Busy-state signature (turn running vs idle/done) ---
# A turn is RUNNING while the live spinner shows its working line, which carries a
# token-rate counter and an elapsed-in-parens, e.g.
#   ✻ Coalescing… (7s · ↑ 237 tokens · thinking)
# When the turn ENDS the line collapses to a static past-tense summary that KEEPS
# the spinner glyph and an elapsed "Ns" but DROPS the counter, e.g.
#   ✻ Baked for 18s
# so neither the glyph nor a bare "Ns" can tell busy from done. The busy-ONLY
# signal is the "(Ns ·" elapsed-in-parens the LIVE spinner prints — gone in the
# done-form, and (unlike the bare word "tokens") absent from a completed sub-agent
# summary like "Done (1 tool · 15k tokens · 23s)" and from streamed output text,
# both of which would otherwise false-trigger busy and wedge completion. Plus
# "esc to interrupt" so a build that prints it still works. Matched in pure ASCII
# (locale-safe; the glyphs are multibyte). Verified against v2.1.145 (no "esc to
# interrupt") and v2.1.161 (thinking spinner "✶ … (2s · thinking)"). is_busy is a
# Phase-1 fast-hint ONLY — completion keys on pane-quiescence (ss_tmux_pane_sig).
SS_BUSY_PATTERN="${SS_BUSY_PATTERN:-(esc to interrupt|\\([0-9]+s)}"
ss_tmux_is_busy() {
  # Bottom region only — the live spinner sits just above the input box, so a
  # stray "(Ns"/"esc to interrupt" in scrollback transcript can't false-trigger.
  ss_tmux_capture "$1" | tail -15 | grep -qE "$SS_BUSY_PATTERN"
}

# A signature of the pane's current visible content: stable when the worker is
# idle, changes while a turn renders (the thinking counter ticks each second,
# streamed output grows, a running sub-agent updates its progress). The
# version-robust activity signal that completion keys on — independent of the
# spinner's text format. A capture MISS yields the empty-input cksum (4294967295
# 0), which differs from any real non-empty pane, so a single transient miss
# registers as a CHANGE (resets the idle timer) rather than spurious quiescence; a
# SUSTAINED miss means the window is gone, which the Phase-2 deadline bounds.
# `|| true` keeps the command substitution from tripping `set -e`.
ss_tmux_pane_sig() { ss_tmux_capture "$1" | cksum || true; }

# ss_tmux_run_turn <window> <file> [<max_secs>] — paste <file> as one turn and
# drive it to completion via an ACTIVITY handshake. Send; wait for the turn to
# START (the pane begins CHANGING — thinking counter ticks / output streams; or a
# busy spinner / perm dialog as fast hints), tolerating a slow opus start up to
# SS_TURN_START_WINDOW; then wait for it to FINISH (the pane stops changing for
# SS_TURN_IDLE_SECS), DENYING any out-of-allowlist permission
# dialog meanwhile. Returns 0 (done), 1 (never started / timed out).
#
# Keying on pane CHANGE (not just the busy-spinner text) is what makes this robust
# across claude versions: v2.1.161's spinner no longer prints the "tokens"/"esc to
# interrupt" cues is_busy relied on, and shows nothing at all during the (long)
# streaming phase — so a spinner-only driver false-reports "submit lost" on a turn
# that actually ran. A real turn keeps the pane changing throughout; a genuinely
# lost submit leaves it static (the unsubmitted paste just sits there), so
# consecutive identical captures correctly fail Phase 1 rather than falsely
# advancing the watermark. The is_busy / SS_BUSY_PATTERN checks remain as fast
# hints and as an extra "not idle" guard, keeping the v2.1.145 path working.
SS_TURN_START_WINDOW="${SS_TURN_START_WINDOW:-90}"
SS_TURN_IDLE_SECS="${SS_TURN_IDLE_SECS:-8}"
ss_tmux_run_turn() {
  local name="$1" file="$2" max="${3:-240}"
  ss_tmux_send_file "$name" "$file"
  # Phase 1 — confirm the turn STARTED: a perm dialog or busy spinner (fast hints,
  # keep the v2.1.145 path), or — authoritative — the pane CHANGING between two
  # consecutive captures. Compare consecutive in-loop captures (NOT a pre-send
  # baseline): a lost submit shows the static unsubmitted paste, whose captures
  # are identical, so it never trips "started" and correctly fails.
  # NB: the is_busy/perm fast-hint is safe to lean on for the WATERMARK-advancing
  # caller (dream) only because dream spawns a FRESH window per cycle — no stale
  # prior-turn spinner can false-start it. (A warm scribe worker's completed prior
  # turn shows the done-form, which carries no "(Ns" anyway, and scribe advances
  # its cursor at dispatch, so a false-start there cannot false-advance.) If dream
  # workers ever become warm, gate this hint on a fresh-window check.
  local sd=$(( $(date +%s) + SS_TURN_START_WINDOW )) started=0
  local prev cur; prev="$(ss_tmux_pane_sig "$name")"
  while (( $(date +%s) < sd )); do
    if ss_tmux_is_perm_dialog "$name" || ss_tmux_is_busy "$name"; then started=1; break; fi
    cur="$(ss_tmux_pane_sig "$name")"
    if [[ "$cur" != "$prev" ]]; then started=1; break; fi
    prev="$cur"
    sleep 0.5
  done
  if (( ! started )); then
    ss_log "drive: turn never started (submit lost?) window=$name"
    return 1
  fi
  # Phase 2 — drive to completion: deny any out-of-allowlist permission prompt;
  # the turn is DONE once the pane has stopped changing for SS_TURN_IDLE_SECS.
  # EVERY busy state repaints the pane within ~1-2s (measured on v2.1.161):
  # thinking ("(Ns · thinking"), streaming (output grows), a sub-agent (the
  # parent's spinner ticks), and even a blocking Bash ("⎿ Running… (Ns)" with a
  # live elapsed) — so only a genuinely settled pane goes quiescent. IDLE_SECS=8
  # is ~4x that cadence; the data-loss asymmetry (too-short = false advance,
  # too-long = mere latency) favors the larger window. (is_busy is deliberately
  # NOT consulted here: a stray "(Ns" in completed output would wedge completion.)
  local deadline=$(( $(date +%s) + max ))
  local last; last="$(date +%s)"; prev=""
  while (( $(date +%s) < deadline )); do
    if ss_tmux_is_perm_dialog "$name"; then
      tmux send-keys -t "$SS_TMUX_SESSION:$name" Escape 2>/dev/null || true
      ss_log "drive: denied off-script prompt window=$name"
      prev=""; last="$(date +%s)"
      sleep 1
      continue
    fi
    cur="$(ss_tmux_pane_sig "$name")"
    if [[ "$cur" != "$prev" ]]; then
      prev="$cur"; last="$(date +%s)"
    elif (( $(date +%s) - last >= SS_TURN_IDLE_SECS )); then
      return 0
    fi
    sleep 0.5
  done
  return 1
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
