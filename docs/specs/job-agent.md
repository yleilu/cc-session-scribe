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
  - "[[cc-session-scribe/docs/principles]]"
---

# cc-session-scribe Spec — Job-agent

## Requirements

### Purpose
This spec defines the job-agent contract, which is the program of the user. The scribe spec and the dream spec tell how the framework works with a job-agent. This spec tells what a job-agent is.

### Intent
1. *(proposed)* A job must provide at least one entry worker: a scribe-worker, a dream-worker or both. The framework must spawn only these entry workers.
2. *(proposed)* Each worker must end its turn with the bare completion sentinel of its phase as the last line of its final message.
3. *(proposed)* The framework must treat a turn as complete only when the process exits 0, `.is_error` is false and the sentinel is present.
4. *(proposed)* When a turn does not complete after class-gated retry, the framework must abort the turn. It must never touch the units registry for a scribe turn, and it must never advance the dream watermark for a dream turn.
5. *(proposed)* A job must use one of two layouts: one single-mode agent file, or a folder with a `main.md` manifest and agents named `<name>--<type>`.
6. *(proposed)* The job-agent contract must stay readable both by plain bash and by an LLM, from the same plain-text frontmatter.
7. *(proposed)* The framework must identify a job only by the `cc-session-scribe: <name>` key in the single file or in `main.md`. A role file must never carry this key.
8. *(proposed)* Bash must act only on the keys in the key table, and it must ignore each extra key that a user adds.
9. *(proposed)* `job-verify` must reject a malformed `scribe-cadence` or `dream-schedule` value, and bash must never silently coerce a value.
10. *(proposed)* The framework must form only the `<store>/<project>` or `<store>/_global` prefix. It must never resolve, form, stat or scan an output leaf.
11. *(proposed)* The framework must grant each worker, at spawn, only the default dirs and the union of the `dirs` that the job declares.
12. *(proposed)* The framework must find dirtiness only in its units registry. It must never list, stat or scan the store.
13. *(proposed)* The framework must require no output leaf convention. `job-verify` must only warn when a contract does not follow the recommended convention.
14. *(proposed)* The framework must remove `Bash` from each worker at spawn, unless `allow-bash` lifts the clamp for that phase. An edit of `tools:` must never lift it.
15. *(proposed)* The framework must select the permission mode for each phase at the top-level spawn: `acceptEdits` for a safe-write spawn, `bypassPermissions` for an `allow-bash` spawn.
16. *(proposed)* A worker must keep the spawn tool only when its `tools:` list names it. This guard must stop accidental worker misbehavior. It is not a sandbox against a hostile job author.
17. *(proposed)* Under `acceptEdits`, an out-of-allowlist write must never run, and it must never stall the worker.
18. *(proposed)* The store and each write target must be outside `~/.claude`.
19. *(proposed)* The framework must prescribe no job structure past the entry workers. A job that uses helpers must use the multi-agent layout.
20. *(proposed)* Bash must check that an agent is registered before it spawns that agent with `--agent`.

## Design

### What a job-agent is

Serves intents 5 and 6.

A user-authored program under `~/.claude/agents/`. It describes a workflow for the two
pipelines; the user owns everything inside it, the framework only runs it. The contract is
**dual-readable** — plain bash parses the frontmatter and locates what it needs, *and* an
LLM reading the files understands them directly. (Single-file jobs need no registration;
multi-mode jobs are built from registered Claude Code agents — see Layouts.)

---

### The required core: the workers

Serves intents 1, 2, 3 and 4.

A job provides a **scribe-worker and/or a dream-worker** — **at least one** (scribe-only,
dream-only, or both). These are the **only** things the framework spawns:

| worker | phase | does |
|---|---|---|
| **scribe-worker** | scribe | observe the transcript → write a file |
| **dream-worker** | dream | analyze the scribe files → act |

That is the entire required contract: whichever phase(s) the job participates in, it
provides that worker. Everything else a job might do is optional — see *Beyond the
minimum*.

