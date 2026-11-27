---
title: cc-session-scribe Spec — Dream
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - dream
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
---

# cc-session-scribe Spec — Dream

## Requirements

### Purpose

This spec defines the mechanism of the dream phase. On a schedule, the framework finds the due
jobs, gives each dream worker its window of new scribe output, and runs that worker so that it
acts. Worker spawn and the headless drive primitive are in the scribe spec, and this spec adds
only the scheduler, the windowing and the act.

### Intent

1. *(proposed)* The dream trigger must start a dream cycle on a schedule, and must run a missed cycle after the host wakes.
2. *(proposed)* Two dream cycles must never run at the same time, and a crashed cycle must never block later cycles.
3. *(proposed)* A dream job must run once for each project, or once for all projects when the job declares `scope: global`.
4. *(proposed)* A `(unit, job)` must be due only when the units registry shows a scribe write after its watermark. The framework must never scan the store.
5. *(proposed)* The framework must give the dream worker its scope as components and its watermark, and must never resolve or parse the output of the job.
6. *(proposed)* A dream cycle must process only the scribe output that is new since the watermark, so that its cost does not grow with the history.
7. *(proposed)* The watermark must advance only after a successful dream turn, so that a failed cycle never strands data.
8. *(proposed)* A failure on one unit must never cause the reprocessing of a different unit.
9. *(proposed)* A job that appends output in its dream phase must write idempotently over a window, so that a re-run never duplicates an entry.
10. *(proposed)* Each dream worker must be a cold one-shot process with no resume and no persisted session ID.
11. *(proposed)* The framework must limit the scope of a dream worker to its store subtree, its project root and its declared `dirs`. A job that declares `allow-bash` for the dream phase is the only exception.
12. *(proposed)* The framework must end a dream turn only on exit 0, a false `.is_error` and the `DREAM_RESULT` sentinel as the last line of `.result`.
13. *(proposed)* A dream turn that makes progress must run to its end. A stalled turn must stop after the idle timeout. Each turn must stop at the hard cap.
14. *(proposed)* Each dream turn must end in exactly one outcome class, and the framework must write that class to the log.
15. *(proposed)* The framework must retry a failed dream turn only as its outcome class permits, and must never repeat the transient retry of the CLI.
16. *(proposed)* The framework must never stage, branch, commit or merge the result of a dream act. The user reviews it with their own git.
17. *(proposed)* Review helpers, review rounds and consensus must stay in the workflow of the job, never in the framework.
18. *(proposed)* The dream cycle must process due jobs and their units one at a time.
19. *(proposed)* A clock time in `dream-schedule` must use the local time zone of the host.

## Design

### Summary

Serves intents 1, 5, 10 and 12.

This doc specifies the **dream-phase mechanism**. Contract in
[[cc-session-scribe/docs/specs/job-agent|job-agent]]; flow in
[[cc-session-scribe/docs/core|core]]; the governing principles in
[[cc-session-scribe/docs/principles|the principles]]. Worker spawning **and the
headless drive primitive** (`ss_run_worker`) are shared with — and defined in —
[[cc-session-scribe/docs/specs/scribe|scribe]] (dream waits for the bare `DREAM_RESULT: wrote|noop`
where scribe waits for `SCRIBE_RESULT: wrote|noop`); this doc adds only the scheduler, windowing,
and act handling.

`scheduled wake → due-check → window → headless dream-worker → act`. On a schedule, a
bash dispatcher finds due jobs, windows the new scribe output, and drives a **cold headless**
`claude -p --agent <job>` dream-worker that acts on it — via the same `ss_run_worker` primitive
scribe uses (defined in [[cc-session-scribe/docs/specs/scribe|scribe]]).

### Scheduler / dispatcher

Serves intents 1, 2, 3, 4, 8 and 18.

- **`dream-trigger.sh` is the platform-agnostic cycle entry point** (due-check → window →
  spawn → watermark). On macOS **production**, a launchd **`StartInterval`** tick (fires on
  wake, so a missed slot catches up) invokes it. On **Linux / the test VM**, invoke
  `dream-trigger.sh` **directly** — that is the "forced cycle". A cross-platform installer
  (launchd on Mac / systemd-timer or cron on Linux) is **deferred to M3 / distribution**.
