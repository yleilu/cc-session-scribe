---
title: cc-session-scribe Spec — Job-agent
created: 2026-05-31T18:32:23+08:00
tags:
  - spec
  - cc-session-scribe
  - job-agent
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/core-constraints]]"
---

# Spec — Job-agent

> Status: `draft`. Defines the **job-agent contract** — the user's program. The
> [[cc-session-scribe/docs/specs/scribe|scribe]] and
> [[cc-session-scribe/docs/specs/dream|dream]] specs describe how the framework *works
> with* a job-agent; this doc defines what one *is*. Governed by
> [[cc-session-scribe/docs/core-constraints|the charter]].

## What a job-agent is

A user-authored program under `~/.claude/agents/`. It describes a workflow for the two
pipelines; the user owns everything inside it, the framework only runs it. The contract is
**dual-readable** — plain bash parses the frontmatter and locates what it needs, *and* an
LLM reading the files understands them directly. (Single-file jobs need no registration;
multi-mode jobs are built from registered Claude Code agents — see Layouts.)

---

## The required core: the workers

A job provides a **scribe-worker and/or a dream-worker** — **at least one** (scribe-only,
dream-only, or both). These are the **only** things the framework spawns:

| worker | phase | does |
|---|---|---|
| **scribe-worker** | scribe | observe the transcript → write a file |
| **dream-worker** | dream | analyze the scribe files → act |

That is the entire required contract: whichever phase(s) the job participates in, it
provides that worker. Everything else a job might do is optional — see *Beyond the
minimum*.

## Layouts — how workers are packaged

**Single mode** — `~/.claude/agents/<job>.md`. The whole file *is* the job, covering
whichever phase(s) it participates in (one or both). The framework spawns this same file
for each phase it defines, signaling which one is running. Best for simple jobs.

```yaml
---
name: daily-journal               # registered agent name (= the job name); how `--agent` spawns it
description: <one line — when to use this agent>
model: sonnet                     # native field; optional, default sonnet
cc-session-scribe: daily-journal  # identification tag; value = the job name (matches `name`)
dream-schedule: "6h"
---
# the workflow: how this job observes in the scribe phase and acts in the dream phase.
# structure it however you like — the framework just signals which phase is running.
```

A single-mode file **is a registered Claude Code agent**, so it needs `name` + `description`;
its `name` equals the job name and matches the `cc-session-scribe` value.

**Multi-agent mode** — `~/.claude/agents/<job>/`. A complex job is a folder of **registered
Claude Code agents sharing a name prefix (the namespace)**, plus a **`main.md` manifest**
that declares the namespace and is **where bash finds the job's frontmatter**.

- `main.md` declares the job + namespace: `cc-session-scribe: <name>`.
- Each related agent is a real Claude Code agent whose `name` is `<name>--<type>` — the
  entry worker(s) `<name>--scribe` and/or `<name>--dream`, plus any helpers like
  `<name>--reviewer` or `<name>--dream-reviewer`. The separator is a **double hyphen `--`**:
  agent names are **lowercase + hyphens only** (colons forbidden), and `--` stays within
  that charset while splitting cleanly even when the job name *or* the type is multi-word
  (and it avoids prefix-collision between jobs whose names share a prefix).

```yaml
# main.md  (manifest — NOT itself an agent; has no name/description)
---
cc-session-scribe: insight-observer     # identification + the namespace
dream-schedule: "08:00, 20:00"
---
# <Job name>
Brief: …
## Workflow
…how scribe-worker and dream-worker run; which helper agents the dream-worker uses…
```

```yaml
# dream.md  (a role file — `dirs` lives with the agent that needs it)
---
name: insight-observer--dream
description: <one line>
dirs: ["~/.claude/**"]   # extra dir beyond the defaults; unioned across the job; sensitive → job-verify flags it
---
```

```
insight-observer/
  main.md        # manifest: job frontmatter + brief + workflow   ← bash reads job keys here
  scribe.md      # name: insight-observer--scribe    (entry; scribe phase)
  dream.md       # name: insight-observer--dream     (entry; dream phase; carries dirs)
  reviewer.md    # name: insight-observer--reviewer  (helper; the dream-worker spawns it)
```

Each related agent is a **pure Claude Code agent** — native `name` / `description` /
`tools` / `model`, plus optionally **`dirs`** (the one framework key a role file may carry,
unioned across the job). Extra keys are tolerated by the loader (VM-confirmed), so the agent
stays fully valid, registered, and **manually spawnable** (`@insight-observer--reviewer`, or
`claude --agent …`). Per-worker **`model` lives in that worker's own file** (native field;
defaults to `sonnet` via the framework's spawn).

