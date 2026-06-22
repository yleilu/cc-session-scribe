---
title: "Framework Migration Plan — Old-Grain → Contract-Owns-Layout"
created: 2026-06-09T10:00:00+08:00
tags:
  - plan
  - cc-session-scribe
  - framework
  - migration
type: plan
related:
  - "[[cc-session-scribe/docs/specs/overview]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/plans/2026-06-09-spec-revision]]"
---

> **Execution shape:** spec reconciliation → per-script framework edits (you review each diff) →
> contract cleanup → commit → clear generated files → re-run on the VM. The dev-Mac **live** plugin is a
> *cache copy* — editing the repo does NOT change it, and we do **not** reinstall it until the VM re-run is
> green. So the live system keeps running the committed old version, undisturbed, throughout.

# Framework Migration Plan

## Goal
Migrate the framework code (`scripts/`) from the old **job-first grain** model to the committed
**contract-owns-layout** design, so the spec-correct contracts run with **no workarounds**. Then clear the
generated files and re-run the full test on the VM to verify every output matches the agreed layout.

## The decided design (what the framework must implement)
- **Default grant (no `dirs` needed):** the **project-root** (session cwd) **+ the store-root**
  (`$SS_STORE` = `~/.cc-session-scribe/store`). *(Lei, 2026-06-09 — store-root, not the tight subtree.)*
- **`dirs`:** only **extras** outside the two defaults (e.g. insight-observer → `~/.claude`).
- **Dispatch hands COMPONENTS, not a resolved path:** the worker receives `project / cwd / date /
  session / store-base` (+ scope) and builds its own output path — so it uses given pieces (incl. `<date>`)
  instead of ignoring the framework and rebuilding from scratch. *(Resolves Issue 2.)*
- **Dirtiness = a units registry** (`~/.cc-session-scribe/units`): marked on a scribe
  `__SCRIBE_RESULT__: wrote`, cleared on dream success (frontier watermark). **No store scan.** *(Resolves Issue 3.)*