- **Global lock:** an `mkdir` lock at `$SS_STATE_DIR/dream.lockdir` guards the whole cycle — if a
  prior (possibly long) cycle is still running, the tick **skips** (no overlapping cycles, no
  colliding workers). The lock holder records its PID inside the lockdir; a contender **reclaims
  only if that PID is dead** (`kill -0` fails), with `SS_LOCK_REAP_SECS` (generous, e.g. `3600`) as
  a reboot / PID-reuse age ceiling. `recycle.sh` does **not** sweep this global lock — it lives one
  level above the swept `$SS_STATE_DIR/locks` dir.
- **Due-check + unit:** by default a dream worker runs **per project** — derived
  automatically, since bash already routed every scribe write by project (no `scope` needed).
  A **`scope: global`** job instead runs **once across all projects**. The unit is therefore
  the **project** (default) or **all projects** (`global`). A `(unit, job)` is **due** when the
  unit has new scribe output past its watermark. (The scheduled trigger runs **cold** — no
  session/cwd/routing context — so it reads the **units registry** (`ss_units_dirty`): the due
  candidates are the `(unit, job)` rows whose `last_wrote_ts` exceeds that `(unit, job)`'s
  `committed_through`. A `scope: global` job folds all its dirtiness to one `__all__` unit. This
  is the **sole** dirtiness source — **no store scan**: the framework never lists or stats the
  store.) Sequential for now (no concurrency knob; deferred). (A manual force-run
  command is deferred — dream runs only on its schedule for now.)