**Why namespaced, registered agents (the LLM side).** `main.md` (provided to the worker —
mechanism in the scribe/dream specs) tells it the **namespace**, so the worker spawns its
job's helpers **via the Agent tool, by their `<name>--…` names**. This needs only that the
helpers are *registered* (VM-confirmed) — it does not depend on Claude Code surfacing the
full agent roster in context (assumed, but not relied on). bash resolves the **entry
worker(s)** by the same convention — `<name>--scribe` and/or `<name>--dream` — and spawns
only those; helpers are the dream-worker's to spawn.

> **Manifest detection — VM-confirmed (CC v2.1.145).** `main.md` sits in `~/.claude/agents/`
> (scanned recursively), but having no `name`/`description` it is **silently skipped** — no
> error, no bogus registry entry — while its sibling role agents still load. So `main.md` is
> invisible to Claude Code's loader and serves purely as data our scripts read.

## Identification & frontmatter

### Identification

A job is marked by the **`cc-session-scribe: <name>`** key in its frontmatter — in the
single file, or in the multi-mode `main.md`. The **value is the job's name**, and in multi
mode it is the **namespace** the job's agents share. Related/helper files (`scribe.md`,
`dream.md`, …) do **not** carry this key — they're identified by their namespaced `name:`
(`<name>--<type>`) instead — so they're never mistaken for standalone jobs.

Detection is **dual** — both read the *same* plain-text frontmatter:

- **bash:** scanning `~/.claude/agents/`, for each `*.md` (single) or `<dir>/main.md`
  (multi) it slices out the YAML frontmatter (the block between the first `---` pair),
  greps for `cc-session-scribe:` — a plain line match, no YAML library needed — and reads
  the value as the job name. Job-level keys come from that file; **`dirs` is the exception** —
  bash also scans the job's role files (`<dir>/*.md`) and **unions** every `dirs` (see
  Write-scope). (Other keys are parsed only for matched jobs.)
- **LLM:** Claude Code is assumed (but not relied on) to list every registered agent (name
  + description) in a session's context, so a worker likely sees its namespace-mates by
  name; and any agent or skill that opens a file reads the `cc-session-scribe:` value
  directly. No tooling; it's plain text.

### Keys — only what bash consumes

A user may add **extra** keys for their own agents' use; bash ignores them.

| key | required | meaning |
|---|---|---|
| `cc-session-scribe` | yes | identification — value is the **job name** (and, in multi mode, the namespace) |
| `dream-schedule` | for the dream phase | when the dream-worker runs (grammar below) |
| `scribe-cadence` | no | throttle the scribe-worker (grammar below; **default `5msg`**) |
| `scope` | no | the **dream fan-out grain**. Default (omitted) = **per-project**, derived automatically (bash already routes scribe by project). Set **`global`** for **one cross-project dream run** (aggregate all projects — e.g. to update global config). Scribe is always per-session and **scope-free**; this affects dream only. See Write-scope |
| `allow-bash` | no | opt the job's workers **out** of the `Bash` clamp (default `false`); see Safety |
| `dirs` | **optional** | **extra** write dirs *beyond the defaults* (the granted `<store>/<project>` subtree — or `<store>/_global` for a global job — plus the `<project-root>` for per-project jobs, which need no declaration). Declared in **each agent file that needs them** and **unioned** across the job; use a `<project>` placeholder for per-project paths. See Write-scope |

- **No `workers` key.** The entry worker(s) are found by the `<name>--scribe` /
  `<name>--dream` naming convention; the full agent set + how they coordinate is described
  in `main.md`'s **workflow prose** (read by the worker, not bash).
- **No `model` key here.** `model` is each worker agent's own **native Claude Code field**
  (single mode: the file; multi mode: each role agent) — `sonnet`/`opus`/`haiku`/full-id;
  default `sonnet` via the framework's spawn.

### `scribe-cadence` grammar

How often the scribe-worker may run (**default `5msg`**). How much to spend is the
**user's choice** — lower the threshold for more coverage, raise it (or run fewer jobs) to
spend less; the framework ships a sane default and the knob, and does **not** police token
spend. One of these forms:

- `<n>msg` — after `n` new transcript messages (USER turns counted since this job's last
  scribe run). e.g. `5msg`.
