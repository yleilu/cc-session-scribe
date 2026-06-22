---
title: "Spec Revision Plan — Charter-Compliant, Contract-Owns-Layout"
created: 2026-06-05T19:30:00+08:00
tags:
  - plan
  - cc-session-scribe
  - spec
  - output-layout
type: plan
related:
  - "[[cc-session-scribe/docs/core-constraints]]"
  - "[[cc-session-scribe/docs/specs/overview]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
---

> Spec-first execution: per doc, **draft → you review the diff → commit**, in the order below. No
> framework/contract code until the specs are committed. Mechanism is **feasibility-confirmed**
> (2026-06-05 spike: deep-path write auto-approves, no-`Bash` `Glob` works, `wrote` marker readable,
> registry cwd-keyed + global fold + dirty-join all pass).

# Spec Revision Plan — bring the specs under the output-opacity charter

## Goal
Revise the canonical specs so they describe the **charter-compliant** model and remove the two
charter violations they currently encode (the framework-owned job-first grain
`<store>/<job>/<project>/<session>/`, and the framework **store-scan** for dirtiness).

## The model the specs must describe (recap)
- **Charter (`6423f55`):** the framework is blind to a job's output — never knows/reads/parses/dictates
  where or what scribe/dream writes.
- **Contract owns the layout** (`scribe-out` / `dream-out`), built from framework-provided
  **components** (`<store>`, `<project>`, `<project-root>`, `<date>`, `<session>`, `<job>`).
- **Framework grants** the **project-root** (default, per-project jobs) + the contract's **`dirs`**, and
  hands components in the dispatch signal. It never resolves/stats/scans the path.
- **Dirtiness = a units registry** (`~/.cc-session-scribe/units`, TSV `unit/job/cwd/project_label/
  last_wrote_ts`; `unit` = the resolved cwd, `__all__` for `scope: global`). Marked on a scribe
  **`wrote`** signal (`__SCRIBE_RESULT__`), cleared on dream success (`committed_through` → the
  **frontier** = max `last_wrote_ts`). One dispatch-epoch clock; **no store scan, no file mtime.**
- **Filename-guard:** the scribe leaf is always `<job>.md`; a `dream-out` leaf must never be `<job>.md`.
- **Worker does the I/O:** safe (no-`Bash`) workers `Write` the path (deep dirs auto-create) and `Glob`
  their files — proven in the spike.

## Edit order (dependency-first)
`overview` → `scribe` → `dream` → `job-agent` → `fixtures` → `core` → cleanup. `overview` owns the
runtime-state vocabulary the others reference, so it leads.

---

## C1 — `docs/specs/overview.md`  (Runtime state & paths; bash-glue table)
- [ ] **Store row** (~L156): delete the grain string `<store>/<job>/<project>/<session>/` **and** the
  whole GC clause (mtime-below-watermark reclaim + age cap). Rewrite to: *the store **root**; jobs may
  write under it via their contract; the framework grants the declared `dirs` + project-root and is
  **blind** to the layout. The project-first browse layout is the contract's (see job-agent.md).*
- [ ] **Add a `units` row:** `~/.cc-session-scribe/units` — the **dirtiness registry** (TSV; `unit` =
  resolved cwd, `__all__` for global; marked on a scribe `wrote`, cleared on dream success). Replaces
  the store mtime-scan; the framework never scans the store.
- [ ] **recycle.sh row** (~L137): drop the store-GC clause; add "prune stale `units` rows" alongside
  the cursor prune.
- [ ] **Runtime-state intro** (~L146): now **three** TSV files — `cursors`, `watermarks`, `units`.
- [ ] **Watermarks row** (~L154): define `unit` = the resolved cwd (per-project) / `__all__` (global);
  `committed_through` advances to the **frontier** on success.
- [ ] **"Persist proper"** (~L139): framework tracks the **cursor** (scribe), the **units registry**
  (dirtiness), and the **watermark** (dream) — and reads **no output bytes**; it hands components.
- [ ] **"Deliberately not stored"** (~L162): the `.project` marker is **removed** — the units registry's
  `cwd` column is now the dream's project-root source.

## C2 — `docs/specs/scribe.md`
- [ ] **"Output partition is fixed"** (~L60): → the worker writes its contract's `scribe-out`; framework
  grants `dirs` + project cwd + hands components; **imposes no layout**. Scribe stays scope-free.
