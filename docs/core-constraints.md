---
title: cc-session-scribe Core Constraints (Charter)
created: 2026-05-30T20:36:14+08:00
tags:
  - spec
  - cc-session-scribe
  - charter
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/design-legacy]]"
---

# cc-session-scribe — Core Constraints (Charter)

This is the **governing document**. Every other design (`core.md`, and the superseded
`design-legacy.md`) and every implementation decision is subordinate to it. When a
proposal and this charter disagree, the charter wins — or the charter is changed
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

## What the framework provides — and nothing more

1. **Job structure + example jobs** — the shape of a job and the two pipelines, plus
   starter jobs the user copies and edits (not framework-owned workflow logic).
2. **Frontmatter API** — the knobs a job declares: scribe frequency, dream frequency,
   model, and the like.
3. **Job creation / verification skill** — helps the user author a valid job and
   validates it.
4. **Hooks + scripts** — the glue that runs the pipelines (trigger, gate, dispatch,
   persist), including the optional **review-before-live gate** for jobs that change
   sensitive things.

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

## Safety constraint

Safety guarantees must be enforced by the framework's **glue and the permission/tools
model — never by instructions in a job's text** — so user-authored (or user-overridden)
behavior cannot weaken them. *How* that's done is a design decision; *that* it's
structural is the constraint.

## Where design decisions live

*How* these constraints are met — orchestration, dispatch, session lifecycle, the git
review path — belongs in `core.md` (and `design-legacy.md`), **not here.** Keeping
mechanism out of the charter is what lets it stay a stable north star as the design
evolves.