- `<n>m` / `<n>h` — at most once per that interval (minutes / hours), measured **since this
  job's last scribe run** (not a wall-clock bucket). e.g. `30m`, `2h`.
- `<n>msg | <interval>` — fire when **either** is reached, whichever comes first. e.g.
  `5msg | 30m` → fires at 5 new messages *or* 30 min since the last run.

`|` (OR) is the only combinator; no other units or forms in v1. **Validation:** `<n>` is a
positive integer; whitespace around `|` is optional; `job-verify` rejects malformed input
(bash never silently coerces).

### `dream-schedule` grammar

When the dream-worker runs (required only if the job has a dream phase). Clock times are in
the **machine's local timezone** (the host running the timer); there is **no override knob
in v1** — see the [[cc-session-scribe/docs/specs/dream|dream]] spec, which owns this. One of
these forms:

- `<n>m` / `<n>h` / `<n>d` — every interval (minutes / hours / days). e.g. `6h`, `90m`, `1d`.
- `HH:MM` — daily at a clock time. e.g. `08:00`.
- `HH:MM, HH:MM, …` — multiple daily times. e.g. `08:00, 20:00`.
- `<interval> @ HH:MM` — every interval, **anchored** to a start time and wrapping the day.
  e.g. `6h @ 08:00` → fires at 08:00, 14:00, 20:00, 02:00.

No other forms in v1. **Validation:** `<n>` is a positive integer; whitespace around `,` and
`@` is optional; `job-verify` rejects malformed input (bash never silently coerces). The two
unit sets differ **by design**: scribe throttles by
message-count or short interval (no day scale, no clock time); dream is schedule-oriented
(clock times + intervals, no message trigger). (Due-check / parsing detail is in the
[[cc-session-scribe/docs/specs/scribe|scribe]] / [[cc-session-scribe/docs/specs/dream|dream]]
specs.)

## Output & write-scope

> Covers the **Output** layout (the component set + filename-guard) and the **Write-scope**
> grant (default dirs, `dirs`, and *Granting the full allowlist at spawn*) — the names the
> other specs reference — plus the act/safety guards.

- **The act is the agent's decision.** What the dream-worker does with its findings —
  create a file, edit specific files, edit a git-tracked location — is up to the job. The
  framework just **persists what the agent writes** (bounded by the `--add-dir` allowlist);
  there is no framework "apply" mode. *How* an act is persisted or reviewed (any git
  handling, review-before-live, etc.) is a scribe/dream-spec concern, not part of this
  contract.
- **The store + default dirs (no per-path rules).** Both **scribe-out** and **dream-out** are
  the **contract's to build**, each composed from the **closed COMPONENT SET** the framework
  hands the worker — `<store>`, `<project>`, `<project-root>`, `<date>`, `<session>`, `<job>`.
  The framework imposes **no layout**: it never resolves, stats, or scans an output path; it
  only grants the **scope** and hands over the components. (`<store>` is the opaque store base, default `~/.cc-session-scribe/store/`.) The **grant** the framework provides is the
  **`<store>/<project>` subtree** (or **`<store>/_global`** for a `scope: global` job) **plus the
  `<project-root>`** (per-project jobs only) **plus the contract's declared `dirs`** — and nothing
  broader. The framework forms **only** the `<store>/<project>` prefix (from the `<store>` base + the
  `<project>` label); it **never** forms the `<date>/<session>/<job>.md` output leaf (that stays the
  contract's). Each worker is granted:
  - **Defaults (no frontmatter):** the **`<store>/<project>` subtree** (or **`<store>/_global`** for a
    global job) and the **`<project-root>`** (per-project) for the unit it processes — so a
    (per-project) job writing under its store subtree *or* its own project tree needs **no `dirs`**.
  - **`dirs` (optional):** extra locations *beyond* the defaults (e.g. the vault, `~/.claude`),
    `<project>` resolved per project — and described (path + format) in the contract, so the
    scribe role writes there and the dream role reads there.
- **Location is the contract's call; the framework stays location-agnostic.** Absent any
  instruction the worker writes under the granted `<store>/<project>` subtree (or `<store>/_global`);
  the contract may point it at the project-root or a declared custom dir. The framework **never knows where a job wrote** —
  it tracks dirtiness through its own **units registry** (`~/.cc-session-scribe/units`), a TSV
  ledger keyed by `unit` (the resolved session cwd for a per-project job, or `__all__` for a
  `scope: global` job) that records a `last_wrote_ts` whenever the scribe worker signals it
  wrote. A `(unit, job)` is **due** when its `last_wrote_ts` exceeds the watermark's
  `committed_through`; the framework hands the dream-worker that `committed_through` and the
  worker windows its own output from the contract-known location. **This ledger is the sole
  dirtiness source** — the framework **never lists, stats, or scans the store**, and a custom
  location's *contents* are never parsed (see [[cc-session-scribe/docs/specs/overview|overview]]
  → *Runtime state & paths*, and scribe/dream).
