---
title: cc-session-scribe Spec — Scribe
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - scribe
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
---

# cc-session-scribe Spec — Scribe

## Requirements

### Purpose

This spec defines the mechanism of the scribe phase. On each Stop hook of an observed session, the
framework gives each due job the new transcript content and runs the warm worker of that job. The
job-agent contract, the flow and the principles are in other documents, and this spec does not
repeat them.

### Intent

1. *(proposed)* The Stop hook must return in less than 100 ms and must do the scribe work in a background process.
2. *(proposed)* The framework must never observe a session that the framework itself started.
3. *(proposed)* The gate must skip a job until its session reaches the `scribe-cadence` of that job. A skip must start no worker.
4. *(proposed)* Each due job must get only the transcript content after its own `(session, job)` cursor, up to `SS_DIFF_CAP` bytes. A cut slice must carry a visible mark.
5. *(proposed)* The scribe phase must keep exactly one worker for each `(observed session, job)` pair, and must never mix two sessions in one worker.
6. *(proposed)* A scribe worker must continue its own conversation from turn to turn and must get only the new delta. A missing worker session must cause one cold turn, never a failure.
7. *(proposed)* The framework must limit the scope of a scribe worker to its store subtree, its project cwd and its declared `dirs`, on each turn.
8. *(proposed)* The framework must never set, read or parse the location or the format of the scribe output, and must never scan the store.
9. *(proposed)* The framework must end a scribe turn only on exit 0 of its own child process, a false `.is_error` and the `SCRIBE_RESULT` sentinel as the last line of `.result`. Text in the observed transcript must never end a turn.
10. *(proposed)* The framework must mark a `(unit, job)` as dirty only when a turn completes with `SCRIBE_RESULT: wrote`.
11. *(proposed)* The scribe cursor must advance at dispatch, so that a failed or dropped turn never blocks the observation of later turns.
12. *(proposed)* Two dispatchers must never drive one `(session, job)` pair at the same time. A new dispatch must never interrupt a running turn.
13. *(proposed)* A scribe turn that makes progress must run to its end. A stalled turn must stop after the idle timeout. Each turn must stop at the hard cap.
14. *(proposed)* Each scribe turn must end in exactly one outcome class, and the framework must write that class to the log.
15. *(proposed)* The framework must retry a failed scribe turn only as its outcome class permits, and must never repeat the transient retry of the CLI.
16. *(proposed)* The scribe drive must never depend on the Claude Code version. The framework must write the version to the log on each spawn.
17. *(proposed)* The cached prompt prefix must stay byte-identical from turn to turn, and all volatile content must go in the user-turn tail.
18. *(proposed)* The recycle step must remove the scribe state of dead sessions, and stale locks, temp files and TSV lines.
19. *(proposed)* The framework must own no worker process between two scribe turns.

## Design

### Summary

Serves intents 5, 6, 8 and 9.

This doc specifies the **scribe-phase mechanism**. The job-agent contract (identification,
layouts, frontmatter, spawn clamps, write-scope, safety) lives in
[[cc-session-scribe/docs/specs/job-agent|job-agent]]; the flow in
[[cc-session-scribe/docs/core|core]]; the governing principles in
[[cc-session-scribe/docs/principles|the principles]]. This doc does **not** restate
them — only what's unique to the scribe phase.

`hook → gate → per-job warm headless worker → store`. On each Stop hook of an observed
Claude Code session, a fast bash front-end computes the transcript **diff**, applies the
**gate**, and for each due job drives a **headless `claude -p --agent` worker** — resumed
**warm** per `(observed-session, job)` via `--resume <worker-session-id>` (a fresh
`--session-id <uuid>` mints it on the first turn) — that writes the job's output and exits. The
worker continues its own conversation and receives only the new transcript **delta**, giving
genuine continuity **and** 1-hour prompt-cache reuse. Spawn flags + clamps are per the job-agent
spawn mechanism; this spec adds the front-end, diff/gate, the warm-resume lifecycle, the headless
drive primitive, and the output (the framework imposes no file layout — see Output).

### Trigger & front-end

Serves intents 1 and 2.

- Stop hook → `hook.sh` — fast (<100 ms), returns immediately, hands off to a backgrounded
  `hook-dispatcher.sh`.
