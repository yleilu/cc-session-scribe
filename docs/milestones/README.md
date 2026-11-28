---
title: cc-session-scribe Milestones
created: 2026-05-30T22:15:06+08:00
tags:
  - plan
  - cc-session-scribe
  - milestones
type: plan
related:
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/core]]"
---

# cc-session-scribe — Milestones

The build path, derived from [[cc-session-scribe/docs/core|the core design]] and
governed by [[cc-session-scribe/docs/principles|the principles]]. Each milestone is
**incremental and independently verifiable** (on the OCI VM, never the dev Mac).

This doc is the **index**. Each milestone gets its own detailed **spec** added later — a
linked doc (`docs/milestones/<id>.md`) or an inline expansion. Until then, "Spec" is a
placeholder.

**Status legend:** `planned` · `spec` (spec written) · `in progress` · `done`

---

## M0 — Plugin skeleton & hook wiring

**Goal.** The plugin installs, the Stop hook fires, and the bash glue skeleton runs (no
real work yet). Proves install + trigger + enable/disable.

**In scope.** Plugin manifest; `hooks/hooks.json`; the bash front-end skeleton (trigger →
no-op gate → heartbeat log); install/verify steps.

**Exit criteria.** On the VM: enabling the plugin makes the Stop hook fire on a session
and write a heartbeat to the log; disabling stops it.

**Spec.** [[cc-session-scribe/docs/specs/overview|specs/overview]]
**Status.** `done`

---

## M1 — Scribe (multi-job)

**Goal.** The scribe pipeline end-to-end for **multiple** jobs: `hook → gate → bash
discovers job specs → routes the diff to N warm per-job sessions (each a claude --agent
warm session, resumed across turns) → each writes its file, isolated`. Ports the proven
session-scribe worker-driving (`send-keys` the diff into a resumable session) into the
plugin's multi-job model — going multi-job directly, no single-job intermediate.

> **Superseded driving (2026-06-18):** M1 shipped **warm**, resumable per-session workers — the
> warm-worker wording in this section records M1 **as built**. Proposal **3ST-5** replaces that with
> a **cold-uniform, sentinel-driven** model (every worker spawned fresh per dispatch and killed
> after the turn) — see [[cc-session-scribe/docs/specs/scribe|scribe]]. Read the warm language below
> as historical milestone scope, not current driving.

**In scope.** Diff computation (cursor); the message-count gate; job discovery
(identification tag); single-file and folder job layouts; scribe-side frontmatter API
(cadence — `model` is the agent's native field, not a framework key); spawning
`claude --agent <worker>` (loads the registered agent) and
resuming it across turns by send-keys'ing the phase + diff into the warm tmux window; the
`cursors` TSV + deterministic tmux window naming ([[cc-session-scribe/docs/specs/scribe|the
window name]] — `<worker>-<first 8 hex chars of the session UUID>` (worker = `<job>`
single-mode / `<job>--scribe` multi-mode), matched whole; the live
tmux server is the worker map — no stored registry) + lifecycle reap (idle kill / prune);
`job-verify` gate (skip/refuse invalid jobs, incl. the no-`Bash`-worker rule); per-job
isolation.

**Exit criteria.** On the VM: 2+ jobs each write their own file from a single dispatch;
each job's session **resumes warm** across turns (fast, not a cold boot); trivial turns
are skipped by the gate; jobs don't observe or interfere with each other; a deliberately
invalid job is skipped with a logged reason; an idle session is reaped. Plus the riskiest
permission code: (a) an out-of-allowlist write is **denied by the driver** (the only
runtime permission job is to deny an off-script prompt) and the worker does **not** stall;
(b) the `--disallowed-tools Bash` clamp holds even when the agent file's `tools:` lists
Bash, and only `allow-bash: true` lifts it; (c) an in-allowlist `dirs` location (granted
at spawn via `--add-dir`) is writable under `acceptEdits` (no prompt). Exercising (a)
requires a scribe-phase `dirs` (or a synthetic-payload test) so M1 actually drives the
allowlist deny path.

**Spec.** [[cc-session-scribe/docs/specs/scribe|specs/scribe]]
**Status.** `done`

---

## M2 — Dream

**Goal.** The dream pipeline: `scheduled wake → due-check → window since the watermark →
spawn a fresh dream-worker over that window within its allowlist → act`. The framework's
job is scheduling, windowing, spawning within scope, and persisting the worker's own writes
within its granted scope — **no** framework git/worktree/commit/branch/merge and **no**
framework review loop.

**In scope.** The scheduler/dispatcher (`dream-trigger.sh`, the platform-agnostic cycle
entry point — per-(unit, job) cadence + `committed_through` success watermark); windowing
(entries since the watermark); spawning the **fresh** dream-worker (`claude --agent`) over
the window with its `--add-dir` allowlist — the full allowlist (the `<store>/<project>`
subtree grant + the unit's project dir, unioned with the unit's `dirs`) is resolvable at
spawn and **granted at spawn**, in-scope writes auto-approve under `acceptEdits` and the
driver's only runtime job is to deny an out-of-allowlist prompt — plus the
`--disallowed-tools Bash` clamp; and "act" = persisting the worker's own writes within its
granted scope. Any reviewer, review-rounds, or
git is the **job's own** design (a reviewer is a job's own helper); the user reviews the
worker's changes **post-hoc via their own git** — the framework neither reviews nor merges.

**Exit criteria.** On the VM: a forced dream cycle — invoke `dream-trigger.sh` directly
(the platform-agnostic "forced cycle"; launchd is the macOS production scheduler only) —
runs end to end: due-check, window since the watermark, spawn within `--add-dir` scope, the
job acts (e.g. writes a report) within its allowlist, and the watermark advances **only on
success**; a crash leaves the window un-advanced (re-processed next cycle).

**Spec.** [[cc-session-scribe/docs/specs/dream|specs/dream]]
**Status.** `done`

---

## M3 — Authoring, examples & distribution

**Goal.** A user can author and validate a new job from the skill + examples, and install
the plugin cleanly. Includes migration from the live M1 system.

**In scope.** `job-author` skill (+ `job-verify` polish); example jobs spanning the axes —
**daily-journal** (single, auto per-project, dream creates-in-project), **doc-updater** (multi,
auto per-project, dream writes a reviewable patch-in-store, never edits the tree), and
**insight-observer** (multi + reviewer-helper,
scope: global, modify-global); user docs; git-URL install + verify; migration steps off
the live M1 `session-scribe`.

**Exit criteria.** A new user authors a working job from the skill + an example; install
and verify are documented and validated on the VM; migration is rehearsed.

**Spec.** [[cc-session-scribe/docs/specs/distribution|specs/distribution]]
**Status.** `in progress`

---

## Notes

- **Order is dependency-driven, not rigid.** M0→M1→M2 build on each other; M3 polish can
  begin once M1/M2 stabilize.
- **Every milestone is principle-checked.** Before adding a milestone's spec, run it through
  the principles' test (does it keep detail user-owned, avoid a third pipeline, stay within
  the four provisions, keep jobs independent, keep permissions minimal?).
