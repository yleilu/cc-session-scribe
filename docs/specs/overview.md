---
title: cc-session-scribe Spec — Overview
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - overview
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
---

# cc-session-scribe Spec — Overview

## Requirements

### Purpose

This document is the implementation map of the plugin. It describes the plugin as an artifact: the
files, the install, the hook wiring, the bash glue and the runtime state. It implements
[[cc-session-scribe/docs/core|the core design]], and [[cc-session-scribe/docs/principles|the
principles]] govern it.

### Intent

1. *(proposed)* The plugin must ship only glue and authoring aids. The workers must be the job-agents of the user, never agents that the framework owns.
2. *(proposed)* The example jobs must ship only as templates that never register as live agents.
3. *(proposed)* A user must install the plugin through the Claude Code plugin system, as a marketplace plugin.
4. *(proposed)* The scripts must find the plugin root from their own path, and must never depend only on `${CLAUDE_PLUGIN_ROOT}`.
5. *(proposed)* The dream trigger must be one platform-agnostic entry point that each platform scheduler only starts.
6. *(proposed)* The `Stop` hook must return exit 0 in less than 100 ms and must never block the turn of the user.
7. *(proposed)* The hook must never observe a session that the framework itself started.
8. *(proposed)* The glue must run on macOS bash 3.2, with BSD-safe forms and `mkdir`-based locks.
9. *(proposed)* The framework must keep its state in line-oriented TSV files under `~/.cc-session-scribe/`, and must never persist job definitions.
10. *(proposed)* The framework must read no output bytes of a job and must never scan the store. The `units` ledger must be the only source of dirtiness.
11. *(proposed)* The framework must grant a worker only the store subtree of its unit, never the full store root.
12. *(proposed)* The scribe cursor must advance at dispatch, so that an aborted scribe turn drops its diff slice.
13. *(proposed)* The dream watermark must advance only when a dream turn succeeds, so that the unit of an aborted dream turn stays due for the next cycle.
14. *(proposed)* Scribe and dream must drive each worker through one headless drive primitive.
15. *(proposed)* A scribe worker must resume one warm Claude session for each pair of observed session and job, and must fall back to a cold turn when that session is missing. A dream worker must always run cold.
16. *(proposed)* Each turn must end in exactly one outcome class, and the `run:` log line must record that class. A turn must get the class `success` only when the process exits 0, `.is_error` is false, and the bare sentinel is the last line of `.result`.
17. *(proposed)* The drive must cancel a turn that makes no progress and must stop each turn at a hard cap. It must never cancel a turn that still makes progress, before the hard cap.
18. *(proposed)* The framework must retry only a `hang` and a CLI-exhausted `transient-api` turn, within an attempt cap and a total-time guard. It must never retry an `over-budget` or a `genuine-error` turn.
19. *(proposed)* Only one turn for each pair of session and job must run at a time.
20. *(proposed)* The driving must never depend on the `claude` version or on the TUI rendering.

## Design

### What the plugin ships

Serves intent 1.

The plugin is a **thin bash layer + headless `claude -p` workers** that run the two pipelines —
scribe workers run **warm via `--resume`** (one persistent Claude session per `(observed-session,
job)`, 1-hour prompt cache), dream workers run **cold**. It ships only glue and authoring aids —
the **workers are the user's job-agents** in `~/.claude/agents/`, never framework-owned.
Concretely it ships:

- a **`Stop` hook** (the scribe trigger) and the **dream trigger** `dream-trigger.sh` — the
  platform-agnostic cycle entry point, fired by launchd on macOS (production) or invoked
  directly on Linux / the test VM;
- the **bash glue** under `scripts/` (the four arrows: trigger → gate → dispatch → persist);
- a **`job-author` agent** + **`job-author` skill** (with example jobs bundled in the skill)
  to author and verify a job;
- these design docs.

Everything job-specific — what to observe, where to write, how to analyze, what to act on — is
in the user's job-agent. The framework owns only the arrows. See
[[cc-session-scribe/docs/principles|the principles]]. Phase mechanics live in
[[cc-session-scribe/docs/specs/job-agent|job-agent]] /
[[cc-session-scribe/docs/specs/scribe|scribe]] / [[cc-session-scribe/docs/specs/dream|dream]]
and are **referenced, not restated**.