- **Filename-guard** unchanged (scribe leaf is `<job>.md`; a dream-out leaf is not).
- **Robustness:** make the spawn ready-timeout env-tunable, and strip trailing `#` comments when parsing
  frontmatter. *(Resolves Issue 4 + the canary's comment-parse finding.)*

## Stage 1 — Spec reconciliation (small)
The committed spec defines the default grant as the tight `<store>/<project>` subtree; the decision above is
the **store-root**. Update the default-grant definition: `overview.md` (store row), `job-agent.md`
(*Output & write-scope*), `fixtures.md` (grant model + the three traces) — subtree → store-root. The coverage
matrix (`dirs: no / no / ~.claude`) is unchanged. *(Skip this stage entirely if Open-Decision 1 picks the subtree.)*

## Stage 2 — Framework migration (`scripts/`) — review each diff before commit

### Task A — `lib.sh`
- **A1 (grant):** rework `ss_build_add_dir_args` → grant `--add-dir <cwd> --add-dir $SS_STORE` + the resolved
  `dirs`. Drop the grain-dir grant; retire `ss_scribe_grain_dir` (the worker forms its own path now).
- **A2 (units registry):** add `SS_UNITS` (`~/.cc-session-scribe/units`, TSV `unit job cwd project_label
  last_wrote_ts`) + `ss_units_touch` (atomic upsert under a lock, mirroring `ss_wm_set`) + `ss_units_dirty`
  (join units ⋈ watermarks → rows where `last_wrote_ts > committed_through`; frontier = max `last_wrote_ts`;
  a `scope: global` job folds its per-cwd rows to one `__all__` unit). **Delete `ss_newest_mtime`** (the
  forbidden store scan).
- **A3 (Issue 4):** add `SS_SPAWN_TIMEOUT="${SS_SPAWN_TIMEOUT:-90}"` so the spawn ready-wait is tunable.
- **A4 (canary fix):** make `ss_frontmatter_value` strip an unquoted trailing `# comment`.

### Task B — `hook.sh`
- **B1:** compute `DATE="$(date +%Y-%m-%d)"`.
- **B2:** scribe dispatch header → add `date:<DATE>` and change `store:` from the grain to the **store-base**:
  `[scribe diff session:.. job:.. project:.. date:.. cursor:a->b store:<base>]`.
- **B3:** delete the grain `mkdir` and the `.project` marker write.
- **B4:** thread `DATE` to the dispatcher; call the new grant signature.

### Task C — `hook-dispatcher.sh`
- **C1:** after the turn, capture the worker pane, parse `__SCRIBE_RESULT__: wrote|noop`; `ss_units_touch` the
  `(unit, job)` **only on `wrote`** (unit = resolved `pwd -P` cwd, or `__all__` for `scope: global`;
  absent/unparsed ⇒ treat as `wrote`, fail-safe). Lock-timeout ⇒ log-and-continue.
- **C2:** switch to the new grant signature; accept the `DATE` positional.

### Task D — `dream-trigger.sh`
- **D1:** enumerate dirty `(unit, job)` from `ss_units_dirty` — **drop** the `ls <store>/<job>` scan, the
  `ss_newest_mtime` due-check, and the `.project` read.
- **D2:** per dirty unit: grant `$SS_STORE` + the unit's **project-root** (from the registry `cwd`) + `dirs`;
  send components + `since_epoch:<committed_through>`; drive; on success advance `committed_through` to the
  **frontier**.
- **D3:** `scope: global` → the single `__all__` unit; grant `$SS_STORE` + `dirs` (no project-root); `_global`.

### Task E — `spawn-worker.sh`
- **E1:** replace the literal `90` ready-wait with `SS_SPAWN_TIMEOUT` (from A3).

## Stage 3 — Contract cleanup (remove the workarounds)
- Remove `dirs: ["~/.cc-session-scribe/store/**"]` from the three scribe contracts — store-root is now a
  default. daily-journal / doc-updater / insight-observer scribe → back to **no `dirs`**; insight-observer
  **dream** keeps `dirs: ["~/.claude/**"]`.
- Simplify the path-building prose: the worker now **builds from the header components** (incl. `date:` and
  `store:<base>`) instead of "ignore the store token and rebuild." *(Resolves Issue 2 on the contract side.)*

## Stage 4 — Clear generated files
- **VM:** `rm -rf ~/.cc-session-scribe` (cursors / watermarks / units / store / locks).
- **Dev-Mac live store: NOT touched.** The live plugin (cache copy) keeps running the committed version;
  reinstalling it onto the migrated code is a deliberate, separate gate after the VM run is green.

## Stage 5 — Re-run + verify (VM)
- Sync repo → VM; re-register the cleaned contracts; pre-trust dirs.
- Per fixture: **force the scribe** via `hook.sh` (synthetic Stop payload; seed a transcript that meets the
  `scribe-cadence`); then run the **dream via the migrated `dream-trigger.sh`** (it should now find the dirty
  unit from the registry and produce the dream-out). Manual-force fallback only if a non-migration snag hits.
- **VERIFY each path == the layout standard:**
  - daily-journal: scribe `<store>/<project>/<date>/<session>/daily-journal.md` · dream `<project-root>/daily-journal/<date>.md`
  - doc-updater: scribe `…/doc-updater.md` · dream `<store>/<project>/docs/<date>.patch`
  - insight-observer: scribe `<store>/_global/<date>/<session>/insight-observer.md` · dream `~/.claude` worktree + `<store>/_global/proposals/<date>.md`
- **Confirm the mechanism, not just the paths:** no permission denials (the default grant covers every write);
  `__SCRIBE_RESULT__` parsed → a `units` row written; the dream consumes since the watermark and advances
  `committed_through` to the frontier (a second cycle goes clean).

## Execution order + checkpoints
Stage 1 (spec) → Stage 2 A→E (review each script diff) → Stage 3 (contracts) → **commit the migration** →
Stage 4 (clear) → Stage 5 (test, iterate until green). The live dev-Mac plugin is reinstalled only after
Stage 5 passes — a separate gate.

## Decisions (resolved 2026-06-09)
1. **Default grant = the tight `<store>/<project>` subtree** (Lei: "if tight will do, use tighter"). The
   committed spec already states the subtree, so **Stage 1 (spec reconciliation) is dropped** — the spec is
   correct as-is, and every phase is *framework → contract → verify* with each framework diff traceable to a
   committed spec line (per `spec-driven-change`).
2. **Phased — one issue at a time**, each via *discuss → draft focused plan → implement → verify*. Stage-2
   Tasks A–E map onto these phases; Stages 4–5 (clear + verify) run per phase, scoped to that phase's output:
   - **Phase 1 — Grant (Issue 1):** `lib.sh` grants project-root + `<store>/<project>` subtree (or
     `<store>/_global`) by default; contracts drop the `dirs: store/**` workaround. *(Tasks A1; Stage 3 partial.)*
   - **Phase 2 — Dispatch (Issue 2):** `hook.sh` computes `<date>` + sends components; contracts build from
     them instead of rebuilding from scratch. *(Tasks B1–B4, C2; Stage 3 path-prose.)*
   - **Phase 3 — Dirtiness + dream (Issue 3):** units registry + `dream-trigger` rewrite; the *scheduled*
     dream works. *(Tasks A2, C1, D1–D3.)*
   - **Phase 4 — Robustness (Issue 4):** env-tunable spawn timeout + frontmatter comment-strip. *(Tasks A3, A4, E1.)*

## Self-review
Every framework change traces to a committed-spec behavior or a flagged bug (Issue 4). The contracts **shed**
workarounds (net-simpler), resolving Issues 1–2. The dream rewrite + units registry resolve Issue 3; the
timeout/comment fixes resolve Issue 4. The live system is untouched (cache copy, no reinstall). Verification is
path-equality **plus** mechanism (grant covers writes, dirtiness via registry, watermark advances) on the VM.

## Phase 3 — detailed plan (Issue 3: dirtiness + dream)
**Step 1 — spec (`scribe.md`):** sentinel `__SCRIBE_RESULT__: wrote|noop` → **`SCRIBE_RESULT: wrote|noop`**
(wrapper-free; a markdown `__…__` wrap renders bold + is stripped from the captured pane; matched leniently
`SCRIBE_RESULT[: =]+(wrote|noop)`). *(done)*

**Step 2 — framework (review each diff):**
- `lib.sh`: add `SS_UNITS` (`~/.cc-session-scribe/units`, TSV `unit job cwd project_label last_wrote_ts`);
  `ss_units_touch` (atomic upsert under `ss_flock`, mirrors `ss_wm_set`); `ss_units_dirty` (join units ⋈
  watermarks → `(unit,job,cwd,label,frontier)` where `last_wrote_ts > committed_through`; `scope:global`
  folds per-cwd rows to one `__all__` unit, frontier = max). Delete `ss_newest_mtime`.
- `hook-dispatcher.sh`: after the turn, `capture-pane` → lenient-grep the sentinel → `ss_units_touch` on
  `wrote` (absent/unparsed ⇒ wrote, fail-safe; `noop` ⇒ skip). unit = resolved `pwd -P` cwd / `__all__`.
- `dream-trigger.sh`: drive off `ss_units_dirty` (drop `ls JOBSTORE` + `ss_newest_mtime` + `.project`); per
  dirty unit grant `ss_scribe_subtree_dir` + project-root (from the registry `cwd`) + dirs; send the dream
  components (`project/cwd/date/store-base`) + `since_epoch:<committed_through>`; on success advance
  `committed_through` to the frontier. `scope:global` → `__all__`, `<store>/_global`, no project-root.

**Step 3 — contracts:** the three dream roles compose dream-out from the new dream dispatch + Glob their
scribe output by the `<job>.md` leaf windowed by `since_epoch`; the three scribe contracts use the new
`SCRIBE_RESULT` sentinel.

**Step 4 — verify (full chain, VM):** per fixture — force scribe → `units` row appears → run `dream-trigger.sh`
→ dream-out lands at its target (journal→repo, patch→store, insight→`~/.claude`+`_global`) → `committed_through`
advances to the frontier → a second cycle is clean. Flaky-spawn (Issue 4) handled with the manual-spawn fallback.

**Decisions:** sentinel = `SCRIBE_RESULT: wrote|noop` (TUI-safe); dream grant takes the project-root from the
units `cwd` column.