- **The filename-guard (authoritative; `job-verify` enforces).** Though the framework never
  reads a job's output, the **leaf filename** is the one shape it constrains — to keep scribe
  and dream from ingesting each other:
  - a **scribe** leaf **MUST be** `<job>.md` (so the dream phase can locate its own job's
    scribe output by name);
  - a **dream-out** leaf **MUST NOT be** `<job>.md` (**anti-self-ingest** — a dream that wrote
    `<job>.md` would re-consume its own act on the next run);
  - a `<date>` component **is required** whenever the job has a **dream phase** (so successive
    dream runs partition cleanly and the windowing stays unambiguous).
  This guard is stated **authoritatively here**; other specs reference it. `job-verify` rejects
  a contract that violates any of the three (it inspects the *declared* layout, never the bytes).
- **`dirs` is unioned across the job's files (session-wide, not per-agent).** Declare `dirs`
  in **each agent file that needs them** (single mode: the one file); bash scans the job and
  **unions** every `dirs` into one allowlist. Because working dirs are **session-level** and a
  sub-agent **inherits the parent's full set** with no per-dispatch narrowing
  (research-confirmed), the union is granted **session-wide** to the top-level worker and
  shared by every agent it spawns — so per-agent `dirs` is **organizational (co-locate the
  need), not isolation**.
- **Granting the full allowlist at spawn (the allowlist).** The full allowlist — the
  defaults (the granted `<store>/<project>` subtree, or `<store>/_global` for a global job, +
  the unit's `<project-root>` for per-project jobs) **unioned with** the unioned `dirs` — is
  **fully resolvable at spawn** and is granted via **`--add-dir` AT SPAWN**. The framework forms
  **only** the `<store>/<project>` prefix (`<store>` base + `<project>` label), never the
  `<date>/<session>/<job>.md` output leaf.
  In-scope writes **auto-approve with no prompt** under `acceptEdits`; an **out-of-scope** write
  raises a prompt. **Gotcha (verified 2026-06-03):** writes under **`~/.claude`** are protected by
  `claude` **regardless of permission mode** — `acceptEdits` won't auto-approve them and a
  `permissions.allow` rule **cannot** override it — so the store and any write target must live
  **outside `~/.claude`**. The driver's **only**
  runtime job is to **DENY any permission prompt that appears** (= a truly out-of-allowlist,
  off-script write) so the worker doesn't stall — **no path parsing, no `/add-dir` at
  runtime, no runtime membership logic**. Helpers a worker spawns **inherit** the session's
  dirs (VM-confirmed); an out-of-allowlist write is never executed. `job-verify` flags
  broad/sensitive `dirs` (e.g. `~/.claude`).
  - *Why bash owns dir-granting (docs-confirmed):* working dirs are a **session-level**
    property set only at the **top-level `claude` spawn** (`--add-dir`/settings); the Agent
    tool has **no dir param**, and a dispatched sub-agent **inherits the parent's full dir
    set** with no per-dispatch narrowing. So an in-session "main agent" can't grant a worker
    its dirs — **bash must**, which is why `scope`/`dirs` are machine-readable frontmatter
    (bash resolves the per-project paths and `--add-dir`s the full allowlist at spawn).
    **Safe-write workers run `acceptEdits`** (+ the `--disallowed-tools Bash` clamp);
    **`allow-bash` workers run `bypassPermissions`** (the declared whole-envelope grant —
    see *No `Bash`* below). A worker's mode is inherited by any sub-agent it spawns and
    cannot be overridden, so the framework selects the mode **per job at the top-level spawn**.
- **No `Bash` — clamped at spawn (the core guard).** The framework spawns every worker
  with `--disallowed-tools "Bash"`, which **removes `Bash` from the session regardless of
  the agent file's own `tools:`** (VM-confirmed — a user can't re-enable it by editing the
  file). No `Bash` → no shell, no `tmux`, no way to launch an unrestricted `claude` — the
  one escape that matters. The framework keeps the spawn tool (`Task`/`Agent`) in the
  session **iff it is listed in the worker's `tools:`** — and clamps it otherwise, the same
  way as `Bash`; so **only helper-orchestrating workers (those that list it) keep it.**
  `job-verify` is a convenience pre-check, not the guard.
  - *Opt-in:* a job that genuinely needs a shell sets **`allow-bash: true`** in its
    frontmatter; the spawner then skips the `Bash` clamp for that job. Editing `tools:`
    alone never works — only this explicit flag does (default off). **This makes the job
    effectively unconfined** — a shell bypasses *every* structural guard, not just the
    `Bash` one: it can run `git`/`tmux`/`claude`, **write anywhere regardless of
    `--add-dir`** (doubly so — `allow-bash` runs the worker in `bypassPermissions`, which by
    itself ignores `--add-dir`; see V5), and spawn unrestricted processes. So `allow-bash` is the user's
    deliberate, whole-envelope risk acceptance; `job-verify` flags it **loudly**. (It also
    lets a shell launch a headless `claude -p`, which breaches the charter's interactive-only
    **billing** constraint — not just write-scope.)
  - *Residual (honest limit) — accepted as out-of-threat-model:* a helper-orchestrating
    worker keeps the spawn tool and can dispatch *any* registered agent — so if some
    unrelated registered agent has `Bash`, that's an indirect path to a shell. The guard's
    real job is preventing **accidental** worker misbehavior; it is not a hard sandbox
    against a deliberately hostile job-author. **Decision:** this residual is **accepted as
    out-of-threat-model** — all dispatchable agents are the user's own. (A session-wide
    `permissions.deny: ["Bash"]`, which subagents inherit, could close it, but is not adopted
    in v1.)

