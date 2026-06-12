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

# Spec — Dream

> Status: `draft`. The **dream-phase mechanism**. Contract in
> [[cc-session-scribe/docs/specs/job-agent|job-agent]]; flow in
> [[cc-session-scribe/docs/core|core]]; the governing principles in
> [[cc-session-scribe/docs/principles|the principles]]. Worker spawning/driving is shared
> with — and defined in — [[cc-session-scribe/docs/specs/scribe|scribe]]; this doc adds only
> the scheduler, windowing, and act handling.

## Summary

`scheduled wake → due-check → window → interactive dream-worker → act`. On a schedule, a
bash dispatcher finds due jobs, windows the new scribe output, and drives an interactive
`claude --agent` dream-worker that acts on it.

## Scheduler / dispatcher

- **`dream-trigger.sh` is the platform-agnostic cycle entry point** (due-check → window →
  spawn → watermark). On macOS **production**, a launchd **`StartInterval`** tick (fires on
  wake, so a missed slot catches up) invokes it. On **Linux / the test VM**, invoke
  `dream-trigger.sh` **directly** — that is the "forced cycle". A cross-platform installer
  (launchd on Mac / systemd-timer or cron on Linux) is **deferred to M3 / distribution**.
- **Global lock:** an `mkdir` lock guards the whole cycle — if a prior (possibly long)
  cycle is still running, the tick **skips** (no overlapping cycles, no colliding workers).
  Stale-lock reclaim by age / dead-PID; `recycle.sh` also sweeps it.
- **Due-check + unit:** by default a dream worker runs **per project** — derived
  automatically, since bash already routed every scribe write by project (no `scope` needed).
  A **`scope: global`** job instead runs **once across all projects**. The unit is therefore
  the **project** (default) or **all projects** (`global`). For each due `(unit, job)`:
  evaluate `dream-schedule` against the dream-state, and run if the schedule fires **and** the
  unit has new scribe output past its watermark. (The scheduled trigger runs **cold** — no
  session/cwd/routing context — so it reads the **units registry** (`ss_units_dirty`): the due
  candidates are the `(unit, job)` rows whose `last_wrote_ts` exceeds that `(unit, job)`'s
  `committed_through`. A `scope: global` job folds all its dirtiness to one `__all__` unit. This
  is the **sole** dirtiness source — **no store scan**: the framework never lists or stats the
  store.) Sequential for now (no concurrency knob; deferred). (A manual force-run
  command is deferred — dream runs only on its schedule for now.)