- [ ] **Spawn `--add-dir`** (~L67): granted `dirs` + project cwd (drop the grain partition string).
- [ ] **Output section** (~L107): default location → the contract's resolved `scribe-out`; **delete the
  `<store>/<job>/*/` mtime-scan**; dirtiness is the **units registry** (the dream's due-check). Add the
  **filename-guard** (scribe leaf always `<job>.md`).
- [ ] **Add the `wrote`/`noop` signal:** the scribe worker ends its turn with
  `__SCRIBE_RESULT__: wrote|noop`; the dispatcher `ss_units_touch`es the unit **only on `wrote`**
  (absent ⇒ treat as `wrote`).
- [ ] **State bullet** (~L80): `cursors` + the units touch (on `wrote`, recording cwd); no `.project` write.

## C3 — `docs/specs/dream.md`
- [ ] **Due-check + grain** (~L41): **delete** "listing the store partition `<store>/<job>/*/` … newest
  mtime." Replace with: the trigger reads **`ss_units_dirty`** — `(unit, job)` rows with
  `last_wrote_ts > committed_through`; `scope: global` folds to one `__all__` unit. No store scan.
- [ ] **Windowing `--add-dir`** (~L62, ~L84): granted `dirs` + the project-root **from the registry cwd**
  (per-project) / none (global). The worker `Glob`s its scribe output and windows by `since_epoch`.
- [ ] **`committed_through`-on-success** (~L70): advance to the **frontier** (max `last_wrote_ts`),
  clearing the unit's dirtiness. Keep advance-only-on-success crash-safety. Dispatch-epoch clock.
- [ ] **Keep** "the framework never parses the output / location-agnostic" — now fully true.

## C4 — `docs/specs/job-agent.md`
- [ ] **"The store + default dirs"** (~L219): → the **contract owns** `scribe-out` / `dream-out`, built
  from the closed component set (`<store>`, `<project>`, `<project-root>`, `<date>`, `<session>`,
  `<job>`); grant = project-root + `dirs`.
- [ ] **"Location is the contract's call"** (~L230): keep location-agnostic; **delete** "dream finds
  dirty units by listing the store partition" → the **units registry**.
- [ ] **`dirs` / allowlist** (~L162, ~L246): "store partition + project dir" → granted `dirs` + project-root.
- [ ] **Add a Validation rule** (job-verify): scribe leaf = `<job>.md`; **`dream-out` leaf ≠ `<job>.md`**
  (anti-self-ingest); `<date>` required when a dream phase exists.
- [ ] **Phase-signaling note** (~L372): the dispatch signal hands **components** (project, cwd, date,
  session, store-base, watermark), not a resolved framework path.

## C5 — `docs/specs/fixtures.md`
- [ ] **Shared facts** (~L40): the worker writes its contract's `scribe-out`; dirtiness via the units
  registry; the grant model (project-root + `dirs`). Introduce the component set + named defaults once.
- [ ] **daily-journal:** scribe → `<store>/<project>/<date>/<session>/daily-journal.md`; dream →
  `<project-root>/daily-journal/<date>.md` (into the repo; leaf `<date>.md` ≠ `<job>.md`).
- [ ] **doc-updater:** scribe → `…/doc-updater.md`; dream → `<store>/<project>/docs/<date>.patch`.
- [ ] **insight-observer (global):** scribe → `<store>/_global/<date>/<session>/insight-observer.md`
  (correct the "same partition" claim — global is project-less); dream → `~/.claude` worktree +
  `<store>/_global/proposals/<date>.md`.
- [ ] **Coverage matrix:** reframe write-locations as the contract's `dream-out`, not a framework partition.

## C6 — `docs/core.md`
- [ ] **L48-49:** framework owns **trigger / gate / dispatch + the scope it grants**, blind to output
  (drop the bare "persistence" verb). One-line: *the framework never reads or dictates a job's output.*

## C7 — Cleanup
- [ ] Delete the throwaway date-prefixed redesign docs once this lands:
  `docs/specs/2026-06-02-contract-output-layout-redesign.md` (untracked) and
  `docs/plans/2026-06-02-contract-output-layout.md` (`git rm`).

---

## Cross-cutting consistency (must hold across all docs)
1. The grain string `<store>/<job>/<project>/<session>/` appears **nowhere** in the framework's voice.
2. Dirtiness = the **units registry**, never a store scan (overview/scribe/dream/job-agent/fixtures).
3. The grant model — **project-root + `dirs` + components** — worded identically everywhere.
4. The **filename-guard** stated authoritatively in job-agent, referenced from scribe/dream/fixtures.
5. The `.project` marker → the registry `cwd` column (overview/scribe/dream).
6. `scope: global` → `_global` layout + `__all__` unit (dream/job-agent/fixtures).

## Verification
- **Feasibility:** done (mechanism proven, see header).
- **Post-edit:** a reviewer pass for **internal consistency** — assert no residual grain/store-scan, no
  doc contradicts another, the cross-cutting list holds. Then the A/B framework+contract implementation
  plan (`2026-06-05-output-layout-redesign.md`) executes under these committed specs.

## Self-Review
- Every C-task is a **deletion of a charter violation + a charter-blind replacement** — no new framework
  knowledge of the output. Mechanism feasibility-confirmed. Edit order respects the overview→others
  vocabulary dependency. Open detail (the exact `__SCRIBE_RESULT__` string, `git apply -p` level) is an
  implementation concern, not a spec one.
