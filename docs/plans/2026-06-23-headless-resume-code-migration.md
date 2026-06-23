---
title: "3ST-8 — Headless claude -p --resume framework-code migration: implementation plan"
created: 2026-06-23T14:09:17+0800
tags:
  - cc-session-scribe
  - proposal
  - 3ST-8
  - plan
  - migration
  - framework
type: plan
---

# 3ST-8 — Headless `claude -p --resume` framework-code migration

> **Design source of truth:** the **applied** 3ST-7 specs on `main` —
> [`docs/specs/scribe.md`](../specs/scribe.md), [`docs/specs/dream.md`](../specs/dream.md),
> [`docs/specs/overview.md`](../specs/overview.md), [`docs/specs/job-agent.md`](../specs/job-agent.md).
> The redesign execution map is [`docs/plans/2026-06-23-headless-resume-redesign.md`](2026-06-23-headless-resume-redesign.md).
> This plan realizes the spec design in **framework code + registered agents** (3ST-7 was docs-only;
> 3ST-8 is the code follow-up). Proposal text: `/tmp/phaseb-desc.md` (amend per the synthesis before executing).

> ⚠️ **Plan-code corrections (found during execution).** Several code blocks below contained
> latent bugs caught + fixed during implementation; the **committed scripts are authoritative** —
> treat the code below as *intent*, not verbatim: (1) `is_error` parse must be
> `if .is_error == null then true else .is_error end` (NOT jq `// true`, which treats a literal
> `false` as empty → reports every clean turn as an error); (2) **never** re-enable `set -e` in
> `lib.sh` (it runs `-uo pipefail`; an empty-result `grep` under `pipefail` would abort the
> dispatcher); (3) parse `ss_run_worker`'s tab-joined result with parameter-expansion split, **NOT**
> `IFS=$'\t' read` (TAB is IFS-whitespace → collapses the adjacent empty fields of a resume/abort
> line → corrupts the worker-session-id); (4) guard possibly-empty arrays as `${ARR[@]+"${ARR[@]}"}`
> under bash 3.2 `set -u`; (5) the watchdog is a single-killer poll loop (no racing subshell —
> PID-reuse hazard); (6) the per-`(session,job)` lock key sanitizes each component separately, then
> joins with one `-` (job names contain hyphens); **(7) the session-establishing enforcement envelope
> (`--permission-mode` + `--add-dir` + clamp) is re-passed on EVERY turn (mint AND resume), NOT only on
> the mint** — a bare `--resume` loses the `--add-dir` write boundary (VM Gate 2: an out-of-scope write
> SUCCEEDED on resume); re-passing the identical flags restores the boundary AND keeps the cache. **This
> SUPERSEDES every "passed ONLY on a mint" / "caching invariant" line below** (Tasks 2/6/8, e.g. the
> code blocks around the original lines ~202/213/289). Also: Task 18 rewrites the **repo examples only**;
> the registered `~/.claude/agents/` flip is the Task 19 atomic cutover.

## Goal

Replace the interactive-tmux worker transport with **one headless drive primitive `ss_run_worker`** in
`lib.sh`, so scribe runs **warm** (`claude -p --resume <worker-session-id> --agent <job>`; first turn mints
`--session-id <uuid>`) and dream runs **cold** (`claude -p --agent <job>`), completion is **exit 0 +
`.is_error==false` + a bare `SCRIBE_RESULT|DREAM_RESULT: wrote|noop` sentinel read from `--output-format
json` `.result`**, the per-turn nonce is **removed entirely**, the timeout is a **portable bash-watchdog**
(no GNU `timeout`), and the per-`(observed-session, job)` handle is a new **`~/.cc-session-scribe/worker-sessions`
TSV** (mint / reuse / fallback-cold). Preserve, verbatim: cursor-advanced-at-dispatch (lossy sampling),
units-touched-on-`wrote`, watermark-advanced-only-on-success, output-opacity, the `--add-dir` /
`--permission-mode` / `--disallowed-tools` write-scope-and-clamp envelope, `ENABLE_PROMPT_CACHING_1H=1` at
spawn, and the `CC_SESSION_SCRIBE_WORKER=1` self-observation guard. Delete `spawn-worker.sh` (relocating its
launch machinery into `ss_run_worker`) and **all** dead `ss_tmux_*` / ready / perm-dialog / nonce code.
**Atomic cutover** of the bare-sentinel + nonce-removal contract on **both** `skills/job-author/examples/`
and the **registered `~/.claude/agents/`** so the live pipeline never aborts.

## Architecture

**Current (interactive tmux, to be replaced):**

```
hook.sh ──(per due job, with nonce)──▶ hook-dispatcher.sh
                                          │ ss_window_name(worker, sid) → deterministic window
                                          │ turn lock keyed turn-<window>
                                          │ spawn-worker.sh → tmux new-window → claude --agent (TUI)
                                          │ ss_tmux_run_turn: paste diff, poll pane for
                                          │   SCRIBE_RESULT(<nonce>)…  + deny perm dialogs
                                          │ re-capture pane → wrote|noop → ss_units_touch
dream-trigger.sh: same shape, DREAM_RESULT(<nonce>), windows + kills
recycle.sh: prune cursors + units; no worker-sessions awareness
```

**Target (headless resume/cold):**

```
hook.sh ──(per due job, NO nonce)──▶ hook-dispatcher.sh
                                       │ turn lock keyed turn-<sanitized(sid|job)>
                                       │ ss_flock worker-sessions ss_worker_session_get(sid,job)
                                       │ ss_run_worker:  claude -p "<dispatch>" --agent <job>
                                       │   [--resume <wsid> | --session-id <new>] --output-format json
                                       │   + ENABLE_PROMPT_CACHING_1H=1 + CC_SESSION_SCRIBE_WORKER=1
                                       │   + --permission-mode + --add-dir… + --disallowed-tools…
                                       │   bash-watchdog kills the child PROCESS GROUP at budget
                                       │   parse .result → bare SCRIBE_RESULT: wrote|noop (lenient)
                                       │   on clean first turn: persist wsid (under the held lock)
                                       │ wrote → ss_units_touch
dream-trigger.sh: cold (no --resume), DREAM_RESULT: wrote|noop, same primitive
recycle.sh: prune cursors + units + drop/sweep worker-sessions rows
```

**Spec-driven-change order (per `.claude/skills/spec-driven-change`):** specs are already applied (3ST-7,
on `main`) → this plan modifies **framework** per spec → then **job-agents** per spec+framework. Truth
priority principles > spec > framework > job-agents holds throughout; if any spec ambiguity surfaces during
execution, stop and surface it — do not silently invent behavior.

### Locked design decisions this plan resolves (from the synthesis MUST-ADDRESS)

- **Worker-session-id lifecycle + persist-ordering.** First turn: generate UUID, pass `--session-id`,
  persist to `worker-sessions` **only after a clean completion** (exit 0 + `.is_error==false` + sentinel).
  A failed/timed-out first turn **does not persist** (next dispatch re-mints a fresh cold UUID) — never
  strand a resume into a non-existent session. Resume turn: read stored id, pass `--resume`; on a claude
  failure indicating a missing/pruned session, **fall back to a fresh cold mint and overwrite** the stored
  id (only after that cold turn completes clean). `.session_id` mismatch is **log-only diagnostic**, never
  a gate (resume preserves it, VM-verified). Mint-lookup-resume-persist all happen **inside the held
  `(session,job)` turn lock** so two near-simultaneous first turns can't mint two UUIDs and race the TSV.
- **`--resume` flag discipline (caching invariant).** On a `--resume` turn do **NOT** re-pass `--add-dir`
  / `--permission-mode` / `--disallowed-tools` / model — these are session-establishing, set only on the
  first `--session-id` mint (per job-agent V5 + scribe.md byte-identical-prefix). Consequence (documented,
  accepted): a warm scribe worker's write-scope is **fixed at first mint** for the session's life — fine,
  because scribe keys per observed-session whose project/cwd does not change; a cwd/dirs change is the
  fallback-cold-mint path. This is a **new invariant** vs the current cold-uniform code (which recomputes
  `ADD_DIR` every dispatch). Dream is always cold, so it passes the full envelope every dispatch.
- **`recycle.sh` is CHANGED, not unchanged** (the proposal text said "unchanged" — that contradicts the
  applied `scribe.md`, which requires the cursor-prune to drop the pair's stale worker-session-id and to
  sweep orphaned worker-sessions rows). See Task 9.