**Completion sentinel (hard obligation — the signal the framework waits on).** A worker MUST end
its turn with a final line carrying its phase's **completion sentinel**, **bare (no nonce)** —
`SCRIBE_RESULT: wrote|noop` for the scribe phase, `DREAM_RESULT: wrote|noop` for the dream phase —
and it MUST be the worker's **LAST line**. This sentinel **IS completion**: the framework drives a
turn by running the worker **headless** (`claude -p`, see *Spawn mechanism*) with the dispatch as
the positional prompt, then reading the worker's **final message** from the final `type:result`
event of `--output-format stream-json` (`.result`) — the sentinel is the **last line of `.result`**. Completion is **process exit 0 AND
`.is_error == false` AND the sentinel present**. There is no other completion signal — the framework
reads this control-plane line from the **stdout of a process it owns**, so it is dispatch
**protocol**, not the job's output files, and does not touch output-opacity (the framework still
never reads what a job wrote). A **non-zero exit, a watchdog cancel (`hang`/`over-budget`), or a missing sentinel** means the turn
did not complete → the framework applies **class-gated retry** (see scribe → *Class-gated retry*) →
if it still does not complete, the turn is **ABORTED** and the relevant progress state is **NOT advanced**.

> **No nonce.** The headless transport reads the stdout of a process the framework owns — there
> is **no shared pane and no echo surface** — so the shared-pane false-match class (the pasted diff
> echoing a literal `SCRIBE_RESULT` token, a stale prior-turn pane line, mid-turn narration) does
> not arise, and the sentinel carries **no nonce**. The sentinel is the **bare** token.

- **Scribe** (`SCRIBE_RESULT: wrote|noop`): a non-zero exit / watchdog cancel / absent sentinel is
  SUSPECT → class-gated retry → ABORTED leaves the **units registry untouched** (so that observation's
  dream never fires).
- **Dream** (`DREAM_RESULT: wrote|noop`): a dream-worker **MUST** emit it, because it now **gates the
  dream watermark** — the watermark advances **only** when `DREAM_RESULT: wrote|noop` is detected
  (success). A non-zero exit / timeout / absent sentinel → ABORTED → the watermark is **NOT
  advanced**, so the dream is treated as not-completed and is **re-dispatched next cycle**. (This
  makes advance-only-on-success and crash-safety strict: a crashed worker can no longer
  false-advance.)

See [[cc-session-scribe/docs/specs/dream|dream]] for the watermark-gating mechanism and
[[cc-session-scribe/docs/specs/scribe|scribe]] for the SUSPECT/retry/ABORT detail.

### Layouts — how workers are packaged

Serves intents 5, 7 and 19.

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

> **Manifest detection.** `main.md` sits in `~/.claude/agents/`
> (scanned recursively), but having no `name`/`description` it is **silently skipped** — no
> error, no bogus registry entry — while its sibling role agents still load. So `main.md` is
> invisible to Claude Code's loader and serves purely as data our scripts read.

### Identification & frontmatter

Serves intents 6, 7, 8 and 9.

#### Identification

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

#### Keys — only what bash consumes

A user may add **extra** keys for their own agents' use; bash ignores them.

| key | required | meaning |
|---|---|---|
| `cc-session-scribe` | yes | identification — value is the **job name** (and, in multi mode, the namespace) |
| `dream-schedule` | for the dream phase | when the dream-worker runs (grammar below) |
| `scribe-cadence` | no | throttle the scribe-worker (grammar below; **default `5msg`**) |
| `scope` | no | the **dream fan-out grain**. Default (omitted) = **per-project**, derived automatically (bash already routes scribe by project). Set **`global`** for **one cross-project dream run** (aggregate all projects — e.g. to update global config). `scope` **never changes scribe keying** — there is always exactly one worker per session × job. At **scribe** time it *does* select the store-subtree grant (`<store>/_global` for `scope: global` vs `<store>/<project>`); at **dream** time it selects the fan-out grain. See Write-scope |
| `allow-bash` | no | opt the job **out** of the `Bash` clamp (default `false`). `true` lifts the clamp for the **whole job** (both phases; runs `bypassPermissions`); `dream` lifts it for the **dream spawn only** (the scribe worker stays `acceptEdits` + Bash-clamped). No `scribe` value. See Safety |
| `dirs` | **optional** | **extra** write dirs *beyond the defaults* (the granted `<store>/<project>` subtree — or `<store>/_global` for a global job — plus the `<project-root>` for per-project jobs, which need no declaration). Declared in **each agent file that needs them** and **unioned** across the job; use a `<project>` placeholder for per-project paths. See Write-scope |