- **Self-exclusion (first line):** workers are spawned with `CC_SESSION_SCRIBE_WORKER=1`;
  `hook.sh` exits early if that marker is set, so the framework's own sessions aren't
  observed (no feedback loop). Confirmed safe because Task subagents fire `SubagentStop`,
  not `Stop` (see job-agent V-notes / the M6 spike).

### Diff & gate

Serves intents 3, 4 and 11.

- **Cursor:** the `cursors` file holds a per-`(session, job)` transcript cursor. The cursor unit
  is a **JSONL line offset** (`awk NR`); each dispatch reads the new content since the cursor
  (capped at `SS_DIFF_CAP` bytes, default 4000; an over-cap slice is truncated to the cap and a
  visible `[diff truncated …]` marker is appended so the contract knows it saw a prefix, not the
  whole window), then advances it. The `<n>msg` cadence counts **user turns only** (matches the
  proven counter `ss_count_new_user_msgs`).
- **Gate:** per-job `scribe-cadence` (default `5msg`; grammar + cost stance in job-agent).
  Below threshold → skip (cheap, no worker touched). The transcript is read and parsed
  **once per dispatch** (jobs never re-read the file); each **due** job is then handed the
  slice since **its own** `(session, job)` cursor, and only that job's cursor advances.

### Per-(session × job) warm workers

Serves intents 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 18 and 19.

- **Keying:** one **warm, resumable** worker per **(observed-session, job)** — scribe is **always
  per-session** (no cross-session bleed in observation). Each dispatch resumes that pair's own
  Claude session, so the worker continues its own conversation and receives only the new transcript
  **delta**. `scope` **never changes scribe keying** (always exactly one worker per session×job);
  at scribe time it **does** select the store-subtree grant (`<store>/_global` for `scope: global`
  vs `<store>/<project>` otherwise). *Cost note:* the load is bounded by the user's working rate,
  not N·M — a human drives one session at a time; idle sessions fire no Stop (and the gate skips
  near-empty turns), so most pairs cost nothing per turn. Warm resume makes a delta turn cheaper
  still: the prior conversation is re-read from the **1-hour prompt cache** (~0.1×) and only the new
  diff is processed (see *Caching*).
- **The worker writes its CONTRACT's scribe-out from the component set:** the framework imposes
  **no** output layout. At spawn it **grants** the scope — the `<store>/<project>` subtree (or
  `<store>/_global` for a `scope: global` job), the project cwd (read-context), and the
  contract's declared `dirs` — and **hands the worker the components** — `<store>`, `<project>`,
  `<project-root>`, `<date>`, `<now>` (the dispatch time `HH:MM`, since a worker has no wall clock
  of its own — **scribe-phase only**; the dream payload carries `since_epoch`, not `<now>`),
  `<session>`, `<job>` — but where, within that grant, the worker
  writes is the **contract's** call, opaque to the framework (job-agent → *Output & write-scope*).
  `scope` **does** make one decision at scribe time — it selects which store-subtree the spawn
  grants (`<store>/_global` for `scope: global`, else `<store>/<project>`) — but it never changes
  scribe keying and the framework still dictates no partition **within** that grant. The agreed
  contract layout lives with the job — see
  [[cc-session-scribe/docs/specs/job-agent|job-agent]] → *Output & write-scope* and the fixtures
  — not here.
