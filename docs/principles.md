---
title: cc-session-scribe Principles
created: 2026-05-30T20:36:14+08:00
tags:
  - spec
  - cc-session-scribe
  - principles
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
---

# cc-session-scribe — Principles

This is the **governing document**. Every other design (`core.md`, the `specs/` docs)
and every implementation decision is subordinate to it. When a
proposal and these principles disagree, the principles win — or a principle is changed
deliberately, first.

## Prime directive

> **The framework provides and runs the pipeline. The work inside it — the workflow —
> and every detail are the user's.**

If a proposed feature puts *detail* or *judgment* into the framework that the user
could own in a job, it is suspect. The framework is a thin engine; the user writes
the program.

## The two pipelines — this is the whole framework

```
1. Scribe:   session activity  →  user process  →  file
2. Dream:    scheduled wake     →  user process  →  act
```

Two pipelines. In both, the **middle step ("user process") is the user's**, expressed
as a job-agent. The framework owns only the arrows: **trigger, gate, dispatch, persist.**
A Dream **act** is whatever the job does with its analysis — writing a report is one
kind of act, alongside updating a doc, proposing a change, and so on.

A job may participate in **one or both** pipelines — scribe-only, dream-only, or both. The
framework imposes no requirement to use both.

## What the framework provides — and nothing more

1. **Job structure + example jobs** — the shape of a job and the two pipelines, plus
   starter jobs the user copies and edits (not framework-owned workflow logic).
2. **Frontmatter API** — the knobs a job declares: scribe frequency, dream frequency,
   and the like. (`model` is the agent's own native Claude Code field, not a framework key.)
3. **Job creation / verification skill** — helps the user author a valid job and
   validates it.
4. **Hooks + scripts** — the glue that runs the pipelines (trigger, gate, dispatch,
   persist).

Four provisions. Anything outside them is not the framework's job.

## The test (apply to every future decision)

Question — and justify or reject — anything that:

- **puts user-ownable detail into the framework** — analysis logic, what to observe,
  what to write, what to do with results;
- **adds a third pipeline**, or complicates the two beyond the basic
  `trigger → user process → persist` shape;
- **grows the framework's surface beyond the four provisions** above;
- **couples jobs to each other** — jobs must stay independent;
- **grants the framework broader permission or read scope than the work requires;**
- **makes the user process anything other than a job-agent the user fully owns.**

## Safety principle

Safety guarantees are enforced by the framework's **glue and the permission/tools model —
never by instructions in a job's text** — so user-authored behavior can't weaken them
through prose. This structural envelope is the **default**; a user may lift it only by an
**explicit, declarative, `job-verify`-flagged opt-in** (e.g. `allow-bash`), never by what a
job's text says or does. *How* it's enforced is a design decision; *that* it's
structural-by-default and lifted only by explicit opt-in is the principle.

## Output-opacity principle

The framework is **blind to a job's output.** It never knows, reads, parses, or dictates
**where or what** scribe and dream write — the **contract owns the output**, both its location and
its format. The framework grants the **scope a job declares** (its read/write dirs, per the
permission model) and **runs** the pipeline; what a job produces, and where, is **opaque** to it.
The framework therefore imposes **no store layout** and scans or parses **nothing** a job wrote.
(*How* it still schedules and permissions the work without seeing the output is a spec concern, not
a principle.)

## Interactive-only principle (billing)

The framework drives Claude Code **only in interactive mode** — a real TUI session (in
tmux, fed via `send-keys`) — and **never** headless `claude -p` or the Agent SDK.

From **2026-06-15**, Anthropic bills programmatic usage (`-p` / SDK) against a small,
capped monthly *Agent-SDK credit* at API rates, **separate from the subscription**;
interactive sessions keep drawing on the subscription. Because the framework spawns many
sessions, headless mode would exhaust that credit fast. Helper agents spawned *within* an
interactive session (via the Agent tool) stay on the interactive side.

**Scope:** this binds every Claude Code invocation the system causes — the framework's own
spawns *and anything a job runs in its shell*. A job granted `allow-bash` technically *could*
launch `claude -p`; it must not: that is a contract obligation, `job-verify` flags contract
text that calls for it, and the starter jobs model the rule. The framework's own side is
structural — it has no headless code path.

> **Accepted-risk assumption (monitor):** that an automated tmux + `send-keys` session
> bills as *interactive*. Mechanically it is a TUI session (indistinguishable from human
> keystrokes), but the policy wording says "human at the terminal." Verify against the
> usage dashboard after 2026-06-15; if it ever bills as programmatic, the cost model must
> be revisited.

## Where design decisions live

*How* these principles are met — the job-agent contract, the scribe/dream mechanism,
session lifecycle, write-scope — belongs in the **spec docs** (`specs/job-agent.md`,
`specs/scribe.md`, `specs/dream.md`), **not here**.
Keeping mechanism out of the principles is what lets them stay a stable north star.
