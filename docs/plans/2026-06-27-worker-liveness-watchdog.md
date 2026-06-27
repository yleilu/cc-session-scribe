---
title: "Worker liveness watchdog + outcome classification + cancel/retry — implementation plan (3ST-11)"
created: 2026-06-27T11:00:00+08:00
tags: [cc-session-scribe, plan, 3ST-11, framework, resilience]
type: plan
---

# Worker Liveness Watchdog + Outcome Classification + Cancel/Retry — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `superpowers:subagent-driven-development` (or `superpowers:executing-plans`) to run this task-by-task. Steps use checkbox (`- [ ]`) tracking. This repo's execution discipline is **`spec-driven-change`** (principles > spec > framework > job-agents; change top-down, review each script diff) under the **`proposal`** governance (this is **3ST-11**). Plans/code land on the `linear issue start 3ST-11` branch; **commits need explicit human approval** (`/commit`); **all worker testing runs on the VM, never the dev Mac**.

**Goal:** Replace `ss_run_worker`'s fixed wall-clock watchdog with an idle/progress watchdog (kill on no-progress, not total-elapsed) plus outcome classification and class-gated cancel/retry — so slow-but-working turns finish, hangs and API non-response die fast and retry, and every turn logs *why* it ended.

**Architecture:** All changes live in the shared drive primitive `scripts/lib.sh` (`ss_run_worker`) plus its two callers (`hook-dispatcher.sh`, `dream-trigger.sh`). The worker is driven with `claude -p --output-format stream-json --verbose --include-partial-messages`; its stdout is piped through a tiny **discard filter** that signals progress (truncates a 0-byte progress file per line → updates mtime) and retains only the final `type:result` line. A bash **watchdog** polls the progress-file mtime: idle > N → cancel (process-group kill); elapsed > hard cap → cancel. `ss_run_worker` emits a **class** (`success|genuine-error|transient-api|hang|over-budget`); the callers do **class-gated retry** (fresh-mint on hang, bounded fresh-retry on CLI-exhausted transient, abort on over-budget/genuine), replacing today's blind retry-once while **preserving** resume-fallback-to-cold-mint.

**Tech Stack:** bash 3.2 (macOS + Linux/VM; BSD-safe, no GNU-only flags, mkdir locks), `jq`, the Claude Code CLI (`claude -p`), the OCI VM harness (`tools/test-reinstall.sh --vm` + `testing-on-vm`).

---

## Source of truth

- Proposal: **Linear 3ST-11** (design decisions D1–D5, the review-hardening section, the a–i VM-spike matrix). Read it first.
- Specs to revise (Phase 1): `docs/specs/dream.md`, `docs/specs/scribe.md`, `docs/specs/overview.md`. Principles (must not violate): `docs/principles.md`.
- Code to change (Phase 2): `scripts/lib.sh` (`ss_run_worker` ~lines 281–388), `scripts/hook-dispatcher.sh` (drive/retry/persist ~99–166), `scripts/dream-trigger.sh` (drive/retry ~146–183, GLOCK heartbeat ~74/164).
- Worked reference for the *shape* of execution: `docs/plans/2026-06-23-headless-resume-code-migration.md` (the 3ST-8 plan) — same spike → spec → per-script framework → VM-verify rhythm. **Heed its lesson:** the literal code below is *intent*; the executor verifies each block (bash 3.2 `set -uo pipefail`, no `set -e`, empty-array guards, `jq` defaults).

## File structure (what changes, and why)

| File | Responsibility after this change |
|---|---|
| `scripts/lib.sh` | `ss_run_worker`: new argv (stream-json + partial msgs + **the unchanged 3ST-8 enforcement envelope**); the **discard-filter** (progress signal + retain result line); the **idle+hard-cap watchdog**; the **stream-json result parse rewrite**; emit `rc \t minted_id \t value \t class`. New env: `SS_SCRIBE_IDLE_TIMEOUT`, `SS_DREAM_IDLE_TIMEOUT`; `SS_*_TURN_TIMEOUT` **demoted to the hard cap**. |
| `scripts/hook-dispatcher.sh` | consume `class`; class-gated retry (replace blind retry-once); **preserve** resume-fallback-to-cold-mint; persist worker-session-id only on `success`. |
| `scripts/dream-trigger.sh` | consume `class`; class-gated retry; move the GLOCK `touch` heartbeat **inside** the drive wait if hard caps grow. |
| `docs/specs/{dream,scribe,overview}.md` | the liveness/classification/retry contract + the `class=` log field + the env-var semantics. |