### Plugin file structure

Serves intent 1 and 2.

One concrete tree (recognized component dirs marked ⚙; everything else is plain shipped files
reached via `${CLAUDE_PLUGIN_ROOT}`):

```
cc-session-scribe/
  .claude-plugin/plugin.json              # manifest
  .claude-plugin/marketplace.json         # directory-marketplace entry (for `marketplace add <path>`)
  hooks/hooks.json                     ⚙  # Stop hook → ${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh
  scripts/                                 # the GLUE (plain files; the hook invokes them)
    lib.sh                                 # shared: plugin-root discovery, paths, state, locks
    hook.sh                                # fast Stop front-end (self-exclusion; hand off)
    hook-dispatcher.sh                     # backgrounded: diff → gate → drive the headless worker per job
    recycle.sh                             # prune stale cursor/unit lines, sweep locks/temp
    dream-trigger.sh                       # platform-agnostic dream cycle (launchd on Mac; run directly on Linux/VM)
  agents/
    job-author.md                       ⚙  # the ONE framework agent; reads the job-author skill
  skills/
    job-author/                         ⚙  # authoring + verification guidance
      SKILL.md
      examples/                            # the 3 example jobs (templates — NOT registered)
        daily-journal.md
        doc-updater/{main,scribe,dream}.md
        insight-observer/{main,scribe,dream,reviewer}.md
  docs/                                    # this design-doc set
```

Why this shape (vs. a framework that owns workers):

- **No framework worker agents.** Scribe/dream workers *are* the user's job-agents; reviewers
  and reporters are a job's own helpers (job-agent → *Beyond the minimum*), not framework
  machinery.
- **Glue ships as plain files, not components.** Only `agents/`, `skills/`, `hooks/` (and a few
  others) auto-load; `scripts/` is ordinary files the hook runs by path. (Verified against the
  CC plugins reference.)
- **Examples live inside the skill.** Placing them under `skills/job-author/examples/` keeps
  them with the authoring guidance and — crucially — a non-`agents/` dir **does not register**
  them as live agents. They are templates the user copies into `~/.claude/agents/`.
- **No `commands/` yet.** Dream runs from `dream-trigger.sh` — fired by launchd on macOS or
  invoked directly on Linux / the test VM; a manual force-run command is a later addition.

### Install & enable

Serves intent 3, 4 and 5.

- **Install** is via the Claude Code plugin system, as a marketplace plugin. Register the
  marketplace, then install the plugin from it:
  ```bash
  claude plugin marketplace add <path|git-url>
  claude plugin install cc-session-scribe@<marketplace>
  ```
  A directory-marketplace (`add <path>`) reads the working tree directly — the proven dev-Mac
  path. The git-URL specifics (pinning a ref, private-repo auth) are **deferred to
  distribution**. A marketplace plugin is copied into the plugin cache at
  **`~/.claude/plugins/cache/<plugin-id>/`**; a `--plugin-dir` install runs in place.
- **`${CLAUDE_PLUGIN_ROOT}`** resolves to the plugin's install dir and is available to the hook
  command, so `hooks.json` can invoke `${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh`.
- **Plugin-root discovery fallback (load-bearing).** The backgrounded dispatcher and the
  spawned `claude` workers do **not** reliably inherit `${CLAUDE_PLUGIN_ROOT}`, so `lib.sh`
  derives the root from its own path:
  ```bash
  SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"
  ```
- **Dream scheduler setup.** `dream-trigger.sh` is the **platform-agnostic** cycle entry point
  (due-check → window → spawn → watermark); the scheduler only has to invoke it. On macOS the
  **launchd** timer is the production scheduler, and it must be registered out-of-band (a plugin
  cannot auto-install a `LaunchAgent`). On Linux / the test VM there is no launchd: invoke
  `dream-trigger.sh` **directly** (it *is* the "forced cycle"). A cross-platform installer
  (launchd on Mac / systemd-timer or cron on Linux) is **deferred to M3 / distribution**; until
  then the registration step (and whether the `job-author` agent or a small installer drives it)
  is an open detail below.

