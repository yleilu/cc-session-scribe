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

This document describes the flow of the two phases and what each phase must do. It also states how
the core of the design reads the principles. The mechanism, the structure, the file layout and the
dispatch detail are in the specs `specs/overview.md`, `specs/job-agent.md`, `specs/scribe.md` and
`specs/dream.md`, not here. [[cc-session-scribe/docs/principles|The principles]] govern this
document.

### Intent

1. *(proposed)* The framework must run exactly two phases, scribe and dream. Each phase must have the shape trigger, then user process, then output.
2. *(proposed)* The framework must own only the trigger, the gate, the dispatch, the persist step and the scope that it grants to a job.
3. *(proposed)* The job-agent of the user must own all analysis and all decisions in each phase.
4. *(proposed)* The framework must never read or dictate where or what scribe and dream write. Its persist step must move output bytes only to the local paths and the git refs that the job declares, with no judgment on them. It must never read the content of an output file or of the memory store of a job.
5. *(proposed)* A job must be one job dir that holds a lead agent and the helper agents of the job. The job must set which helpers exist and the order of their calls.
6. *(proposed)* A job must be able to take part in the scribe phase only, the dream phase only, or both phases.
7. *(proposed)* The frontmatter of the lead `agent.md` of a job must hold the parameters that the framework reads, for example the scribe cadence and the dream schedule.
8. *(proposed)* The scribe phase must run on session activity, at the scribe cadence of the job, and a cheap gate must skip a trigger that has no new input.
9. *(proposed)* The dream phase must run on the dream schedule of each job. The job, not the framework, must decide from its own state which scribe output a dream analyzes.
10. *(proposed)* Each job must run independently of the other jobs.
11. *(proposed)* A dream act must be whatever the job decides. The framework must never require a report as a separate output.

## Design

### The flow

Serves intent 1, 2, 3, 4, 8 and 9.

Two phases. Each is `trigger → user process → output`:

- **Scribe:** session activity → the job reads the synced transcripts → the job writes its notes.
- **Dream:** scheduled wake → the job reads its notes → the job acts on its findings. A report is
  one kind of act.

The framework has two halves:

- **The local half** is a `Stop` hook and a small set of bash scripts on the machine of the user.
- **The cloud half** is one always-on Managed Agents session for each pair of project and job
  (the **job session**). The job files of the user define the agents of that session.

No local `claude` process runs a turn. The cloud platform queues the messages, runs the turns and
reports when each turn is done.

```mermaid
flowchart TB
    User((user)) -. writes .-> Job[job files: lead and helpers]

    subgraph Local["Local half"]
        direction LR
        Hook[Stop hook] --> Sender[sender]
        Sched[schedule entry] --> Sender
        Waiter[waiter] --> Paths[(declared paths and refs)]
    end

    subgraph Cloud["Cloud half: one job session"]
        direction LR
        Lead[lead agent] --> Helpers[helper agents]
        Helpers --> Store[(memory store)]
        Helpers --> Out[(output files)]
    end

    Job -. apply .-> Lead
    Sender -- upload and message --> Lead
    Out -- download --> Waiter
```

The framework owns the four arrows:

| Arrow | Scribe | Dream |
|---|---|---|
| **Trigger** | The `Stop` hook for a count cadence, a schedule entry for a time cadence | A schedule entry for the dream schedule |
| **Gate** | The apply gate, the cadence, the budget checks, and "no new input sends nothing" | The apply gate and the budget checks. The job decides whether a dream has work |
| **Dispatch** | The sender uploads the changed inputs and sends one message to the job session | The same sender sends one dream message. Before it, the sender sends the content that no scribe message carried as one scribe message, in its own turn |
| **Persist** | The waiter collects: it records the cost, downloads the outputs and copies each one to the place that the job declares | The same waiter |

The framework also grants the **scope** of a job: the cloud sandbox of the job pair, the inputs
that the sync uploads, and the write-back targets that the job declares.

The job owns its own progress. The agent keeps its cursor, its pending notes and each other state
file in the memory store of the job pair. The framework keeps no cursor, no watermark and no
dirtiness ledger. Its own local records hold only the sync state of the uploads and downloads, the
apply state, the session of each job pair with its rotation state, the cost, and the errors that
wait for a report to the user.

An on-demand command can run one of the two phases early, for one job. It is not a third
pipeline: it runs the same sender, with the same checks, and skips only the time gate.

The **user** owns the analysis and the decisions, in the job files.