No new files. No job-agent contract change. No principles change.

---

## Phase 0 — VM spike (de-risk; resolve the unknowns BEFORE building)

The design has load-bearing unknowns. **Do not write framework code until Phase 0 outputs are in hand.** Run everything on the VM (`tools/test-reinstall.sh --vm` to sync, then drive per `testing-on-vm`). Record outputs as a comment on 3ST-11.

### Task 0.1 — Confirm stream-json shape + the result parse (spike g)
**Files:** none (a throwaway VM script under `~/seed/` on the VM).
- [ ] **Step 1** — On the VM, run a trivial agent headless and capture the raw stream:
  ```bash
  ssh ubuntu@158.179.177.121 '~/.local/bin/claude -p "say hi then end with SCRIBE_RESULT: noop" \
    --output-format stream-json --verbose --include-partial-messages > /tmp/sj.jsonl 2>/tmp/sj.err; echo "exit=$?"'
  ```
- [ ] **Step 2** — Confirm the LAST `type:result` event carries the fields we parse:
  ```bash
  ssh ubuntu@158.179.177.121 'tail -5 /tmp/sj.jsonl | jq -c "select(.type==\"result\") | {is_error, result, session_id}"'
  ```
  Expected: one object with `is_error`, `result` (the `.result` containing the sentinel), and a recoverable `session_id` (on the result event or an earlier `system/init` event — note which).