- **No `workers` key.** The entry worker(s) are found by the `<name>--scribe` /
  `<name>--dream` naming convention; the full agent set + how they coordinate is described
  in `main.md`'s **workflow prose** (read by the worker, not bash).
- **No `model` key here.** `model` is each worker agent's own **native Claude Code field**
  (single mode: the file; multi mode: each role agent) — `sonnet`/`opus`/`haiku`/full-id;
  default `sonnet` via the framework's spawn.

#### `scribe-cadence` grammar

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
(bash never silently coerces). The runtime
threshold function stays **silent** (it runs on every Stop, so a WARN there would fire on every
event for a spec-legal form — wrong place, wrong noise).

#### `dream-schedule` grammar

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

### Output & write-scope

Serves intents 10, 11, 12, 13, 14, 15, 16, 17 and 18.

> Covers the **Output** layout (the component set + the recommended leaf-naming convention) and
> the **Write-scope** grant (default dirs, `dirs`, and *Granting the full allowlist at spawn*) —
> the names the other specs reference — plus the act/safety guards.

- **The act is the agent's decision.** What the dream-worker does with its findings —
  create a file, edit specific files, edit a git-tracked location — is up to the job. The
  framework just **persists what the agent writes** (bounded by the `--add-dir` allowlist);
  there is no framework "apply" mode. *How* an act is persisted or reviewed (any git
  handling, review-before-live, etc.) is a scribe/dream-spec concern, not part of this
  contract.
- **The store + default dirs (no per-path rules).** Both **scribe-out** and **dream-out** are
  the **contract's to build**, each composed from the **COMPONENT SET** the framework
  hands the worker — `<store>`, `<project>`, `<project-root>`, `<date>`, `<session>`, `<job>`,
  and `<now>` (the dispatch time `HH:MM`, **scribe-phase only** — a worker has no wall clock of
  its own; defined in [[cc-session-scribe/docs/specs/scribe|scribe]]).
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
- **The leaf-naming convention (contract-owned; `job-verify` advises).** The framework
  dictates **nothing** about output location or format — it never forms or checks an output leaf
  name. But the contract owns a **recommended layout convention** that keeps scribe and dream
  from ingesting each other; this doc is its SSOT, and other specs reference it:
  - a **scribe** leaf is conventionally named `<job>.md` (so the dream phase can glob/locate its
    own job's scribe output by name);
  - a **dream-out** leaf conventionally is **not** named `<job>.md` (**anti-self-ingest** — so a
    dream's own output is never re-globbed as fresh scribe input on the next run);
  - a job with a **dream phase** conventionally includes a `<date>` component (so the dream can
    window cleanly and successive runs partition without ambiguity).
  `job-verify` **advises** (warns) on the convention — it does **not** reject. The framework
  requires none of it: a contract that deviates owns the coherence consequence (it can build a
  self-ingesting job — the author's own program, the author's own risk, per the Prime directive).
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
  raises a prompt. **Gotcha:** writes under **`~/.claude`** are protected by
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
    see *No `Bash`* below). The headless spawn also sets **`ENABLE_PROMPT_CACHING_1H=1`** in the
    worker's environment (pins the 1-hour prompt-cache TTL deterministically; never set
    `FORCE_PROMPT_CACHING_5M` / `DISABLE_PROMPT_CACHING`) — caching detail lives in the
    [[cc-session-scribe/docs/specs/scribe|scribe]] spec; it does not affect the permission envelope.
    A worker's mode is inherited by any sub-agent it spawns and
    cannot be overridden, so the framework selects the mode **per job at the top-level spawn** —
    and, because `allow-bash` is **per-phase** (`true` = both phases; `dream` = the dream spawn
    only), the framework makes that selection **per phase**: under `allow-bash: dream` the scribe
    spawn stays `acceptEdits` + Bash-clamped while only the dream spawn runs `bypassPermissions`.