### Job-agents: the program

Serves intent 3, 5, 6 and 7.

A job is the program of the user. It:

1. is **one job dir** in the `.claude/agents/` dir of a project. The dir holds a lead `agent.md`,
   one `agent.md` for each helper, and the cloud environment and memory store of the job.
2. **describes a workflow**. The lead routes each message to the helpers that its prompt names, in
   the order that the job wants. The lead does no job work itself.
3. holds the **framework keys** in the frontmatter of the lead, for example the scribe cadence and
   the dream schedule. The cloud never sees these keys. The model of each agent is a cloud field of
   that agent, not a framework key.
4. covers **one or both phases**. A job may be scribe-only, dream-only, or both:
   - **Scribe phase:** how to read the transcripts, and how to write the notes.
   - **Dream phase:** how to read the notes, and what to do with the result. The act can be a
     report, a doc update or a proposed change.

The job dir, its files and the framework keys are in
[[cc-session-scribe/docs/specs/job-agent|the job-agent spec]].

### What's expected in each phase

Serves intent 8, 9, 10 and 11.

#### Scribe phase

- Runs on session activity, at the scribe cadence of the job.
- A cheap gate skips a trigger that has no new or changed input. The gate sends no message for it.
- For each job: the job reads the new transcript content, as its scribe workflow says, and writes
  its notes.
- Lightweight and frequent. Each job runs independently of the other jobs.

#### Dream phase

- Runs on the dream schedule of the job.
- For each job: the job reads the notes that it kept since its last dream, then **acts** on them,
  as its dream workflow says.
- The job decides whether a dream has work. The framework sends the dream message, and the job
  checks its own pending notes.
- **An act is whatever the job decides**: a report, a doc update, a proposed change. A report is
  one kind of act, not a required separate output. *How* the framework moves an act to the local
  machine is in the dream spec. *What* the act is stays the design of the job.

### Principle readings

Serves intent 2, 3 and 4.

The core of the design reads three principles as follows. Each reading keeps the principle text
unchanged.

- **Provision 4, hooks and scripts.** The deploy scripts count as the glue of provision 4. These
  are the `apply` program, the skill export, the recovery after a lost lock file and the
  `credential` command. No pipeline can run before the job is in place in the cloud, so the deploy
  of a job is a part of the glue that runs the pipelines.
- **The test: a user process that the user fully owns.** "Fully owns" covers the cloud objects
  that the job files of the user define. The files are the source. The cloud objects are a copy of
  them, in the own account of the user. An apply of those files creates and changes the agents, the
  environment, the memory store, the skills and the vault. Outside an apply, the sender creates the
  job session and changes its budget, and the `credential` command adds credentials to the vault.
- **Output opacity.** The framework moves output bytes to the places that the job declares, and
  makes no judgment on them. The advance check reads only the list of memory paths and their
  `content_sha256` values. It never reads the content of a memory or of an output file.

## Acceptance criteria

- [ ] The plugin has a scribe trigger and a dream trigger, and no other pipeline trigger. The on-demand command accepts only `scribe` or `dream`. (Intent 1)
- [ ] Each framework script does one or more of trigger, gate, dispatch and persist, and holds no analysis logic of a job. (Intent 2, 3)
- [ ] No framework script reads the content of an output file or of a memory. The advance check reads only the memory paths and their `content_sha256` values. (Intent 4)
- [ ] A write-back writes only to the `to` paths and the refs that the job declares. (Intent 4)
- [ ] A job dir with a lead and two helpers runs its phases. A dir in `.claude/agents/` with no lead `agent.md` that holds the `cc-session-scribe` key gets no `jobs` row. (Intent 5)
- [ ] A job with no `dream-schedule` gets no dream schedule entry. A job with `scribe-cadence: off` gets no scribe message. (Intent 6)
- [ ] A committed change of `scribe-cadence` or `dream-schedule` in the lead frontmatter changes when that job runs, after the next apply. (Intent 7)
- [ ] A second trigger with no change of a synced file, after a successful turn, sends no message: the event list holds no new `user.message`, and the manifest holds no new `up` line. (Intent 8)
- [ ] `~/.cc-session-scribe/` holds no cursor file, no watermark file and no units file. (Intent 9)
- [ ] Two jobs of one project have two different session IDs in `jobs`. A failed turn of one job does not stop or change the turns of the other job. (Intent 10)
- [ ] A dream job that writes no report, and only updates a doc, completes its turn with no error. (Intent 11)