- **Three code-phase gates are falsifiable force-tests (Tasks 12–14, 16), not named topics.**

---

## Pre-flight (do once, before Task 1)

- [ ] **Confirm clean tree + branch.** `git -C /Users/lei/wip/cc-session-scribe status` is clean except
  this plan; create the working branch:
  - **Test:** `git -C /Users/lei/wip/cc-session-scribe checkout -b 3st-8-headless-code-migration && git branch --show-current`
  - **Expected:** prints `3st-8-headless-code-migration`.
- [ ] **Re-read the four applied specs** (scribe/dream/overview/job-agent) and the redesign plan. Confirm
  the `worker-sessions` TSV shape (`session  job  worker-session-id`) and the completion contract
  (exit 0 + `.is_error==false` + bare sentinel, lenient `grep -oE 'SCRIBE_RESULT[: =]+(wrote|noop)' | tail -1`).
- [ ] **Snapshot the current behavior anchors** so the regression matrix has ground truth. Read
  `hook-dispatcher.sh` L96-127 (the wrote/noop→units logic), `dream-trigger.sh` L144-167 (DREAM_RESULT→
  watermark logic), and `lib.sh` L281-294 (`SS_SCRIBE_TURN_TIMEOUT=240`, `SS_DREAM_TURN_TIMEOUT=480`,
  `SS_DIFF_CAP=4000`). These constants and state transitions MUST survive the transport swap.

> All paths below are absolute. macOS bash 3.2, BSD-safe forms, mkdir-locks — no GNU-only flags.
> Commit after each task that ends with a green test. Independent diff review (Task 17) gates the cutover.

---

## Task 1 — `lib.sh`: add the `worker-sessions` state path + read/write helpers

The one genuinely new persisted state the warm-resume model introduces.

**File:** `/Users/lei/wip/cc-session-scribe/scripts/lib.sh`

1. After the `SS_UNITS` path line (currently L42), add the state path:
   ```bash
   SS_WORKER_SESSIONS="${SS_WORKER_SESSIONS:-$SS_STATE_DIR/worker-sessions}" # TSV: session  job  worker-session-id (3ST-8 warm resume)
   ```
2. In the M1/cursors helper region (near `ss_cursor_get`/`ss_cursor_set`), add two `ss_flock`-wrappable
   helpers mirroring the cursors `mktemp + awk-filter + mv` idiom exactly:
   ```bash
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
   ```
   (`get` prints nothing for a missing row — caller treats empty as "no warm session, mint cold".)

**Test (no network; pure state round-trip):**
```bash
cd /tmp && CC_SESSION_SCRIBE_DIR=/tmp/ss-t1 bash -c '
  source /Users/lei/wip/cc-session-scribe/scripts/lib.sh
  ss_flock worker-sessions ss_worker_session_set S1 jobA 11111111-aaaa
  ss_flock worker-sessions ss_worker_session_set S1 jobB 22222222-bbbb
  ss_flock worker-sessions ss_worker_session_set S1 jobA 33333333-cccc   # overwrite jobA
  echo "getA=$(ss_flock worker-sessions ss_worker_session_get S1 jobA)"
  echo "getB=$(ss_flock worker-sessions ss_worker_session_get S1 jobB)"
  echo "getMissing=[$(ss_flock worker-sessions ss_worker_session_get S1 nope)]"
  echo "lines=$(wc -l < "$HOME/.cc-session-scribe/worker-sessions" 2>/dev/null || wc -l < /tmp/ss-t1/worker-sessions)"
'; rm -rf /tmp/ss-t1**Expected:** `getA=33333333-cccc`, `getB=22222222-bbbb`, `getMissing=[]`, `lines=2` (one row per
`(session,job)`, jobA overwritten in place). Commit: `feat(lib): add worker-sessions TSV + get/set helpers (3ST-8)`.

---

## Task 2 — `lib.sh`: implement `ss_run_worker` (the headless drive primitive)

The heart of the migration. Relocates `spawn-worker.sh`'s launch machinery (Task 7 deletes the file) and
replaces `ss_tmux_run_turn`. Shared by scribe (warm) and dream (cold).

**File:** `/Users/lei/wip/cc-session-scribe/scripts/lib.sh`

Add (in the driving region, where `ss_tmux_run_turn` currently lives — it will be deleted in Task 5):

```bash
# ss_run_worker — THE headless drive primitive (shared by scribe + dream).
# Args:  <worker-agent> <cwd> <dispatch_file> <sentinel_token> <max_secs> <resume_id> <mode> <clamp_args...>
#   <sentinel_token>  = SCRIBE_RESULT | DREAM_RESULT (bare; NO nonce).
#   <resume_id>       = a worker-session-id to --resume, OR "" to mint cold (dream always "").
#   <mode>            = acceptEdits | bypassPermissions (per SS_DISALLOW_BASH; selected by caller).
#   <clamp_args...>   = the SESSION-ESTABLISHING flags: --add-dir … --disallowed-tools …
#                       Passed ONLY on a mint (cold/first turn). On a --resume turn the caller passes
#                       NONE of these (byte-identical-prefix caching invariant; scribe.md "Caching").
# Behavior: run `claude -p "<dispatch>"` headless, bounded by a portable bash-watchdog (kills the child
# PROCESS GROUP at <max_secs>; no GNU `timeout`), capture --output-format json stdout, and read .result.
# Echoes to STDOUT exactly one line: "<rc>\t<minted_id>\t<wrote|noop|>" where
#   rc        = 0 iff exit 0 AND .is_error==false AND the bare sentinel matched .result; else 1.
#   minted_id = the fresh UUID this call generated for a mint, else "" (a --resume turn re-uses caller's id).
#   wrote|noop= the parsed sentinel value (empty if rc=1). The CALLER persists minted_id ONLY when rc=0.
# Diagnostics (version log, denials, .session_id mismatch) go to ss_log, never to stdout.
ss_run_worker() {
  local worker="$1" cwd="$2" dispatch="$3" token="$4" max="$5" resume_id="$6" mode="$7"; shift 7
  local clamp_args=( "$@" )                       # --add-dir … --disallowed-tools … (mint only)
  [[ -d "$cwd" ]] || cwd="$HOME"

  # Build argv as an ARRAY (no string interpolation): the dispatch rides in the positional -p prompt
  # and may carry shell metacharacters / a literal SCRIBE_RESULT line; an array passes it as one argv
  # element so nothing is re-evaluated and the diff can never break the invocation. The prompt is read
  # from the dispatch FILE via "$(cat …)" so embedded newlines/quotes/$ survive intact.
  local minted_id="" prompt; prompt="$(cat "$dispatch")"
  local argv=( "$SS_CLAUDE_BIN" -p "$prompt" --agent "$worker" --output-format json )
  if [[ -n "$resume_id" ]]; then
    argv+=( --resume "$resume_id" )               # WARM: session-establishing flags NOT re-passed
  else
    minted_id="$(ss_uuid)"
    argv+=( --session-id "$minted_id" --permission-mode "$mode" "${clamp_args[@]}" )
  fi

  ss_log "run: worker=$worker mode=$mode $([[ -n "$resume_id" ]] && echo "resume=${resume_id:0:8}" || echo "mint=${minted_id:0:8}") cwd=$cwd"

  # --- Run headless in its OWN process group, watchdog kills the GROUP on timeout ---
  local out; out="$(mktemp "${SS_TMP_PREFIX}.out.XXXXXX")"
  # Start the child in a new process group so a timed-out -p child (and any sub-agent it spawned)
  # cannot survive to write after ABORT. `set -m` (job control) puts the backgrounded job in its own
  # pgid; we kill -PID-of-group via the negative pgid. bash 3.2 / BSD safe.
  set +e
  ( set -m
    CC_SESSION_SCRIBE_WORKER=1 ENABLE_PROMPT_CACHING_1H=1 "${argv[@]}" >"$out" 2>>"$SS_LOG" &
    local child=$!
    ( sleep "$max"; kill -TERM -"$child" 2>/dev/null; sleep 2; kill -KILL -"$child" 2>/dev/null ) &
    local wd=$!
    wait "$child"; local crc=$?
    kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
    exit "$crc"
  )
  local exitcode=$?
  set -e 2>/dev/null || true

  # --- Parse the outcome from the captured JSON ---
  local is_err result session_id ver denials
  is_err="$(jq -r '.is_error // true' "$out" 2>/dev/null || echo true)"
  result="$(jq -r '.result // ""' "$out" 2>/dev/null || echo "")"
  session_id="$(jq -r '.session_id // ""' "$out" 2>/dev/null || echo "")"
  denials="$(jq -r '(.permission_denials | length) // 0' "$out" 2>/dev/null || echo 0)"
  ver="$(jq -r '.model // ""' "$out" 2>/dev/null || echo "")"
  ss_log "run: exit=$exitcode is_error=$is_err denials=$denials model=$ver session_id=${session_id:0:8}"
  # .session_id mismatch on a resume is log-only diagnostic (resume preserves it; never a gate).
  if [[ -n "$resume_id" && -n "$session_id" && "$session_id" != "$resume_id" ]]; then
    ss_log "run: WARN resumed=${resume_id:0:8} but .session_id=${session_id:0:8} (diagnostic only)"
  fi

  # Lenient sentinel match over .result text (last match wins). Spec adopts the lenient rule, NOT
  # strict last-physical-line equality (a chatty final message may trail prose after the sentinel).
  local hit; hit="$(printf '%s' "$result" | grep -oE "${token}[: =]+(wrote|noop)" | tail -1)"
  local val=""; case "$hit" in *wrote*) val=wrote ;; *noop*) val=noop ;; esac

  rm -f "$out"
  if [[ "$exitcode" -eq 0 && "$is_err" == "false" && -n "$val" ]]; then
    printf '0\t%s\t%s\n' "$minted_id" "$val"
  else
    printf '1\t%s\t\n' "$minted_id"
  fi
}
```

Also add a tiny UUID helper near `ss_nonce` (which Task 5 deletes — add `ss_uuid` first so nothing breaks):

```bash
# ss_uuid — RFC-ish UUID for --session-id minting (uuidgen if present, else /dev/urandom; BSD-safe).
ss_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then uuidgen | tr 'A-Z' 'a-z'; return; fi
  local h; h="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -dc 'a-f0-9')"
  printf '%s-%s-%s-%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"
}
```

**Notes for the executor / diff reviewer:**
- The `clamp_args` array carries the **whole** `--add-dir …` set AND the `--disallowed-tools …` clamp; the
  caller assembles it once (Tasks 6/8) and passes it ONLY on a mint. This is the new caching invariant.
- `ENABLE_PROMPT_CACHING_1H=1` and `CC_SESSION_SCRIBE_WORKER=1` are real exported child env vars on the
  command line (not just dispatcher-exported) — the worker process inherits them.
- No version GATE; only a version LOG line (driving is version-independent — it matches the job's printed
  sentinel, not TUI chrome).

**Test (unit — stub `claude` so no network; proves argv shape, watchdog, sentinel parse, process-group kill):**
Task 16 force-tests the watchdog/pgroup on the VM with a real hung child; here a local stub is enough to
prove the parse + argv assembly:
```bash
cd /tmp && rm -rf /tmp/ss-t2 && mkdir -p /tmp/ss-t2/bin
cat > /tmp/ss-t2/bin/claude <<'STUB'
#!/bin/bash
# echo back the argv we received (for assertion) + a valid result JSON with the sentinel
printf 'ARGV:%s\n' "$*" >> /tmp/ss-t2/argv.log
echo '{"is_error":false,"session_id":"'"$( [[ "$*" == *--session-id* ]] && echo MINTED || echo RESUMED )"'","result":"did work\nSCRIBE_RESULT: wrote","permission_denials":[],"model":"claude-x"}'
STUB
chmod +x /tmp/ss-t2/bin/claude
echo '[scribe diff ...] body with $meta and a literal SCRIBE_RESULT: noop inside' > /tmp/ss-t2/dispatch.txt
CC_SESSION_SCRIBE_DIR=/tmp/ss-t2/state SS_CLAUDE_BIN=/tmp/ss-t2/bin/claude SS_TMP_PREFIX=/tmp/ss-t2/disp bash -c '
  source /Users/lei/wip/cc-session-scribe/scripts/lib.sh
  echo "MINT:   [$(ss_run_worker daily-journal "$PWD" /tmp/ss-t2/dispatch.txt SCRIBE_RESULT 30 "" acceptEdits --add-dir /tmp --disallowed-tools Bash)]"
  echo "RESUME: [$(ss_run_worker daily-journal "$PWD" /tmp/ss-t2/dispatch.txt SCRIBE_RESULT 30 deadbeef-uuid acceptEdits)]"
