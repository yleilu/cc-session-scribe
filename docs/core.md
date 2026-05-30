---
title: cc-session-scribe Core Design
created: 2026-05-30T19:53:02+08:00
tags:
  - spec
  - cc-session-scribe
  - plugin
  - architecture
type: spec
related:
  - "[[cc-session-scribe/docs/core-constraints]]"
  - "[[cc-session-scribe/docs/design-legacy]]"
---

# cc-session-scribe — Core Design

> **Scope.** This doc describes the **flow** and **what's expected in each phase** — nothing
> more. Mechanism, structure, file layout, and dispatch detail are implementation
> (`design-legacy.md`, pending reconciliation) and deliberately out of scope here. Governed by
> [[cc-session-scribe/docs/core-constraints|the charter]].

## The flow

Two phases. Each is `trigger → user process → output`:

- **Scribe:** session activity → the job analyzes the transcript → writes a file.
- **Dream:** scheduled wake → the job analyzes its scribe files → acts on the findings (a report is one kind of act).

```mermaid
flowchart TB
    You((you)) -. authors .-> Job[job-agent: a workflow]

    subgraph Scribe["Scribe phase"]
        direction LR
        T1[session activity] --> SA[analyze transcript] --> File[(file)]
    end

    subgraph Dream["Dream phase"]
        direction LR
        T2[scheduled wake] --> DA[analyze scribe files] --> Act[act]
    end

    Job -. defines .-> SA
    Job -. defines .-> DA
    File --> DA
```

The **framework** owns the triggers, gating, and persistence. The **user** owns the
analysis and the decisions — expressed in a job-agent.

## Job-agents: the program

A job-agent is the user's program. It:

1. may be a **single file** or a **multi-agent (folder) layout**;
2. **describes a workflow**;
3. includes **frontmatter** for parameters — scribe frequency, dream frequency / schedule,
   model, and the like;
4. its workflow covers **both phases**:
   - **Scribe phase** — how to analyze the transcript; how to output to a file.
   - **Dream phase** — how to analyze the scribe-output files; what to do with the result (the act — e.g. write a report, update a doc, propose a change).

## What's expected in each phase

### Scribe phase

- Runs on session activity, cheaply gated so trivial turns are skipped.
- Per job: analyze the new transcript content per the job's scribe workflow, and write
  its output file.
- Lightweight and frequent; each job independent of the others.

### Dream phase

- Runs on the job's schedule.
- Per job: analyze the scribe output accumulated since the last run, then **act** on it
  per the job's dream workflow.
- **An act is whatever the job decides** — writing a report, updating a doc, proposing a
  change. A report is one kind of act, not a required separate output.
- By default acts just write files; a review-before-live path is available for jobs that
  change sensitive things.