- **Spawn (headless, warm via `--resume`):** every qualifying signal drives the pair's worker as a
  **headless `claude -p "<dispatch>" --agent <worker> --output-format stream-json --verbose --include-partial-messages`** process the framework
  owns — **resumed warm** via `--resume <worker-session-id>`, or, on the **first** turn for the
  pair, minted with `--session-id <uuid>` (we generate the id; `.session_id` from the JSON is a
  cross-check). It is granted the **full allowlist via `--add-dir` at spawn** and **nothing
  broader** — (1) the `<store>/<project>` subtree (or `<store>/_global` for a `scope: global` job),
  formed from the `<store>` base + the `<project>` component, so the worker can reach the scribe-out
  it writes there; (2) the session's **project cwd** (read-context; omitted for `scope: global`);
  (3) the contract's declared `dirs` — plus `--disallowed-tools "Bash"`, the marker env, and
  **`ENABLE_PROMPT_CACHING_1H=1`** (all per the job-agent spawn mechanism). The framework forms
  **only** this subtree prefix; it never forms or knows the `<date>/<session>/<job>.md` leaf (that
  stays the contract's). There is **no tmux session, no window, and no send-keys** — the framework
  runs the process, captures its stdout, and the process exits when the turn is done; there is
  **nothing to kill** and no worker→window map (the per-`(session, job)` handle is the
  **worker-session-id**, below — not a derived name).
- **Worker-session-id (this doc owns it):** the per-`(session, job)` handle is a **worker session
  UUID**, persisted alongside the `cursors`/`watermarks` TSV state (see *State*). Lifecycle: **mint** a fresh UUID on the first turn and pass
  `--session-id <uuid>`; **reuse** it via `--resume <uuid>` on every subsequent turn; **fall back**
  to a cold turn (no `--resume`) and mint a new id if the session is missing or pruned — graceful
  degrade, never a break (the worst case is one cold delta turn). The id is opaque and matched
  whole, never parsed back; nothing keys off a name derived from the job/session.
- **State:** the framework persists, per `(session, job)`, the `cursors` line
  (`~/.cc-session-scribe/cursors`, TSV: one line per `(session, job)` → `cursor` + `last-run-ts`)
  and the **worker-session-id** in `~/.cc-session-scribe/worker-sessions` (TSV: one line per
  `(session, job)` → the resumable Claude session UUID — minted on the first turn, reused via
  `--resume`, re-minted on a missing-session fallback). On a **`wrote`**
  signal it also **touches the `units` ledger** (`~/.cc-session-scribe/units`) — recording the
  writing session's resolved cwd, its `project_label`, and `last_wrote_ts` against the `(unit,
  job)`. These are the only persisted scribe state; **no `.project` marker is written** (the cwd
  lives in `units`). The `cursor` is advanced to the transcript's line count **at dispatch** and is
  **not coupled** to worker success (a dropped/failed turn still moves it forward — the
  lossy-by-design contract above). `project` is re-derived from cwd each dispatch; the worker is
  resumed under its stored worker-session-id (or minted fresh on the first/fallback turn); job
  definitions are re-scanned. Atomic line rewrites under per-key `mkdir` locks
  (`~/.cc-session-scribe/locks/`) — BSD/bash-3.2 safe.
- **Driving (`ss_run_worker` — the headless drive primitive; shared by dream):** the dispatcher
  builds the **dispatch** — the existing header (date, cursor bounds, the COMPONENT SET, phase)
  **minus the `nonce:` field**, plus the transcript diff — and passes it as the **positional `-p`
  prompt** (the user-turn **tail**, after the cached prefix). It then **runs the worker headless**
  (`claude -p`, resumed via `--resume <worker-session-id>` or minted on the first turn) with
  **`--output-format stream-json --verbose --include-partial-messages`** (token-level deltas, so a
  long-but-working answer is never silent), captures the stream, and reads the outcome from the
  final `type:result` event's `.result` — the worker's final message.
  **Completion = process exit 0 AND `.is_error == false` AND the bare sentinel
  `SCRIBE_RESULT: wrote|noop` as the LAST line of `.result`** (dream reads `DREAM_RESULT: wrote|noop`
  the same way). **The sentinel IS completion:** there is **no start-gate**, **no quiescence /
  pane-checksum phase**, and **no ready-detection** — the framework matches a control line the
  **job** prints in the stdout of a process **it owns**. **No nonce:** there is no shared pane and no
  echo surface, so a diff that itself contains a literal `SCRIBE_RESULT` (e.g. observing a
  cc-session-scribe session) **cannot false-complete the turn** — the framework never reads a pane,
  only `.result` of its own child. The entire false-match class is gone, so the per-turn nonce is
  **removed entirely**. A clean exit + `.is_error==false` + the sentinel ends the turn (success);
  anything else (non-zero exit, `.is_error==true`, a watchdog cancel (`hang`/`over-budget`), or a missing sentinel) means the turn
  failed (see *Turn liveness — idle watchdog + hard cap*). The full allowlist was granted via `--add-dir`
  **at spawn**, so in-scope writes auto-approve under `acceptEdits` (no prompt); an **out-of-scope**
  write does not stall the headless worker (no interactive prompt to hang on) and is refused — so there is **no**
  runtime prompt to resolve, **no** path parsing, **no** runtime `/add-dir`, **no** runtime
  allowlist-membership logic (job-agent → *Granting*). Because
  each turn is a single resumed exchange, scribe is **lossy by design** (a sampling per-turn
  observer, not a ledger): a per-`(session, job)` turn lock — **re-keyed off the `(session, job)`
  identity, not a window name** — guards against two dispatchers driving the same pair at once. The
  dispatcher acquires the `(session, job)` turn lock before the spawn and **holds it across the whole
  drive** — from before the `claude -p` run through the JSON capture **and** the failure retry —
  releasing it in a trap on exit. A second dispatcher for the same key (a Stop firing while a turn is
  still running) attempts the lock with a **try-once** acquire; finding a **live** holder (its
  recorded PID answers `kill -0`) it logs `DROPPED` and **exits 0** without spawning — the running
  worker is never interrupted mid-turn. This is safe because the cursor is advanced **at dispatch**,
  not on worker success (the lossy contract above), so a dropped dispatch leaves no gap to close. (A
  **dead** holder PID means a crashed prior dispatcher, and the lock is reclaimed; see lib.sh's
  PID-aware lock primitive.) Contrast the dream `committed_through` watermark, which is the crash-safe
  ledger (advance-only-on-success); the scribe cursor is not.
- **Completion signal (`SCRIBE_RESULT: wrote|noop`, primary & mandatory):** the scribe worker ends
  its turn with a **bare** sentinel line `SCRIBE_RESULT: wrote|noop` (**no nonce**) as its **last
  line** — both the **primary completion signal** the framework reads from `.result` *and* its
  self-report of whether it actually produced output this turn. Emitting it is **mandatory**: it is
  what tells the framework the turn is done (there is no other completion signal). The framework
  reads the last line of `.result` (the worker's final message, from the final `type:result` event of the `--output-format stream-json` output) and matches the bare token leniently — `SCRIBE_RESULT[: =]+(wrote|noop)`. **No nonce is
  needed:** the framework reads the stdout of a process it owns, never a shared pane, so the diff
  echoing a literal `SCRIBE_RESULT` (e.g. observing a cc-session-scribe dev session) cannot
  false-complete the turn — the whole false-match class is gone. The dispatcher touches the `units`
  ledger **only on `wrote`** (a turn that wrote nothing leaves the `(unit, job)` clean — no dream
  wake-up). A **non-zero exit, `.is_error == true`, a watchdog cancel (`hang`/`over-budget`), or an
  absent sentinel** means the turn never completed on script — it is treated as **suspect**, not
  `wrote`, and assigned its outcome **class** (above). The dispatcher then does **class-gated retry**
  (above) — fresh-mint on `hang`, bounded fresh on a CLI-exhausted `transient-api`, abort on
  `over-budget`/`genuine-error` — preserving the missing-session **resume-fallback-to-cold-mint**;
  on a final miss it **ABORTS** the dispatch: it does **NOT** touch `units` (touching would
  manufacture phantom dirtiness for output that never existed) — it logs the aborted observation
  instead. This is the framework's sole dirtiness input; it reads the sentinel, never the output the
  worker wrote.
- **Turn liveness — idle watchdog + hard cap (not a fixed wall-clock budget):** the headless run is
  bounded by **two** portable bash-watchdog conditions (no GNU `timeout` dependency), not a single
  fixed elapsed budget:
  1. an **IDLE watchdog** — the turn is cancelled when there has been **no progress for longer than
     `SS_SCRIBE_IDLE_TIMEOUT`**. The **progress signal** is the stream itself: any token-level delta
     from `--output-format stream-json --verbose --include-partial-messages` is progress, and an
     `api_retry` / `rate_limit_event` event also counts as **alive** (the CLI is handling a transient
     error, not hung). A slow-but-working turn that keeps streaming therefore runs to completion; only
     a genuinely stalled turn is killed.
  2. a **HARD CAP** — `SS_SCRIBE_TURN_TIMEOUT` (default **240s**, env-tunable), **demoted** from "the
     turn budget" to the **absolute ceiling**: the turn is cancelled when total elapsed exceeds the
     cap regardless of streaming, so a worker that progresses forever (continuous output, no sentinel)
     still terminates.
  The **3ST-8 enforcement-envelope re-pass is UNCHANGED** — `--permission-mode` and the
  `--add-dir` / `--disallowed-tools` clamp ride **every** turn (mint AND resume); the new
  `--include-partial-messages` joins the **CONSTANT** flag set, so the byte-identical-prefix cache
  discipline (below) is preserved.
- **Outcome classification (`class=`):** every turn ends in exactly one **outcome class** —
  `success | genuine-error | transient-api | hang | over-budget` — logged as `class=<…>` with a
  secondary `reason=<…>`. `success` = clean exit + `.is_error == false` + the bare sentinel;
  `hang` = the idle watchdog fired (no progress past the idle timeout); `over-budget` = the hard cap
  fired (progress never stopped, but the turn never finished within the ceiling); `transient-api` =
  a `result` error after `api_retry` activity, **or** a watchdog cancel (idle or hard-cap) that fired
  **while the CLI was actively retrying a transient error** (a fresh `api_retry` event
  within the idle window; a `rate_limit_event` is normal status — it counts as *alive* but is NOT a retry signal) — the hard cap itself is unchanged; only the *class* of the cancel differs
  when a transient retry is in flight; `genuine-error` = a real failure (non-zero exit, `.is_error`
  with no transient signal, or an absent sentinel on a clean exit).
- **Class-gated retry (layered ABOVE the CLI's own internal retry):** the framework does **not**
  duplicate the CLI's transient backoff — that is the CLI's job and an `api_retry` counts as alive.
  Above it, the dispatcher retries by class: a **`hang`** retries with a **fresh mint** (the stalled
  session is abandoned); a **`transient-api`** (a cancel that fired while the CLI was actively
  retrying, or a transient `result` error) retries **fresh, bounded** by **both** a small attempt cap
  (`SS_RETRY_MAX`) **and** a wall-clock total-time guard (`SS_SCRIBE_RETRY_TOTAL`);
  **`over-budget`** and **`genuine-error`** **abort** with no
  retry. The existing **resume-fallback-to-cold-mint** is **preserved**: a `--resume` against a
  missing/pruned session degrades to one cold-mint retry exactly as before. An ABORTED scribe turn
  **does not touch `units`** (touching would manufacture phantom dirtiness); the cursor, advanced at
  dispatch, still moves forward, so that `(session, job)` is observed on the next qualifying signal
  (resumed if its session survives, else minted cold).
- **Honest cost of cancellation:** any output the worker writes **after** a cancel/abort loses its
  dirtiness signal until a **later** `wrote` on the same `(unit, job)` re-touches `units` — a
  permanent loss only if that turn held the unit's **final** write (no later turn ever re-dirties it).
  Likewise, if the dispatcher cannot take the `units` lock within its own short timeout it **drops**
  the `units` touch (the same final-write residual applies). None of these touch `units`, so none
  manufacture phantom dirtiness.
- **Lifecycle:** workers are **warm and resumable** — each dispatch resumes the pair's own Claude
  session (`--resume <worker-session-id>`) for a single exchange, then the headless process exits.
  There are **no tmux windows to kill or garbage-collect** — the framework owns no long-lived
  process between turns; a resumable session is server-side state addressed by the worker-session-id,
  and a missing/pruned session degrades to a cold mint (above). `recycle.sh` therefore reclaims **no
  windows**; it keeps only **state pruning** — a **cursor-line-prune** for **dead sessions**
  (transcript gone / long-idle ≥ 7 d — nothing left to replay), which **preserves nothing to
  replay** and drops that pair's stale **worker-session-id** with it, plus sweeping stale **temp /
  locks / TSV** lines. Dream idempotency (keyed entries overwrite) is the backstop against any replay
  duplicate.

### Output (feeds the dream phase)

Serves intents 8 and 10.

The worker writes/append its file(s) per its scribe workflow, into its granted scope (the
`<store>/<project>` subtree — or `<store>/_global` — ∪ the project cwd ∪ the contract's declared
`dirs`) — **the framework imposes no layout**; daily, hourly, or one append file is the job's
choice. By **recommended convention** (the contract's to follow, not the framework's to enforce),
a scribe leaf is named `<job>.md` so the job's own dream phase can glob and locate its output;
`job-verify` *advises* on this, it does not reject, and a contract that deviates owns the
coherence consequence. The convention is described in
[[cc-session-scribe/docs/specs/job-agent|job-agent]] (its SSOT) — this doc only references it.
The framework never parses the output format, and **never scans the store** to find dirtiness. Instead, dirtiness
flows through the **`units` registry**: on a scribe **`wrote`** signal the dispatcher touches
`~/.cc-session-scribe/units` for the `(unit, job)` — advancing its `last_wrote_ts`. That ledger
is the **sole** dirtiness source; the (cold) dream trigger reads it, never the store bytes and
never the store's directory listing. For the dream phase to process **incrementally**, the *job*
should make its output windowable by time (e.g. timestamped entries, or time-named files); the
framework only tracks the `committed_through` watermark (advanced to the consumed `last_wrote_ts`
frontier on success) and hands it to the dream-worker, which windows by the job's own layout
(see [[cc-session-scribe/docs/specs/dream|dream]]).

### Caching (1-hour, deterministic — scribe-only)

Serves intents 7 and 17.

Warm resume gives the scribe phase **1-hour prompt-cache reuse**: each delta turn re-reads the
prior conversation (system prompt + agent definition + prior turns) from cache at ~0.1× and
processes only the new diff. The discipline that keeps it firing:

- **`ENABLE_PROMPT_CACHING_1H=1` at spawn** pins the 1-hour TTL deterministically (subscription auth
  auto-selects it, but the framework sets it explicitly so it never depends on auth detection). Never
  set `FORCE_PROMPT_CACHING_5M` / `DISABLE_PROMPT_CACHING`.
- **Re-pass the enforcement envelope every turn (safety + cache).** `--permission-mode` and the
  `--add-dir` / `--disallowed-tools` clamp are re-passed **identically on every turn — mint AND
  resume**, never only on the first mint. They are **process-level enforcement, NOT stored in the
  session**: a bare `--resume` reverts to the no-deny default and an out-of-scope write SUCCEEDS, so
  the `--add-dir` write boundary (the **safety principle**) must be re-asserted every turn. Re-passing
  the **identical** flags restores the boundary *and* keeps the cache — they do not change the cached
  prompt prefix (the prompt content is already in the resumed session).
- **Byte-identical-prefix discipline.** The cached prefix — the system prompt, the agent definition,
  the prior conversation, and the re-passed (identical) spawn flags — must not change turn-to-turn.
  The stream flags `--output-format stream-json --verbose --include-partial-messages` are part of
  that **CONSTANT** re-passed flag set — passed identically on mint AND resume — so they do not
  perturb the cached prefix. **All volatile content** (the date, the cursor bounds, the diff) lives
  in the **user-turn tail** (the positional `-p` dispatch, *after* the cached prefix); with the nonce
  gone there is nothing else volatile to leak into the prefix. A drifted prefix only costs **one cold
  write** (1.0×) that turn — degradation, never breakage.
- **Refresh-on-use** keeps the entry warm for free as long as consecutive scribe turns are **< 1h
  apart** (1h is the ceiling — Anthropic offers only 5-min and 1-hour ephemeral tiers). Scribe turns
  are minutes apart, so they stay inside the window → cheap delta turns. (The cache is **server-side,
  prefix-hash-keyed, and process-independent**, and the Messages API is stateless — so a warm
  long-lived process would give **no** caching advantage over `--resume`; that is why nothing keeps
  tmux. **Dream** runs **cold**, always past the TTL — no `--resume`, no cache reliance — see
  [[cc-session-scribe/docs/specs/dream|dream]].)

### Headless transport

Serves intents 7, 9, 16 and 19.

- **No ready-detection, no tmux, no panes.** The headless transport has no pane-driving subsystem:
  no `cc-session-scribe` tmux session, no `send-keys`, no pane capture/polling, no
  `(-- INSERT --|❯ )` ready pattern, no trust-dialog false-match handling, no cksum / quiescence
  pane-watch, and no per-turn nonce. The framework runs `claude -p` and
  reads the process's `--output-format stream-json` stdout (the final `type:result` event) — there is no chrome to recognize and no shared
  surface to misread.
- **The headless drive primitive is `ss_run_worker`** (run
  `claude -p` resumed/minted, bound by the **idle + hard-cap watchdog**, capture the stream-json output, parse the bare
  sentinel from the final `type:result` event's `.result`, mint/reuse + persist the worker-session-id). It is **shared with the dream
  phase** (dream calls it cold; see [[cc-session-scribe/docs/specs/dream|dream]]).
- **Version handling** — driving is **version-INDEPENDENT**: completion is process exit + a control
  line in `.result` (a string the **job** prints), not Claude's TUI chrome, so there is **no
  known-good version gate**. The framework keeps only a plain **version LOG line** per spawn for
  diagnostics — it never gates a dispatch on the claude version.
- **Permission handling needs no driver code.** With the full allowlist granted via `--add-dir`
  **at spawn**, in-scope writes auto-approve under `acceptEdits` and an out-of-scope write **does not
  stall** the headless worker and is refused. There is **no**
  `/add-dir` relay and **no** off-script-prompt to deny at runtime.

## Acceptance criteria

- [ ] `hook.sh` returns in less than 100 ms and starts `hook-dispatcher.sh` in the background — intent 1.
- [ ] With `CC_SESSION_SCRIBE_WORKER=1` in the environment, `hook.sh` exits before it starts a dispatcher — intent 2.
- [ ] A job with `scribe-cadence: 5msg` gets no worker until its session has 5 new user turns after its cursor — intent 3.
- [ ] A slice of more than `SS_DIFF_CAP` bytes reaches the worker cut to the cap, with the `[diff truncated …]` marker at its end — intent 4.
- [ ] When two jobs are due in one dispatch, each job gets the slice after its own cursor, and only the cursor of a due job advances — intent 4.
- [ ] When one job observes two sessions, `~/.cc-session-scribe/worker-sessions` holds two different worker-session-ids for that job — intent 5.
- [ ] The second turn of a pair runs with `--resume <worker-session-id>` — intent 6.
- [ ] After the removal of the worker session of a pair, the next turn mints a new id and ends with `class=success` — intent 6.
- [ ] A worker write outside its store subtree, its project cwd and its declared `dirs` fails, on a mint turn and on a resume turn — intent 7.
- [ ] No framework script reads, lists or stats a file under `<store>` — intent 8.
- [ ] A diff that holds a literal `SCRIBE_RESULT: wrote` line does not end the turn — intent 9.
- [ ] A turn that exits 0 with no sentinel as the last line of `.result` gets a class other than `success` — intent 9.
- [ ] A turn that ends with `SCRIBE_RESULT: noop`, or that aborts, leaves `~/.cc-session-scribe/units` unchanged — intent 10.
- [ ] After a failed turn, the `cursors` line of the pair holds the transcript line count at dispatch — intent 11.
- [ ] A second dispatch for a pair with a live turn lock writes `DROPPED` to the log, exits 0 and starts no worker — intent 12.
- [ ] A worker that streams no event for longer than `SS_SCRIBE_IDLE_TIMEOUT` stops with `class=hang` — intent 13.
- [ ] A worker that streams for longer than `SS_SCRIBE_TURN_TIMEOUT` stops with `class=over-budget` — intent 13.
- [ ] Each turn writes exactly one `class=` value to the log: `success`, `genuine-error`, `transient-api`, `hang` or `over-budget` — intent 14.
- [ ] A `hang` turn retries with a fresh mint. An `over-budget` turn or a `genuine-error` turn does not retry — intent 15.
- [ ] Each spawn writes the Claude Code version to the log, and no dispatch stops because of the version — intent 16.
- [ ] A resume turn within 1 hour of the previous turn shows `cache_read` greater than 0 in the usage of its `type:result` event — intent 17.
- [ ] After `recycle.sh` runs, no `cursors` line and no `worker-sessions` line remains for a session whose transcript is gone or idle for 7 days or more — intent 18.
- [ ] After a turn ends, no `claude` process of that turn is alive — intent 19.
