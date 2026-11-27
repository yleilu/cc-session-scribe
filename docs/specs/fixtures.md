---
title: cc-session-scribe Spec — Reference Fixtures
created: 2026-06-01T19:19:32+08:00
tags:
  - spec
  - cc-session-scribe
  - fixtures
type: spec
related:
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
---

# cc-session-scribe Spec — Reference Fixtures

## Requirements

### Purpose
This spec traces three reference jobs end to end through the scribe and dream pipeline. The traces are the test harness of the design.

### Intent
1. *(proposed)* The reference fixtures must together cover both grains, the three layouts, the three acts and the three write locations of the coverage matrix.
2. *(proposed)* Each fixture must trace end to end through the current scribe and dream mechanism. A step that the mechanism cannot express must be recorded as a design gap.
3. *(proposed)* A change to a fixture must pass a dedicated fixture review for design validation before the change lands in a commit.
4. *(proposed)* Each fixture must follow the recommended leaf convention, so that no dream-out is read again as scribe input.
5. *(proposed)* The daily-journal fixture must declare no `scope` and no `dirs`. Its dream must write one date-keyed entry for each project into the project tree, and a re-run must not duplicate it.
6. *(proposed)* The doc-updater fixture must deliver a reviewable git patch under the store, and it must never edit the working tree of the project.
7. *(proposed)* The insight-observer fixture must be the only fixture with `scope: global` and with declared `dirs`. Its dream must stage `~/.claude` changes in a worktree, vetted by a reviewer helper, for the user to review with their own git.
8. *(proposed)* A fixture must lift the `Bash` clamp only for the phase that needs a shell: the dream phase of doc-updater and of insight-observer.

## Design

### How to use this doc

Serves intents 1, 2, 4 and 8.

Each fixture is traced end-to-end through the pipeline defined in
[[cc-session-scribe/docs/specs/job-agent|job-agent]] /
[[cc-session-scribe/docs/specs/scribe|scribe]] /
[[cc-session-scribe/docs/specs/dream|dream]]. The fixtures themselves are owned by the
job-agent fixtures table; this doc is the **walkthrough**.

These three jobs are chosen to span the design's whole surface — **grain × act ×
write-location × layout** (matrix at the end). For each, we trace the concrete path:

```
Stop hook → gate → scribe worker → store   …   schedule → dream fan-out → window → act
```

**How to review the design with them:** walk each trace. If a step **can't be expressed**
in the current mechanism — a component the framework can't hand, a dir it can't grant, a decision
bash can't make without reading prose — that's a **design gap**, recorded under *Design
checks* or *Open questions*. The frontmatter shown is *illustrative* (enough to trace the mechanics), not
production agent prose.