### Hook wiring

Serves intent 6 and 7.

- `hooks/hooks.json` registers a **`Stop`** hook whose command runs
  `${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh`.
- **`hook.sh` is the front-end:** fast (<100 ms), returns **exit 0** (never blocks the user's
  turn — exit 2 would block, which we never want here), and hands off to a **backgrounded**
  `hook-dispatcher.sh`.
- **Self-exclusion (first line):** workers are spawned with `CC_SESSION_SCRIBE_WORKER=1`;
  `hook.sh` exits immediately if that marker is set, so the framework's own sessions aren't
  observed. (Safe because Task sub-agents fire `SubagentStop`, not `Stop` — job-agent V-notes.)
- **cwd caveat:** a hook runs in the *user's* cwd, not the plugin root — hence every script
  path goes through `${CLAUDE_PLUGIN_ROOT}` / `SS_PLUGIN_ROOT`, never a relative path.
- Mechanism of the diff/gate/dispatch that follows is in
  [[cc-session-scribe/docs/specs/scribe|scribe]].

### Bash glue

Serves intent 2, 8, 10, 12 and 14.

The shared `lib.sh` + five scripts implement the principles' four arrows. macOS bash 3.2,
BSD-safe forms, `mkdir`-based locks (proven M1 forms — preserved, not reinvented).

| script | arrow(s) | role |
|---|---|---|
| `lib.sh` | (shared) | plugin-root discovery; path/state constants; TSV-state + `mkdir`-lock helpers |
| `hook.sh` | **trigger + gate** | fast Stop front-end; self-exclusion; discover the registered jobs; per due `(session, job)`: apply the cadence gate, cut the diff slice, advance the cursor **at dispatch**, and fork one backgrounded dispatcher with that slice |
| `hook-dispatcher.sh` | **dispatch + persist** | per forked `(session, job)`: drive the turn via **`ss_run_worker`** — run the scribe worker **headless** (`claude -p "<dispatch>" --agent <job> --output-format stream-json --verbose --include-partial-messages`, **warm via `--resume <worker-session-id>`**; the first turn mints the id with `--session-id <uuid>`), **idle + hard-cap watchdog-bound**, then **parse the bare `SCRIBE_RESULT: wrote\|noop` sentinel** from the final `type:result` event's `.result` (exit 0 + `.is_error==false` — the contract's completion signal); touch the `units` ledger on a `wrote`, and persist/reuse the worker-session-id. No `send-keys`, no nonce, no window to kill |
| `dream-trigger.sh` | **trigger (dream)** | platform-agnostic dream cycle (due-check → window → drive → watermark); drives the **cold** dream worker via the same **`ss_run_worker`** primitive (`claude -p --agent <job>`, **no `--resume`**); launchd-fired on macOS, run directly on Linux/VM |
| `recycle.sh` | **persist (hygiene)** | prune stale `cursors` and `units` rows (old, fully-consumed); `watermarks` is never GC'd (the crash-safe ledger must survive); sweep locks/temp. **No worker-window GC** — there are no windows (the headless worker is a child process the dispatcher owns) |

"**Persist**" proper is split: the *worker* writes its output (the framework imposes no
layout), and the framework tracks only three ledgers — **`cursors`** (scribe), the **`units`**
dirtiness registry, and **`watermarks`** (dream, keyed by `committed_through`) — and reads **no
output bytes**.
Details in [[cc-session-scribe/docs/specs/scribe|scribe]] /
[[cc-session-scribe/docs/specs/dream|dream]].

### Runtime state & paths

Serves intent 9, 10, 11, 12, 13 and 15.

