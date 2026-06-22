---
title: "Contract-Owns-Layout Output Redesign — Implementation Plan"
created: 2026-06-05T18:40:00+08:00
tags:
  - plan
  - cc-session-scribe
  - output-layout
  - scribe
  - dream
type: plan
related:
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
  - "[[cc-session-scribe/docs/specs/overview]]"
---

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Spec-first
> (Task C committed before A/B). Steps use `- [ ]` checkboxes.
>
> v3 — the **`dirs`-granted, contract-owns-layout** model. The framework grants the *scope* and
> hands *components*; the worker builds the path and reads/writes with its `Glob`/`Read`/`Write`
> tools (no `Bash` needed). The framework never resolves, stats, or parses the path.

# Plan — Contract-Owns-Layout, `dirs`-Granted Output

## Goal
The job-agent **contract owns the output layout** (scribe-out + dream-out), written as paths built
from framework-provided **components** (`<store>`, `<project>`, `<date>`, `<session>`). The framework
**grants `dirs` (scope) + the project-root** (default), **hands the components** in the dispatch
signal, **tracks dirtiness** in a units registry (marked on a scribe `wrote` signal, cleared on dream
success), and **never resolves, stats, or parses** a job's output path. scribe writes per its contract
and signals `wrote`/`noop`; dream **`Glob`s + reads** the scribe files per the *same* contract and acts.

## Decisions (locked)
- **Rule 2 holds:** the framework grants the *scope* (`dirs` + project-root) and the *components*; it
  never knows/owns the path layout. (No template-resolution, no path stat.)
- **Dirtiness via a units registry, set on `wrote`** (option a) — not on every dispatch (avoids
  spawning a dream worker for an abstaining job).
- **Unit identity = the resolved cwd** (`pwd -P`), *not* `basename(cwd)` — fixes a latent
  cross-tree collision (`~/a/api` vs `~/b/api`).
- **Store path is a `<store>` token** the framework resolves (`$SS_STORE`); contracts never hardcode
  `~/cc-session-scribe-test` (public-repo portability).

## Architecture — STOP / START
**Removed:** `ss_scribe_grain_dir` (the job-first grain), the per-dispatch store `mkdir`, the
`.project` marker, the dream **store mtime-scan**, `ss_newest_mtime`, and the store-GC (spec text).
**Added:** the **units registry** (dirtiness, location-agnostic), a scribe **`wrote`/`noop`** signal,
and components in the dispatch signal. The layout lives in the **contracts**.

