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
  - "[[cc-session-scribe/docs/core-constraints]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
---

# Spec — Dream

> Status: `draft`. The **dream-phase mechanism**. Contract in
> [[cc-session-scribe/docs/specs/job-agent|job-agent]]; flow in
> [[cc-session-scribe/docs/core|core]]; constraints in
> [[cc-session-scribe/docs/core-constraints|the charter]]. Worker spawning/driving is shared
> with — and defined in — [[cc-session-scribe/docs/specs/scribe|scribe]]; this doc adds only
> the scheduler, windowing, and act handling.

## Summary

`scheduled wake → due-check → window → interactive dream-worker → act`. On a schedule, a
bash dispatcher finds due jobs, windows the new scribe output, and drives an interactive
`claude --agent` dream-worker that acts on it.

## Scheduler / dispatcher

- A launchd **`StartInterval`** tick (fires on wake, so a missed slot catches up) runs
  `dream-trigger.sh`.
- **Global lock:** an `mkdir` lock guards the whole cycle — if a prior (possibly long)
  cycle is still running, the tick **skips** (no overlapping cycles, no colliding workers).
  Stale-lock reclaim by age / dead-PID; `recycle.sh` also sweeps it.
- **Due-check + grain:** by default a dream worker runs **per project** — derived
  automatically, since bash already routed every scribe write by project (no `scope` needed).
  A **`scope: global`** job instead runs **once across all projects**. The unit is therefore
  the **project** (default) or **all projects** (`global`). For each due `(unit, job)`:
  evaluate `dream-schedule` against the dream-state, and run if the schedule fires **and** the
  unit has new scribe output past its watermark. (The framework knows which projects are
  "dirty since last dream" because it routed their scribe diffs — it need not read the store.)
  Sequential by default (`concurrency`). (A manual force-run command is deferred — dream runs
  only on its schedule for now.)
- **State** (`~/.cc-session-scribe/watermarks`, TSV): one line per **`(unit, job)`** — one per
  project (default), or a single line for a `global` job — `committed_through` (ISO watermark) +
  `last_run` + `status` (`idle`/`running`). Per-project lines advance **independently** (a crash
  on one project doesn't reprocess others). Atomic line rewrites under `mkdir` locks.

## Windowing & watermark

- The framework hands the dream-worker its unit's **store** subtree —
  `--add-dir <store>/<job>/<project>/` per-project (default), or `<store>/<job>/` for a
  `global` job — **and that unit's `committed_through`
  watermark** (last-success time). The **worker** reads the scribe output — from the store, or
  from the project / a declared `dirs` location if the contract wrote there — in whatever
  layout the scribe workflow wrote (daily/hourly/append), and processes what's **new since the
  watermark**. The framework **never parses** the user-defined output format and is
  location-agnostic; windowing is the worker's job (given the watermark + the contract).
- **`committed_through` advances ONLY on success** (framework-tracked). A
  crashed/interrupted cycle leaves it unchanged, so the same window is re-processed next
  cycle — no data is stranded. (This is why the watermark is separate from
  `last_run`/`status`.)
- **Idempotency:** because a crash re-processes, an append-style job (e.g.
  daily-journal) must make its writes idempotent over a window — key entries by their
  source ISO-timestamp so a re-run overwrites rather than duplicates. (The `job-author`
  skill documents this.)

## Spawn & drive the dream-worker

- Per due `(unit, job)`: spawn the dream worker as an **interactive `claude --agent`**
  (tmux), scoped with the **default** dirs — the **project dir** (per-project default, so e.g.
  doc-updater writes into this project's tree; a `global` job gets no single project dir) **+
  its store subtree** (to read scribe output) — `--disallowed-tools "Bash"`, the marker env —
  all per the job-agent spawn mechanism — then `send-keys` the watermark. Any **extra `dirs:`**
  (unioned across the job's files, `<project>` resolved to *this* project) are granted
  **on-demand via the relay** — `/add-dir` iff the target is in the allowlist (defaults ∪ the
  unioned `dirs`),
  else denied — exactly the write-scope mechanism in [[cc-session-scribe/docs/specs/scribe|scribe]].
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

- **`dream-schedule` clock times use the system local TZ** (decided — no config knob; `08:00`
  means 08:00 on the host running the cron). The exact bash-3.2 BSD `date -j` due-check
  formula is a plan-phase porting detail.
- **Concurrency — sequential for now (deferred).** Dream processes due jobs, and a job's
  per-project workers, sequentially; parallelizing is safe (separate workers, separate
  watermarks) but deferred — turn it on only if cycle wall-time hurts.