- **State** (`~/.cc-session-scribe/watermarks`, TSV): one line per **`(unit, job)`** — one per
  project (default), or a single line for a `global` job — `committed_through` (epoch-seconds
  watermark) + `last_run` (ISO) + `status` (`idle`/`running`). Per-project lines advance **independently** (a crash
  on one project doesn't reprocess others). Atomic line rewrites under `mkdir` locks. The
  `status` field is **advisory / observational only** — the global lock serializes cycles, so
  `status` self-heals on the next run (a crash leaving a stale `running` does not block).

### Windowing & watermark

Serves intents 5, 6, 7 and 9.

- The framework hands the dream-worker its scope as **components**, not a resolved output
  path: the granted `dirs` (the contract's declared read/write dirs) **unioned with the
  project-root taken from the units registry `cwd`** for a per-project unit (none for a
  `global` job) — **and that unit's `committed_through` watermark** (the `since_epoch`, last-success
  time). The **worker** then **Globs its own scribe output** by the conventional `<job>.md` leaf its
  contract uses — the recommended scribe-leaf convention (anti-self-ingest: a dream-out leaf is
  conventionally *not* named `<job>.md`, so the glob does not re-consume the dream's own prior output),
  described in [[cc-session-scribe/docs/specs/job-agent|job-agent]] (the framework requires none of
  this — a contract that deviates owns the coherence consequence) — from the store, or from the
  project / a declared `dirs` location if the contract wrote there — in whatever layout the scribe
  workflow wrote (daily/hourly/append), and windows it by `since_epoch`, processing what's **new
  since the watermark**. The framework **never parses** the user-defined output format, **never
  scans the store**, and is fully location-agnostic; windowing is the worker's job (given the
  watermark + the contract). **Window strictly:** read only what is new at/after `since_epoch` —
  do **not** re-scan the whole accumulated history each cycle; re-reading everything makes the
  per-run cost grow without bound and can exceed `SS_DREAM_TURN_TIMEOUT` on a busy unit.
- **`committed_through` advances ONLY on success** — i.e. only when the worker's bare
  `DREAM_RESULT: wrote|noop` sentinel is detected (process exit 0 + `.is_error == false` + the
  sentinel as the last line of `.result`; see *The act*) — to the
  **frontier** — the max
  `last_wrote_ts` consumed from the units registry this cycle — which **clears the unit's
  dirtiness** (`last_wrote_ts` no longer exceeds `committed_through`, so the unit is no longer
  due). It is a **dispatch-epoch clock** (framework-tracked). A crashed/interrupted cycle leaves
  it unchanged, so the unit stays dirty and the same window is re-processed next cycle — no data
  is stranded. (This is why the watermark is separate from `last_run`/`status`.)
- **Idempotency:** because a crash re-processes, an append-style job (e.g.
  daily-journal) must make its writes idempotent over a window — key entries by their
  source ISO-timestamp so a re-run overwrites rather than duplicates. (The `job-author`
  skill documents this.)

### Spawn & drive the dream-worker

Serves intents 10, 11, 12, 13 and 17.

- Per due `(unit, job)`: spawn the dream worker as a **cold headless `claude -p --agent <job>`**
  (no `--resume` — dream cycles are hours apart, always past the 1-hour cache TTL, so there is
  nothing to reuse), `--disallowed-tools "Bash"`, the marker env,
  `--output-format stream-json --verbose --include-partial-messages` — all per
  the job-agent spawn mechanism — passing the **dream dispatch** (the header — **no nonce** — plus the
  watermark) as the **positional `-p` prompt**, and **driving the turn with the shared
  `ss_run_worker` primitive** (defined in [[cc-session-scribe/docs/specs/scribe|scribe]]): run the
  worker, capture its stream, and read the **bare** `DREAM_RESULT: wrote|noop` completion
  sentinel as the **last line of `.result`** (the worker's final message, from the final `type:result`
  event of `--output-format stream-json --verbose --include-partial-messages`), bounded by an **IDLE
  watchdog** (cancel on no-progress > `SS_DREAM_IDLE_TIMEOUT`) **and a HARD CAP**
  (`SS_DREAM_TURN_TIMEOUT`, demoted to the absolute ceiling) — a portable bash-watchdog with no GNU
  `timeout` dependency. The **progress signal** is the stream: any token-level delta is progress, and
  an `api_retry` / `rate_limit_event` event counts as **alive** (the CLI is handling a transient
  error). A slow-but-working dream act (e.g. a long sub-agent gap) therefore runs to completion; only a
  stalled turn is killed. Completion is **process exit 0 AND `.is_error == false` AND the sentinel
  present** — there is no shared pane, no start-gate, no pane-quiescence phase, and no nonce (the
  headless transport reads the stdout of a process the framework owns, so the entire shared-pane
  false-match class disappears). The enforcement-envelope re-pass (3ST-8 Gate-2) is **UNCHANGED** and
  `--include-partial-messages` joins the **CONSTANT** flag set (byte-identical-prefix cache discipline;
  see [[cc-session-scribe/docs/specs/scribe|scribe]] → *Caching*). Any
  off-script permission prompt is denied by the worker's own `--permission-mode` /
  `--disallowed-tools` envelope, not a pane driver. The worker is spawned with **`--add-dir` over the full
  allowlist AT SPAWN**, and NOTHING broader — the **`<store>/<project>` subtree** (formed from
  the `<store>` base + the `<project>` component; or **`<store>/_global`** for a `scope: global`
  job) **unioned with the project-root taken from the units registry `cwd`** (so e.g.
  daily-journal's dream writes `<project-root>/daily-journal/<date>.md` into the project's own repo;
  a `global` job gets no single project dir) **unioned with the contract's declared `dirs:`**
  (`<project>` resolved to *this* project). The
  store subtree is essential: the dream worker **reads** its scribe output under
  `<store>/<project>/...` and writes store-bound dream-out there, so without it the worker
  cannot reach its own I/O. Granting the `<store>/<project>` prefix is principle-compliant — a
  scope formed from components the framework already knows (store base + project label), never
  the `<date>/<session>/<job>.md` leaf, and tighter than granting the whole `<store>` root (no
  cross-project reach). The granted scope is **components** the framework hands over
  (store subtree + project-root + declared `dirs`), never a framework-resolved output path.
  Safe-write workers run `acceptEdits` so in-scope
  writes don't prompt (the store lives **outside `~/.claude`**, which `claude` write-protects
  regardless of mode); an **`allow-bash` dream spawn (e.g. doc-updater, insight-observer) runs
  `bypassPermissions`** and is unconfined by `--add-dir` (under `allow-bash: dream` their scribe
  worker stays `acceptEdits` + Bash-clamped). For `acceptEdits` workers the driver's
  only runtime job is to **deny** any permission prompt that appears (a truly out-of-allowlist,
  off-script write) so the worker doesn't stall — see Write-scope in
  [[cc-session-scribe/docs/specs/job-agent|job-agent]].