## File Structure
| File | Change |
|---|---|
| `scripts/lib.sh` | drop `ss_scribe_grain_dir` + `ss_newest_mtime`; add `ss_units_touch`/`ss_units_dirty`; rework `ss_build_add_dir_args` → project-root + `dirs`; resolve a `<store>` token in `dirs` |
| `scripts/hook.sh` | compute `<date>` once; cwd-keyed unit; signal carries components; remove the `.project` write |
| `scripts/hook-dispatcher.sh` | thread `<date>` (pinned positional); read the scribe `wrote`/`noop` marker → `ss_units_touch` only on `wrote`; drop the `GRAIN`/store `mkdir` |
| `scripts/dream-trigger.sh` | enumerate dirty units from `ss_units_dirty` (flat rows → re-resolve MODE/MANIFEST/WORKER/SCOPE via a grep'd `ss_list_jobs` blob; global fold); project-cwd from the registry; signal carries components + watermark frontier |
| `scripts/recycle.sh` | add a `units` prune (mirror the cursor prune); keep lock/cursor/temp sweeps |
| `skills/job-author/examples/*` | each fixture declares scribe-out + dream-out via `<store>`/component tokens + `dirs`; scribe ends with the `wrote`/`noop` marker; obey the anti-self-ingest rule |
| `docs/specs/{scribe,dream,overview,job-agent,fixtures}.md` | document the model; strike the store-grain/scan/GC and the old template tokens |
| `docs/{plans/2026-06-02-contract-output-layout.md, specs/2026-06-02-contract-output-layout-redesign.md}` | delete/mark-superseded (conflicting old template mechanism) |

---

## (A) FRAMEWORK changes

- [ ] **A1 — Units registry (`lib.sh`).** State `~/.cc-session-scribe/units` (TSV:
  `unit  job  cwd  project_label  last_wrote_ts`) where `unit` = the resolved `cwd` (`pwd -P`) for
  per-project jobs, or the literal `__all__` for a `scope: global` job. Mirror the proven
  `ss_cursor_set` idiom (atomic temp-rewrite under `ss_flock units`):
  - `ss_units_touch <unit> <job> <cwd> <label> <ts>` — upsert.
  - `ss_units_dirty` — join `units` ⋈ `watermarks`; emit `(unit, job, cwd, label, frontier)` for units
    where `last_wrote_ts > committed_through`, `frontier` = that `last_wrote_ts`. For a `scope: global`
    job, **fold** all its per-cwd rows into one `__all__` unit, `frontier` = the max over them
    (`ss_units_dirty` re-joins to `ss_list_jobs` for each job's `scope`).
  - All values are **dispatch epochs** (one clock; no file mtime).

- [ ] **A2 — `--add-dir` = project-root + `dirs` (`lib.sh`).** Rework `ss_build_add_dir_args`:
  `--add-dir <cwd>` (per-project default; **global jobs get none**) + the contract's resolved `dirs`
  (with the `<store>` token expanded to `$SS_STORE`, glob suffix stripped). **Delete**
  `ss_scribe_grain_dir`, its callers, and the store `mkdir`. (A safe worker still creates its leaf
  dir under the granted scope via its `Write` tool — verify acceptEdits auto-approves a new subdir;
  if not, the framework may `mkdir` the leaf from components — that's creating a dir, not owning a layout.)

- [ ] **A3 — `<date>` once + threaded (`hook.sh`, `hook-dispatcher.sh`).** `DATE="$(date +%Y-%m-%d)"`
  near `NOW_TS`; **append** as the last positional to the dispatcher (update the `nohup` call site
  and the unpack together). A component, not a routing key.

- [ ] **A4 — Signal carries components (`hook.sh`, `dream-trigger.sh`).** Replace the resolved
  `store:<grain>` with: `[scribe project:<label> cwd:<cwd> date:<d> session:<sid> store:<store-base> cursor:a->b]`
  and `[dream project:<label> cwd:<cwd> date:<d> store:<store-base> since_epoch:<frontier>]`. The worker
  builds its own path. `since_epoch` is an **advisory** lower bound (workers window inclusively /
  idempotently, not a strict mtime cut). Re-send the full header on **every** dispatch (warm or cold).

- [ ] **A5 — Scribe `wrote`/`noop` signal (`hook-dispatcher.sh`, scribe contracts).** The scribe
  worker ends its turn with `__SCRIBE_RESULT__: wrote` or `__SCRIBE_RESULT__: noop`. After the turn,
  the dispatcher captures the pane and `ss_units_touch`es **only** on `wrote`; `noop` → no dirty-mark;
  **absent → treat as `wrote`** (bias to not miss a write). Keep the cursor's at-dispatch advance.

- [ ] **A6 — recycle.sh + GC.** No store-GC exists in `recycle.sh` today (it does idle-kill /
  cursor-prune / lock-temp). Add a **`units` prune**: drop rows where `last_wrote_ts <= committed_through`
  AND `last_wrote_ts < now-7d`. The store-GC *spec text* is struck in C3 (it lived in `overview.md`).

- [ ] **A7 — Dream loop restructure (`dream-trigger.sh`).** The loop inverts from job-outer/unit-inner
  to **per dirty-row**: capture `ss_list_jobs` once into a blob; for each `ss_units_dirty` row, `grep`
  the blob for the job's MODE/MANIFEST/WORKER/SCOPE, honor `ONLY_JOB`, take the **project-cwd from the
  row** (replacing the `.project` read), `--add-dir <cwd>` (non-global) + `dirs`, send the dream signal,
  drive, and on success `ss_wm_set` `committed_through = frontier`. Keep the per-`(unit,job)` flock +
  `running`/`idle` status.

- [ ] **A8 — Best-effort units lock (`hook.sh`/dispatcher).** `ss_units_touch` runs on the `set -e`
  Stop path — wrap so a lock timeout **logs and continues** (never aborts the hook; mirror
  `spawn-worker.sh:46`). Fold the touch into the cursor's critical section where possible.

---

## (B) CONTRACT revisions

- [ ] **B1 daily-journal** — scribe → `<store>/<project>/<date>/<session>/daily-journal.md`
  (`dirs: ["<store>/**"]`), end with the `wrote`/`noop` marker. dream → `<project-root>/daily-journal/<date>.md`
  (project-root grant; rewrite the "JOURNAL.md in the store / don't touch the repo" steps); `Glob`
  `<store>/<project>/**/daily-journal.md`.
- [ ] **B2 doc-updater** — scribe → `<store>/<project>/<date>/<session>/doc-updater.md`. dream →
  `<store>/<project>/docs/<date>.patch` (`git diff --no-index`, appended; review + `git apply -p…`).
  Reads project via the project-root grant.
- [ ] **B3 insight-observer** (`scope: global`) — scribe → `<store>/_global/<date>/<session>/insight-observer.md`.
  dream → `~/.claude` worktree (existing `dirs: ["~/.claude/**"]`) + a proposal at
  `<store>/_global/proposals/<date>.md` (add `<store>/**` to its `dirs`); reads `<store>/_global/**/insight-observer.md`.
- [ ] **Anti-self-ingest invariant (job-verify rule):** the scribe leaf is always `<job>.md`; a
  dream-out leaf must **never** be `<job>.md`; dream reads enumerate by `<job>.md`. (Keeps doc-updater's
  `docs/<date>.patch` and insight-observer's `proposals/<date>.md` from being re-ingested.)

---

## (C) SPEC updates (drafted + committed FIRST)
- [ ] **C1 scribe.md** — write target is fully the contract's (grant = project-root + `dirs`,
  components in the signal); the `wrote`/`noop` marker; cursor advance unchanged.
- [ ] **C2 dream.md** — dirtiness = the **units registry** (epoch clock, frontier advance), not a
  store listing; the worker `Glob`s the contract location; strike the store-mtime/replay framing.
- [ ] **C3 overview.md** — Runtime-state: add `units`; remove the `store/<job>/<project>/<session>`
  layout claim **and** the store-GC sentences (`:137`, `:156`).
- [ ] **C4 job-agent.md** — formalize: contract owns scribe-out + dream-out; framework grants
  scope + components; default grant = project-root + `dirs`; the anti-self-ingest `job-verify` rule.
- [ ] **C5 fixtures.md** — re-trace the three fixtures under the contract-declared layout.
- [ ] **C6 cleanup** — delete/mark-superseded the two 2026-06-02 output-layout docs (old template
  mechanism); confirm no template-token claims leak into the canonical specs.

---

## (D) MIGRATION
Minimal — the live store holds only forced test data. Clear `~/cc-session-scribe-test/*`, reset
`cursors`/`watermarks`, create empty `units`. **Re-key:** since the unit is now cwd-derived, the
watermark reset (this step) absorbs the re-key — no row carries a stale basename key. (Old data backed
up at `~/cc-session-scribe-oldstore-*.tgz`.)

## (E) VERIFY (dev Mac, v2.1.161)
- [ ] Force scribe (threshold=1) against a real transcript for a project + the global job; assert notes
  at the contract paths, `units` rows present (cwd-keyed; `__all__` for the global job), and a `noop`
  scribe leaves the unit **clean**.
- [ ] Force dream; assert: daily-journal → `<project-root>/daily-journal/<date>.md` with **no denied
  prompt** + the store `--add-dir` used the `pwd -P` path; doc-updater → `<store>/<project>/docs/<date>.patch`;
  insight-observer → worktree + `_global/proposals/<date>.md`; watermarks advance to the frontier; a
  **second cycle finds nothing dirty**.
- [ ] **Crash-safety:** kill a dream window mid-turn → watermark NOT advanced + unit still dirty → a
  clean re-run advances it.
- [ ] **Concurrency:** fire several synthetic Stops at once → every `hook.sh` exits 0, all `units` rows present.

## Self-Review
- **Coverage:** rule 1 → A2; rule 2 → A4 (components) + A2 (`dirs` scope, no path); rule 3 → B (contract
  read/write) + A5 (`wrote` signal) + A7 (registry dirtiness). No framework path-layout code.
- **Review must-fixes folded:** value-space (A1, one epoch clock + frontier); read path (the worker
  `Glob`s a granted `dirs` — no resolution); `.project`→registry cwd (A2/A7); global fold (A1/A7);
  no-op dirtiness (A5); basename collision (cwd-keyed unit); units prune (A6); anti-self-ingest (B);
  best-effort lock (A8); store-GC is a spec edit (A6/C3); stale docs (C6).
- **Open:** the `wrote`/`noop` marker's exact string + pane-read reliability (A5 — verify in E);
  `git apply -p` level for doc-updater patches; whether the framework must `mkdir` the leaf scribe dir
  (A2 — verify acceptEdits auto-creates).