The framework keeps **minimal, line-oriented state** — no JSON, and **job definitions are never
persisted** (they're re-scanned from `~/.claude/agents/` each dispatch). Progress lives in
**three line-oriented TSV files** — `cursors` (scribe), `watermarks` (dream), and `units`
(dirtiness) — and the framework reads **no output bytes**; the table below enumerates them.
Everything lives under **one directory**, `~/.cc-session-scribe/`, in a namespace isolated from
the pre-plugin M1 system's paths (`.claude/CLAUDE.md` → transform 2):

| path | what |
|---|---|
| `~/.cc-session-scribe/cursors` | **scribe progress** — TSV, one line per `(session, job)`: `session  job  cursor  last-run-ts`. The non-derivable bit: where each job last read the transcript (for the next diff + the message-count gate). Advances **at dispatch** (not coupled to worker success) — **lossy by design** and **not crash-safe**; contrast the `watermarks` row |
| `~/.cc-session-scribe/watermarks` | **dream progress** — TSV, one line per `(unit, job)` — `unit` is the resolved session cwd (per-project) or `__all__` for a `scope: global` job: `unit  job  committed_through  last_run  status`. `committed_through` advances **only on success**, to the **frontier** (the max `last_wrote_ts` consumed), clearing the unit's dirtiness — crash-safe, incremental ledger |
| `~/.cc-session-scribe/units` | **dirtiness registry** — TSV, one line per `(unit, job)`: `unit  job  cwd  project_label  last_wrote_ts`. `unit` is the dirtiness key (the resolved session cwd for a per-project job, or `__all__` for a `scope: global` job); `cwd` is **always** the writing session's resolved cwd (so even a `global` unit records which project produced the signal); `project_label` is that cwd's human-readable project name (e.g. the repo basename). A scribe **wrote** signal sets `last_wrote_ts`; the `(unit, job)` is **due** for dream when `last_wrote_ts` exceeds its `committed_through`. This ledger is the **sole** dirtiness source — the dream learns what is dirty from it and **never scans the store**. The `cwd` is carried so the dream can grant the project-root without re-deriving or reading any output |
| `~/.cc-session-scribe/locks/` | transient `mkdir`-based per-key locks (atomic line rewrites; BSD/bash-3.2 safe) |
| `~/.cc-session-scribe/store/` | the **store root** — a base directory jobs *may* write under (the `<store>` component). The framework grants only the relevant **subtree** as the worker's store scope — `<store>/<project>` for a per-project job, `<store>/_global` for a `scope: global` job — forming just that subtree prefix (from the `<store>` base + the project/`_global` component) and **never** the `<date>/<session>/<job>.md` leaf. Within that subtree it stays **blind to the layout**: it never resolves, stats, scans, or GCs anything — *where* and *what* a job writes is the **contract's** call (see [[cc-session-scribe/docs/specs/job-agent|job-agent]] → *Output & write-scope*). The subtree grant is tighter than the whole store root (no cross-project reach). No framework-owned partition; no store GC |
| `~/.cc-session-scribe/log` | **debug log** — always-on (no rotation/GC) |
| `~/.cc-session-scribe/worker-sessions` | **scribe worker session-id** — TSV, one line per `(session, job)`: `session  job  worker-session-id`. The per-`(observed-session, job)` Claude session UUID a warm scribe **resumes** (`--resume <worker-session-id>`). **Minted** on the first turn (passed as `--session-id <uuid>`), **reused** every subsequent turn, and **fallback** to a fresh cold turn + a new id if the session is missing/pruned — graceful degrade, never breaks. No worker→window map, no tmux session. Dream is always **cold** and keeps no session-id |
| `~/.claude/agents/` | the **user's job-agents** — re-scanned each dispatch for `cc-session-scribe`-tagged jobs (never persisted) |
| `~/.claude/plugins/cache/<plugin-id>/` | the **installed plugin** (glue, `job-author` agent, skill + examples). Plugin agents register from here, *outside* `~/.claude/agents/`, so they're never mistaken for user jobs |

**Deliberately *not* stored:** job definitions (re-scanned each dispatch). There is **no
worker→window map and no tmux session** — the warm-scribe `worker-session-id` (above) is the only
worker identity kept, and the headless worker is a child process the dispatcher
owns for the duration of one turn. The session's cwd/`project` *is* recorded — in the `units`
ledger — so the dream resolves the project-root from the ledger, never by scanning the store. The
three irreducible progress markers (`cursors`, `watermarks`, `units`) plus the warm-scribe
`worker-sessions` map persist; everything else is derived.

### Driving a turn

Serves intent 13, 14, 15, 16, 17, 18, 19 and 20.

Both pipelines share **one** drive primitive, **`ss_run_worker`**. It runs the worker
**headless** — `claude -p "<dispatch>" --agent <job> --output-format stream-json --verbose
--include-partial-messages` — bounds the turn with **two** portable bash-watchdog conditions (no GNU
`timeout` dependency; kill the child on expiry) — an **IDLE watchdog** (cancel on no-progress >
`SS_*_IDLE_TIMEOUT`) **and a HARD CAP** (`SS_*_TURN_TIMEOUT`, the absolute ceiling) — then
reads the worker's **final message** from the final `type:result` event's `.result` and **parses the
bare sentinel off its last line**. The **progress signal** is the stream: any token-level delta is
progress, and an `api_retry` / `rate_limit_event` event counts as **alive** (so a slow-but-working
turn is never killed; only a stalled one). The two phases differ only in warmth:

- **Scribe runs warm** via `--resume <worker-session-id>` (one persistent Claude session per
  `(observed-session, job)`, resumed each turn so it receives only the new transcript delta and
  reuses the 1-hour prompt cache); the **first** turn mints the id with `--session-id <uuid>`.
- **Dream runs cold** — `claude -p --agent <job>`, **no `--resume`** (cycles are hours apart,
  always past the cache TTL).

The **dispatch** is the header (with **no `nonce:` field**) + the transcript diff (capped
by `SS_DIFF_CAP`), passed as the positional prompt — the **user-turn tail**, after the cached prefix
(see [[cc-session-scribe/docs/specs/scribe|scribe]] for the caching discipline). The spawn carries
the permission/write-scope envelope (`--add-dir`, `--permission-mode`, the per-phase `Bash`/spawn-tool
clamp via `--disallowed-tools`) plus `ENABLE_PROMPT_CACHING_1H=1` and the `CC_SESSION_SCRIBE_WORKER=1`
self-observation marker (see [[cc-session-scribe/docs/specs/job-agent|job-agent]] → *Output &
write-scope*).

**Completion = process exit 0 AND `.is_error == false` AND the sentinel present.** The outcome is
the contract's own `SCRIBE_RESULT: wrote|noop` (scribe) / `DREAM_RESULT: wrote|noop` (dream — see
[[cc-session-scribe/docs/specs/dream|dream]]) — **bare, no nonce** — on the **last line of
`.result`**. There is no start-gate and no pane-activity phase: the framework reads a value the
**job** prints, not Claude's chrome. The enforcement envelope is **re-passed on every turn**
(3ST-8 Gate-2), and `--include-partial-messages` is part of the **CONSTANT** flag set (byte-identical-prefix cache
discipline; see [[cc-session-scribe/docs/specs/scribe|scribe]] → *Caching*).