- **No `Bash` — clamped at spawn (the core guard).** The framework spawns every worker
  with `--disallowed-tools "Bash"`, which **removes `Bash` from the session regardless of
  the agent file's own `tools:`** (VM-confirmed — a user can't re-enable it by editing the
  file). No `Bash` → no shell, no `tmux`, no way to launch an unrestricted `claude` — the
  one escape that matters. The **spawn tool** (written `Task`/`Agent` — the live name varies by
  claude version) is governed by two mechanisms that don't overlap: a worker **with an explicit
  `tools:` list** is already bounded by the **native strict allowlist** (the spawn tool is kept
  **iff it is listed**, dropped otherwise — no framework action needed); a worker with **no
  `tools:` list** has the spawn tool **clamped by the framework** (both names, the same way as
  `Bash`), so a no-list worker can't dispatch a sub-agent. Either way, **only helper-orchestrating
  workers (those that list the spawn tool) keep it.** `job-verify` is a convenience pre-check,
  not the guard.
  - *Opt-in (per-phase):* a job that genuinely needs a shell sets `allow-bash` in its
    frontmatter; the spawner then skips the `Bash` clamp for the granted phase(s). Editing
    `tools:` alone never works — only this explicit flag does (default `false`). The values:
    - `true` — lift the clamp for the **whole job** (both phases; runs `bypassPermissions`).
      Kept for compatibility and the user's whole-envelope risk acceptance.
    - `dream` — lift the clamp **only on the dream spawn**; the scribe worker stays
      `acceptEdits` + Bash-clamped. This is the **narrowest grant** for the common case (a job
      whose dream phase needs `git`/a shell but whose scribe phase only writes notes), and per
      the principles' test — *grant the narrowest envelope the work needs* — it is the value a
      job should prefer over bare `true`.
    - There is **no `scribe` value** (YAGNI — no plausible job needs a shell in scribe but not
      dream, and a dangling half-wired value is worse than its absence; add it the day a job
      needs it).

    **A granted phase is effectively unconfined** — a shell bypasses *every* structural guard,
    not just the `Bash` one: it can run `git`/`tmux`/`claude`, **write anywhere regardless of
    `--add-dir`** (doubly so — that spawn runs in `bypassPermissions`, which by itself ignores
    `--add-dir`; see V5), and spawn unrestricted processes. So `allow-bash` is the user's
    deliberate risk acceptance for the phase(s) it covers; `job-verify` flags it **loudly**.
  - *Residual (honest limit) — accepted as out-of-threat-model:* a helper-orchestrating
    worker keeps the spawn tool and can dispatch *any* registered agent — so if some
    unrelated registered agent has `Bash`, that's an indirect path to a shell. The guard's
    real job is preventing **accidental** worker misbehavior; it is not a hard sandbox
    against a deliberately hostile job-author. **Decision:** this residual is **accepted as
    out-of-threat-model** — all dispatchable agents are the user's own. (A session-wide
    `permissions.deny: ["Bash"]`, which subagents inherit, could close it, but is not adopted
    in v1.)

---

### Beyond the minimum — what a user can build

Serves intents 16 and 19.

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

### Reference jobs (test fixtures)

Serves intents 5, 11 and 14.

| job | mode | scope | what it does | exercises |
|---|---|---|---|---|
| **daily-journal** | single | — (auto per-project) | scribe writes per-session output under the store; dream **creates/appends** one journal **per project** into the project's **own repo** at `<project-root>/daily-journal/<date>.md` (idempotent) | per-project consolidation; create-new in the project tree — **no `dirs`**, **no `scope`** (both default) |
| **doc-updater** | multi | — (auto per-project) | scribe logs per-session notes under the store; dream writes a **reviewable git patch** at `<store>/<project>/docs/<date>.patch` and **never** edits the project's working tree | per-project; reviewable-patch (not in-place); write **under the store** — **no `dirs`**, **no `scope`** |
| **insight-observer** | multi | `global` | scribe per-session output; dream stages `~/.claude` changes in a **throwaway git worktree** (reviewed; user reviews via their git), using a reviewer | global grain (the one `scope: global` fixture); modify-global via a reviewed worktree; multi-agent; **the only fixture that declares `dirs`** (in `dream.md`; sensitive → `job-verify`) |