- **Cold, fresh per dispatch:** every dream worker is a **one-shot headless process** that exits
  when its turn ends — there is no persisted worker session-id and no `--resume` (unlike scribe,
  which resumes a warm session per `(observed-session, job)`). Dream cycles are hours apart, always
  past the 1-hour cache TTL, so there is nothing to reuse anyway.
- **Helpers are the worker's own workflow.** A reviewer / review rounds / consensus are the
  *job's* design, orchestrated by the (top-level) dream-worker via the `Agent` tool — not
  framework machinery. See job-agent → *Beyond the minimum*.

### The act

Serves intents 7, 12, 13, 14, 15 and 16.

- The worker analyzes the window and acts per its dream workflow (analyze → act) — write a
  report, edit specific docs, edit `~/.claude`, propose a change — **within its `--add-dir`
  scope**. A report is one kind of act, not a required output. (What an act *is* — and any
  git review — is the job's decision; contract in job-agent.)
- **No framework git/merge.** If the act edits a git-tracked tree (e.g. `~/.claude`), the
  worker just writes the files; the user reviews them with their own git (`git diff` →
  commit/revert), post-hoc. The framework does not stage, branch, or merge.
- **Success** = the framework reads the bare `DREAM_RESULT: wrote|noop` sentinel from the worker's
  `.result` (process exit 0 + `.is_error == false`) before the **IDLE watchdog** or the **HARD CAP**
  fires. The hard cap is `SS_DREAM_TURN_TIMEOUT` (default `900`s, env-tunable; **demoted** to the
  absolute ceiling) and the idle window is `SS_DREAM_IDLE_TIMEOUT`; a dream act over a *windowed*
  batch is bounded, but a busy unit's batch can still be large (and a sub-agent gap can be silent for
  a while), so the dream budgets are more generous than scribe's. On success → advance
  `committed_through` and record `status`/`last_run`.
- **Outcome classification (`class=`):** every dream turn ends in exactly one **outcome class** —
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
  Above it, the dispatcher retries by class: a **`hang`** retries with a **fresh mint**; a
  **`transient-api`** (a cancel that fired while the CLI was actively retrying, or a transient
  `result` error) retries **fresh, bounded** by **both** a small attempt cap (`SS_RETRY_MAX`) **and**
  a wall-clock total-time guard (`SS_DREAM_RETRY_TOTAL`);
  **`over-budget`** and **`genuine-error`** **abort** with no retry (dream is always cold, so
  every retry is fresh anyway). The existing **resume-fallback-to-cold-mint** is **preserved** (it is
  a no-op for dream, which never resumes, but the shared `ss_run_worker` primitive keeps the branch).
  On a final miss the cycle is **ABORTED** — the watermark is left **unchanged**, the unit stays
  dirty and is **re-dispatched next cycle** (advance-only-on-success). The watchdog cancel is a
  framework-imposed deadline, not only an external crash.
- **Bare `DREAM_RESULT: wrote|noop` sentinel — the primary, watermark-gating completion
  signal:** a dream worker emits as its **last line** the bare `DREAM_RESULT: wrote|noop` token (a
  dream-phase contract convention, symmetric to scribe's `SCRIBE_RESULT: wrote|noop`). There is
  **no nonce** — the headless transport reads the stdout of a process the framework owns, so the
  shared-pane false-match class the nonce defended against no longer exists. The framework reads
  the sentinel from the worker's final message (`--output-format stream-json` → the final
  `type:result` event's `.result`, last line) to
  **drive the turn**, and the **watermark advances ONLY when `DREAM_RESULT: wrote|noop` is detected
  (success)**; if it is absent / the process exits non-zero / the watchdog fires ⇒ SUSPECT ⇒
  class-gated retry (above) ⇒ ABORT ⇒ watermark **not** advanced ⇒ unit re-dispatched next cycle.
  This **gates** the
  watermark. Because a crashed worker emits no sentinel (and a
  non-zero exit is itself a failure signal), an unprocessed window can **never** false-advance the
  watermark. The signal is only useful if the **dream worker emits it** — the convention lives in
  [[cc-session-scribe/docs/specs/job-agent|job-agent]] and the example jobs emit it; a job that
  omits it will always be ABORTED and never advance (so emitting it is effectively mandatory, as it
  already is for scribe).

### Time zone & concurrency

Serves intents 18 and 19.

- **`dream-schedule` clock times use the machine's local TZ** (decided — no override knob in
  v1; `08:00` means 08:00 on the host running the timer). dream.md owns this; job-agent
  defers to it.