**Outcome classification (`class=`).** Every turn ends in exactly one **outcome class** —
`success | genuine-error | transient-api | hang | over-budget` — logged as `class=<…>` with a
secondary `reason=<…>` on the `run:` line. `success` = clean exit + `.is_error == false` + the bare
sentinel; `hang` = the idle watchdog fired; `over-budget` = the hard cap fired; `transient-api` = the
CLI exhausted its own internal API retries; `genuine-error` = a real failure (non-zero exit,
`.is_error`, or an absent sentinel on a clean exit). The framework then does **class-gated retry**,
**layered ABOVE the CLI's own internal retry** (it does **not** duplicate the CLI's transient
backoff): a **`hang`** retries **fresh-mint**; a **CLI-exhausted `transient-api`** retries **fresh,
bounded**; **`over-budget`** and **`genuine-error`** **abort** with no retry. The
**resume-fallback-to-cold-mint** (a `--resume` against a missing/pruned session degrades to one
cold-mint retry) is **preserved**. On a final miss the dispatch is **ABORTED** and progress state is
**left untouched**.

> **No nonce.** A per-turn nonce guards a polled *shared pane* against a dispatch echoing the
> literal token, a stale prior-turn line, or mid-turn narration.
> Headless reads the **stdout of a process the framework owns** — there is **no shared pane and no
> echo surface** — so that entire false-match class disappears and the sentinel carries **no
> nonce**. The sentinel is the **bare** token.