---

## Beyond the minimum — what a user can build

The workers are all the framework requires; **everything past them is the user's
imagination**, built inside the job. The framework prescribes none of it — no "reviewer"
role, no review rounds, no consensus, no internal structure.

Because the entry workers run as **top-level sessions**, they can orchestrate helper agents
themselves (dispatch them via the **Agent tool**, loop, gather verdicts). So a user can
build, for example:

- a **reviewer** that gates the dream-worker's act before it writes;
- **multiple review rounds** until a bar is met;
- **several reviewers voting** for consensus;
- …many other shapes.

**Helpers require multi mode.** A helper is just another registered agent in the job's
folder (`<name>--reviewer`, …); a worker spawns it with the **Agent tool, which must be in
that worker's `tools:`** (an explicit `tools:` list is a strict allowlist — VM-confirmed).
**Single mode is worker-only** — one file has no sibling agents to spawn, so a job that
wants helpers uses the folder layout. An **act** itself can be anything — a report, a new
doc, an edit, a proposal; a report is one kind of act, not a required separate output.

## Reference jobs (test fixtures)

| job | mode | scope | what it does | exercises |
|---|---|---|---|---|
| **daily-journal** | single | — (auto per-project) | scribe per-session output; dream **creates** one journal **per project** (in the store) | per-project consolidation; create-new in the store — **no `dirs`**, **no `scope`** (both default) |
| **doc-updater** | multi | — (auto per-project) | scribe per-session output; dream **modifies** each project's **own docs** (per the project's location/format) | per-project; modify-existing; write **into the project tree** — **no `dirs`**, **no `scope`** (the project dir *is* the default) |
| **insight-observer** | multi | `global` | scribe per-session output; dream **edits global `~/.claude`** (one cross-project run; user reviews via their git), using a reviewer | global grain (the one `scope: global` fixture); modify-global; multi-agent; **the only fixture that declares `dirs`** (in `dream.md`; sensitive → `job-verify`) |

