---
title: Proposal System (EIP-style change governance)
created: 2026-06-17T16:30:00+08:00
tags:
  - spec
  - cc-session-scribe
  - process
  - proposals
type: spec
related:
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/.claude/skills/spec-driven-change/SKILL]]"
---

# Proposal System — Spec

An EIP-style governance wrapper around the existing `spec-driven-change`
discipline. A **proposal** is the human-approved unit of change in this repo,
tracked as a **Linear issue**: it carries motivation, a category, and a status,
and moves through a fixed lifecycle gated entirely by the human. The proposal
records *what we agreed to change and why*; `spec-driven-change` remains the
engine that *executes* the change.

This is **repo-governance tooling** — like the existing `spec-driven-change`
skill — not a change to the cc-session-scribe product. It therefore does not run
through `spec-driven-change` itself, and the `proposal` skill (`SKILL.md` +
references) is its own source of truth.

**Backend:** proposals live in **Linear** (team `3ST`, project
`cc-session-scribe`), not in the repo. An earlier draft of this spec stored
proposals as files under `docs/proposals/` on `main`; that was superseded by the
Linear backend before anything shipped.

## Participants (roles)

Two participants. The agent may delegate to subagents internally, but to the
human it is a single actor.

| Role | Who | Does | Never does |
|---|---|---|---|
| **Sponsor** | The human (Lei) — the only human participant | Raises ideas; owns every gate (enter flow, confirm shape, approve execution, approve commits, ask to apply) | — |
| **Agent** | The assistant (coordinator + any subagents it spawns) | All work between gates: investigate, draft the issue, change spec/code, verify, update Linear, merge | Cross a principle conflict silently; commit or merge without Sponsor approval |