Because the sentinels are mandatory and gating:

- **`SCRIBE_RESULT: wrote|noop` / `DREAM_RESULT: wrote|noop` are the primary completion signals.**
  Each MUST be the worker's **last** line, read from `.result`; a miss feeds the outcome class and
  the class-gated retry above. The scribe `cursor` was already
  advanced **at dispatch** (lossy by design), so an ABORTED scribe turn simply drops that diff
  slice. The dream **watermark gates on `DREAM_RESULT`**: it advances **only when the sentinel is
  detected** (success); an ABORTED dream turn leaves `committed_through` untouched, so the
  `(unit, job)` stays dirty and is **re-dispatched next cycle** — a crashed worker cannot
  false-advance the watermark.
- **Per-`(session, job)` try-once lock.** The lock is **keyed off the `(session, job)`
  identity**, not a window name — one turn per `(session, job)` at a time; a concurrent Stop for the
  same pair is dropped.
- **Version-independent driving.** Driving matches the job's printed sentinel and the process exit,
  **not** any TUI rendering, so it does not gate on the `claude` version. The framework keeps only a
  plain version **log** line per spawn (no known-good gating).

The sentinel is a **control-plane** line in the process's stdout / `.result` — the framework owns
that process — **never** the job's output file, so promoting it to the primary completion signal
keeps output-opacity intact (see [[cc-session-scribe/docs/principles|the principles]]).

#### The `run:` log line & timeout env vars

Each driven turn emits one **`run:`** line to `~/.cc-session-scribe/log` summarizing the outcome.
Besides the diagnostic fields (process exit, `.is_error`, `denials=` the per-turn
`permission_denials` count — the only per-turn visibility into out-of-scope `--add-dir` write
attempts — `model=` the per-spawn `claude` model/version, session-id prefix) it carries the
**outcome class**:

| field | meaning |
|---|---|
| `class=<…>` | the turn's **outcome class** — one of `success`, `genuine-error`, `transient-api`, `hang`, `over-budget` |
| `reason=<…>` | a secondary free-form reason (e.g. which watchdog fired, the transient subtype) |

On a **non-success** class the framework also logs a short `tail`-of-stderr line so a failure's
reason survives (the chatty `--verbose` stderr is kept off the shared log only on success).

The drive timeouts are env-tunable. The turn is bounded by an **idle watchdog** *and* a **hard cap**
(both portable bash-watchdogs, no GNU `timeout`):

| env | role | default |
|---|---|---|
| `SS_SCRIBE_IDLE_TIMEOUT` | scribe **idle watchdog** — cancel on no-progress beyond this many seconds | `90` (provisional — see *Open questions*) |
| `SS_DREAM_IDLE_TIMEOUT` | dream **idle watchdog** — cancel on no-progress beyond this many seconds | `300` (provisional — see *Open questions*) |
| `SS_SCRIBE_TURN_TIMEOUT` | scribe **HARD CAP** (the absolute ceiling, not the turn budget) | `240` |
| `SS_DREAM_TURN_TIMEOUT` | dream **HARD CAP** (the absolute ceiling) | `900` |

The **class-gated retry** of a retryable class (`hang` / `transient-api`) is bounded by **both** an
attempt cap and a wall-clock total-time guard:

| env | role | default |
|---|---|---|
| `SS_RETRY_MAX` | max **fresh-mint retries** per turn for a retryable class (the first drive is not counted) | `2` |
| `SS_SCRIBE_RETRY_TOTAL` | scribe **retry total-time guard** — stop retrying once cumulative elapsed since the first drive exceeds this | `480` (~2× the hard cap; VM-tunable) |
| `SS_DREAM_RETRY_TOTAL` | dream **retry total-time guard** — stop retrying once cumulative elapsed since the first drive exceeds this | `1800` (~2× the hard cap; VM-tunable) |

The progress signal that resets the idle watchdog is the stream itself — any token-level delta from
`--include-partial-messages`, including an `api_retry` / `rate_limit_event` event (which counts as
**alive**). The hard cap is the upper bound a forever-progressing turn is allowed (→ `over-budget`);
a watchdog cancel (idle or hard-cap) that fires while a fresh `api_retry` is in flight is classified
`transient-api` (retryable) rather than `hang`/`over-budget` — the cap value itself is unchanged.