- **State** (`~/.cc-session-scribe/watermarks`, TSV): one line per **`(unit, job)`** — one per
  project (default), or a single line for a `global` job — `committed_through` (ISO watermark) +
  `last_run` + `status` (`idle`/`running`). Per-project lines advance **independently** (a crash
  on one project doesn't reprocess others). Atomic line rewrites under `mkdir` locks. The
  `status` field is **advisory / observational only** — the global lock serializes cycles, so
  `status` self-heals on the next run (a crash leaving a stale `running` does not block).

## Windowing & watermark

- The framework hands the dream-worker its scope as **components**, not a resolved output
  path: the granted `dirs` (the contract's declared read/write dirs) **unioned with the
  project-root taken from the units registry `cwd`** for a per-project unit (none for a
  `global` job) — **and that unit's `committed_through` watermark** (the `since_epoch`, last-success
  time). The **worker** then **Globs its own scribe output** (by the `<job>.md` leaf — the
  **filename-guard**, anti-self-ingest, defined in [[cc-session-scribe/docs/specs/job-agent|job-agent]]:
  a scribe leaf is always `<job>.md`, a dream-out leaf is never `<job>.md`, so the glob can never
  re-consume the dream's own prior output) — from the store, or from the
  project / a declared `dirs` location if the contract wrote there — in whatever layout the scribe
  workflow wrote (daily/hourly/append), and windows it by `since_epoch`, processing what's **new
  since the watermark**. The framework **never parses** the user-defined output format, **never
  scans the store**, and is fully location-agnostic; windowing is the worker's job (given the
  watermark + the contract).
- **`committed_through` advances ONLY on success**, to the **frontier** — the max
  `last_wrote_ts` consumed from the units registry this cycle — which **clears the unit's
  dirtiness** (`last_wrote_ts` no longer exceeds `committed_through`, so the unit is no longer
  due). It is a **dispatch-epoch clock** (framework-tracked). A crashed/interrupted cycle leaves
  it unchanged, so the unit stays dirty and the same window is re-processed next cycle — no data
  is stranded. (This is why the watermark is separate from `last_run`/`status`.)
- **Idempotency:** because a crash re-processes, an append-style job (e.g.
  daily-journal) must make its writes idempotent over a window — key entries by their
  source ISO-timestamp so a re-run overwrites rather than duplicates. (The `job-author`
  skill documents this.)

## Spawn & drive the dream-worker

- Per due `(unit, job)`: spawn the dream worker as an **interactive `claude --agent`**
  (tmux), `--disallowed-tools "Bash"`, the marker env — all per the job-agent spawn mechanism —
  then `send-keys` the watermark. The worker is spawned with **`--add-dir` over the full
  allowlist AT SPAWN**, and NOTHING broader — the **`<store>/<project>` subtree** (formed from
  the `<store>` base + the `<project>` component; or **`<store>/_global`** for a `scope: global`
  job) **unioned with the project-root taken from the units registry `cwd`** (so e.g.
  doc-updater writes into this project's tree; a `global` job gets no single project dir)
  **unioned with the contract's declared `dirs:`** (`<project>` resolved to *this* project). The
  store subtree is essential: the dream worker **reads** its scribe output under
  `<store>/<project>/...` and writes store-bound dream-out there, so without it the worker
  cannot reach its own I/O. Granting the `<store>/<project>` prefix is principle-compliant — a
  scope formed from components the framework already knows (store base + project label), never
  the `<date>/<session>/<job>.md` leaf, and tighter than granting the whole `<store>` root (no
  cross-project reach). The granted scope is **components** the framework hands over
  (store subtree + project-root + declared `dirs`), never a framework-resolved output path.
  Safe-write workers run `acceptEdits` so in-scope
  writes don't prompt (the store lives **outside `~/.claude`**, which `claude` write-protects
  regardless of mode); **`allow-bash` workers (e.g. doc-updater, insight-observer) run
  `bypassPermissions`** and are unconfined by `--add-dir`. For `acceptEdits` workers the driver's
  only runtime job is to **deny** any permission prompt that appears (a truly out-of-allowlist,
  off-script write) so the worker doesn't stall — see Write-scope in
  [[cc-session-scribe/docs/specs/job-agent|job-agent]].
- **Fresh, not warm:** dream cycles are hours apart, so the cache won't survive between
  them — each cycle spawns fresh (unlike the scribe phase's warm resume).
- **Helpers are the worker's own workflow.** A reviewer / review rounds / consensus are the
  *job's* design, orchestrated by the (top-level) dream-worker via the `Agent` tool — not
  framework machinery. See job-agent → *Beyond the minimum*.

## The act

- The worker analyzes the window and acts per its dream workflow (analyze → act) — write a
  report, edit specific docs, edit `~/.claude`, propose a change — **within its `--add-dir`
  scope**. A report is one kind of act, not a required output. (What an act *is* — and any
  git review — is the job's decision; contract in job-agent.)
- **No framework git/merge.** If the act edits a git-tracked tree (e.g. `~/.claude`), the
  worker just writes the files; the user reviews them with their own git (`git diff` →
  commit/revert), post-hoc. The framework does not stage, branch, or merge.
- On **success** → advance `committed_through` and record `status`/`last_run`.

## Deferred & porting notes

- **`dream-schedule` clock times use the machine's local TZ** (decided — no override knob in
  v1; `08:00` means 08:00 on the host running the timer). dream.md owns this; job-agent
  defers to it. The exact bash-3.2 BSD `date -j` due-check formula is a plan-phase porting
  detail.
- **Concurrency — sequential for now (deferred).** Dream processes due jobs, and a job's
  per-project workers, sequentially; parallelizing is safe (separate workers, separate
  watermarks) but deferred — turn it on only if cycle wall-time hurts.