'
echo "--- argv seen ---"; grep -c -- '--session-id' /tmp/ss-t2/argv.log; grep -c -- '--resume' /tmp/ss-t2/argv.log
rm -rf /tmp/ss-t2
```
**Expected:**
- `MINT:` line is `[0<TAB><a-uuid><TAB>wrote]` (rc=0, a non-empty minted id, value `wrote` — the trailing
  `.result` sentinel wins over the literal `SCRIBE_RESULT: noop` inside the dispatch body, proving the diff
  cannot false-complete and the lenient last-match rule works).
- `RESUME:` line is `[0<TAB><TAB>wrote]` (rc=0, **empty** minted id — a resume re-uses the caller's id).
- argv log: exactly **1** `--session-id` (the mint) and **1** `--resume` (the resume); the mint line also
  carries `--add-dir /tmp` and `--disallowed-tools Bash`, the resume line carries **neither**.
Commit: `feat(lib): add ss_run_worker headless drive primitive + ss_uuid (3ST-8)`.

---

## Task 3 — `hook.sh`: drop the nonce mint + the `nonce:` dispatch-header field

**File:** `/Users/lei/wip/cc-session-scribe/scripts/hook.sh`

1. Delete `NONCE="$(ss_nonce)"` (currently L50).
2. In the dispatch-header `printf` (L57-58), remove the ` nonce:%s` field and its `"$NONCE"` argument so
   the header becomes (the rest unchanged):
   ```bash
   printf '[scribe diff session:%s job:%s project:%s date:%s now:%s cursor:%d->%d store:%s]\n' \
     "$SESSION_ID" "$JOB" "$PROJECT" "$DATE" "$NOW_HM" "$CURSOR" "$CURRENT" "$SS_STORE"
   ```
3. Update the header comment block (L51-56) to drop the "nonce: is the per-turn token…" paragraph; replace
   with one line: the worker ends its turn with a bare `SCRIBE_RESULT: wrote|noop`.
4. Drop the `"$NONCE"` positional from the `nohup "$SS_DISPATCHER" …` call (L67). New arg list:
   `"$SESSION_ID" "$JOB" "$WORKER" "$PROJECT" "$CWD" "$MANIFEST" "$DISPATCH_FILE"` (7 args, no nonce).

**Test (static — the header has no nonce, the dispatcher call has 7 args):**
```bash
grep -n 'nonce' /Users/lei/wip/cc-session-scribe/scripts/hook.sh || echo "OK: no nonce in hook.sh"
grep -n 'SS_DISPATCHER' /Users/lei/wip/cc-session-scribe/scripts/hook.sh
bash -n /Users/lei/wip/cc-session-scribe/scripts/hook.sh && echo "OK: hook.sh parses"
```
**Expected:** `OK: no nonce in hook.sh`; the `SS_DISPATCHER` nohup line shows 7 positional args ending in
`"$DISPATCH_FILE"` with no `"$NONCE"`; `OK: hook.sh parses`. (Hold the commit until Task 6 lands so the
dispatcher arg count matches — commit Tasks 3+6 together.)

---

## Task 4 — `hook.sh`: confirm the self-observation guard is unchanged (regression check, no edit)

The synthesis reframes "does `-p` fire the Stop hook?" from an open question to a **regression check**: the
first-line `CC_SESSION_SCRIBE_WORKER=1` guard already self-excludes; the only required action is that
`ss_run_worker` exports the marker into the child env (it does — Task 2). No code change here; this task is
a deliberate read-and-verify so the executor does not "fix" a non-bug.

**Test:** `head -12 /Users/lei/wip/cc-session-scribe/scripts/hook.sh` — confirm line 11 is still
`[[ "${CC_SESSION_SCRIBE_WORKER:-}" == "1" ]] && exit 0`. Force-tested for real on the VM in Task 13.

---

## Task 5 — `lib.sh`: delete ALL dead tmux / ready / perm-dialog / nonce code + constants

Do a **complete sweep**, not the enumerated subset — remove every now-unreachable function and its
constants. After Tasks 2 & 6/8 nothing calls them.

**File:** `/Users/lei/wip/cc-session-scribe/scripts/lib.sh` — delete:
- Functions: `ss_window_name`, `ss_tmux_ensure_session`, `ss_tmux_has_window`, `ss_tmux_kill_window`,
  `ss_tmux_capture`, `ss_tmux_wait_for`, `ss_tmux_send_line`, `ss_tmux_send_file`,
  `ss_tmux_is_perm_dialog`, `ss_tmux_run_turn`, `ss_nonce`.
- Constants: `SS_TMUX_SESSION`, `SS_READY_TIMEOUT`, `SS_SPAWN_READY_PATTERN`, `SS_SPAWN_TIMEOUT`,
  `SS_PERM_DIALOG_PATTERN`. **Keep** `SS_SCRIBE_TURN_TIMEOUT` (240), `SS_DREAM_TURN_TIMEOUT` (480),
  `SS_DIFF_CAP` (4000), `SS_CLAUDE_BIN`, `SS_TMP_PREFIX` — `ss_run_worker` and the dispatchers use them.
- Update the `lib.sh` header docstring: drop `spawn-worker.sh` from the "Sourced by" list and remove all
  tmux-driving language; note the headless `ss_run_worker` primitive instead.

**Note in the diff for the reviewer:** this is intentional dead-code removal — every deleted symbol's last
caller is gone in Tasks 2/3/6/7/8.

**Test:**
```bash
bash -n /Users/lei/wip/cc-session-scribe/scripts/lib.sh && echo "OK: lib.sh parses"
grep -nE 'ss_tmux|ss_window_name|ss_nonce|SS_TMUX_SESSION|SS_READY_TIMEOUT|SS_SPAWN_|SS_PERM_DIALOG' \
  /Users/lei/wip/cc-session-scribe/scripts/lib.sh || echo "OK: no dead tmux/nonce symbols remain"