- **Concurrency — sequential for now (deferred).** Dream processes due jobs, and a job's
  per-project workers, sequentially; parallelizing is safe (separate workers, separate
  watermarks) but deferred — turn it on only if cycle wall-time hurts.

## Acceptance criteria

- [ ] On macOS, a launchd `StartInterval` job runs `dream-trigger.sh`. After a sleep that skips a slot, the next wake starts a cycle — intent 1.
- [ ] A second `dream-trigger.sh` that starts while a live cycle holds `$SS_STATE_DIR/dream.lockdir` exits and spawns no worker — intent 2.
- [ ] When `$SS_STATE_DIR/dream.lockdir` holds a dead PID, the next `dream-trigger.sh` takes the lock and runs the cycle — intent 2.
- [ ] A job with no `scope` that wrote in two projects gets two dream turns in one cycle. A `scope: global` job gets one turn for the unit `__all__` — intent 3.
- [ ] A `(unit, job)` whose `last_wrote_ts` is not greater than its `committed_through` gets no dream turn — intent 4.
- [ ] No framework script reads, lists or stats a file under `<store>` — intents 4 and 5.
- [ ] The dream dispatch holds the watermark as `since_epoch` and holds no resolved output path — intent 5.
- [ ] The dream workflow of each example job reads only the entries at or after `since_epoch` — intent 6.
- [ ] After a `success` turn, `committed_through` equals the largest `last_wrote_ts` that the cycle consumed — intent 7.
- [ ] After an aborted turn, `committed_through` is unchanged and the unit is due in the next cycle — intent 7.
- [ ] A failure on project A leaves the `watermarks` line of project B unchanged — intent 8.
- [ ] Two dream runs of the daily-journal example over one window give the same journal file — intent 9.
- [ ] The dream spawn command holds no `--resume`, and `~/.cc-session-scribe/` holds no dream worker-session-id — intent 10.
- [ ] A write of an `acceptEdits` dream worker outside its store subtree, its project root and its declared `dirs` fails — intent 11.
- [ ] A dream turn that exits 0 with no `DREAM_RESULT` as the last line of `.result` leaves the watermark unchanged — intent 12.
- [ ] A dream worker that streams no event for longer than `SS_DREAM_IDLE_TIMEOUT` stops with `class=hang` — intent 13.
- [ ] A dream worker that streams for longer than `SS_DREAM_TURN_TIMEOUT` stops with `class=over-budget` — intent 13.
- [ ] Each dream turn writes exactly one `class=` value to the log — intent 14.
- [ ] An `over-budget` dream turn or a `genuine-error` dream turn does not retry — intent 15.
- [ ] No framework script runs `git add`, `git commit`, `git branch` or `git merge` on the target of a dream act — intent 16.
- [ ] The framework holds no reviewer agent and no review step — intent 17.
- [ ] In one cycle, no two dream workers run at the same time — intent 18.
- [ ] With `dream-schedule: 08:00`, the due time is 08:00 in the local time zone of the host — intent 19.

## Open questions

- This spec does not define how `dream-schedule` gates a dirty `(unit, job)`. Which rule must decide that a dirty unit is due at a given tick?
- *Spawn & drive the dream-worker* holds two rules that disagree. One rule says that the `--permission-mode` / `--disallowed-tools` envelope of the worker denies an off-script prompt. The other rule says that the driver denies the prompt at runtime. Scribe → *Headless transport* says that no driver denies a prompt at runtime. Which rule is correct?