## Acceptance criteria

- [ ] The plugin tree holds no agent file other than `agents/job-author.md`. (Intent 1)
- [ ] After an install, no example job from `skills/job-author/examples/` shows as a registered agent. (Intent 2)
- [ ] `claude plugin marketplace add <path>` and then `claude plugin install cc-session-scribe@<marketplace>` install a plugin whose `Stop` hook fires. (Intent 3)
- [ ] With `CLAUDE_PLUGIN_ROOT` unset, `lib.sh` sets `SS_PLUGIN_ROOT` to the plugin root. (Intent 4)
- [ ] A direct run of `dream-trigger.sh` on Linux completes one dream cycle with no launchd. (Intent 5)
- [ ] `hook.sh` exits 0 in less than 100 ms, also when a dispatch starts. (Intent 6)
- [ ] With `CC_SESSION_SCRIBE_WORKER=1` set, `hook.sh` exits and starts no dispatcher. (Intent 7)
- [ ] The scripts run under `/bin/bash` 3.2 on macOS, and they use no `flock` binary and no GNU-only flag. (Intent 8)
- [ ] Each state file under `~/.cc-session-scribe/` is TSV, and no state file holds a job definition. (Intent 9)
- [ ] No framework script reads a file under the store, and a dream turn is due only from a `units` row. (Intent 10)
- [ ] The `--add-dir` value of a worker spawn is `<store>/<project>` or `<store>/_global`, never `<store>` itself. (Intent 11)
- [ ] After an aborted scribe turn, the `cursors` row of that pair has the value that the dispatch set. (Intent 12)
- [ ] After an aborted dream turn, `committed_through` of that unit does not change, and the next cycle dispatches that unit again. (Intent 13)
- [ ] `hook-dispatcher.sh` and `dream-trigger.sh` both drive their worker through `ss_run_worker`, and neither uses tmux. (Intent 14)
- [ ] A second scribe turn of one pair passes `--resume` with the id that the first turn minted. A dream spawn passes no `--resume`. (Intent 15)
- [ ] With a missing or pruned worker session, the scribe turn retries one time as a cold mint with a new id. (Intent 15)
- [ ] A turn that exits 0 with no sentinel on the last line of `.result` gets the class `genuine-error`. (Intent 16)
- [ ] A stub worker that sends no stream line for longer than `SS_SCRIBE_IDLE_TIMEOUT` gets the class `hang`. A stub worker that sends stream lines past `SS_SCRIBE_TURN_TIMEOUT` gets the class `over-budget`. (Intent 16, 17)
- [ ] A `hang` turn retries at most `SS_RETRY_MAX` times, and an `over-budget` or `genuine-error` turn does not retry. (Intent 18)
- [ ] A second `Stop` for a pair that has a turn in progress starts no second turn. (Intent 19)
- [ ] A spawn on a `claude` version that the framework has no record of drives the turn to its outcome class, and the log holds one version line for that spawn. (Intent 20)

## Open questions

- **Dream-scheduler registration** — how the platform scheduler that fires the agnostic
  `dream-trigger.sh` gets installed on enable (a plugin can't auto-install one). On macOS this
  is a launchd `LaunchAgent`; on Linux a systemd-timer or cron entry; on the test VM there is no
  installer at all — `dream-trigger.sh` is invoked directly. A cross-platform installer is
  **deferred to M3 / distribution**. Candidates for it: the `job-author` agent walks the user
  through it, a small `bin/` installer, or a documented manual step. Resolve when drafting
  distribution / M2–M3.
- **Idle-timeout defaults** — the `SS_SCRIBE_IDLE_TIMEOUT` (90 s) and `SS_DREAM_IDLE_TIMEOUT`
  (300 s) defaults are provisional starting points, to be tuned on the VM. What are the final
  values?
- **Definition of `transient-api`** — this spec defines `transient-api` as a turn where the CLI
  exhausted its own internal API retries. The scribe spec also counts a watchdog cancel (idle or
  hard cap) during an active `api_retry` as `transient-api`. Which definition holds?