Shared facts (so the traces don't repeat them):
- The framework is **blind to a job's output** — it never resolves, stats, or scans WHERE a job
  writes. The **contract** owns the output (location + format); the framework hands the worker a
  **COMPONENT SET** and grants the **scope**, then runs the pipeline. The component set is:
  `<store>` (the granted-scope root, `~/.cc-session-scribe/store/`), `<project>` (the writing
  session's human-readable project label, e.g. repo basename), `<project-root>` (that project's
  resolved cwd), `<date>`, `<session>`, `<now>` (the dispatch time `HH:MM` — **scribe-phase only**;
  a worker has no wall clock of its own, so the scribe dispatch header carries it and the dream
  payload does not), `<job>`. Each fixture references these; the framework imposes no layout of its
  own.
- **Named default layout** (the *contract's* convention the fixtures follow, NOT a framework
  partition): per-project scribe writes `<store>/<project>/<date>/<session>/<job>.md`;
  a `scope: global` scribe is project-LESS and writes `<store>/_global/<date>/<session>/<job>.md`.
  The three fixtures share one **recommended leaf convention** (owned by the contract, not the
  framework — described in [[cc-session-scribe/docs/specs/job-agent|job-agent]]): a scribe leaf is
  conventionally named `<job>.md` so the dream phase can glob/locate its own job's output; a
  dream-out leaf conventionally is not `<job>.md` (anti-self-ingest, so a dream's own output is
  never re-globbed as fresh scribe input); a job with a dream phase conventionally includes a
  `<date>` component so the dream can window. `job-verify` *advises* (warns) on the convention; the
  framework requires none of it, and a contract that deviates owns the coherence consequence. Scribe
  is **always per-session**; only its `_global` vs per-`<project>` partition reflects the job's
  `scope`.
- **Grant model.** The framework grants the **`<store>/<project>` subtree** (per-project jobs) — or
  **`<store>/_global`** for a `scope: global` job — plus the **project-root** (default, per-project
  jobs only; omitted for global) plus the contract's declared **`dirs`** — the full allowlist,
  `--add-dir`-granted **at spawn**. (The store subtree is what lets a worker reach its own I/O:
  scribe writes its scribe-out under `<store>/<project>/…` and dream reads it there; the
  project-root is not the store.)
  Workers spawn **headless** (`claude -p`, marker env + `ENABLE_PROMPT_CACHING_1H=1`): scribe
  **resumes** a warm per-`(session, job)` session (`--resume <worker-session-id>`; `--session-id
  <uuid>` on the first turn), dream is **cold** (no `--resume`). Safe-write
  spawns use `--disallowed-tools "Bash"` + `acceptEdits`; an `allow-bash` spawn uses
  `bypassPermissions` (no clamp, unconfined by `--add-dir`). `allow-bash` is **per-phase**
  (see [[cc-session-scribe/docs/specs/job-agent|job-agent]]): doc-updater and insight-observer both
  declare `allow-bash: dream`, so only their **dream** spawn runs `bypassPermissions` while their
  **scribe** worker stays `acceptEdits` + Bash-clamped. Under
  `acceptEdits` in-scope writes auto-approve and the driver's only runtime job is to **deny** any
  permission prompt that appears (a truly out-of-allowlist, off-script write) so the worker
  doesn't stall — no path parsing, no runtime `/add-dir`, no membership logic.
- **Dirtiness via the units registry, not a store scan.** A scribe `wrote` signal touches the
  **units registry** (`~/.cc-session-scribe/units`: `unit  job  cwd  project_label  last_wrote_ts`),
  setting `last_wrote_ts`. A `(unit, job)` is **due** when `last_wrote_ts` exceeds its
  `committed_through` (in `watermarks`). The framework **never scans the store** to find work.
- Dream fans out **per-project automatically** unless `scope: global`. `committed_through`
  advances only on success — to the consumed frontier — clearing that unit's dirtiness;
  per-project rows advance independently.

### Review workflow

Serves intent 3.

Because these fixtures live in the repo, changes to them are **code changes** and pass a
**review gate before they are applied** — i.e. before they land in a commit: the change is
drafted, reviewed, findings addressed, then committed (with approval).

Fixtures are reviewed by their **own dedicated reviewer with its own rule set**, separate from
a generic code or prose review. A fixture review judges **design-validation** — does the
fixture faithfully exercise the current mechanisms, and does any step it needs expose a design
gap? — not writing quality. The reviewer and its rules are defined separately; this note only
records that the gate and the dedicated fixture-reviewer exist.

---

### 1 — daily-journal

Serves intents 2, 4 and 5.

**What & why.** A per-project work journal: log each session as it happens, then once a day
consolidate a project's sessions into one running journal. Stresses the **simplest path** —
single-file layout, **auto per-project** fan-out (no `scope`), **create/append** act, default
dirs only (no `dirs`), and append **idempotency**.

**Layout & frontmatter** — single file `~/.claude/agents/daily-journal.md`:

```yaml
---
name: daily-journal
description: Per-project work journal — logs each session, consolidates one journal per project per day.
model: sonnet
cc-session-scribe: daily-journal     # identification (single-file = job name)
scribe-cadence: 5msg                 # default; throttle trivial turns
dream-schedule: "02:00"              # nightly
# no scope  → auto per-project
# dirs: project-root is granted by default; this contract adds none for scribe
#        (dream writes into <project-root>, already in the default grant)
---
# daily-journal
Scribe: append one terse, ISO-timestamped bullet of what this session did
(files touched, decisions, blockers) to this session's scribe-out
`<store>/<project>/<date>/<session>/daily-journal.md`.
Dream: read this project's session scribe-out new since the watermark; append/overwrite
**one dated entry** in the project's OWN journal at
`<project-root>/daily-journal/<date>.md`, keyed by date (idempotent on re-run).
```

**Scribe trace.** Session Stop → `hook.sh` (marker absent) → dispatcher computes the diff,
gate passes at ≥5 msgs → a **warm** `daily-journal` worker for *(this session, daily-journal)* —
resumed headless via `claude -p --resume <worker-session-id>` (the first turn mints the id with
`--session-id <uuid>`), handed the component set (`<store>`, `<project>`, `<project-root>`,
`<date>`, `<session>`, `<job>`) and granted the **`<store>/<project>` subtree** + the
**project-root** (default; no extra `dirs`) → the contract writes its scribe-out
`<store>/<project>/<date>/<session>/daily-journal.md` (inside the granted store subtree). On its `wrote` signal the
dispatcher touches the **units registry** (sets `last_wrote_ts` for unit = this session's cwd).
Each subsequent qualifying Stop **resumes the same session** with the new diff as the dispatch
(the user-turn tail), so the worker receives only the delta and reuses the 1-hour prompt cache.

**Dream trace.** 02:00 tick → due-check against the **units registry**: for **each unit** whose
`last_wrote_ts` exceeds its `committed_through` (auto per-project — each per-project session cwd
is its own unit) → spawn a **cold** `daily-journal` worker for *(unit, daily-journal)* (dream is
always cold — no `--resume`, cycles are past the cache TTL), handed the component set and granted
the **`<store>/<project>` subtree** (to read the scribe-out) + the **project-root** (default; no
extra `dirs`), with the watermark in the dispatch → the contract reads the project's session
scribe-out new since the watermark and
appends today's entry to its dream-out `<project-root>/daily-journal/<date>.md` — into the
**project's own repo**, and with a `<date>.md` leaf that conventionally is not `<job>.md`
(anti-self-ingest) → on success, that unit's `committed_through` advances to the consumed
frontier, clearing its dirtiness. (Scribe-out and dream-out live in **different** trees —
`<store>/…` vs `<project-root>/…` — so the dream can't re-ingest its own output; the framework
imposes none of this, it's the contract's layout, a `job-author` skill concern.)

**Design checks.**
- **Auto per-project with no field** — bash already keys by project, so the per-project
  journal needs neither `scope` nor `dirs`. The minimal job really is minimal.
- **Single file, both phases** — the same file is spawned for scribe and dream; the
  framework signals which phase. Confirms single-mode covers both phases.
- **Independent watermarks** — a crash journaling project A doesn't reprocess project B.
- **Append idempotency** — keying the entry by date (`<date>.md`) means a re-run (crash before
  watermark advance) overwrites rather than duplicates (dream-spec idempotency rule).
- **User-facing output in the project, not plumbing** — the **scribe-out** stays in the
  opaque `<store>`, but the **dream-out** is the user-facing journal and lands in the project's
  **own repo** (`<project-root>/daily-journal/<date>.md`), reachable under the **default**
  project-root grant with **no `dirs`**. Confirms a contract can keep raw notes in the store yet
  deliver the consolidated artifact where the user actually wants it.

---

### 2 — doc-updater

Serves intents 2, 4, 6 and 8.

**What & why.** Keep each project's **own docs** in step with what its sessions actually did.
Stresses **multi-agent layout without a helper** (separate scribe/dream roles for distinct
tools/model), **auto per-project**, a **reviewable-patch** act (a git patch saved to the store,
reviewed then applied by the user — nothing auto-applied) using only the **default project-root
grant — no `dirs`**, and **per-project convention discovery** (each project has its own doc
location + format, which the worker must read out of the project).

**Layout & frontmatter** — folder `~/.claude/agents/doc-updater/`:

```
doc-updater/
  main.md        # manifest (job keys)            ← bash reads job keys here
  scribe.md      # name: doc-updater--scribe       (entry; scribe phase)
  dream.md       # name: doc-updater--dream        (entry; dream phase)
```

```yaml
# main.md
---
cc-session-scribe: doc-updater
scribe-cadence: 5msg
dream-schedule: "6h"
allow-bash: dream    # lift the Bash clamp for the DREAM spawn only (git diff → patch);
                     # the scribe worker stays acceptEdits + Bash-clamped
# no scope → auto per-project ;  default project-root grant covers reading conventions
---
# doc-updater
Brief: keep each project's docs consistent with its sessions.
## Workflow
- scribe (doc-updater--scribe): note doc-relevant changes (new commands, renamed
  files, changed behavior) to this session's scribe-out
  `<store>/<project>/<date>/<session>/doc-updater.md`.
- dream (doc-updater--dream): per project, read the session scribe-out; **discover
  this project's doc conventions** (read its CLAUDE.md / docs/ / README); emit a
  reviewable **git patch** as dream-out `<store>/<project>/docs/<date>.patch` —
  the user reviews it, then applies it; nothing is auto-applied.
```

```yaml
# dream.md  (distinct tools from scribe — needs Glob/Grep to find docs + Bash to diff a patch)
---
name: doc-updater--dream
description: Draft a reviewable doc-update patch for this project from its session scribe-out.
tools: [Read, Write, Glob, Grep, Bash]
model: sonnet
# allow-bash is the job-level key in main.md (= dream) — the dream spawn runs bypassPermissions
---
```

**Scribe trace.** Same shape as daily-journal: per-session `doc-updater--scribe` worker writes
doc-relevant notes to its scribe-out `<store>/<project>/<date>/<session>/doc-updater.md`; the
`wrote` signal touches the **units registry** for this session's unit.

**Dream trace.** 6h tick → due-check against the **units registry** → per dirty per-project unit,
spawn `doc-updater--dream` for *(unit, doc-updater)*, handed the component set and granted the
**`<store>/<project>` subtree** (read the scribe notes + write the patch under it) + the
**project-root** (default — read conventions + diff the tree) → worker globs the project to learn
where docs live and their format, drafts the changes, then writes a **git patch** as its dream-out
`<store>/<project>/docs/<date>.patch` (leaf `<date>.patch`, conventionally not `<job>.md`).
Nothing is auto-applied: the **user reviews then applies** the patch. → success advances that
unit's `committed_through` to the consumed frontier.

**Design checks.**
- **Multi-agent without a helper** — `main.md` + two role files exists purely to give the
  scribe and dream phases **different `tools:`** (dream adds `Bash`+`Glob`/`Grep` to discover docs
  and build a git patch; scribe doesn't). Tests the multi layout distinct from insight-observer's
  *with-helper* case.
- **Read conventions under the default grant; deliver a reviewable patch** — (auto
  per-project — the default grants the **project-root**; no scope key), so **reading** the
  project's own docs needs **no `dirs`**, and the contract delivers a `<store>/<project>/docs/
  <date>.patch` rather than auto-editing. The user reviews then applies — the framework neither
  edits the project nor knows where the patch went.
- **Per-project location/format is the contract's job** — bash hands the worker the
  project-root; the **worker reads** the project's conventions. This is exactly the "framework is
  location-agnostic; the contract owns where/how" line — and the project-root grant gives read
  access, so discovery works.
- **Minor — "doc-relevant" is a judgment the scribe worker makes.** Fine (it's the user's
  workflow), but it means the gate (`5msg`) can pass on turns with nothing doc-relevant; the
  worker then writes an empty/no-op note. Acceptable, but confirms the gate is a *cheapness*
  throttle, not a *relevance* filter — relevance is the worker's call.

---

### 3 — insight-observer

Serves intents 2, 4, 7 and 8.

**What & why.** Spot **cross-project** patterns and improve the **global** `~/.claude` config.
Stresses everything the other two don't: **`scope: global`** (one cross-project run, single
watermark), a **multi-agent job with a helper** (a reviewer spawned via the Agent tool), a
**declared `dirs`** for a **sensitive global** location (`~/.claude`, `job-verify`-flagged),
**spawn-time `--add-dir` granting**, **session-wide dir inheritance** (the helper inherits the
grant), and **no-framework-git** (the user reviews the staged `~/.claude` worktree themselves).

**Layout & frontmatter** — folder `~/.claude/agents/insight-observer/`:

```
insight-observer/
  main.md        # manifest (job keys)
  scribe.md      # name: insight-observer--scribe     (entry; scribe phase)
  dream.md       # name: insight-observer--dream       (entry; dream phase; carries dirs)
  reviewer.md    # name: insight-observer--reviewer    (helper; the dream-worker spawns it)
```

```yaml
# main.md
---
cc-session-scribe: insight-observer
dream-schedule: "08:00, 20:00"
scope: global          # one cross-project dream run
allow-bash: dream      # lift the Bash clamp for the DREAM spawn only (stage a ~/.claude worktree);
                       # the scribe worker stays acceptEdits + Bash-clamped
# no scribe-cadence → default 5msg
---
# insight-observer
Brief: find cross-project friction; propose improvements to ~/.claude.
## Workflow
- scribe (insight-observer--scribe): note friction/patterns per session to the
  project-LESS global scribe-out `<store>/_global/<date>/<session>/insight-observer.md`.
- dream (insight-observer--dream): across ALL projects, synthesize insights;
  stage edits in a ~/.claude **worktree** and spawn insight-observer--reviewer to
  vet each; write a proposal at `<store>/_global/proposals/<date>.md`.
```

```yaml
# dream.md  (carries dirs + Agent tool to spawn the reviewer)
---
name: insight-observer--dream
description: Synthesize cross-project insights and edit ~/.claude, gated by a reviewer.
tools: [Read, Edit, Write, Glob, Grep, Agent]
dirs: ["~/.claude/**"]    # extra (beyond defaults); sensitive → job-verify flags it
model: opus
---
```

**Scribe trace.** Per-session `insight-observer--scribe` worker notes friction to the
**project-LESS** global scribe-out `<store>/_global/<date>/<session>/insight-observer.md` — a
`scope: global` job partitions under `_global`, **not** under a `<project>` (global has none).
**Scribe is per-session regardless of `scope`** (scope steers only the `_global` vs per-project
partition). On its `wrote` signal the dispatcher touches the **units registry** with unit =
`__all__` (the global dirtiness key), while still recording the writing session's `cwd` +
`project_label` so even a global unit shows which project produced the signal.

**Dream trace.** 08:00 (or 20:00) tick → `scope: global` ⇒ the `__all__` unit is the **one** unit
for the whole job; due when its `last_wrote_ts` exceeds the single `committed_through` → spawn one
**cold** `insight-observer--dream` worker (dream is always cold — no `--resume`), granted **at
spawn** (via `--add-dir`) the full allowlist:
the **`<store>/_global` subtree** (read all projects' global scribe-out under `<store>/_global/…`)
∪ the declared `dirs` (`~/.claude`) — **no project-root** (global has none) — with the single
watermark in the dispatch → worker
synthesizes across projects, stages edits in a **`~/.claude` worktree**, spawns
**`insight-observer--reviewer`** (Agent tool) to vet each; insight-observer declares
`allow-bash: dream`, so this dream spawn runs `bypassPermissions` — staging into the `~/.claude`
worktree (its declared `dirs` grant)
proceeds with **no prompt** (bypass does not gate writes). It also writes a proposal as dream-out
`<store>/_global/proposals/<date>.md` (leaf `<date>.md`, conventionally not `<job>.md`) → the
single `committed_through` advances on success. The user later reviews the staged worktree changes
with their **own git**.

**Design checks.**
- **`scope: global` = one run, one watermark** — bash spawns a single worker for the
  `__all__` unit, granted the `<store>/_global` subtree to read every project's `_global`
  scribe-out; the cross-project view (impossible per-project) is exactly what justifies the one
  opt-in field.
- **Helper via the Agent tool, namespaced** — the dream-worker spawns
  `insight-observer--reviewer` because the framework keeps `Task`/`Agent` **iff** it is in the
  worker's `tools:` (here it is), and the helper is a registered `<job>--<role>` agent. Tests
  multi-agent **with** orchestration.
- **`dirs` in the role file, granted at spawn** — `~/.claude` is declared in `dream.md`
  (not `main.md`), unioned into the allowlist, and `--add-dir`-granted **at spawn**. Because
  insight-observer declares `allow-bash: dream` (→ the dream spawn runs `bypassPermissions`),
  `--add-dir`/`dirs` is **advisory,
  not runtime-enforced** at dream time (bypass ignores it; `job-verify` still flags `~/.claude`
  loudly), and
  the driver's deny-out-of-scope guard — an `acceptEdits` property — does **not** apply here.
- **Session-wide inheritance is a feature here** — the reviewer sub-agent inherits the
  `~/.claude` grant (it may need to read the proposed target). Confirms "union is session-wide,
  not per-agent" is the *intended* behavior, not just a limitation.
- **No framework git** — the worker stages a `~/.claude` worktree and writes a proposal to
  `<store>/_global/proposals/<date>.md`; review is the user's, post-hoc. The framework neither
  commits nor knows where the proposal landed.

---

### Cross-fixture coverage matrix

Serves intents 1 and 8.

| dimension | daily-journal | doc-updater | insight-observer |
|---|---|---|---|
| **layout** | single file | multi (no helper) | multi (+ reviewer) |
| **grain (`scope`)** | auto per-project | auto per-project | `global` |
| **dream worker count** | one per project | one per project | one (all projects) |
| **act** | create/append | reviewable patch | staged worktree + proposal |
| **scribe-out (contract)** | `<store>/<project>/<date>/<session>/daily-journal.md` | `<store>/<project>/<date>/<session>/doc-updater.md` | `<store>/_global/<date>/<session>/insight-observer.md` |
| **dream-out (contract)** | `<project-root>/daily-journal/<date>.md` | `<store>/<project>/docs/<date>.patch` | `~/.claude` worktree + `<store>/_global/proposals/<date>.md` |
| **grant** | `<store>/<project>` subtree + project-root | `<store>/<project>` subtree + project-root | `<store>/_global` subtree + `~/.claude` (declared `dirs`) |
| **`dirs` declared?** | no | no | yes (in `dream.md`) |
| **helper agents?** | no | no | yes (Agent tool) |
| **watermark** | per-project, independent | per-project, independent | single (global) |
| **idempotency mode** | date-keyed append | date-keyed convergent patch | convergent + global |

**`allow-bash` IS exercised** — by doc-updater and insight-observer (both declare
`allow-bash: dream`, so only their dream spawn runs `bypassPermissions`; their scribe workers stay
`acceptEdits` + Bash-clamped). The whole-job `allow-bash: true` value is not exercised by any
fixture.

## Acceptance criteria

- [ ] The coverage matrix shows auto per-project and `global` grain, single, multi and multi-with-helper layout, and three different acts and write locations (intent 1).
- [ ] For each step of each trace, a review names the job-agent, scribe or dream spec section that expresses the step, or the step is in *Open questions* (intent 2).
- [ ] Each commit that changes a fixture has a dedicated fixture review before the commit (intent 3).
- [ ] Each fixture scribe leaf is `<job>.md`, no fixture dream-out leaf is `<job>.md`, and each fixture dream-out path holds `<date>` (intent 4).
- [ ] The daily-journal frontmatter holds no `scope` key and no `dirs` key (intent 5).
- [ ] Two daily-journal dream runs on the same date and the same scribe-out give one entry in `<project-root>/daily-journal/<date>.md` (intent 5).
- [ ] After a doc-updater dream run, `git status --porcelain` in the project root shows no change, and `<store>/<project>/docs/<date>.patch` exists (intent 6).
- [ ] insight-observer is the only fixture whose frontmatter holds `scope: global` or a `dirs` key (intent 7).
- [ ] After an insight-observer dream run, the `~/.claude` repo has no new commit by the worker (intent 7).
- [ ] The scribe spawn of each fixture has `--disallowed-tools Bash`. Only the dream spawn of doc-updater and of insight-observer runs without it (intent 8).

## Open questions

- **doc-updater — patch idempotency is subtler than append.** On a crash-replay the worker
  re-drafts a patch for docs it already targeted; the date-keyed `<date>.patch` **overwrites**
  (so re-runs don't accumulate files), but the *patch content* must still **converge** against
  the current tree, which is harder to guarantee than date-keyed appends. The dream-spec
  idempotency note is written around append jobs — does it give enough guidance for *patch*
  jobs? Flag for the `job-author` skill.
  - Related gap: **Idempotency guidance for *convergent* jobs** (doc-updater's patch, insight-observer's
    staged edits) is thinner than for append jobs — the `job-author` skill should cover convergent
    patches/edits, not just keyed appends. *(M3 — job-author skill.)*
- **insight-observer — coarse global watermark wastes work on crash.** One watermark for the
  whole `__all__` unit means a crash after synthesizing 9/10 projects reprocesses all 10 next
  cycle. This is the accepted cost of `global` (recorded in the dream/job-agent discussion); the
  fixture makes it concrete. Acceptable, but the `job-author` skill should warn global jobs to
  keep the act idempotent.
- **insight-observer — `~/.claude` must be a git repo for the staged-worktree act + "user
  reviews via their own git" to hold.** True for this maintainer; a general user may not version
  `~/.claude`. Staging into a **worktree** presupposes a repo (more than just *review* assuming
  git now) — a contract for an unversioned `~/.claude` would need a different act. Worth a README
  note; the fixture documents the assumption rather than forcing a mechanism change.
  - Related gap: **`~/.claude` act + review affordance assume a git repo** — the staged-worktree act presupposes
    a versioned `~/.claude`; the README should state this and the review workflow expects the same.
    *(M3 — user docs.)*
- **Not exercised by any fixture:** single-phase (scribe-only / dream-only)
  jobs, the `scribe-cadence` interval form (`<n>m`/`<n>h`) and its `<n>msg | <interval>`
  OR-combinator, and the `dream-schedule` `<n>d` (days) form plus the anchored
  `<interval> @ HH:MM` form (all clock-time forms — not only the anchored one — need
  `date -j` math). Consider a fourth, smaller fixture or explicit unit coverage in the
  verification suite. *(M1/M3 — test coverage.)*
- **Scribe-phase allowlist deny not triggered by any fixture:** daily-journal and doc-updater
  declare no `dirs`, and insight-observer's `dirs` are dream-phase — so no reference fixture
  ever attempts a scribe-phase out-of-allowlist write that the driver must deny. **M1 must
  exercise the relay deny** via a synthetic scribe-phase out-of-allowlist write (or an interim
  test fixture). *(M1 — test coverage.)*
- *How to use this doc* says that the job-agent fixtures table owns the fixtures. Job-agent → *Reference jobs (test fixtures)* names this spec as the SSOT for the fixtures. Which spec is the SSOT?