**Two standing agent obligations** (built in, not the Sponsor's to enforce):
1. Never proceed past a principle conflict — stop and surface it.
2. Never commit or merge without explicit Sponsor approval (per `/commit`).

## Proposal types (categories)

Exactly three, set as a single label from the Linear **`Category`** label group
(single-select). The category sets expectations for which layers a proposal
touches and how it is verified.

| Category (Linear label) | What it is                               | Typically touches                                     |
| ----------------------- | ---------------------------------------- | ----------------------------------------------------- |
| `Feature`               | New framework/product capability         | spec → framework → job-agents                         |
| `refactor`              | Restructure with core behavior preserved | framework and/or docs; spec if structure is specified |
| `doc`                   | Documentation-only change                | `docs/`, README, skills                               |

(The `feature` category reuses the existing workspace label `Feature` — Linear
names are case-insensitive and globally unique.)

**What "core behavior preserved" means for `refactor`.** A refactor may change a
great deal of *incidental* behavior — internal sequencing, file/module layout,
intermediate representations, naming, logging — as long as the **spec-level
guarantees hold**: the two pipelines' observable outcome, the job-agent contract,
output-opacity, and the safety/permission envelope all behave the same to a job
and to the user. The litmus test: *does any guarantee the spec/principles make
change?* If **no** (only structure and incidental mechanics move) → `refactor`.
If **yes** (a promise is added, removed, or altered) → `feature`. A refactor may
edit the spec to describe new *structure*, but never to change what the system
*promises*.

## Status lifecycle (Linear states)

The repo's lifecycle maps onto 3ST's native workflow states — no custom states.

| Proposal status | Linear state | Meaning |
|---|---|---|
| Proposed | **Todo** | Issue created; awaiting execution approval |
| Accepted + Executing | **In Progress** | Branch started; code being changed and verified |
| Applied | **Done** | Squash-merged to `main`, branch deleted |
| Rejected / Withdrawn / Superseded | **Canceled** | Not pursued — reason in a comment; Superseded links the replacement issue |

There is no separate "verified on branch, not merged" state — the issue stays
**In Progress** (with a "ready to apply" comment) until the apply merges it to
**Done**. The branch/PR link signals merge-readiness.

## The human gates (the spine)

Five Sponsor gates; everything between them is the agent's work.

1. **Entry gate** — agent asks "turn this into a proposal?"; nothing is created until yes
2. **Confirm shape** — agent shows the screen, Sponsor confirms/redirects → Linear issue created (Todo = Proposed)
3. **Approve execution** — `linear issue start 3ST-N` (Todo → In Progress)
4. **Approve commits** — every commit, via `/commit` (the code on the branch, the squash-merge)
5. **Ask to apply** — squash-merge + delete branch → issue **Done**

Plus one **auto-stop**: a principle conflict halts the flow and is surfaced to
the Sponsor (not a scheduled gate — it fires only on conflict).

## Workflow A — Writing a proposal

| Step | Sponsor | Agent |
|---|---|---|
| 0. Raise | States an idea in natural language, possibly open-ended (*"simplify the structure, give me ideas"*) | Discusses/surfaces ideas in plain conversation — nothing created |
| 1. **Entry gate** | Decides: enter the flow, or keep brainstorming | Once an idea is concrete, asks "turn this into a proposal?"; does not proceed until yes |
| 2. Investigate | — | Reads principles + specs + code; assesses impact and **principle-legality** |
| 3. Principle check | (pulled in only on conflict) | Conflict → stop & surface; else continue |
| 4. **Confirm shape** | Confirms or redirects | Presents screen: `{title, category, motivation, affected layers, plan-needed?}` |
| 5. Create | — | Creates the Linear issue in project `cc-session-scribe` — labels `proposal` + one category, description from template, state **Todo**. Linear assigns `3ST-N`. **No branch, no git commit.** |

End state: **Proposed** (Todo) in Linear. No spec/code touched.

## Workflow B — Executing a proposal

| Step | Sponsor | Agent |
|---|---|---|
| 1. **Approve execution** | Approves | `linear issue start 3ST-N` → creates the branch and moves the issue to **In Progress** |
| 2. Implement | — | Runs `spec-driven-change` on the branch (**code only**): revise spec → framework → job-agents |
| 3. Verify | — | Reviews diffs vs spec, regression-checks; runs on the OCI VM **if the agent judges the change warrants it** (invoke `testing-on-vm`); records evidence as a comment |
| 4. **Approve commits** | Approves each commit | Stages and proposes commits on the branch (`/commit`) |
| 5. Close | — | Leaves the issue **In Progress**; comments that the work is verified on the branch and **ready to apply** |

End state: **In Progress**, verified on the branch, not merged.

**VM-verify judgment:** the agent decides per change whether a VM run is
required, not a fixed rule. A `doc`-only change usually needs none; a change to
`scripts/` or pipeline behavior usually does. The decision and its reason go in a
comment on the issue.

## Workflow C — Applying a proposal

| Step | Sponsor | Agent |
|---|---|---|
| 1. **Ask to apply** | Requests apply | — |
| 2. Merge | **Approves the squash commit message** | Squash-merges the issue's branch → `main`, deletes the branch |
| 3. Record | — | Moves the issue to **Done**; comments the apply (commit SHA, branch deleted) |

End state: **Done**.

## Where the proposal record lives (invariant)

The proposal record **is** the Linear issue — it persists regardless of the branch
and merge outcome, so a Rejected/Withdrawn proposal stays as a **Canceled** issue.
The branch created by `linear issue start` carries **code only** and never holds
the proposal text. The repo's `docs/` does not store proposals. Keeping the issue
and the branch apart is what lets the squash-merge at apply land cleanly.

## Artifacts (Linear)

| Concept | Linear home |
|---|---|
| Proposal record | An **issue** in team `3ST`, project `cc-session-scribe` |
| Number | The issue identifier **`3ST-N`** (Linear-assigned; no manual numbering) |
| Marker | The **`proposal`** label (separates proposals from ordinary issues) |
| Category | One label from the **`Category`** group: `Feature` / `refactor` / `doc` |
| Index | The **Proposals** saved view (filter: label = `proposal`) |
| Status | The issue's **workflow state** (see lifecycle above) |
| Status log | Linear's **activity feed** + a short comment at each gate |
| Branch | Created by `linear issue start`; code only |

### Issue description template

Markdown body, mirroring the EIP-style sections:

1. **Summary** — one paragraph
2. **Motivation** — why now
3. **Affected layers** — which of principles / spec / framework / job-agents / docs
4. **Before → After** — concrete contrast of current vs proposed state
5. **Proposed change** — what changes; links a `docs/plans/` plan if complex
6. **Verification** — how it will be checked; the VM-verify decision + reason

(No "Status log" section — Linear's activity feed records transitions; gate
comments supplement it.)

## Skill — `.claude/skills/proposal/`

```
.claude/skills/proposal/
  SKILL.md              # overview, the 3 workflows, roles, gates, Linear-state lifecycle
  references/types.md   # Feature / refactor / doc — the Category label group
  references/format.md  # issue template + the create/start/apply Linear params
  references/rules.md   # guardrails — NEVER violate principles; the gates; commit/merge approval
```

`SKILL.md` is the single discoverable entry point; details load on demand from
`references/`. It specifies *what* Linear objects to create/update and defers the
command mechanics (CLI vs GraphQL, labels/state, the API key) to the `linear`
skill. The description triggers on: writing/creating a proposal,
approving/executing a proposal, applying a proposal, and "improvement proposal /
EIP" phrasing.

## Relationship to existing process

- **`spec-driven-change`** — unchanged. It is the execution engine invoked in
  Workflow B; the proposal is the approval/record wrapper around it. The truth
  priority `principles > spec > framework > job-agents` still governs *how* the
  change lands.
- **`linear`** skill — provides the Linear command mechanics this skill builds on.
- **`docs/plans/`** — unchanged role. A proposal may reference/spawn a dated plan
  for complex work; simple proposals need none.
- **`docs/principles.md`** — supreme, as always. The principle check in
  Workflow A and the auto-stop obligation enforce it.

## Out of scope (YAGNI)

- No multi-author review, voting, or approver lists — one human participant.
- No `process`/`meta`/`fix`/`spec` categories — three categories only.
- No custom Linear workflow states — the four native states suffice.
- No webhook/automation enforcement of the lifecycle — the agent updates Linear.
