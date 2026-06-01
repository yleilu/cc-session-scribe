---
title: cc-session-scribe Milestones
created: 2026-05-30T22:15:06+08:00
tags:
  - plan
  - cc-session-scribe
  - milestones
type: plan
related:
  - "[[cc-session-scribe/docs/core-constraints]]"
  - "[[cc-session-scribe/docs/core]]"
---

# cc-session-scribe — Milestones

The build path, derived from [[cc-session-scribe/docs/core|the core design]] and
governed by [[cc-session-scribe/docs/core-constraints|the charter]]. Each milestone is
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
**Status.** `planned`

---

## M1 — Scribe (multi-job)

**Goal.** The scribe pipeline end-to-end for **multiple** jobs: `hook → gate → bash
discovers job specs → routes the diff to N warm per-job sessions (spec injected, resumed
across turns) → each writes its file, isolated`. Ports the proven session-scribe
worker-driving (`send-keys` the diff into a resumable session) into the plugin's
multi-job model — going multi-job directly, no single-job intermediate.

**In scope.** Diff computation (cursor); the message-count gate; job discovery
(identification tag); single-file and folder job layouts; scribe-side frontmatter API
(cadence/model); spawning a session with a job spec body injected and **resuming** it
across turns (warm/cache-hot); the session registry + lifecycle reap (idle kill / prune);
`job-verify` gate (skip/refuse invalid jobs, incl. the no-`Bash`-worker rule); per-job
isolation.

**Exit criteria.** On the VM: 2+ jobs each write their own file from a single dispatch;
each job's session **resumes warm** across turns (fast, not a cold boot); trivial turns
are skipped by the gate; jobs don't observe or interfere with each other; a deliberately
invalid job is skipped with a logged reason; an idle session is reaped.

**Spec.** [[cc-session-scribe/docs/specs/scribe|specs/scribe]]
**Status.** `planned`

---

## M2 — Dream

**Goal.** The dream pipeline: `scheduled wake → due-check → spawn worker session over
accumulated files → act`. Includes the bash-controlled review loop and the **opt-in**
review-before-live (git) path for jobs that change sensitive things.

**In scope.** The scheduler/dispatcher (per-job dream cadence + success watermark);
windowing (entries since the watermark); the worker session over the window; "act"
handling (write a report and/or other outputs); the optional review loop; the opt-in git
review path (bash does worktree/commit, human merges — nothing auto-merges).

**Exit criteria.** On the VM: a forced/scheduled dream cycle reads only the window since
the watermark, the job acts (e.g. writes a report), and the watermark advances on
success; an opt-in sensitive job leaves a review branch for manual merge; a crash leaves
the window un-advanced (re-processed next cycle), nothing on the live checkout.

**Spec.** [[cc-session-scribe/docs/specs/dream|specs/dream]]
**Status.** `planned`

---

## M3 — Authoring, examples & distribution

**Goal.** A user can author and validate a new job from the skill + examples, and install
the plugin cleanly. Includes migration from the live M1 system.

**In scope.** `job-author` skill (+ `job-verify` polish); example jobs spanning the
matrix (a `direct` job, a scheduled job, a git-review job); user docs; git-URL install +
verify; migration steps off the live M1 `session-scribe`.

**Exit criteria.** A new user authors a working job from the skill + an example; install
and verify are documented and validated on the VM; migration is rehearsed.

**Spec.** [[cc-session-scribe/docs/specs/distribution|specs/distribution]]
**Status.** `planned`

---

## Notes

- **Order is dependency-driven, not rigid.** M0→M1→M2 build on each other; M3 polish can
  begin once M1/M2 stabilize.
- **Every milestone is charter-checked.** Before adding a milestone's spec, run it through
  the charter's test (does it keep detail user-owned, avoid a third pipeline, stay within
  the four provisions, keep jobs independent, keep permissions minimal?).
- **`design-legacy.md`** holds prior detailed mechanism (permissions syntax, scheduling
  math, safety, test matrix) worth mining when writing M1/M2 specs — but reconcile it to
  the current core first; where they disagree, core wins.
