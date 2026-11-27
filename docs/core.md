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
  - "[[cc-session-scribe/docs/principles]]"
---

# cc-session-scribe Core Design

## Requirements

### Purpose

This document describes the flow of the two phases and what each phase must do. The mechanism, the
structure, the file layout and the dispatch detail are in the specs `specs/job-agent.md`,
`specs/scribe.md` and `specs/dream.md`, not here. [[cc-session-scribe/docs/principles|The
principles]] govern this document.

### Intent

1. *(proposed)* The framework must run exactly two phases, scribe and dream. Each phase must have the shape trigger, then user process, then output.
2. *(proposed)* The framework must own only the trigger, the gate, the dispatch, the persist step and the scope that it grants to a job.
3. *(proposed)* The job-agent of the user must own all analysis and all decisions in each phase.
4. *(proposed)* The framework must never read or dictate where or what scribe and dream write. Its persist step must track only progress markers.
5. *(proposed)* A job-agent must work as a single file or as a multi-agent folder layout.
6. *(proposed)* A job must be able to take part in the scribe phase only, the dream phase only, or both phases.
7. *(proposed)* The frontmatter of a job-agent must hold the parameters that the framework reads, for example the scribe frequency and the dream schedule.
8. *(proposed)* The scribe phase must run on session activity, and a cheap gate must skip trivial turns.
9. *(proposed)* The dream phase must run on the schedule of each job and must analyze the scribe output since the last run of that job.
10. *(proposed)* Each job must run independently of the other jobs.
11. *(proposed)* A dream act must be whatever the job decides. The framework must never require a report as a separate output.

## Design

### The flow

Serves intent 1, 2, 3, 4, 8 and 9.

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

The **framework** owns the four arrows — trigger, gate, dispatch, and persist — plus the
**scope it grants** a job (its read/write dirs). Here *persist* means tracking **progress
markers** (cursor / watermark / units ledger), not the job's output: the framework is
**blind** to what scribe and dream write — it never reads or dictates where or what they
write. The **user** owns the analysis and the decisions — expressed in a job-agent.

### Job-agents: the program

Serves intent 3, 5, 6 and 7.

A job-agent is the user's program. It:

1. may be a **single file** or a **multi-agent (folder) layout**;
2. **describes a workflow**;
3. includes **frontmatter** for the parameters the framework consumes — scribe frequency,
   dream frequency / schedule, and the like (`model` is the agent's own native field);
4. its workflow covers **one or both phases** (a job may be scribe-only, dream-only, or
   both):
   - **Scribe phase** — how to analyze the transcript; how to output to a file.
   - **Dream phase** — how to analyze the scribe-output files; what to do with the result (the act — e.g. write a report, update a doc, propose a change).

### What's expected in each phase

Serves intent 8, 9, 10 and 11.

#### Scribe phase

- Runs on session activity, cheaply gated so trivial turns are skipped.
- Per job: analyze the new transcript content per the job's scribe workflow, and write
  its output file.
- Lightweight and frequent; each job independent of the others.

#### Dream phase

- Runs on the job's schedule.
- Per job: analyze the scribe output accumulated since the last run, then **act** on it
  per the job's dream workflow.
- **An act is whatever the job decides** — writing a report, updating a doc, proposing a
  change. A report is one kind of act, not a required separate output. *How* an act is
  persisted or reviewed (e.g. any git handling) is the job's design, specified in the
  scribe/dream specs — not here.

## Acceptance criteria

- [ ] The plugin has a scribe trigger and a dream trigger, and no other pipeline trigger. (Intent 1)
- [ ] Each framework script does one or more of trigger, gate, dispatch and persist, and holds no analysis logic of a job. (Intent 2, 3)
- [ ] No framework script reads, parses or names a path inside the output of a job. (Intent 4)
- [ ] A single-file job and a folder-layout job both run their phases. (Intent 5)
- [ ] A scribe-only job runs no dream turn, and a dream-only job runs no scribe turn. (Intent 6)
- [ ] A change to the scribe frequency or the dream schedule in the frontmatter of a job changes when that job runs. (Intent 7)
- [ ] A trivial turn that the gate skips starts no scribe worker. (Intent 8)
- [ ] A dream turn gets only the scribe output since the last dream run of that job. (Intent 9)
- [ ] A failed turn of one job does not stop or change the turns of a different job. (Intent 10)
- [ ] A dream job that writes no report, and only updates a doc, completes its cycle with no error. (Intent 11)
