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

# Spec — Reference Fixtures

> Status: `draft`. Three reference jobs that double as the design's **test harness**.
> Each is traced end-to-end through the pipeline defined in
> [[cc-session-scribe/docs/specs/job-agent|job-agent]] /
> [[cc-session-scribe/docs/specs/scribe|scribe]] /
> [[cc-session-scribe/docs/specs/dream|dream]]. The fixtures themselves are owned by the
> job-agent fixtures table; this doc is the **walkthrough**.

## Purpose & how to use this doc

These three jobs are chosen to span the design's whole surface — **grain × act ×
write-location × layout** (matrix at the end). For each, we trace the concrete path:

```
Stop hook → gate → scribe worker → store   …   schedule → dream fan-out → window → act
```

**How to review the design with them:** walk each trace. If a step **can't be expressed**
in the current mechanism — a path the framework can't form, a dir it can't grant, a decision
bash can't make without reading prose — that's a **design gap**, recorded under *Design
checks*. The frontmatter shown is *illustrative* (enough to trace the mechanics), not
production agent prose.

Shared facts (so the traces don't repeat them):
- Scribe is **always per-session** and **scope-free**; it writes the fixed partition
  `<store>/<job>/<project>/<session>/` (`<store>` = `~/.cc-session-scribe/store/`).
- Workers spawn as **interactive `claude --agent`** (tmux + `send-keys`), marker env. Safe-write
  jobs use `--disallowed-tools "Bash"` + `acceptEdits` + a generated allow-list; **`allow-bash`
  jobs (doc-updater, insight-observer) use `bypassPermissions`** (no clamp, unconfined by
  `--add-dir`). The full allowlist — defaults (the store partition + the unit's project dir) ∪
  the unioned `dirs` — is granted **via `--add-dir` at spawn**; under `acceptEdits` in-scope
  writes auto-approve and the driver's only runtime job is
  to **deny** any permission prompt that appears (a truly out-of-allowlist, off-script write) so
  the worker doesn't stall — no path parsing, no runtime `/add-dir`, no membership logic.
- Dream fans out **per-project automatically** unless `scope: global`. `committed_through`
  advances only on success; per-project rows advance independently.

## Review workflow

Because these fixtures live in the repo, changes to them are **code changes** and pass a
**review gate before they are applied** — i.e. before they land in a commit: the change is
drafted, reviewed, findings addressed, then committed (with approval).

Fixtures are reviewed by their **own dedicated reviewer with its own rule set**, separate from
a generic code or prose review. A fixture review judges **design-validation** — does the
fixture faithfully exercise the current mechanisms, and does any step it needs expose a design
gap? — not writing quality. The reviewer and its rules are defined separately; this note only
records that the gate and the dedicated fixture-reviewer exist.

---

## 1 — daily-journal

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
# no dirs   → writes the store (default)
---
# daily-journal
Scribe: append one terse, ISO-timestamped bullet of what this session did
(files touched, decisions, blockers) to this session's notes file.
Dream: read this project's session notes new since the watermark; append/overwrite
**one dated entry** in the project's JOURNAL, keyed by date (idempotent on re-run).
```

**Scribe trace.** Session Stop → `hook.sh` (marker absent) → dispatcher computes the diff,
gate passes at ≥5 msgs → warm `daily-journal` worker for *(this session, daily-journal)*,
granted `<store>/daily-journal/<project>/<session>/` + the project dir → it appends a bullet
to `…/<session>/notes.md`. Subsequent turns resume the warm session, `send-keys` the new
diff.

**Dream trace.** 02:00 tick → due-check: for **each project** with output past its watermark
(auto per-project — bash routed every note by project) → spawn a fresh `daily-journal` worker
for *(project, daily-journal)*, granted the project's store subtree
`<store>/daily-journal/<project>/` + project dir, `send-keys` the watermark → it reads the
project's session notes since the watermark and appends today's entry to
`<store>/daily-journal/<project>/JOURNAL.md` → on success, that project's `committed_through`
advances. (Note the dream grant is **one level up** — `…/<project>/` — from the per-session
scribe grant `…/<project>/<session>/`, so it spans all the project's sessions *and* can write
the project-level `JOURNAL.md`.) Because `JOURNAL.md` lands in the same `<project>/` subtree it
reads notes from, the worker should read the `<session>/` partitions specifically, not the
subtree root, to avoid re-ingesting its own output — the framework won't enforce this, so it's
a `job-author` skill contract concern.

**Design checks.**
- ✅ **Auto per-project with no field** — bash already keys by project, so the per-project
  journal needs neither `scope` nor `dirs`. The minimal job really is minimal.
- ✅ **Single file, both phases** — the same file is spawned for scribe and dream; the
  framework signals which phase. Confirms single-mode covers both phases.
- ✅ **Independent watermarks** — a crash journaling project A doesn't reprocess project B.
- ✅ **Append idempotency** — keying the entry by date means a re-run (crash before watermark
  advance) overwrites rather than duplicates (dream-spec idempotency rule).
- ⚠️ **Open question — is the store the right home for a *user-facing* journal?** As written
  the journal lands in `~/.cc-session-scribe/store/`, which is plumbing. A real user likely
  wants it in their vault/project — expressible today by adding `dirs` + a contract path, but
  worth deciding whether the *default* example should model that. (No mechanism gap; a
  defaults/ergonomics choice.)

---

## 2 — doc-updater

**What & why.** Keep each project's **own docs** in step with what its sessions actually did.
Stresses **multi-agent layout without a helper** (separate scribe/dream roles for distinct
tools/model), **auto per-project**, the **modify-existing** act **inside the project tree**
(the default project dir — no `dirs`), and **per-project convention discovery** (each project
has its own doc location + format, which the worker must read out of the project).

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
# no scope → auto per-project ;  no dirs → writes the project tree (default)
---
# doc-updater
Brief: keep each project's docs consistent with its sessions.
## Workflow
- scribe (doc-updater--scribe): note doc-relevant changes (new commands, renamed
  files, changed behavior) for this session.
- dream (doc-updater--dream): per project, read the session notes; **discover this
  project's doc conventions** (read its CLAUDE.md / docs/ / README); update the
  affected docs **in place**, matching the project's location + format.
```

```yaml
# dream.md  (distinct tools from scribe — needs Edit + Glob/Grep to find & modify docs)
---
name: doc-updater--dream
description: Update this project's own docs from its session notes.
tools: [Read, Edit, Write, Glob, Grep]
model: sonnet
---
```

**Scribe trace.** Same shape as daily-journal: per-session `doc-updater--scribe` worker writes
doc-relevant notes to `<store>/doc-updater/<project>/<session>/`.

**Dream trace.** 6h tick → per project with new output → spawn `doc-updater--dream` for
*(project, doc-updater)*, granted `<store>/doc-updater/<project>/` (read notes) + the **project
dir** (read conventions + write docs) → worker globs the project to learn where docs live and
their format, then edits them in place → success advances the project's watermark.

**Design checks.**
- ✅ **Multi-agent without a helper** — `main.md` + two role files exists purely to give the
  scribe and dream phases **different `tools:`** (dream needs `Edit`; scribe doesn't). Tests
  the multi layout distinct from insight-observer's *with-helper* case.
- ✅ **Write into the project tree = default** — (auto per-project — the default grants the
  project dir; no scope key), so modifying the project's own docs needs **no `dirs`**.
- ✅ **Per-project location/format is the contract's job** — bash hands the worker the project
  dir; the **worker reads** the project's conventions. This is exactly the "framework is
  location-agnostic; the contract owns where/how" line — and `--add-dir` grants read+write, so
  discovery works.
- ⚠️ **Open question — modify-existing idempotency is subtler than append.** On a crash-replay
  the worker re-edits docs it already edited; edits must **converge** (re-applying yields no
  change), which is harder to guarantee than date-keyed appends. The dream-spec idempotency
  note is written around append jobs — does it give enough guidance for *modify* jobs? Flag
  for the `job-author` skill.
- ⚠️ **Minor — "doc-relevant" is a judgment the scribe worker makes.** Fine (it's the user's
  workflow), but it means the gate (`5msg`) can pass on turns with nothing doc-relevant; the
  worker then writes an empty/no-op note. Acceptable, but confirms the gate is a *cheapness*
  throttle, not a *relevance* filter — relevance is the worker's call.

---

## 3 — insight-observer

**What & why.** Spot **cross-project** patterns and improve the **global** `~/.claude` config.
Stresses everything the other two don't: **`scope: global`** (one cross-project run, single
watermark), a **multi-agent job with a helper** (a reviewer spawned via the Agent tool), a
**declared `dirs`** for a **sensitive global** location (`~/.claude`, `job-verify`-flagged),
**spawn-time `--add-dir` granting**, **session-wide dir inheritance** (the helper inherits the
grant), and **no-framework-git** (the user reviews the global edits themselves).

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
# no scribe-cadence → default 5msg
---
# insight-observer
Brief: find cross-project friction; propose improvements to ~/.claude.
## Workflow
- scribe (insight-observer--scribe): note friction/patterns per session.
- dream (insight-observer--dream): across ALL projects, synthesize insights;
  draft edits to ~/.claude; spawn insight-observer--reviewer to vet each edit;
  write only the approved ones.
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

**Scribe trace.** Per-session `insight-observer--scribe` worker notes friction to
`<store>/insight-observer/<project>/<session>/` — same partition as the others; **scribe is
identical regardless of `scope`** (scope is dream-only).

**Dream trace.** 08:00 (or 20:00) tick → `scope: global` ⇒ **one** unit for the whole job →
spawn one fresh `insight-observer--dream` worker, granted **at spawn** (via `--add-dir`) the
full allowlist: the **whole** store subtree `<store>/insight-observer/` (read all projects) ∪
the declared `dirs` (`~/.claude`) — **no single project dir** (global has none) —
`send-keys` the single watermark → worker synthesizes across projects, drafts an edit to
`~/.claude/…`, spawns **`insight-observer--reviewer`** (Agent tool) to vet it; insight-observer
is `allow-bash` so the worker runs `bypassPermissions` — the write into `~/.claude` (its declared
`dirs` grant) proceeds with **no prompt** (bypass does not gate writes) → worker
writes approved edits → the single `committed_through` advances on success. The user later
reviews the `~/.claude` diff with their **own git**.

**Design checks.**
- ✅ **`scope: global` = one run, one watermark** — bash spawns a single worker over all
  projects' store; the cross-project view (impossible per-project) is exactly what justifies
  the one opt-in field.
- ✅ **Helper via the Agent tool, namespaced** — the dream-worker spawns
  `insight-observer--reviewer` because the framework keeps `Task`/`Agent` **iff** it is in the
  worker's `tools:` (here it is), and the helper is a registered `<job>--<role>` agent. Tests
  multi-agent **with** orchestration.
- ✅ **`dirs` in the role file, granted at spawn** — `~/.claude` is declared in `dream.md`
  (not `main.md`), unioned into the allowlist, and `--add-dir`-granted **at spawn**. Because
  insight-observer is `allow-bash` (→ `bypassPermissions`), `--add-dir`/`dirs` is **advisory,
  not runtime-enforced** (bypass ignores it; `job-verify` still flags `~/.claude` loudly), and
  the driver's deny-out-of-scope guard — an `acceptEdits` property — does **not** apply here.
- ✅ **Session-wide inheritance is a feature here** — the reviewer sub-agent inherits the
  `~/.claude` grant (it may need to read the proposed target). Confirms "union is session-wide,
  not per-agent" is the *intended* behavior, not just a limitation.
- ✅ **No framework git** — the worker just writes `~/.claude`; review is the user's, post-hoc.
- ⚠️ **Open question — coarse global watermark wastes work on crash.** One watermark for the
  whole job means a crash after synthesizing 9/10 projects reprocesses all 10 next cycle. This
  is the accepted cost of `global` (recorded in the dream/job-agent discussion); the fixture
  makes it concrete. Acceptable, but the `job-author` skill should warn global jobs to keep
  the act idempotent.
- ⚠️ **Open question — `~/.claude` must be a git repo for "user reviews via their own git" to
  hold.** True for this maintainer; a general user may not version `~/.claude`. The act still
  *writes* safely (scoped, reviewer-gated); only the *review* affordance assumes git. Worth a
  README note, not a mechanism change.

---

## Cross-fixture coverage matrix

| dimension | daily-journal | doc-updater | insight-observer |
|---|---|---|---|
| **layout** | single file | multi (no helper) | multi (+ reviewer) |
| **grain (`scope`)** | auto per-project | auto per-project | `global` |
| **dream worker count** | one per project | one per project | one (all projects) |
| **act** | create/append | modify-existing | modify-global |
| **write location** | store (default) | project tree (default) | `~/.claude` (declared `dirs`) |
| **`dirs` declared?** | no | no | yes (in `dream.md`) |
| **helper agents?** | no | no | yes (Agent tool) |
| **watermark** | per-project, independent | per-project, independent | single (global) |
| **idempotency mode** | date-keyed append | convergent modify | convergent + global |

## Gaps surfaced (for action)

- **Idempotency guidance for *modify* jobs** (doc-updater, insight-observer) is thinner than
  for append jobs — the `job-author` skill should cover convergent edits, not just keyed
  appends. *(M3 — job-author skill.)*
- **Defaults ergonomics** — should the daily-journal *example* model writing to the vault/
  project (via `dirs`) rather than the store, so the starter job is immediately useful?
  *(Authoring decision, M1/M3.)*
- **`~/.claude` review affordance assumes git** — README should state the global-edit review
  workflow expects a versioned target. *(M3 — user docs.)*
- **`allow-bash` IS exercised** — by doc-updater and insight-observer (both run `bypassPermissions`).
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