- [ ] **Step 3** — Confirm partial deltas appear during generation (so a long answer isn't silent): `grep -c '"type":"stream_event"\|content_block_delta' /tmp/sj.jsonl` > 0.
- [ ] **Output:** the exact `jq` to extract `result/is_error/session_id`; whether `--include-partial-messages` is needed for deltas (it should be). Record on 3ST-11.

### Task 0.2 — Confirm `api_retry` surfaces + measure the CLI retry budget (spike c, h)
**Files:** none.
- [ ] **Step 1** — Force a transient error if feasible (e.g. point at a bad gateway / saturate), OR inspect docs/behaviour: confirm `{"type":"system","subtype":"api_retry",...}` lines appear in the stream on 429/529/timeout.
- [ ] **Step 2** — Note the observed retry cadence + total budget (docs: up to 10×, exp backoff, `API_TIMEOUT_MS`=600000 ≈ 600 s; 20 s no-data → retry).
- [ ] **Output:** does `api_retry` surface in `-p stream-json --verbose`? the effective max retry-window seconds (call it `CLI_RETRY_BUDGET`, ~600 s). This sets the C3 hard-cap invariant.

### Task 0.3 — Measure silent tool / sub-agent gaps → set N (spikes a, e)
**Files:** none (use real example jobs against seeded transcripts per `testing-on-vm`).
- [ ] **Step 1** — Drive a `doc-updater--dream` turn on a doc-rich seeded unit; from the stream, measure the **longest gap between consecutive lines** (the silent-tool window — `git diff`, file writes).
- [ ] **Step 2** — Drive an `insight-observer--dream` turn (spawns an **Agent sub-agent** — the worst-case silent gap); measure its longest line-gap.
- [ ] **Output:** per-phase idle threshold **N** = comfortably above the longest observed silent gap (sub-agent gap dominates dream; expect minutes). Candidate starting points to confirm: dream N ≈ longest-sub-agent-gap + margin; scribe N ≈ 60–90 s. Record the numbers.

### Task 0.4 — Measure `--include-partial-messages` /tmp volume (spike i)
**Files:** none.
- [ ] **Step 1** — Drive a long (multi-doc) `doc-updater--dream` turn capturing the **raw** stream to a file; `ls -la` the file size.
- [ ] **Step 2** — Confirm the discard-filter approach (Task 2.2) keeps only the result line (a few KB) and the progress file stays 0 bytes.
- [ ] **Output:** raw delta volume (MB) — justifies the discard-filter; confirms `/tmp` is not a concern with it.

### Task 0.5 — Settle the C3 open decision (hard cap vs CLI retry budget)
- [ ] **Decide (record on 3ST-11):** because `api_retry` counts as *alive*, a CLI stuck retsrying is bounded only by the hard cap. For correct classification the **dream hard cap (900 s) already exceeds `CLI_RETRY_BUDGET` (~600 s)** → a transient exhaustion surfaces as a `result` error → classify `transient-api` → fresh-retry. The **scribe hard cap (240 s) is below 600 s**. Choose ONE:
  - **(A)** raise scribe hard cap > `CLI_RETRY_BUDGET` (accept a scribe turn can block ~10 min under sustained overload), **or**
  - **(B) [recommended]** track a separate `api_retry_started` timestamp; if `now - api_retry_started > CLI_RETRY_BUDGET + margin` classify `transient-api (exhausted-while-waiting)` and cancel+fresh-retry — independent of the hard cap. This keeps scribe's short cap *and* a correct class.
- [ ] **Output:** the chosen option drives the watchdog logic in Task 2.3.

**Phase 0 gate:** all outputs recorded on 3ST-11. If any result invalidates the design (e.g. `api_retry` never surfaces, or `result` event lacks `is_error`), STOP and revise the proposal before Phase 1.

---

## Phase 1 — Spec (revise the contract first; `spec-driven-change` Step 1)

### Task 1.1 — `docs/specs/dream.md` + `scribe.md`: liveness/classification/retry contract
**Files:** Modify `docs/specs/dream.md` (the "Spawn & drive" + "Success/SUSPECT" bullets), `docs/specs/scribe.md` (the `ss_run_worker` driving + caching-discipline bullets).
- [ ] **Step 1** — In the driving section, replace "fixed wall-clock `SS_*_TURN_TIMEOUT`" with: **completion is bounded by an idle watchdog** (cancel on no-progress > `SS_*_IDLE_TIMEOUT`) **and a hard cap** (`SS_*_TURN_TIMEOUT`, demoted to the absolute ceiling). State the progress signal (stream-json + partial messages; `api_retry` counts as alive). State that the enforcement-envelope re-pass (3ST-8 Gate-2) is unchanged and `--include-partial-messages` joins the **constant** flag set (cache discipline).
- [ ] **Step 2** — Define the **outcome class** contract: `success | genuine-error | transient-api | hang | over-budget`, logged as `class=` (+ `reason=`). Define retry: class-gated (hang→fresh; CLI-exhausted transient→bounded fresh; over-budget/genuine→abort), layered above the CLI's internal retry; resume-fallback-to-cold-mint preserved.
- [ ] **Step 3** — `bash`-free check: `grep -n "SS_.*_TURN_TIMEOUT\|idle\|class=" docs/specs/dream.md docs/specs/scribe.md` reads coherently.
- [ ] **Step 4 — Commit** (`/commit`-gated): `docs(spec): liveness watchdog + outcome class + retry contract (3ST-11)`.

### Task 1.2 — `docs/specs/overview.md`: the `class=` log field + env vars
**Files:** Modify `docs/specs/overview.md` (Runtime state & paths / the `run:`/`dispatch:` log line description; the env-var table if present).
- [ ] **Step 1** — Document the new log fields on the `run:` line: `class=<…> reason=<…>`, and the new env: `SS_SCRIBE_IDLE_TIMEOUT`, `SS_DREAM_IDLE_TIMEOUT` (defaults from Phase 0), and the demoted meaning of `SS_*_TURN_TIMEOUT` (now the hard cap; defaults unchanged: scribe per 0.5, dream 900).
- [ ] **Step 2 — Commit** (`/commit`-gated): `docs(spec): document class= log field + idle-timeout env (3ST-11)`.

---

## Phase 2 — Framework (per `spec-driven-change` Step 2; review each script diff before commit)

### Task 2.1 — `lib.sh`: argv (add stream flags; keep the envelope)
**Files:** Modify `scripts/lib.sh` (`ss_run_worker` argv assembly ~307–319).
- [ ] **Step 1** — Change the base argv output format and add partial-messages, keeping `--permission-mode "$mode"` + `${clamp_args[@]+...}` (the 3ST-8 envelope) and the `--session-id`/`--resume` branch UNCHANGED:
  ```bash
  local argv=( "$SS_CLAUDE_BIN" -p "$prompt" --agent "$worker" \
    --output-format stream-json --verbose --include-partial-messages \
    --permission-mode "$mode" ${clamp_args[@]+"${clamp_args[@]}"} )
  # … existing --session-id <minted> | --resume <resume_id> branch unchanged …
  ```
- [ ] **Step 2** — `bash -n scripts/lib.sh` → OK. Confirm the envelope still rides EVERY turn (`grep -n 'permission-mode\|add-dir' scripts/lib.sh`).
- [ ] **Step 3** — No commit yet (continues into 2.2/2.3 — one coherent `ss_run_worker` change).

### Task 2.2 — `lib.sh`: the discard-filter (progress signal + retain result)
**Files:** Modify `scripts/lib.sh` (the run/capture block ~329–345).
- [ ] **Step 1** — Replace "capture stdout to `$out`" with: pipe worker stdout through a per-line filter that (a) truncates a 0-byte **progress** file each line (mtime = progress; no growth), (b) flags `api_retry`, (c) keeps only the final `type:result` line. Worker stderr no longer floods the shared log (I4):
  ```bash
  local prog="$out.prog" res="$out.res" retry="$out.retry"; : >"$prog"; : >"$res"; rm -f "$retry"
  # NOTE: --verbose stderr is chatty; send it to a per-turn errfile, not $SS_LOG (I4)
  ( CC_SESSION_SCRIBE_WORKER=1 ENABLE_PROMPT_CACHING_1H=1 "${argv[@]}" 2>"$out.err" \
    | while IFS= read -r line; do
        : >"$prog"                                   # progress tick (mtime only; 0 bytes)
        case "$line" in
          *'"subtype":"api_retry"'*) : >"$retry" ;;  # CLI is handling a transient error
          *'"type":"result"'*)       printf '%s' "$line" >"$res" ;;
        esac
      done ) &
  local child=$!
  ```
  *(Spike i confirms volume; if per-line truncate overhead is high, throttle to every Kth line.)*
- [ ] **Step 2** — `bash -n` OK; smoke locally is NOT allowed (dev Mac); defer behaviour check to Phase 3 VM.

### Task 2.3 — `lib.sh`: the idle + hard-cap watchdog (+ api_retry-aware) and classification
**Files:** Modify `scripts/lib.sh` (the watchdog poll loop ~344–358 and the parse ~362–387).
- [ ] **Step 1** — Replace the elapsed-only kill loop with an **idle + hard-cap** loop (uses `$prog` mtime; honours the C3 decision from 0.5):
  ```bash
  local idle="${idle_secs}" cap="${max}" t0; t0=$(date +%s)
  local last_prog; last_prog=$(stat -f %m "$prog" 2>/dev/null || echo "$t0")   # BSD stat; Linux: stat -c %Y
  while kill -0 "$child" 2>/dev/null; do
    sleep 5
    local now mtime; now=$(date +%s); mtime=$(stat -f %m "$prog" 2>/dev/null || echo "$last_prog")
    # progress within idle window? (any line, incl. api_retry, refreshes mtime → alive)
    if (( now - mtime >= idle )); then KILLCLASS=hang; break; fi
    if (( now - t0 >= cap ));      then KILLCLASS=over-budget; break; fi
    # C3 option B: a CLI stuck only emitting api_retry past CLI_RETRY_BUDGET → transient exhaustion
    if [[ -f "$retry" ]] && (( now - $(stat -f %m "$retry" 2>/dev/null || echo "$now") < idle )) \
       && (( now - t0 >= SS_CLI_RETRY_BUDGET )); then KILLCLASS=transient-api; break; fi
  done
  if [[ -n "${KILLCLASS:-}" ]]; then kill -TERM -"$child" 2>/dev/null; sleep 2; kill -KILL -"$child" 2>/dev/null; fi
  wait "$child" 2>/dev/null; local exitcode=$?
  ```
  *(`stat` form differs BSD vs Linux — provide both, pick by `uname`, per CLAUDE.md portability.)*
- [ ] **Step 2** — Rewrite the parse to read the retained **result line** (`$res`), not a single-object `$out` (C1):
  ```bash
  local is_err val sid
  if [[ -s "$res" ]]; then
    is_err=$(jq -r 'if .is_error == null then true else .is_error end' "$res" 2>/dev/null || echo true)
    sid=$(jq -r '.session_id // empty' "$res" 2>/dev/null)
    val=$(jq -r '.result // ""' "$res" 2>/dev/null | grep -oE "${token}[: =]+(wrote|noop)" | tail -1 || true)
  else is_err=true; fi
  ```
- [ ] **Step 3** — Classify + emit `rc \t minted_id \t value \t class` (caller does the retry):
  ```bash
  local class
  if   [[ -n "${KILLCLASS:-}" ]];                 then class="$KILLCLASS"
  elif [[ "$exitcode" -eq 0 && "$is_err" == false && -n "$val" ]]; then class=success
  elif [[ "$is_err" == true ]] && jq -e '.subtype? // .error? | test("rate_limit|overloaded|api_error")' "$res" >/dev/null 2>&1; then class=transient-api
  elif [[ -f "$retry" ]];                         then class=transient-api
  else class=genuine-error; fi
  local rc=0; [[ "$class" == success ]] || rc=1
  ss_log "run: exit=$exitcode is_error=${is_err} class=$class denials=… model=… session_id=${sid:0:8}"
  printf '%s\t%s\t%s\t%s\n' "$rc" "${minted_id:-}" "$val" "$class"
  ```
- [ ] **Step 4** — Add env + the per-call `idle_secs` arg threading (signature gains an idle param; callers pass per-phase). New defaults near the existing timeouts (~255–271):
  ```bash
  SS_SCRIBE_IDLE_TIMEOUT="${SS_SCRIBE_IDLE_TIMEOUT:-90}"   # from spike 0.3
  SS_DREAM_IDLE_TIMEOUT="${SS_DREAM_IDLE_TIMEOUT:-300}"    # from spike 0.3 (sub-agent gap dominates)
  SS_CLI_RETRY_BUDGET="${SS_CLI_RETRY_BUDGET:-600}"        # from spike 0.2
  # SS_*_TURN_TIMEOUT comments rewritten: now the HARD CAP, not the turn budget (S2)
  ```
- [ ] **Step 5** — `bash -n scripts/lib.sh` OK. Dispatch a **spec-compliance + code-quality review** of the `ss_run_worker` diff (fresh reviewer) before any commit; fix findings.
- [ ] **Step 6 — Commit** (`/commit`-gated): `feat(framework): idle-watchdog + outcome class + stream-json parse in ss_run_worker (3ST-11)`.

### Task 2.4 — `hook-dispatcher.sh`: consume class, class-gated retry, preserve resume-fallback
**Files:** Modify `scripts/hook-dispatcher.sh` (`parse_drive_result` + the retry/persist block ~99–166).
- [ ] **Step 1** — Extend `parse_drive_result` to also capture the 4th field `class` (param-expansion tab split, NOT `IFS=$'\t' read`, per the 3ST-8 lesson).
- [ ] **Step 2** — Replace the blind SUSPECT→retry-once with class-gated logic:
  ```bash
  case "$CLASS" in
    success)        ;;                                  # persist worker-session-id; touch units on wrote
    transient-api|hang)  drive_retry=1 ;;               # fresh-mint retry, bounded (SS_RETRY_MAX, default 2)
    over-budget|genuine-error) ss_log "dispatch: ABORTED job=$JOB session=$SID class=$CLASS"; drive_retry=0 ;;
  esac
  ```
  Retry mints fresh (drop `resume_id`); cap attempts via `SS_RETRY_MAX` (default 1–2) + a total-time guard.
- [ ] **Step 3 — Preserve resume-fallback (I1):** a `--resume` that fails with "no such session" classifies `genuine-error` from the worker, BUT the dispatcher must still cold-mint retry once (the existing missing/pruned-session self-heal). Keep that branch: `if resume_id set AND class=genuine-error AND first-attempt → retry fresh-mint`.
- [ ] **Step 4** — Persist worker-session-id ONLY on `class=success` (unchanged gate); units touched only on `wrote`.
- [ ] **Step 5** — `bash -n` OK; review the diff; **Commit** (`/commit`-gated): `feat(framework): class-gated scribe retry, resume-fallback preserved (3ST-11)`.

### Task 2.5 — `dream-trigger.sh`: consume class, class-gated retry, GLOCK heartbeat
**Files:** Modify `scripts/dream-trigger.sh` (the drive/retry ~146–183; GLOCK `touch` ~74/164).
- [ ] **Step 1** — Same `parse_drive_result` 4th-field + class-gated retry as 2.4 (dream is always cold-mint, so all retries are fresh). Watermark advances ONLY on `class=success` (unchanged).
- [ ] **Step 2 — GLOCK heartbeat (S5):** turns can now run to the (larger) hard cap; ensure the per-unit `touch "$GLOCK"` fires *inside* the drive wait if `cap > SS_LOCK_REAP_SECS` risk. Simplest: `touch "$GLOCK"` once per attempt is retained AND `ss_run_worker`'s poll loop `touch`es it each interval (pass `$GLOCK` in, or heartbeat in the caller around the call). Document the choice.
- [ ] **Step 3** — `bash -n` OK; review the diff; **Commit** (`/commit`-gated): `feat(framework): class-gated dream retry + GLOCK heartbeat (3ST-11)`.

---

## Phase 3 — VM-verify (the a–i gate matrix; `testing-on-vm`)

### Task 3.1 — Reinstall on the VM + run the gate matrix
**Files:** none (VM run).
- [ ] **Step 1** — `bash tools/test-reinstall.sh --vm` (rsync + reinstall on the VM). Pre-trust cwds; seed real transcripts (`testing-on-vm`).
- [ ] **Step 2** — Run each gate against stub/real workers and assert the `class=` + behaviour:
  - (a) stub streams steadily > dream hard cap → **FINISHES** (not killed) — *idle-watchdog lets slow work run*.
  - (b) stub goes silent (no `api_retry`) past N → killed `class=hang` → **fresh-retried**.
  - (c) stub emits `api_retry` (or forced overload) → **NOT killed** during the window; on exhaustion → `class=transient-api` → retried.
  - (d) genuine over-budget (continuous progress, no sentinel) → killed at hard cap `class=over-budget` → **no retry**.
  - (e) `insight-observer--dream` sub-agent job → the long silent sub-agent gap does **NOT** false-kill (N tuned per 0.3).
  - (f) cancel mid-`Write` → fresh retry yields a **coherent** (not doubled/corrupt) artifact (C2).
  - (g) parse: `class=success` + correct `wrote|noop` from the result event; `session_id` recovered + persisted (C1).
  - (h) scribe transient overload → class is `transient-api` (per the 0.5 decision), **not** mis-classified `over-budget` (C3).
  - (i) `/tmp` delta volume bounded by the discard-filter (I3); `$prog` stays 0 bytes.
- [ ] **Step 3** — Record the matrix result as a comment on 3ST-11. Any FAIL → fix in Phase 2 + re-run.

---

## Phase 4 — Independent review, commit, apply (governance)

### Task 4.1 — Final independent review
- [ ] Dispatch a fresh `superpowers:code-reviewer` over the whole 3ST-11 diff vs the spec + `docs/principles.md` (output-opacity, safety, the 3ST-8 envelope re-pass). Fix findings.

### Task 4.2 — Apply (proposal Workflow C)
- [ ] **Ask to apply** (human gate). On approval: squash/ff-merge the branch → `main`, delete the branch, move **3ST-11 → Done** with an apply comment (commit SHA + the VM matrix result).
- [ ] **Dev-Mac cutover** is a SEPARATE human-confirmed gate (the live reinstall) — `tools/test-reinstall.sh --local --yes` (the 3ST-10 guard runs); monitor `~/.cc-session-scribe/log` for `class=success` and absence of false `hang`/`over-budget`.

---

## Open decision carried into execution
- **C3 (Task 0.5):** scribe hard-cap vs `CLI_RETRY_BUDGET` — recommend **option B** (separate `api_retry`-exhaustion timer) so scribe keeps its short cap and still classifies correctly. Confirm with the Sponsor before Task 2.3.

## Self-review (against 3ST-11)
- **D1 liveness + parse rewrite** → Tasks 2.1, 2.2, 2.3 (+ spike 0.1). ✓
- **D2 idle N + hard cap (+ forever-progressing → over-budget)** → 2.3, spike 0.3, gates (a)(d)(e). ✓
- **D3 classification (`class=` enum + log field)** → 2.3 Step 3, Task 1.2. ✓
- **D4 cancel/retry above CLI + cancel-safety + resume-fallback** → 2.4, 2.5, gates (b)(c)(f), I1 in 2.4 Step 3. ✓
- **D5 scope + env demotion + C3 invariant** → 2.3 Step 4, 0.5, gate (h), S2 in 1.2. ✓
- **Gate-2 envelope re-pass** → 2.1 Step 1 + Step 2 check + 4.1. ✓
- **I3 delta discard / I4 stderr / S3 constant flag / S5 GLOCK** → 2.2, 2.2 Step 1 (errfile), 2.1 (constant flag), 2.5 Step 2. ✓
- **No placeholders:** spike-dependent values (N, `CLI_RETRY_BUDGET`, the `result` jq) are *parameters resolved in Phase 0*, not TODOs — each has a candidate default + a spike that confirms it. The `stat` BSD/Linux form is flagged for the executor.