Together they span the grain (auto per-project ×2, `scope: global` ×1), both layouts (single,
multi+helper), the three acts (create / modify-in-project / modify-global), and three write
locations (the store, the project's own tree, a global sensitive dir). `allow-bash` **is**
exercised — doc-updater and insight-observer both set it (and so run `bypassPermissions`).
Not exercised: single-phase jobs.

## Resolved decisions & VM-verified facts

**Verified on the VM (CC v2.1.145–.149):**
- **V1 — custom frontmatter keys tolerated.** A normal agent file carrying `cc-session-scribe`
  / `dream-schedule` / `scribe-cadence` registers and dispatches with **no warning**. Job
  metadata can live in agent-file / `main.md` frontmatter; no sidecar needed.
- **V2 — nameless `.md` skipped cleanly.** `main.md` (no `name`/`description`) is silently
  ignored, siblings still load, subfolders scanned recursively. `main.md` stays as the
  manifest. (So **manifest filename resolved: `main.md`**.)
- **V3 — `--` names work.** `<job>--<role>` registers, Task-dispatches, and `--agent`-resolves
  with no rename/rejection.
- **V4 — spawn-time tool clamp overrides the agent file.** `claude --agent <w> --disallowed-tools
  "Bash"` removes `Bash` from the session at init **even when the agent's own `tools:` lists
  it** — surgically (Read/Edit/Write remain), and the spawn tool (`Task`/`Agent`) is clampable
  the same way. So the framework can guarantee no-`Bash` workers regardless of the user's file.
  The **Bash clamp** uses the CLI flag `--disallowed-tools` (a prior spike found `--settings`
  suppressed the *tool set*). The framework uses **no `--settings`**: once the store lives outside
  `~/.claude`, in-scope writes need no allow-rule — `acceptEdits` auto-approves them natively (V5).
- **V5 — `--add-dir` = write-scope, and it propagates.** Spawning with `--add-dir <dirs>` +
  `acceptEdits` auto-approves in-dir writes (no prompt) and an
  out-of-dir write raises a prompt the driver denies — so `--add-dir` **is** the write boundary;
  an `Agent`-tool helper **inherits** the dir scope. **This boundary is an `acceptEdits` property
  only:** under **`bypassPermissions`**, `--add-dir` does **not** bound writes (verified 2026-06-03
  — a bypass-mode worker wrote a file outside every granted dir), so `allow-bash` (bypass) workers
  are **unconfined by `--add-dir`**. The **no-out-of-dir-write** block (under `acceptEdits`) holds
  in *both* headless and interactive; the **no-stall** property holds only
  **headless** — in **interactive** an out-of-allowlist write raises a permission prompt,
  which the send-keys driver resolves by **denying** it (see *Write-scope → Granting the
  full allowlist at spawn*); until that driver is built such a write stalls the worker (the
  write still never happens).

**Spawn mechanism — DECIDED (interactive `claude --agent`, spike-confirmed):**
Entry workers launch as **interactive `claude --agent <worker>` in tmux, driven by
`send-keys`** — **never `-p`** (charter's interactive-only constraint, incl. its
accepted-risk "send-keys bills as interactive" assumption to verify post-2026-06-15).
Because `--agent` loads the *registered* agent, this resolves the dependent points:
- **model (was B3):** the worker's **native `model:` applies directly** (Claude Code
  honors it under `--agent`); set `model: sonnet` in the file for the default.
- **single-mode identity (was M1):** a single-mode file **is a registered agent** —
  needs `name` + `description` (+ the `cc-session-scribe` tag); spawned the same way.
- **phase signaling (was M2):** the framework `send-keys` the phase + its payload, which
  carries the **COMPONENT SET** for the worker to build its own paths — `<project>` /
  `project_label`, the session `cwd`, `<date>`, `<session>`, and the `<store>` base — **never a
  framework-resolved output path**. For **scribe** the payload adds the transcript diff it
  computed (framework owns the transcript cursor); for **dream** it adds the watermark
  `since_epoch` (`committed_through`), after which the **worker** windows its own output files
  by its own layout (see [[cc-session-scribe/docs/specs/dream|dream]]). The framework never
  resolves an output path nor parses the user-defined output format.
- **helper spawning (was M3):** the (top-level interactive) worker spawns helpers via the
  **Agent tool, which MUST be listed in its `tools:`** (spike T2/T3 — an explicit `tools:`
  list is a strict allowlist; independent of `Bash`).
- **registration check:** `claude --agent <bad-name>` silently runs as the *default*
  agent (no error), so bash **must confirm the agent is registered** before `--agent`.

Full sequencing/lifecycle detail lands in the scribe/dream specs.

**Single-phase jobs — RESOLVED: allowed.** A job may be scribe-only, dream-only, or both;
it provides a worker for each phase it participates in. `job-verify` requires **at least
one** phase. `dream-schedule` and `dirs` apply only if the job has a dream phase;
`scribe-cadence` applies only if it has a scribe phase.

(Act persistence / git-review handling is deferred to the scribe/dream specs, not a
job-agent open question.)