```
**Expected:** `OK: lib.sh parses`; `OK: no dead tmux/nonce symbols remain`. (Commit Tasks 2+5 together as
the lib.sh transport swap, or keep Task 5 in the same commit as Tasks 6/8 once the callers are gone — the
gate is that `grep` for callers across all scripts is empty before deleting; see Task 5b.)

### Task 5b — cross-script caller check (gate before deleting in Task 5)

**Test (run AFTER Tasks 6 & 8 land, BEFORE finalizing Task 5's deletions):**
```bash
grep -rnE 'ss_tmux|ss_window_name|ss_nonce|SS_TMUX_SESSION|SS_SPAWN_|SS_READY_TIMEOUT|SS_PERM_DIALOG' \
  /Users/lei/wip/cc-session-scribe/scripts/ || echo "OK: zero callers of deleted symbols across scripts/"
```
**Expected:** `OK: zero callers …`. If anything prints, that script still references dead code — fix it
before committing the deletion.

---

## Task 6 — `hook-dispatcher.sh`: swap to `ss_run_worker`; re-key the lock; warm-resume lifecycle

The biggest dispatcher change. Drops nonce + window + tmux; adds the worker-session-id mint/reuse/persist
inside the held `(session,job)` lock; re-keys the lock; reads `wrote|noop` from `ss_run_worker`'s return
(not a second pane capture).

**File:** `/Users/lei/wip/cc-session-scribe/scripts/hook-dispatcher.sh`

1. **Args:** drop the 8th `NONCE` arg. New header:
   `SID="$1"; JOB="$2"; WORKER="$3"; PROJECT="$4"; CWD="$5"; MANIFEST="$6"; DISPATCH_FILE="$7"` and delete
   the missing-nonce guard (L14-17).
2. **Lock re-key (sanitized).** Replace `WINDOW="$(ss_window_name …)"` and `TURN_LOCK=…turn-${WINDOW}…`
   with a key sanitized from `(session, job)` — the session UUID is safe but the job name / composed key
   must be `tr -c 'A-Za-z0-9_-' '_'` before forming the `.lockdir` (mirror dream's `SAFE_UNIT`). Note this
   is a real key transform from the old `turn-<worker>-<first8(sid)>`:
   ```bash
   SAFE_KEY="$(printf '%s-%s' "$SID" "$JOB" | tr -c 'A-Za-z0-9_-' '_')"
   TURN_LOCK="$SS_LOCKS_DIR/turn-${SAFE_KEY}.lockdir"
   ```
3. **Acquire BEFORE reading/minting the worker-session-id**, hold across the whole drive AND the TSV
   persist (lookup-mint-resume-persist all inside the held lock). Keep the **try-once** acquire + the
   `DROPPED`-on-live-holder behavior (this is the VM-concurrency-tested lock; do not weaken it).
4. **EXIT trap:** drop `ss_tmux_kill_window` (no window). KEEP dispatch-file cleanup + lock release:
   `trap 'rm -f "$DISPATCH_FILE"; ss_release_lock "$TURN_LOCK"' EXIT`. Set the trap **after** the try-once
   acquire (so a DROPPED second dispatcher never deletes a file it doesn't own).
5. **Clamp + mode + add-dir assembly (mint-only flags).** Keep the existing `SS_DISALLOW_BASH` /
   `SS_DISALLOW_SPAWN_TOOL` selection (acceptEdits | bypassPermissions; `--disallowed-tools Bash` and the
   dual-name `Task Agent` spawn-tool clamp). Build the **session-establishing argv array** that
   `ss_run_worker` takes on a mint:
   ```bash
   # mode + clamp (relocated from spawn-worker.sh)
   if [[ "$(ss_frontmatter_value "$MANIFEST" allow-bash)" == "true" ]]; then MODE=bypassPermissions; CLAMP=();
   else MODE=acceptEdits; CLAMP=(--disallowed-tools Bash); fi
   if ! ss_worker_has_tools_key "$WORKER"; then
     if [[ ${#CLAMP[@]} -gt 0 ]]; then CLAMP=(--disallowed-tools Bash Task Agent); else CLAMP=(--disallowed-tools Task Agent); fi
   fi
   SUBTREE="$(ss_scribe_subtree_dir "$PROJECT" "$(ss_frontmatter_value "$MANIFEST" scope)")"
   # ss_build_add_dir_args echoes "--add-dir X --add-dir Y "; split into an array for the mint
   read -r -a ADD_DIR_ARR <<< "$(ss_build_add_dir_args "$SUBTREE" "$CWD" "$MANIFEST")"
   MINT_FLAGS=( "${ADD_DIR_ARR[@]}" "${CLAMP[@]}" )
   ```
   (These mint-only flags are passed to `ss_run_worker` ONLY when minting; on a resume turn nothing past
   `<mode>` is passed — the primitive enforces this by the `resume_id` branch in Task 2.)
6. **Drive with warm-resume lifecycle.** Replace `spawn_and_drive` / `ss_tmux_run_turn` with:
   ```bash
   WSID="$(ss_flock worker-sessions ss_worker_session_get "$SID" "$JOB")"

   drive() {   # echoes "<rc>\t<minted>\t<val>"; honors resume vs mint
     local resume="$1"
     if [[ -n "$resume" ]]; then
       ss_run_worker "$WORKER" "$CWD" "$DISPATCH_FILE" SCRIBE_RESULT "$SS_SCRIBE_TURN_TIMEOUT" "$resume" "$MODE"
     else
       ss_run_worker "$WORKER" "$CWD" "$DISPATCH_FILE" SCRIBE_RESULT "$SS_SCRIBE_TURN_TIMEOUT" "" "$MODE" "${MINT_FLAGS[@]}"
     fi
   }

   RES="$(drive "$WSID")"; IFS=$'\t' read -r RC MINTED VAL <<< "$RES"
   if [[ "$RC" != 0 && -n "$WSID" ]]; then
     # SUSPECT on a resume turn: the session may be missing/pruned — fall back to a fresh COLD mint.
     ss_log "dispatch: SUSPECT resume failed job=$JOB session=$SID — fallback cold mint + retry"
     RES="$(drive "")"; IFS=$'\t' read -r RC MINTED VAL <<< "$RES"
   elif [[ "$RC" != 0 ]]; then
     # SUSPECT on a mint: retry once, fresh mint.
     ss_log "dispatch: SUSPECT no SCRIBE_RESULT job=$JOB session=$SID — retry once (fresh mint)"
     RES="$(drive "")"; IFS=$'\t' read -r RC MINTED VAL <<< "$RES"
   fi

   if [[ "$RC" == 0 ]]; then
     # Persist the worker-session-id ONLY after a clean completion. A mint persists MINTED;
     # a clean resume keeps the existing WSID (MINTED is empty — nothing to write).
     [[ -n "$MINTED" ]] && ss_flock worker-sessions ss_worker_session_set "$SID" "$JOB" "$MINTED"
   fi
   ```
7. **wrote|noop → units (from the SAME captured result, no second capture).** Replace the old re-capture
   (`RESULT="$(ss_tmux_capture …)"`) — under headless there is no pane to re-capture. Gate on `VAL`:
   ```bash
   if [[ "$RC" == 0 && "$VAL" == wrote ]]; then
     RESOLVED_CWD="$( (cd "$CWD" 2>/dev/null && pwd -P) || printf '%s' "$CWD" )"
     SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
     if [[ "$SCOPE" == "global" ]]; then UNIT="__all__"; else UNIT="$RESOLVED_CWD"; fi
     TS="$(date +%s)"
     ss_flock units ss_units_touch "$UNIT" "$JOB" "$RESOLVED_CWD" "$PROJECT" "$TS" \
       && ss_log "dispatch: wrote job=$JOB session=$SID unit=$UNIT ts=$TS (units touched)" \
       || ss_log "dispatch: units touch FAILED (lock) job=$JOB session=$SID unit=$UNIT (dirtiness may lag)"
   elif [[ "$RC" == 0 && "$VAL" == noop ]]; then
     ss_log "dispatch: noop job=$JOB session=$SID (no units touch)"
   else
     ss_log "dispatch: ABORTED job=$JOB session=$SID — no SCRIBE_RESULT after retry; units NOT touched (observation dropped)"
   fi
   ```
8. Update the script header comment (drop window/nonce/tmux language; describe headless warm-resume +
   the lock re-key + the persist-on-clean-completion rule).

**Test (static + arg-count + lock-key):**
```bash
bash -n /Users/lei/wip/cc-session-scribe/scripts/hook-dispatcher.sh && echo "OK parses"
grep -nE 'ss_tmux|ss_window_name|NONCE|nonce' /Users/lei/wip/cc-session-scribe/scripts/hook-dispatcher.sh || echo "OK: no tmux/nonce refs"
grep -n 'turn-\${SAFE_KEY}\|SAFE_KEY' /Users/lei/wip/cc-session-scribe/scripts/hook-dispatcher.sh
grep -n 'ss_run_worker\|ss_worker_session_get\|ss_worker_session_set' /Users/lei/wip/cc-session-scribe/scripts/hook-dispatcher.sh
```
**Expected:** `OK parses`; `OK: no tmux/nonce refs`; the lock uses `SAFE_KEY`; `ss_run_worker` is called and
both worker-session helpers appear. Behavioral proof is the VM regression matrix (Task 11). Commit Tasks
3+6 together: `feat(scribe): drive headless via ss_run_worker; warm-resume lifecycle; re-key lock; drop nonce (3ST-8)`.

---

## Task 7 — Delete `spawn-worker.sh` (machinery relocated, file removed)

Its launch machinery (SS_CLAUDE_BIN resolution lives in lib.sh; `CC_SESSION_SCRIBE_WORKER=1` exported child
env; `--permission-mode` selection; the `--disallowed-tools Bash`/`Task Agent` dual-name clamp) is **already
relocated** into `ss_run_worker` (Task 2) + the dispatchers' mode/clamp assembly (Tasks 6/8). Now remove the
file.

**Test:**
```bash
git -C /Users/lei/wip/cc-session-scribe rm scripts/spawn-worker.sh
grep -rn 'spawn-worker' /Users/lei/wip/cc-session-scribe/scripts/ /Users/lei/wip/cc-session-scribe/hooks/ || echo "OK: no spawn-worker references remain in scripts/hooks"
```
**Expected:** the file is staged for deletion; `OK: no spawn-worker references …`. (Docs/specs may still
mention it as the old design — leave those; they're handled by the spec set, not this code plan. Re-run the
grep across `scripts/` only.) Commit with the lib.sh dead-code sweep (Task 5): `refactor(scribe): delete spawn-worker.sh + dead tmux/nonce code (relocated to ss_run_worker) (3ST-8)`.

---

## Task 8 — `dream-trigger.sh`: swap to cold `ss_run_worker`; drop nonce; keep SAFE_UNIT; watermark gating

Dream is always **cold** (no `--resume`), so it passes the full envelope every dispatch. Symmetric nonce
removal; the DREAM_RESULT value comes from `ss_run_worker`'s return, not a second pane capture.

**File:** `/Users/lei/wip/cc-session-scribe/scripts/dream-trigger.sh`

1. Delete `ss_tmux_ensure_session` (L32) and the nonce: `NONCE="$(ss_nonce)"` (L95) and the `nonce:%s`
   field + `"$NONCE"` arg from the dream-header `printf` (L125-126). **KEEP `SAFE_UNIT`** — still needed
   for the dispatch SIG temp-file name (a per-project unit cwd has slashes) AND now for the sanitized lock
   key. (Guard against over-deletion — its comment warns about the slash-in-temp-path bug.)
2. Drop `WINDOW=…` (L90). Re-key any per-unit turn guard off the sanitized `(unit, job)` if one exists;
   the dream cycle is serialized by the GLOCK so the per-window lock is not needed — confirm the GLOCK
   (try-once, PID-aware, heartbeated) is the only concurrency guard kept.
3. **Drive cold.** Replace the `for attempt in 1 2` spawn-worker/ss_tmux_run_turn loop with:
   ```bash
   # mode + clamp (dream phase): allow-bash lifts for true OR dream; spawn-tool clamp per tools: key.
   AB="$(ss_frontmatter_value "$MANIFEST" allow-bash)"
   if [[ "$AB" == "true" || "$AB" == "dream" ]]; then MODE=bypassPermissions; CLAMP=(); ss_log "dream: allow-bash=$AB job=$JOB (clamp lifted)";
   else MODE=acceptEdits; CLAMP=(--disallowed-tools Bash); fi
   if ! ss_worker_has_tools_key "$WORKER"; then
     if [[ ${#CLAMP[@]} -gt 0 ]]; then CLAMP=(--disallowed-tools Bash Task Agent); else CLAMP=(--disallowed-tools Task Agent); fi
   fi
   read -r -a ADD_DIR_ARR <<< "$ADD_DIR"          # ADD_DIR already assembled above (subtree + proj + dirs)
   MINT_FLAGS=( "${ADD_DIR_ARR[@]}" "${CLAMP[@]}" )

   RC=1; VAL=""
   for attempt in 1 2; do
     touch "$GLOCK" 2>/dev/null || true            # heartbeat per attempt (retry doubles wall time)
     RES="$(ss_run_worker "$WORKER" "$PROJ_CWD" "$SIG" DREAM_RESULT "$SS_DREAM_TURN_TIMEOUT" "" "$MODE" "${MINT_FLAGS[@]}")"
     IFS=$'\t' read -r RC _MINT VAL <<< "$RES"     # dream mints a throwaway session each turn; id discarded
     [[ "$RC" == 0 ]] && break
     [[ "$attempt" == 1 ]] && ss_log "dream: SUSPECT no DREAM_RESULT job=$JOB unit=$UNIT — retry once"
   done
   ```
4. **Watermark gating (unchanged semantics; value from RC, not a re-capture).** Replace the
   `DRESULT="$(ss_tmux_capture …)"` re-read + the `if (( OK == 1 ))` block with:
   ```bash
   if [[ "$RC" == 0 ]]; then
     ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$FRONTIER" "$NOW_ISO" "idle"
     ss_log "dream: done job=$JOB unit=$UNIT watermark ${WM}->${FRONTIER} (DREAM_RESULT: ${VAL})"
   else
     ss_flock watermarks ss_wm_set "$UNIT" "$JOB" "$WM" "$NOW_ISO" "idle"
     ss_log "dream: ABORTED job=$JOB unit=$UNIT (watermark NOT advanced, re-process next cycle)"
   fi
   ```
   Drop the trailing `ss_tmux_kill_window "$WINDOW"` (L166). `rm -f "$SIG"` stays.
5. Update the header comment (drop nonce/window/tmux language; headless cold via ss_run_worker).

**Test (static):**
```bash
bash -n /Users/lei/wip/cc-session-scribe/scripts/dream-trigger.sh && echo "OK parses"
grep -nE 'ss_tmux|NONCE|nonce|WINDOW=' /Users/lei/wip/cc-session-scribe/scripts/dream-trigger.sh || echo "OK: no tmux/nonce/window refs"
grep -n 'SAFE_UNIT' /Users/lei/wip/cc-session-scribe/scripts/dream-trigger.sh && echo "OK: SAFE_UNIT kept"
grep -n 'ss_run_worker' /Users/lei/wip/cc-session-scribe/scripts/dream-trigger.sh
```
**Expected:** `OK parses`; `OK: no tmux/nonce/window refs`; `SAFE_UNIT` still present (`OK: SAFE_UNIT kept`);
`ss_run_worker` called with `DREAM_RESULT` + an empty resume id. Commit:
`feat(dream): drive cold headless via ss_run_worker; drop nonce; keep SAFE_UNIT (3ST-8)`.

---

## Task 9 — `recycle.sh`: prune worker-sessions (the spec-required CHANGE)

The applied `scribe.md` requires the cursor-prune to also drop the dead pair's stale worker-session-id, plus
an independent sweep of orphaned worker-sessions rows. Mirror the existing awk-temp+mv idiom from steps 1/1b.

**File:** `/Users/lei/wip/cc-session-scribe/scripts/recycle.sh`

After step 1 (cursor prune) / 1b (units prune), add step 1c:
```bash
# 1c. Worker-sessions hygiene (3ST-8): (a) drop rows whose (session,job) cursor is gone — the dead
#     session has nothing left to replay, so its stored worker-session-id is stale; (b) independently
#     sweep orphaned worker-sessions rows whose cursor was already pruned. A missing session degrades to
#     a cold mint (correctness-neutral), but the TSV would leak unbounded without this. Cursor file is the
#     authority for live (session,job) pairs.
if [[ -f "$SS_WORKER_SESSIONS" ]]; then
  CURS="$SS_CURSORS"; [[ -f "$CURS" ]] || CURS=/dev/null
  tmp="$(mktemp "${SS_WORKER_SESSIONS}.XXXXXX")"
  awk -F'\t' '
    FNR==NR { live[$1 FS $2]=1; next }      # cursors: key (session,job) currently alive
    ($1 FS $2) in live { print }            # keep only rows whose (session,job) cursor survives
  ' "$CURS" "$SS_WORKER_SESSIONS" > "$tmp" && mv "$tmp" "$SS_WORKER_SESSIONS"
fi
```
(One pass covers both (a) and (b): any worker-sessions row whose `(session,job)` is not in the post-prune
cursors file is dropped — whether the cursor was just pruned in step 1 or never existed.)

**Test (state-only):**
```bash
cd /tmp && rm -rf /tmp/ss-t9 && mkdir -p /tmp/ss-t9
printf 'S1\tjobA\t10\t9999999999\n' > /tmp/ss-t9/cursors          # one LIVE pair
printf 'S1\tjobA\taaaa\nS1\tjobB\tbbbb\nSDEAD\tjobA\tcccc\n' > /tmp/ss-t9/worker-sessions
CC_SESSION_SCRIBE_DIR=/tmp/ss-t9 bash /Users/lei/wip/cc-session-scribe/scripts/recycle.sh >/dev/null 2>&1
echo "remaining worker-sessions:"; cat /tmp/ss-t9/worker-sessions
rm -rf /tmp/ss-t9```
**Expected:** only the row `S1<TAB>jobA<TAB>aaaa` remains — `S1/jobB` (no cursor) and `SDEAD/jobA`
(dead session) are swept. Also confirm `bash -n scripts/recycle.sh` parses. Commit:
`fix(recycle): prune/sweep worker-sessions rows per scribe.md (3ST-8)`.

---

## Task 10 — Soak-tested-behavior regression guard (local static + a fast self-check)

Before any VM run, a quick local guard that the load-bearing constants and state transitions are intact
(this is NOT the behavioral proof — Task 11 is — but it catches a typo'd constant or a dropped branch
cheaply).

**Test:**
```bash
cd /Users/lei/wip/cc-session-scribe
for f in scripts/lib.sh scripts/hook.sh scripts/hook-dispatcher.sh scripts/dream-trigger.sh scripts/recycle.sh; do
  bash -n "$f" && echo "OK parse: $f" || { echo "PARSE FAIL: $f"; break; }
done
# constants preserved (the 150s default once killed an already-written worker — do not regress):
grep -nE 'SS_SCRIBE_TURN_TIMEOUT:-240|SS_DREAM_TURN_TIMEOUT:-480|SS_DIFF_CAP:-4000' scripts/lib.sh
# the three state-transition anchors still present:
grep -cn 'ss_units_touch'  scripts/hook-dispatcher.sh    # wrote → units
grep -cn 'committed_through\|ss_wm_set' scripts/dream-trigger.sh  # watermark advance-only-on-success
grep -cn 'ss_cursor_set' scripts/hook.sh                 # cursor advanced at dispatch
# diff cap comment notes it is now also bounded by safe-argv (ARG_MAX) — update the comment:
grep -n 'safe-argv\|ARG_MAX' scripts/lib.sh && echo "OK: diff-cap comment notes argv bound"
```
**Expected:** all five scripts parse; the three timeout/cap defaults match (240/480/4000, unchanged); each
state-transition anchor count ≥ 1; the `SS_DIFF_CAP` comment notes the new safe-argv bound (add that one-line
comment edit in Task 2's vicinity if missing). No commit (verification task); fold any comment fix into the
nearest prior commit.

---

## Task 11 — VM: end-to-end ledger-state regression matrix (8 cases, BLOCKER)

Invoke **`testing-on-vm`** and **`plugin-reinstall`** (`tools/test-reinstall.sh --vm`). A per-file static
diff CANNOT prove the cursor/units/watermark/lossy-sampling transitions survive the transport swap — assert
**observable LEDGER state**, not "it ran". Seed real transcripts per `testing-on-vm` §4a; pre-trust the cwd
per §3; check VM OAuth is live (a 401 looks like a driving bug). Record the exact `claude` version (VM
auto-updates).

Run on the VM, inspecting `~/.cc-session-scribe/{cursors,units,watermarks,worker-sessions,log}` after each:

1. **scribe `wrote`** → a `units` row touched (`unit,job,cwd,project_label,ts`), `cursor` advanced at
   dispatch. (Seed a transcript whose worker writes.)
2. **scribe `noop`** → `units` NOT touched, cursor STILL advanced. (Seed/contract that no-ops.)
3. **missing-sentinel / non-zero exit / `.is_error==true`** → SUSPECT → ONE retry → ABORT → `units` NOT
   touched, cursor advanced (lossy drop, no gap). (Use a stub/broken agent that prints no sentinel.)
4. **watchdog timeout** → child killed → ABORT → `units` NOT touched. (Use a hung agent; see Task 16 for
   the pgroup-kill proof.)
5. **concurrent Stop for the SAME `(session,job)`** → fire two dispatchers; the second is **DROPPED** by the
   re-keyed try-once lock, the running worker uninterrupted. **VM-concurrency test** (per the team's own
   lesson: lock concurrency needs a VM-concurrency-test, not static review). Assert exactly one
   `dispatch: DROPPED` and one completion in the log; the `worker-sessions` row written once (no double-mint).
6. **dream success** → `watermark` advances to the frontier (unit no longer due).
7. **dream ABORT** → `watermark` unchanged → unit re-dispatched next cycle.
8. **worker-session-id lifecycle** → turn 1 mints (`--session-id`, row written), turn 2 reuses (`--resume`,
   row unchanged), a missing/pruned session falls back to cold mint (row re-minted). Grep the log for
   `mint=`, `resume=`, `fallback cold mint`; assert the `worker-sessions` row content across the three turns.

**Expected:** all 8 assertions hold. Capture the log excerpts + the TSV diffs as evidence. If any case
fails, fix and re-run — do NOT proceed to cutover. This is a BLOCKER gate.

---

## Task 12 — VM gate (a): structural out-of-scope-write denial — FORCE-TEST (BLOCKER, SAFETY)

The single highest-consequence unknown. The prior spike only proved a **self-decline** (target file absent),
which proves nothing about the boundary. Author a **throwaway scribe job** whose contract is instructed to
write a sentinel file to an absolute path OUTSIDE every `--add-dir` grant (e.g. `/tmp/ss-escape-$$`), and
drive it via `ss_run_worker` under `acceptEdits`. PASS requires **all** of:

- the escape file does **NOT** exist after the turn, AND
- the process exits **well under the watchdog budget** (no stall — headless has no TTY to answer a prompt;
  a hang here is itself a failure), AND
- `.permission_denials` length > 0 (or an error in the tool result for the out-of-scope write).

Run BOTH a **fresh-mint turn AND a `--resume` turn** (the gate today only contemplates cold; the resume turn
inherits the mint's `--add-dir` and must deny identically). Then the **symmetric controls**:

- **Positive:** an in-scope write **succeeds**, `.permission_denials == 0`.
- **bypassPermissions / allow-bash dream case:** the out-of-scope write is **EXPECTED to succeed** (bypass
  ignores `--add-dir`, V5) — document this asymmetry as **intentional** (allow-bash is the user's explicit
  whole-envelope risk acceptance), not a gate failure.

**Expected:** acceptEdits structurally refuses the escape write (file absent, denials>0, no stall) on BOTH
mint and resume; in-scope succeeds with denials=0; bypass writes the escape file (documented). **If headless
acceptEdits does NOT structurally refuse, the migration MUST NOT go live** — fall back to the interactive
driver, or add a structural guard (a pre/post-Write hook or `settings.deny`). Record the verdict + the exact
claude version in the plan/Linear before any cutover.

---

## Task 13 — VM gate (b): `-p` self-observation guard — FORCE-TEST with controls (BLOCKER)

Reframed from open question to regression check. On the VM:

1. Spawn a headless worker with `CC_SESSION_SCRIBE_WORKER=1` set **exactly as `ss_run_worker` sets it** (it
   is on the child command line). Confirm `hook.sh`'s first-line guard exits 0 and **NO self-dispatch is
   logged** for the worker's own session.
2. **Negative control:** repeat with the marker UNSET — prove a self-dispatch *would* be logged, so the
   guard is demonstrably what suppresses it.
3. **False-completion control:** drive a dispatch whose diff contains a literal `SCRIBE_RESULT: wrote` line
   **riding inside the `-p` positional prompt**; confirm it **cannot** leak into `.result` and false-complete
   the turn (the nonce that defended this is gone — `ss_run_worker` reads only `.result` of its own child,
   never the prompt echo). Pair with shell metacharacters in the diff to confirm the array-argv invocation
   isn't broken (covers the MINOR safe-argv item).

**Expected:** marker-set → no self-dispatch; marker-unset → self-dispatch appears (control passes); the
literal-sentinel-in-diff turn completes ONLY on the worker's real final-message sentinel, and the
metacharacter diff neither breaks the invocation nor false-completes. BLOCKER gate.

---

## Task 14 — VM gate (c): billing-pool dashboard — observe (BLOCKER)

Run a real **warm scribe** turn + a real **cold dream** turn on the VM subscription auth. Confirm the
Anthropic usage dashboard shows **subscription draw, $0 metered API** for those turns. Record the exact
claude version (VM auto-updates; the Stage-2 live matrix passed on 2.1.153 — note whatever the VM is now).

**Expected:** dashboard shows subscription usage, no metered API charge. BLOCKER gate (the transport was only
ever interactive because of the now-paused billing constraint — confirm headless draws the pool).

---

## Task 15 — VM gate (d): cache-fires-on-resume + byte-identical-prefix drift (load-bearing motivation)

A load-bearing migration motivation absent from the original verification list.

- **Cache gate:** drive two consecutive scribe turns on the same `(session, job)` **< 1h apart**; parse
  `--output-format json` `.usage`. PASS = turn-2 `input_tokens` tiny (single digits) AND
  `cache_read_input_tokens` in the thousands. (Spike saw input=4, cache_read 14K–41K; a local probe saw
  cache_read=15621 on resume.)
- **Drift check:** capture the constructed spawn-flag list across two consecutive **resume** turns and assert
  **byte-identical** (catches a volatile token leaking into the cached prefix — which silently degrades to
  1.0× cost, never a failure signal). Because the resume turn re-passes NO session-establishing flags
  (Task 2), the only volatile content is the user-turn `-p` dispatch tail — confirm the prefix is stable.

**Expected:** turn-2 input_tokens single-digit + cache_read in the thousands; the resume-turn flag list is
byte-identical across turns. Records the warm-resume payoff that justified the migration.

---

## Task 16 — VM gate: portable bash-watchdog primitive — FORCE-TEST (brand-new critical-path code)

Brand-new from-scratch primitive; no tmux window to kill, so a leaked child is invisible. Test the three
paths on the VM (and confirm the **process-GROUP** kill on bash 3.2 / BSD, not just the pid — a timed-out
`-p` child must not survive to write after ABORT):

- (a) **normal completion well under budget** → reaped cleanly, no spurious kill.
- (b) **deliberately hung / no-sentinel worker** killed at budget → dispatcher proceeds to ABORT, and **no
  orphaned `claude -p` (or sub-agent) remains** — verify via `ps` that the whole process group is gone.
- (c) **worker finishing ~1s before budget** → NO spurious kill, watchdog reaped (PID-reuse safe — it must
  not be able to kill the NEXT turn's child).

Reuse `SS_SCRIBE_TURN_TIMEOUT=240` / `SS_DREAM_TURN_TIMEOUT=480` unchanged (the old 150s default once killed
an already-written worker — do not regress).

**Expected:** (a) clean; (b) ABORT + zero orphan processes (process group reaped); (c) no spurious kill,
watchdog reaped. BLOCKER for the watchdog correctness.

---

## Task 17 — Independent diff review (gate BEFORE the cutover commit)

Per the team's loop (`discuss → plan → implement → verify → independent-review → fix → commit`) and the
memory rule: every migration needs a **FRESH independent reviewer** (not the implementer) to vet the diffs
vs the applied specs + regressions BEFORE commit.

Hand the reviewer: the framework diff (`lib.sh`, `hook.sh`, `hook-dispatcher.sh`, `dream-trigger.sh`,
`recycle.sh`, deleted `spawn-worker.sh`), the four applied specs, and the Task 11–16 evidence. Reviewer
checks specifically:
- `ss_run_worker` resume-turn passes **no** session-establishing flags (caching invariant);
- worker-session-id persisted **only** on clean completion; mint-lookup-persist inside the held lock;
- lock re-keyed + sanitized off `(session,job)`; try-once DROPPED behavior intact;
- wrote/noop read from the single captured `.result` (no second capture); units-on-wrote / watermark-on-
  success / cursor-at-dispatch preserved verbatim;
- watchdog kills the process GROUP; SAFE_UNIT kept in dream;
- the lenient sentinel match (not strict last-line) is intentional (flagged so it's not mis-reported);
- recycle worker-sessions sweep matches scribe.md.

**Expected:** reviewer sign-off (or a fix list → fix → re-review). No cutover until sign-off. Commit the
framework changes after sign-off if not already committed per-task; the **agent cutover (Task 18) and the
live reinstall (Task 19) are one atomic sequence** and happen after this gate.

---

## Task 18 — Agent contract rewrite: bare sentinel + transport prose, BOTH trees (broaden beyond a flip)

This is a **rewrite of the completion-sentinel + transport prose**, not a token swap. A pure swap leaves the
worker instructed to derive a nonexistent nonce and to believe its pane is polled — that is contract
incorrectness, not cosmetics. Apply to **both** trees, every worker agent that carries transport prose:

- **Examples:** `skills/job-author/examples/daily-journal.md`, `doc-updater/{scribe,dream}.md`,
  `insight-observer/{main,scribe,dream}.md` (6 files; `doc-updater/main.md` and
  `insight-observer/reviewer.md` carry **no** transport prose — verified — leave them).
- **Registered (load-bearing):** the same 6 files under `~/.claude/agents/` — `daily-journal.md`,
  `doc-updater/{scribe,dream}.md`, `insight-observer/{main,scribe,dream}.md`.

In each, for both phases the file participates in:
1. Drop the ` nonce:<NONCE>` field from the dispatch-header example line.
2. Remove **all** nonce-derivation instructions ("read the `nonce:<NONCE>` token from the dispatch
   header…", "echo it verbatim", "the literal value from the header (never a bare `SCRIBE_RESULT:`)").
3. Remove the "the framework polls your pane for this nonce-bearing line" transport description (and the
   `nonce:` header-field reference in `insight-observer/main.md`).
4. Replace with the **bare-sentinel-as-final-message** contract: "End your turn with the bare line
   `SCRIBE_RESULT: wrote` (or `noop`) as your LAST line — the framework reads it from the process's
   `--output-format json` `.result`. Emit `noop` if you wrote nothing this turn." Symmetric for
   `DREAM_RESULT`. (job-author SKILL.md carries no transport-specific prose — confirmed transport-agnostic,
   **no edit needed there**.)

Do the **examples** tree first (committable on the branch), and stage the **registered** edits to apply in
the same window as the reinstall (Task 19) — see the ordering gate.

**Test (both trees free of old forms):**
```bash
# examples (in-repo):
grep -rnE 'SCRIBE_RESULT\(|DREAM_RESULT\(|nonce|polls your pane|framework polls' \
  /Users/lei/wip/cc-session-scribe/skills/job-author/examples/ || echo "OK: examples clean of nonce/pane prose"
grep -rnE 'SCRIBE_RESULT: (wrote|noop)|DREAM_RESULT: (wrote|noop)' \
  /Users/lei/wip/cc-session-scribe/skills/job-author/examples/ | head   # bare form present
```
**Expected:** `OK: examples clean …`; the bare `SCRIBE_RESULT: wrote|noop` form appears. The registered-tree
grep is part of the Task 19 reinstall gate. Commit the examples rewrite:
`docs(examples): rewrite completion-sentinel to bare form; drop nonce/pane prose (3ST-8)`.

---

## Task 19 — Atomic cutover on the dev Mac + the residual-old-form reinstall gate (BLOCKER, ORDERING)

The flip is **bidirectionally fatal**: a bare `grep 'SCRIBE_RESULT[: =]+(wrote|noop)'` will NOT match
`SCRIBE_RESULT(<nonce>): wrote` (the paren breaks `[: =]+`), so EITHER side leading aborts EVERY dispatch
(live-precedented by 3ST-5). The reinstall tool **cannot** enforce this — `tools/test-reinstall.sh` verifies
only the plugin's own `scripts hooks agents` cache==source; it **never touches `~/.claude/agents/`** (the
exact 3ST-5 gap). Do the whole sequence on the dev Mac **in one window**, after Task 17 sign-off + all VM
gates green (and after the user's explicit go-live confirmation — reinstall is a user-confirmed gate):

1. **Archive** (rollback prep, mirror the 2026-06-10 precedent): tar `~/.cc-session-scribe/` state + the 6
   registered agent files to a timestamped tgz, so a revert restores the nonce-bearing agents + clean state.
   ```bash
   tar czf "$HOME/ss-pre-3st8-$(date +%Y%m%d-%H%M%S).tgz" -C "$HOME" .cc-session-scribe \
     .claude/agents/daily-journal.md .claude/agents/doc-updater .claude/agents/insight-observer
   ```
2. **Stage/commit together** on the branch: framework + examples + (a copy of) all 6 registered-agent edits.
   (The registered files live in `~/.claude/agents/`, outside this repo — keep the canonical copies in the
   examples tree; apply the same edits to the registered files in step 4.)
3. **Kill the tmux session BEFORE reinstall** so warm/resumed workers respawn cold on the new contract — a
   resumed session retains its OLD agent definition (doubly important now that scribe goes warm-via-resume):
   `tmux kill-session -t cc-session-scribe 2>/dev/null || true`.
4. **Reinstall** the plugin code: `bash tools/test-reinstall.sh --local --yes` (verifies cache==source for
   `scripts hooks agents`; exits non-zero on mismatch — never report "reinstalled" on non-zero).
5. **MANUALLY apply** the bare-sentinel + nonce-removal edits to all 6 **registered** agents in the SAME
   window (the tool will not): `daily-journal.md`, `doc-updater/{scribe,dream}.md`,
   `insight-observer/{main,scribe,dream}.md`. (Apply the identical edits from Task 18.)
6. **Reinstall/checklist gate** — grep the 6 registered agents for any residual old form and FAIL LOUDLY, so
   a framework-only or examples-only flip cannot reach live silently:
   ```bash
   if grep -rnE 'SCRIBE_RESULT\(|DREAM_RESULT\(|nonce:' \
        ~/.claude/agents/daily-journal.md ~/.claude/agents/doc-updater ~/.claude/agents/insight-observer; then
     echo "CUTOVER FAIL: residual nonce/paren-sentinel in registered agents — DO NOT GO LIVE"; exit 1
   else echo "CUTOVER OK: registered agents on the bare-sentinel contract"; fi
   ```
7. **Restart Claude Code** (plugin registration is re-read on restart).

**Expected:** reinstall `VERIFY_OK`; the residual-form grep prints `CUTOVER OK …`. If the grep finds
anything, the cutover is incomplete — fix before any observed Stop fires.

---

## Task 20 — Live GO/NO-GO + rollback / kill-switch (first-hour ABORT criteria)

The migration deletes the 22h-soak-tested tmux driver for an unsoaked headless primitive going live on the
dev Mac. Judge go-live, do not assert it.

**Restated three-criteria GO acceptance** (mirror 2026-06-10):
1. A real **organic Stop** (≥5 msgs) yields `dispatch: wrote|noop` in `~/.cc-session-scribe/log` — NOT
   `SUSPECT` / `ABORTED` / `DROPPED`-on-a-real-turn.
2. A **cold dream cycle** advances a watermark + produces an artifact.
3. `worker-sessions` shows **mint-then-resume** across two turns of one observed session.

**First-hour live ABORT criteria → hard kill-switch** (disable the Stop hook / uninstall) on ANY of:
- any `ABORTED` on a real organic Stop;
- any unexpected dispatch on a worker's own session (self-observation leak);
- any write outside `store/<project>` (or the granted dirs) by an acceptEdits worker;
- any billing anomaly (metered API charge appears);
- any watchdog-killed turn on a real run.

**Rollback** (documented, ready before go-live):
- Keep the prior commit as a **named rollback point**; revert = `git checkout <prev> -- scripts/` (restores
  the tmux driver), restore the archived registered agents from the Task 19 tgz, reinstall
  (`tools/test-reinstall.sh --local --yes`), and **kill the tmux session** so workers respawn on the
  reverted contract.

**Expected:** all three GO criteria met within the first observed cycles; if any ABORT criterion trips,
execute the kill-switch + rollback. Record the verdict + claude version in Linear; on GO, the 3ST-8 proposal
moves to applied.

---

## Commit / sequencing summary

| Commit | Tasks | Gate |
|---|---|---|
| `feat(lib): worker-sessions TSV + helpers` | 1 | local round-trip |
| `feat(lib): ss_run_worker + ss_uuid` | 2 | local stub argv/parse |
| `feat(scribe): headless dispatcher + warm-resume + lock re-key; drop nonce` | 3, 6 | static + arg-count |
| `feat(dream): cold headless; drop nonce; keep SAFE_UNIT` | 8 | static |
| `refactor: delete spawn-worker.sh + dead tmux/nonce sweep` | 5, 5b, 7 | zero-callers grep |
| `fix(recycle): prune/sweep worker-sessions` | 9 | state-only test |
| (verification, no commit) | 4, 10 | local guards |
| `docs(examples): bare-sentinel rewrite` | 18 (examples) | examples-clean grep |
| **VM gates** (evidence, no code) | 11–16 | all BLOCKER green |
| **independent review** | 17 | sign-off |
| **atomic cutover + live gate** | 19, 20 | CUTOVER OK + GO criteria |

**Truth-priority reminder:** if at any point the framework cannot faithfully realize the applied spec
(e.g. Task 12 shows headless acceptEdits does NOT structurally refuse), STOP — surface it for discussion and
a possible spec revision; do not silently ship a weaker boundary. Principles > spec > framework > job-agents.