Together they span the grain (auto per-project ×2, `scope: global` ×1), both layouts (single,
multi+helper), three acts (create-in-project / reviewable-patch / reviewed-worktree-global), and
three write locations (the project's own tree, the store, a global sensitive dir). `allow-bash`
**is** exercised — doc-updater and insight-observer both set it (`allow-bash: dream`). Not
exercised: single-phase jobs. (See [[cc-session-scribe/docs/specs/fixtures|fixtures]] — the SSOT
for the fixtures' acts and locations.)

### Resolved decisions & VM-verified facts

Serves intents 1, 2, 3, 5, 8, 11, 14, 15, 17 and 20.

**Claude Code facts the design relies on:**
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
  only:** under **`bypassPermissions`**, `--add-dir` does **not** bound writes, so `allow-bash` (bypass) workers
  are **unconfined by `--add-dir`**. The **no-out-of-dir-write** block (under `acceptEdits`) holds, and **headless `claude -p`
  never stalls** on an out-of-allowlist write — there is no interactive permission prompt to
  hang on; the write is refused and the turn proceeds. The
  out-of-scope write is denied on a cold mint *and* on a `--resume` turn — but **only because the
  enforcement envelope (`--permission-mode` + `--add-dir` + clamp) is re-passed on every turn.** Those
  flags are process-level, NOT stored in the session, so a *bare* `--resume` reverts to the no-deny
  default and the write SUCCEEDS; re-passing the identical envelope restores the boundary while keeping
  the cache (see [[cc-session-scribe/docs/specs/scribe|scribe]] → the re-pass-every-turn discipline).

**Spawn mechanism — DECIDED (headless `claude -p`):**
Entry workers launch **headless** — `claude -p "<dispatch>" --agent <worker> --output-format stream-json --verbose --include-partial-messages` (the framework reads the final `type:result` event; see scribe → *Turn liveness*).
**Scribe** runs **warm via `--resume <worker-session-id>`** (one persistent Claude session per
`(observed-session, job)`, resumed each turn so it receives only the new transcript delta and reuses
the 1-hour prompt cache); the first turn mints the id with `--session-id <uuid>`. **Dream** runs
**cold** (no `--resume` — cycles are hours apart, always past the cache TTL). Completion is **process
exit 0 + `.is_error == false` + the bare `.result` sentinel** (see *Completion sentinel*); the turn
is bounded by a **portable bash-watchdog timeout** (no GNU `timeout` dependency).
Because `--agent` loads the *registered* agent, this resolves the dependent points:
- **model:** the worker's **native `model:` applies directly** (Claude Code
  honors it under `--agent`); set `model: sonnet` in the file for the default.
- **single-mode identity:** a single-mode file **is a registered agent** —
  needs `name` + `description` (+ the `cc-session-scribe` tag); spawned the same way.
- **phase signaling:** the framework passes the phase + its payload as the **dispatch**
  (the positional `-p` prompt — the user-turn tail, after the cached prefix), which carries the
  **COMPONENT SET** for the worker to build its own paths — `<project>` / `project_label`, the
  session `cwd`, `<date>`, `<session>`, and the `<store>` base — **never a framework-resolved output
  path**. For **scribe** the payload adds the transcript diff it computed (framework owns the
  transcript cursor) and **`now:` (`<now>`, the dispatch time `HH:MM` — scribe-phase only)**; for
  **dream** it adds the watermark `since_epoch` (`committed_through`) — **not `<now>`** — after which
  the **worker** windows its own output files by its own layout (see
  [[cc-session-scribe/docs/specs/dream|dream]]). The framework never resolves an output path nor
  parses the user-defined output format.
- **helper spawning:** the (top-level) worker spawns helpers via the **Agent tool, which
  MUST be listed in its `tools:`** (spike T2/T3 — an explicit `tools:` list is a strict allowlist;
  independent of `Bash`; sub-agents work under `-p`, VM-confirmed).
- **registration check:** `claude --agent <bad-name>` silently runs as the *default*
  agent (no error), so bash **must confirm the agent is registered** before `--agent`.

Full sequencing/lifecycle detail (warm session-id mint/reuse/fallback, the bash-watchdog timeout,
the byte-identical-prefix caching discipline) lands in the scribe/dream specs.

**Single-phase jobs — RESOLVED: allowed.** A job may be scribe-only, dream-only, or both;
it provides a worker for each phase it participates in. `job-verify` requires **at least
one** phase. `dream-schedule` and `dirs` apply only if the job has a dream phase;
`scribe-cadence` applies only if it has a scribe phase.

(Act persistence / git-review handling is deferred to the scribe/dream specs, not a
job-agent open question.)

## Acceptance criteria

- [ ] `job-verify` rejects a job that provides neither a scribe-worker nor a dream-worker (intent 1).
- [ ] For a multi-agent job, the framework spawns only `<name>--scribe` and `<name>--dream`, and never a helper (intent 1).
- [ ] A worker run whose `.result` has no sentinel on its last line ends as ABORTED after class-gated retry (intents 2, 3 and 4).
- [ ] A turn with exit 0, `.is_error == false` and the sentinel completes with no retry (intent 3).
- [ ] After an ABORTED scribe turn, the units registry row of that unit has the same `last_wrote_ts` as before the turn (intent 4).
- [ ] After an ABORTED dream turn, the `committed_through` of that `(unit, job)` has the same value as before the turn (intent 4).
- [ ] The bash scan finds a job at `~/.claude/agents/<job>.md` and a job at `~/.claude/agents/<job>/main.md` (intents 5 and 7).
- [ ] The bash scan does not find a role file `<name>--<type>.md` as a standalone job (intent 7).
- [ ] An extra frontmatter key that a user adds changes no spawn command and no dispatch (intent 8).
- [ ] `job-verify` rejects `scribe-cadence: 0msg` and `dream-schedule: "25:00"` (intent 9).
- [ ] The dispatch of each phase holds the component set and holds no output leaf path (intent 10).
- [ ] The spawn command of a per-project worker holds `--add-dir` for `<store>/<project>`, for the `<project-root>` and for each declared dir, and for no other dir (intent 11).
- [ ] A dream due-check reads the units registry and the watermarks file, and reads no path under the store (intent 12).
- [ ] `job-verify` warns, and does not reject, a contract whose dream-out leaf is `<job>.md` (intent 13).
- [ ] A worker with no `allow-bash` has no `Bash` tool, also when its `tools:` lists `Bash` (intent 14).
- [ ] Under `allow-bash: dream`, the scribe spawn has `--disallowed-tools Bash` and `acceptEdits`, and the dream spawn has `bypassPermissions` (intents 14 and 15).
- [ ] A worker with no `tools:` list cannot dispatch a sub-agent (intent 16).
- [ ] Under `acceptEdits`, a worker write outside the allowlist creates no file, and the turn ends before its watchdog limit (intent 17).
- [ ] The default `<store>` path is outside `~/.claude` (intent 18).
- [ ] The framework scripts hold no reviewer role, no review round and no consensus logic (intent 19).
- [ ] For an agent name that is not registered, bash does not run `claude --agent` with that name (intent 20).
- [ ] `job-verify` flags `allow-bash` and a broad `dirs` value such as `~/.claude` (intents 11 and 14).

## Open questions

- Intent 18 and *Output & write-scope* say that the store and each write target must be outside `~/.claude`. The insight-observer fixture declares `dirs: ["~/.claude/**"]` and stages its edits in a `~/.claude` worktree. Which rule holds?
- *Reference jobs (test fixtures)* names [[cc-session-scribe/docs/specs/fixtures|fixtures]] as the SSOT for the fixtures. The fixtures spec says that the job-agent fixtures table owns the fixtures. Which spec is the SSOT?
- *Single-phase jobs* says that `dirs` applies only to a job with a dream phase. *Output & write-scope* says that `dirs` lets the scribe role write to a declared dir. Which rule holds?
- *Output & write-scope* says that the only runtime job of the driver is to deny each permission prompt that appears. The headless transport has no pane driver. Scribe → *Headless transport* says that no off-script prompt exists to deny at runtime. Which text is correct? Dream → *Open questions* holds the same conflict for *Spawn & drive the dream-worker*.
- *`scribe-cadence` grammar* defines the `<n>m` / `<n>h` interval forms and the `<n>msg | <interval>` form. `ss_job_cadence_threshold` in `scripts/lib.sh` honors only the count. It reads `30m` as the default of 5 messages, and it reads `5msg | 30m` as 5 messages with no interval. A comment in `scripts/lib.sh` says that time-gating is deferred M3 work. The code has no WIP marker pair for this spec line (doc-management T2). Must the code get a WIP marker pair tracked in M3, or must the spec change?
