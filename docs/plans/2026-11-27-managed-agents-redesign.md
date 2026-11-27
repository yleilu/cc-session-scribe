---
title: "Managed Agents redesign: design plan"
created: 2026-11-27T19:57:19+08:00
tags:
  - cc-session-scribe
  - plan
  - redesign
  - managed-agents
type: plan
---

# Managed Agents redesign: design plan

This plan is a design draft (layer 3). It changes no spec and no principle. Lei approves the
principle changes and the spec changes separately, through the gates of `docs/principles.md` and
the spec requirements blocks.

Marks in this document:

- **Lei's decision**: Lei made this decision in the discussion, or in the answers to the builder
  check.
- **Coordinator's call**: the coordinator made this decision. Lei can reverse it.
- **Proposal for Lei**: the plan suggests it. Nobody decided it.
- **TV-n**: a fact to verify on the VM. Section 8.2 collects all of them.

Each Managed Agents fact cites one of these source files of the `claude-api` skill:
`managed-agents-overview.md`, `managed-agents-core.md`, `managed-agents-environments.md`,
`managed-agents-events.md`, `managed-agents-memory.md`, `managed-agents-multiagent.md`,
`managed-agents-tools.md`, `anthropic-cli.md`, `managed-agents-onboarding-from-url.md` §4. The
citations use the short names `overview`, `core`, `environments`, `events`, `memory`, `multiagent`,
`tools`, `cli` and `onboarding §4`.

## Terms

| Term | Meaning in this plan |
|---|---|
| project | One git repository, identified by its main repository root, or one worktree under `worktrees: separate` (section 5.3). `~/.claude` is also a project |
| job | One unit of work that the user defines, for example `daily-journal` |
| global job | A job of the `~/.claude` project. It observes the Claude Code sessions of all projects (section 5.4) |
| job pair | One (project × job) combination |
| job session | The one always-on Managed Agents session of a job pair |
| cloud agent | The Managed Agents agent objects of a job pair: one lead agent and its helper agents |
| lead agent | The agent that the job session runs. It is a router: its prompt sets which helper gets each task, in which order. It does no job work itself |
| helper agent | An agent in the roster of the lead agent. The job sets which helpers exist (section 4.13). The templates use a scribe helper and a dream helper. insight-observer adds a reviewer helper (section 4.14) |
| helper thread | The session thread in which one helper agent runs |
| entry point | One of the two message kinds that the framework sends to the lead: a scribe message or a dream message. The framework knows no other entry point (section 4.13) |
| declared skill | A skill that the local job file names in its `skills` key. The framework uploads it with the cloud agent at each apply (section 4.15) |
| local job file | `<repo>/.claude/agents/<job>.md`: a local Claude Code subagent plus the job config |
| cloud job dir | `<repo>/.claude/cc-session-scribe/agents/<job>/`: the cloud agent files in `ant apply` format |
| managed-asset list | `~/.cc-session-scribe/<project-id>/assets`: one line for each job, with its agent ID, its version, the hash of its applied cloud files and declared skills, and its state (section 5.17) |
| apply gate | The check in the `Stop` hook that compares the committed cloud files and the current declared skills of each job with the managed-asset list (section 5.17) |
| verification spike | The VM test run that checks the load-bearing TV items before any build phase (section 9.1) |
| sender | The background bash process that uploads files and sends one message |
| waiter | The background bash process that waits for the job session to go idle and collects the result |
| sweep | The periodic local process that collects each result that a waiter did not collect |
| write-back | The copy of cloud output to a local path that the job declares |
| pending note | A scribe note that no dream turn processed yet |
| deny list | The path patterns that the framework never uploads |
| sync list | `~/.cc-session-scribe/<project-id>/sync-list`: each directory of the project under `~/.claude/projects/` (section 5.7) |
| manifest | `~/.cc-session-scribe/<project-id>/manifest`: one line for each file that the framework uploaded or downloaded, with its path, size, hash and cloud file ID (section 5.7) |
| part file | An upload that holds only the new bytes of a transcript, from one byte offset to the end of the file (section 5.7) |
| project-ID placeholder | The token in the `name` and the `metadata` of each cloud `agent.md` that the export step replaces with the project ID of the job pair (section 5.4) |
| progress file | `/mnt/session/outputs/.cursor`: the record of the agent of how far it processed each transcript. The framework sets its format and never reads its content (section 5.19) |
| dispatch mark | The local record of the hook of where it last dispatched a `(cc-session, job)` pair. The cadence gate uses it. It is not a processed cursor (section 5.8) |
| monthly ledger | `~/.cc-session-scribe/ledger`: the estimated list cost of the current month, over all job sessions (section 5.15) |
| monthly cap | The monthly spend limit in the global config, default $150. At the cap, the framework sends no new work (section 5.15) |
| redaction | The replacement of secret-like strings in transcript text with `[REDACTED]` before an upload (section 5.7) |
| template version | The version number that each template carries, and that each copied job records in its `template` key (section 5.4) |

## 1. Intent and why

Lei gave three reasons:

1. "I have free API credits." The org gets $200 of API credit each month, and unused credit expires.
2. "The local session always blocks queued processes." Workers that run locally on the Mac block the queue.
3. "Different projects can have different job-agents. Although they do a similar job, each project
   can have different requirements. That is why we make it a template, so we can create different
   agents from it."

The redesign moves each worker from a local `claude -p` process to a Claude Managed Agents session
in the cloud. The local side keeps only the hook, the config and the framework bash. No local
`claude` process runs for a scribe turn or a dream turn. The install unit becomes the project, and
each project gets its own copy of each job from a template.

## 2. Goals, non-goals, anti-goals

### Goals

1. Scribe and dream workers run on Managed Agents with `config.type: cloud` (Lei's decision).
2. The spend uses the monthly API credit: API tokens plus session running time (Lei's decision).
3. No local process waits on a model. The hook returns at once, and the server queues the work.
4. Each project installs its own jobs, and each project customizes its own copy (Lei's decision).
5. Each job pair keeps one always-on session for scribe turns and dream turns (Lei's decision).
6. The framework manages the cloud agent config with `ant apply`. The apply gate in the `Stop`
   hook runs it from the committed job files (Lei's decision, section 5.17).
7. By default, a git worktree maps to its main repository, which fixes the 3ST-15 defect. A job can
   set `worktrees: separate` to make each worktree its own project (Lei's decision, section 5.3).
8. `~/.claude` is a project like each other project. A job in `~/.claude` is a global job
   (Lei's decision, section 5.4).
9. A session budget caps the spend of each session (Lei's decision).
10. Each role of a job runs on its own helper agent, with its own prompt and its own model
    (Lei's decision, option B, section 4.8). A job defines any number of helpers. The framework
    knows only the two entry points (Lei's decision, section 4.13).
11. The new system starts from zero, with no dual run and no migration (Lei's decision,
    section 4.9). The old system was cleared on 2026-11-27 (section 9.4).
12. The glue runs on macOS and on Linux, through one scheduling command and one credential step
    (Lei's decision, section 9.3).
13. A job declares the skills that it needs by name. Each apply uploads the current skill files
    with the cloud agent (Lei's decision, option B, section 4.15).
14. The sync moves only changes, in both directions. The sender uploads only new or changed local
    files, and the waiter downloads only new or changed cloud output (Lei's decision,
    sections 4.16 and 5.7).
15. A monthly cap limits the estimated spend of all job sessions together (Lei's decision,
    section 5.15).
16. The agent keeps its own processed cursor in the cloud. A failed turn loses no content, because
    the next turn continues from that cursor (Lei's decision, section 5.19).

### Non-goals

- A self-hosted sandbox. The cloud environment runs the tools.
- Managed Agents memory stores (section 4.4).
- Managed Agents scheduled deployments (section 4.6).
- A migration of the old system: no old store, no old state files and no registered
  `~/.claude/agents/` jobs move into the new system (Lei's decision, section 4.9). The first session
  of a job pair holds only the current repository and transcripts.
- A framework step that removes old artifacts. The old system was cleared on 2026-11-27, outside
  the framework (Lei's decision, section 9.4).
- A change to the analysis of any job. The example templates keep their workflows.
- A free-form request path from the user to a job session. The on-demand command only starts one
  of the two pipelines early (Lei's decision, section 7, item 2).
- A check of the git history for deny-listed paths. The bundle uploads as it is (Lei's decision,
  section 5.7).
- A rule, a check or a README warning about the content of a job file, or about whether the user
  publishes it (Lei's decision, section 5.2).

### Anti-goals

The design must never do these things:

- Run a local `claude` process for each turn.
- Share one session between two or more jobs.
- Let a job lift the deny list.
- Copy a write-back result into the working branch of the user, or into an undeclared path.
- Archive or delete a session, an agent or an environment without an explicit request of the user.
  The sources say that archive is permanent (`overview`, `core`).

## 3. Constraints

### 3.1 Managed Agents facts

| Fact | Source |
|---|---|
| Managed Agents is in beta, behind the `managed-agents-2026-04-01` header | overview |
| An agent is a persisted, versioned object. A session pins one agent version at creation | overview, core |
| An update outside the `ant apply` files makes the next `ant apply` refuse to run | overview |
| Session states are `rescheduling`, `running`, `idle` and `terminated`. `terminated` is final | core |
| The server queues messages that you send while the session is `running` or `idle`, and processes them in order | core, events |
| The server can process several queued messages as one coherent turn | events |
| A session that waits for a tool confirmation accepts only settle events. A `user.message` gets a 400 | core, events |
| A session accepts at most 999 file resources | environments |
| Uploaded files mount read-only under `/mnt/session/uploads/` | environments |
| The agent writes output files to `/mnt/session/outputs/`. The Files API lists them with `scope_id` | environments |
| Output files appear in the list 1 to 3 seconds after `session.status_idle` | environments |
| `resources.add()` exists for a session. It does not accept a memory store | core, memory |
| A GitHub repository resource needs a GitHub URL and a token | environments |
| `limited` networking denies egress by default | environments |
| Session running time costs $0.08 for each hour. Tokens cost the list price | core |
| `active_seconds` counts only the time with at least one running thread. The runtime price uses it | core, events |
| A session budget is create-only. The user can change it or remove it, but no request can add it later | core |
| At the budget, the session goes `idle` with `stop_reason: budget_reached`. Only a budget change resumes it | core, events |
| Near the maximum context, the API compacts the history and sends `agent.thread_context_compacted` | core, events |
| The `system` field of an agent is fixed for the session. A `system.message` event appends context | core, events |
| The SSE stream has no replay. A client must merge the stream with the event list after a reconnect | overview, events |
| `ant apply` records each resource ID in `claude-lock.json`. Without the lock file, a file creates a second resource | cli |
| `ant apply` accepts `--lock-file`, but the source does not describe its key format | cli |
| Without a terminal, `ant apply` applies only with `--yes` | cli |
| A walk of a directory applies each file that sits directly in an `agents/` directory | cli |
| One directory per agent holds `agent.md` and `environment.yaml` side by side | cli, onboarding §4 |
| In `agent.md`, the frontmatter is the agent config and the body is the system prompt | cli, onboarding §4 |
| A lead agent lists its subagents by file path in `multiagent.subagents.predefined_agents` (`ant` 1.40.0 or later) | onboarding §4, cli |
| `multiagent` is a top-level agent field of type `multiagent_20261001`, not a `tools[]` entry. In an `ant apply` file, it goes in the frontmatter | multiagent |
| A roster entry is an agent ID string (latest version), `{type: agent, id, version?}` or `{type: self}` | multiagent |
| A roster holds at most 20 entries. Only one level of delegation exists: a roster agent with its own `multiagent` fails the create | multiagent |
| A session holds at most 25 child threads, idle threads included, until a thread is archived | multiagent |
| Each thread has its own context, model, system prompt and tools. All threads share one container and one filesystem | multiagent |
| A thread persists. The lead can send a follow-up to a helper that it called before, and the helper keeps its earlier turns | multiagent |
| A roster agent runs on its own config, and its tokens cost the rates of its own model | multiagent |
| `subagents.inline_agents` and `workflows` are on by default. `{type: disabled}` turns each off | multiagent |
| A session budget is one shared cap across all threads. The session-level `usage.list_cost` is the total. The thread figures do not add up to it | multiagent |
| A helper call that waits for a confirmation is cross-posted to the primary thread. The answer names only the `tool_use_id` | multiagent |
| A roster agent stays at its listed version until an update of the lead sends the list again | multiagent |
| An agent attaches skills in its `skills` array. A custom skill entry has a `skill_id` and an optional `version`, which defaults to `latest` | tools |
| A session holds at most 500 skills, counted one time across all its agents | tools |
| `ant apply` manages a skill as a directory with `SKILL.md` at its root. An agent names it by a path relative to the agent file, for example `skills: [../skills/<name>]` | cli |
| `ant apply` also applies each file that a named file references, and fills in the IDs | cli |
| A changed agent file gets a new agent version, and `ant apply` updates each resource that references a changed resource in the same run. Whether a skill change alone gives each referencing agent a new version is TV-29 | cli |

### 3.2 Local constraints

- The glue runs on macOS bash 3.2, with BSD-safe forms and `mkdir` locks.
- The test VM runs Linux (Ubuntu 24.04, aarch64). The glue must also run there. Section 9 lists the
  platform items.
- The `Stop` hook returns in less than 100 ms.
- This framework repository is public. No document or committed file of it holds an agent ID, a
  session ID, a workspace ID or a key. This rule covers the framework repository only. It sets
  nothing for the job files of a user project (section 5.2).
- The API key has no workspace scope. Each `ant` call must send the workspace ID from the local
  config of the user (TV-13).

## 4. Approaches considered

### 4.1 Where the tools run: cloud or self-hosted

- **Cloud** (`config.type: cloud`). Anthropic runs the container. No local process runs a tool.
- **Self-hosted** (`config.type: self_hosted`). A local worker polls for work and runs the tools.
  A self-hosted environment accepts only memory store resources (`memory`).

Picked: cloud (Lei's decision). A self-hosted worker is a local process again, and it brings back
the queue block of reason 2.

### 4.2 Job install: copy or versioned reference

- **Copy.** The install copies the template files into the project. The project edits its copy.
- **Versioned reference.** The project points to a template version plus local overrides.

Picked: copy (Lei's decision, option A). Reason 3 asks for per-project requirements, and a copy lets
each project change any part of the job. Cost: a fix to a template does not reach the copies.

Template drift (Lei's decision). Each template carries a version number. Each copied job records
its source template and version, for example `template: daily-journal@v3`. `job-verify` compares
that version with the current template version. When the template is newer, `job-verify` reminds
the user and reports the changes of the template between the two versions. `job-verify` only
reminds. It never merges a template change into a copy (section 5.4).

### 4.3 Session grain

| Option | For | Against |
|---|---|---|
| One session for each job pair | One context for scribe and dream. Jobs stay independent | Several Claude Code sessions of one project share one job session |
| One session for each project | Fewer sessions | Couples jobs, which the principles forbid |
| One session for each Claude Code session × job | The current scribe grain | Many cold sessions. A dream turn has no scribe context. More uploads |

Picked: one session for each job pair (Lei's decision, "reading 2"). Scribe turns and dream turns are
messages to the same session. Under option B of section 4.8, each role runs in its own helper
thread of that session. They share the container and the filesystem, but not the
conversation (`multiagent`). The session still belongs to one job (Lei's decision).

### 4.4 Pending notes: memory store or outputs dir

A memory store persists across sessions (`memory`). The plan does not use it, for these reasons:

1. A memory store attaches only at session creation. `resources.add()` does not accept it (`memory`).
2. A memory store has workspace scope. A session of a different project could attach it by
   mistake, and that couples projects.
3. Each memory change makes an immutable version. A secret in a note stays in the versions until
   someone redacts them (`memory`).
4. The notes must reach the local disk anyway, for the local mirror (section 5.12). The outputs dir
   already gives that path.
5. A memory store needs a second beta header and a second API surface (`overview`).

Picked: the outputs dir plus a local mirror (Lei's decision).

### 4.5 Repository input: GitHub mount or git bundle

| Option | For | Against |
|---|---|---|
| GitHub repository resource | Server-side cache. Git proxy keeps the token out of the container | Needs a GitHub remote and a token. Misses unpushed commits and local branches. Loads `.claude/skills` of the repository into the session (`environments`) |
| `git bundle` upload | All branches and unpushed commits. Works with no remote. One file | The framework builds and uploads the bundle. The agent clones it in the container |

Picked: git bundle (Lei's decision). This repository has no remote, and a bundle counts as one file
against the 999-file limit.

### 4.6 Dream trigger: deployment or local trigger

- **Scheduled deployment.** The server runs a cron schedule. Each run sends its `initial_events`
  to a session that it makes for that run (`cli`, `onboarding §4`, TV-22).
- **Local trigger.** The local scheduler (section 9.3) runs `dream-trigger.sh`, which sends a
  dream message to the existing job session.

Picked: local trigger (coordinator's call). A new session for each run conflicts with one session
for each job pair (section 4.3). A deployment also cannot know whether a job pair is dirty.

### 4.7 Result collection: waiter, next hook or sweep

| Option | For | Against |
|---|---|---|
| A. The next hook collects the last result | No extra process | No result while the user is away. The hook grows past 100 ms |
| B. A background waiter for each send | Prompt result | The process dies on sleep or kill |
| C. A periodic sweep | Survives sleep and kill | Latency up to the sweep interval |

Picked: B as the main path, with C as a safety net (Lei's decision).

### 4.8 Roles and models

| Option | For | Against |
|---|---|---|
| A. One agent runs both phases | One prompt. One thread. No delegation step | Both phases use one model. The rare dream turn and the frequent scribe turn cannot get different models |
| B. A thin router lead plus one helper agent for each phase | Each phase has its own prompt and its own model | One more agent file for each phase. Each turn adds one delegation step. The router tokens add a small overhead |

Picked: B (Lei's decision). Reason: scribe runs often and dream runs rarely, so each phase uses a
model that fits its cost. The session still belongs to one job.

- The lead agent is a router. It reads the phase in the message header and sends each task to the
  helper that its prompt names, with `send_to_agent` (`multiagent`). It does no job work itself.
- Each helper has its own `model`, `system` and `tools`.
- The model of each role is in its own `agent.md`. The template default models (Lei's decision):

  | Role | Template default model |
  |---|---|
  | lead | Claude Haiku 5.5, `claude-haiku-5-5` |
  | scribe helper | Claude Sonnet 5.5, `claude-sonnet-5-5` |
  | dream helper | Claude Opus 5.5, `claude-opus-5-5` |
  | insight-observer reviewer | Claude Sonnet 5.5, `claude-sonnet-5-5` |

  A user can change each model in the copy of the job. The verification spike checks that a Haiku
  lead routes reliably (TV-38). When it does not, the template lead becomes Claude Sonnet 5.5
  (Lei's decision).
- Section 4.13 extends option B from two fixed helpers to a roster that the job defines.

### 4.9 Cutover

- **Dual run.** The old system and the new system run side by side for a time.
- **Migration.** The old store, the old state and the registered `~/.claude/agents/` jobs move into
  the new system.
- **Start over.** The new system starts from zero.

Picked: start over (Lei's decision). Reason: the old system was paused, and it stopped a long time
ago. No dual run occurs. The old store, the old state and the registered `~/.claude/agents/` jobs do
not move into the new system. The old system was cleared on 2026-11-27, so no old artifact sits
next to the new system (Lei's decision, section 9.4).

### 4.10 Who runs `ant apply`

| Option | For | Against |
|---|---|---|
| A. Only a manual command, `cc-session-scribe apply` | Each apply has a yes of the user | The user must remember to run it after each edit. Until then, the background processes skip the job |
| B. An apply gate in the `Stop` hook | A committed edit of a known job applies with no user step. A new job asks the user one time | The hook does one more check on each turn. It must stay below 100 ms |

Picked: B (Lei's decision). When a repository tracks the job files, the gate reads only their
committed version, so an edit that the user did not commit never reaches the cloud. The declared
skills are an exception: the gate reads them from the disk (Lei's decision, section 5.17). When no
repository tracks the job files, the gate reads them from the disk, and each change takes the ask
path (Lei's decision, option A, section 5.17). Background processes other than the apply gate
never run `ant apply` (coordinator's call, kept).

### 4.11 Global jobs: render copy or `~/.claude` as a project

- **Render copy.** A global job is a template. The framework copies it for each project, and each
  project gets its own cloud agent and session.
- **`~/.claude` as a project.** `~/.claude` is a git repository (dot-claude). A job in it is a job
  of the `~/.claude` project, with one agent, one session and one lock file.

Picked: `~/.claude` as a project (Lei's decision). The user-scope hook fires for each Claude Code
session, so a global job sees the sessions of all projects. Its results belong to the `~/.claude`
project. Note (coordinator's reasoning): all projects share the one agent of a global job. This is
acceptable, because job independence is between jobs, not between projects. insight-observer fits
this model.

### 4.12 Worktrees: merge or separate

- **Merge.** Each worktree maps back to the main repository. The job has one agent and one session.
- **Separate.** Each worktree is its own project, as the `~/.claude/projects/` names of Claude Code
  are.

Picked: a job config key, `worktrees: merge | separate`, with the default `merge` (Lei's decision).
Reason: repositories use worktrees in different ways. A feature branch is part of the same
project. In dot-claude, each worktree is the config of a different project.

### 4.13 Helpers: a fixed pair or a roster that the job defines

- **Fixed pair.** Each job has exactly one scribe helper and one dream helper. The framework knows
  both.
- **Job-defined roster.** A job defines any number of helpers in the roster of the lead. Scribe,
  dream, reviewer and each other role are all helpers.

Picked: job-defined roster (Lei's decision).

- The framework knows only the two entry points: when to send a scribe message, and when to send a
  dream message. It sends each message to the lead.
- Which helpers exist, which helper calls which, in what order and with which model is the design
  of the job. The prompt of the lead holds it.
- The framework requires no helper name. The templates use `scribe` and `dream` by convention.

The limits come from `multiagent` (section 3.1):

1. Only one level of delegation exists. A helper cannot call a helper. Each chain goes through the
   lead.
2. A roster holds at most 20 entries.
3. A session holds at most 25 child threads. The count is already a rotation trigger (section 5.6).

Template mapping (Lei's decision):

| Template | Roster of the lead |
|---|---|
| daily-journal | scribe, dream |
| doc-updater | scribe, dream |
| insight-observer | scribe, dream, reviewer |

### 4.14 insight-observer reviewer: where the review runs

- **A. The reviewer is a helper in the roster of the lead.** The dream helper returns its proposals
  to the lead. The lead sends each proposal to the reviewer. Only the kept proposals are staged.
- **B. A Managed Agents outcomes grader.** The grader is designed for one deliverable for each
  session. Its fit with an always-on session is not verified.
- **C. The dream helper reviews its own proposals.** This review is not independent.

Picked: A (Lei's decision). Section 5.9 gives the flow.

### 4.15 Skills: copy into the job or reference by name

- **A. Copy.** The job holds its own copy of each skill. The copy is frozen, and it does not follow
  updates of the skill.
- **B. Reference by name.** The job declares each skill by name in its config. At each apply, the
  framework reads the current skill directory and uploads it with the cloud agent.

Picked: B (Lei's decision). Reason: a global skill update reaches the cloud agent with no edit of
the job. The apply gate includes the skill files in its hash, so a skill update applies the agent
again automatically (section 5.17).

Risk: a companion `*-patches` skill must be declared too. Without it, the cloud agent uses the
unpatched skill. Example: daily-journal declares `asd-ste100-skill` and its companion
`asd-ste100-patches` for the journal writing. `job-verify` reports a warning when a declared skill
has a known companion that the job does not declare (coordinator's call).

### 4.16 Sync transport: Files API or a tunnel to the Mac

The model is the `cloud-session` plugin of Lei (`cc-house-plugins/plugins/cloud-session/`). Its
shipper runs on a cloud VM and sends only the new transcript bytes to a mirror on the Mac. It
pushes them live through a Cloudflare tunnel.

- **A. Files API, incremental.** The sender uploads only the changes (local → cloud). New
  transcript bytes go up as part files. Each other file goes up whole when its hash changes. The
  waiter downloads only new or changed output (cloud → local). A sync list and a manifest record
  the state (section 5.7).
- **B. A tunnel from the cloud to the Mac.** The cloud container connects to a receiver on the Mac,
  as the shipper of `cloud-session` does.

Picked: A (Lei's decision). B is rejected:

1. A Managed Agents cloud container cannot reach the Mac directly.
2. A tunnel exposes the files of the Mac to an outside connection.

## 5. The design

### 5.1 Overview

```
Claude Code session (project P, any worktree)
  Stop hook ─► hook.sh: apply gate, cadence gate, set dispatch mark, fork sender, exit
                 apply gate ─► all hashes equal: no action
                            ├► changed known job, committed source: fork background ant apply ─► update assets ─► mark rotation
                            └► new job, or a change with no tracking repo: return a message ─► Claude shows the plan ─► user yes ─► apply command
                 sender ─► check cap and pause ─► write sync list ─► redact ─► upload changes (part files) ─► add resources
                           ─► send user.message ("new files are synced. Continue from your cursor.") ─► fork waiter
                                                                         │
                                       Managed Agents job session (P × job) queues and runs
                                         lead agent (router) ─► the helper threads of the job
                                                                (for example scribe, dream, reviewer)
                                         the agent updates /mnt/session/outputs/.cursor
                                                                         │
                 waiter ─► wait for idle ─► read sentinel and progress report ─► add cost to ledger
                           ─► download new or changed outputs ─► write-back
scheduler (dream schedule) ─► dream-trigger.sh ─► send dream user.message to the same job session
scheduler (every 10 min)   ─► sweep.sh ─► collect what no waiter collected. On the 1st: reset paused budgets
user or local subagent     ─► cc-session-scribe send <job> scribe|dream ["<note>"] ─► the same sender, early
```

The scheduler is launchd on macOS, and cron or a systemd timer on the Linux VM. One framework
scheduling command picks the scheduler (section 9.3).

### 5.2 Layout

Project repository (committed, so the user owns and reviews it):

```
<repo>/.claude/
  settings.json                         # enables the plugin at project scope (the Stop hook)
  agents/
    <job>.md                            # local job file: local subagent + job config
  cc-session-scribe/
    disabled-jobs                       # optional: one global job name per line (section 5.4)
    agents/
      <job>/
        agent.md                        # lead agent: the router, with the multiagent roster
        environment.yaml                # cloud environment of this job pair
        <helper>/agent.md               # one dir for each helper of the job (section 4.13),
                                        # for example scribe/, dream/, reviewer/
```

The cloud job dir holds no skill. The local job file names each declared skill, and the apply
reads the skill from its current directory (section 5.18).

Each `agent.md` holds its frontmatter config and, in its body, its system prompt. The lead lists
each helper by relative path in `multiagent.subagents.predefined_agents` (`onboarding §4`). A
global job has the same files under `~/.claude/agents/<job>.md` and
`~/.claude/cc-session-scribe/agents/<job>/`, committed in the `~/.claude` repository. The
framework applies them as the job files of the `~/.claude` project (section 5.4).

The apply gate finds the repository that tracks the job files with a `git` command in
`<repo>/.claude/cc-session-scribe/` (Lei's decision, option A, section 5.17):

- In the setup of Lei, each `<repo>/.claude/` is a worktree of the dot-claude repository, for
  example on the branch `project/<name>`. Then the repository that tracks the job files of a
  project is that worktree, not `<repo>`.
- For other users, the repository that tracks the job files is usually the project repository.
- When a repository tracks the job files, the apply gate reads only their committed version.
- When no repository tracks the job files, the apply gate reads them from the disk, and each
  change of them takes the ask path.

What a user writes in a job file, and whether the user publishes it, is the business of the user
(Lei's decision). The framework sets no rule, no check and no README warning for it. A job file can
hold an ID, a key or a token. `job-verify` does not scan the job files for them.

Template mapping (each current example to the new files):

| Current example file | New local job file | New cloud job dir |
|---|---|---|
| `daily-journal.md` (one file, both phases) | the job config | lead, plus the scribe part as `scribe/agent.md` and the dream part as `dream/agent.md` |
| `doc-updater/main.md` | the job config | lead `agent.md` |
| `doc-updater/scribe.md`, `doc-updater/dream.md` | none | `scribe/agent.md`, `dream/agent.md` |
| `insight-observer/main.md` | the job config | lead `agent.md` |
| `insight-observer/scribe.md`, `insight-observer/dream.md` | none | `scribe/agent.md`, `dream/agent.md` |
| `insight-observer/reviewer.md` | none | `reviewer/agent.md`, a helper in the roster of the lead (Lei's decision, section 4.14) |

The examples live under `skills/job-author/examples/`. Section 4.13 gives the roster of each
template.

Claude Code scans `.claude/agents/` recursively and registers each file that has `name` and
`description`. It does not scan `.claude/cc-session-scribe/`. The cloud file stays out of
`.claude/agents/` for three reasons:

1. Claude Code would register it as a local subagent.
2. The `tools` field has two different formats in the two runtimes.
3. The system prompt names cloud paths, such as `/mnt/session/outputs/`, that do not exist locally.

The framework keys stay in the local job file only. A framework key in the cloud `agent.md` could
make the API reject the file (TV-3).

`ant apply` applies each file that sits directly in an `agents/` directory during a directory walk
(`cli`). So `.claude/agents/<job>.md` looks like a cloud agent to a walk of `.claude/`. The
framework must name each cloud file explicitly and never pass a directory to `ant apply`.

Local state (never committed):

```
~/.cc-session-scribe/
  log
  locks/
  config                                # global config, user-editable: monthly-cap-usd (default 150) (section 5.15)
  ledger                                # TSV: month  total-list-cost  (section 5.15)
  projects                              # TSV: project-id  main-root  last-seen
  <project-id>/
    claude-lock.json                    # ant apply --lock-file: agent, environment and skill IDs
    assets                              # TSV: job  agent-id  version  hash  state  source  (section 5.17)
    sessions                            # TSV: job  session-id  agent-versions  created  state  resources  threads  last-cost  last-progress
    sync-list                           # one line for each directory of the project under ~/.claude/projects/ (section 5.7)
    manifest                            # TSV: direction  path  size  hash  file-id  (section 5.7)
    resources                           # TSV: session-id  file-id  mount-path
    dispatch                            # TSV: cc-session  job  dispatch-mark  last-run  (the cadence gate only, section 5.8)
    units                               # TSV: job  last_wrote_ts
    watermarks                          # TSV: job  committed_through  last_run  status
    events                              # TSV: job  last-collected-event-id
    progress/<job>/.cursor              # byte copy of the progress file of the job session (section 5.19)
    pending/<job>/                      # local mirror of pending notes
```

The `state` column of `sessions` takes the values `live`, `paused` and `rotated`. `paused` marks a
session at its budget (section 5.15).

The framework keeps no processed cursor locally (Lei's decision, section 5.19). The `dispatch` file
holds only the dispatch mark of the cadence gate.

The lock file lives outside the repository because it holds the own agent IDs of the user, and
this repository is public (Lei's decision). A lost lock file makes `ant apply` create duplicate
agents (`cli`). Section 5.17 gives the orphan report. The `~/.claude` project has its own
`<project-id>/` directory, with its own lock file and its own managed-asset list.

### 5.3 Project identity

The project ID is the Claude Code encoding of a project root (Lei's decision). The job config key
`worktrees: merge | separate` sets the root (Lei's decision). The default is `merge`.

1. Run `git rev-parse --path-format=absolute --git-common-dir` in the cwd of the hook. The parent
   directory of the result is the main repository root, also from a worktree.
2. Run `git rev-parse --show-toplevel` in the cwd of the hook. The result is the worktree root.
3. For a job with `worktrees: merge`, the project root is the main repository root.
4. For a job with `worktrees: separate`, the project root is the worktree root. This is the same
   grain as the `~/.claude/projects/` names of Claude Code.
5. Replace each `/` and each `.` of the project root with `-`.

A cwd outside a git repository uses the cwd itself as the root.

Example: `/Users/<user>/wip/cc-session-scribe` becomes `-Users-<user>-wip-cc-session-scribe`.

- Under `merge`, the worktree `/Users/<user>/wip/cc-session-scribe.worktrees/x` maps to the same
  project ID. Its own transcript directory, `-Users-<user>-wip-cc-session-scribe-worktrees-x`, is
  part of the project sync (section 5.7).
- Under `separate`, the same worktree has its own project ID,
  `-Users-<user>-wip-cc-session-scribe-worktrees-x`, with its own agent, session and lock file.

**Authoritative copy** (Lei's decision):

- With `worktrees: merge`, the copy of the job files in the main repository root wins. The
  framework never reads or applies the copy of a worktree for that job.
- With `worktrees: separate`, each worktree uses its own job files.
- The rule covers the local job file and the cloud job dir.

The framework reads the `worktrees` key of a job from the main repository root first (Lei's
decision):

1. A job whose main-root copy says `merge`, or has no `worktrees` key, uses the main root copy.
2. Each other job of the worktree uses the worktree copy, when that copy says `separate`.

### 5.4 Install and merge rules

- The install unit is the project (Lei's decision). The plugin is enabled at project scope in
  `<repo>/.claude/settings.json` (TV-15).
- A job install copies the template files: the local job file, the cloud job dir and its helpers
  (coordinator's call).
- The cloud job files hold no project ID (Lei's decision). The `name` and the `metadata` of each
  cloud `agent.md` hold the project-ID placeholder. At each apply, the framework builds an export
  copy of the job files, in the same step that assembles the declared skills (sections 5.17 and
  5.18). The export writes the project ID of the job pair into the `name` and the `metadata` of
  each exported `agent.md`:
  - Under `worktrees: merge`, the project ID of the main repository.
  - Under `worktrees: separate`, the project ID of the worktree.
  - For a global job, the project ID of `~/.claude`.

  So one set of job files gives a correct name in the main repository and in each worktree. Each
  job pair is its own cloud agent (Lei's decision), and the `metadata` match of the orphan report
  sees each job pair apart (section 5.17).
- **Template version** (Lei's decision, section 4.2). Each template carries a version number and a
  record of its changes for each version. The install writes the `template` key into the local job
  file, for example `template: daily-journal@v3`. `job-verify` reads the `template` key and the
  current template version:
  1. When the versions are equal, `job-verify` reports nothing.
  2. When the template is newer, `job-verify` reminds the user. The reminder holds the changes of
     the template between the two versions.
  3. `job-verify` never merges a template change into the copy.
- **`~/.claude` is a project** (Lei's decision). `~/.claude` is a git repository (dot-claude).
  A job installed in `~/.claude` is a job of the `~/.claude` project. It has one agent, one
  session and one lock file, with the same rules as each other project.
  - Where to install a job (Lei's decision). A job for the work of one project, for example
    daily-journal, is not recommended in the global `~/.claude`. Install it in that project. A job
    that must observe all projects, for example insight-observer, belongs in the global
    `~/.claude`, as a job of the `~/.claude` project.
  - The plugin hook at user scope fires for each Claude Code session. So a global job sees the
    sessions of all projects.
  - The results of a global job belong to the `~/.claude` project. Its write-back targets and its
    state files are those of the `~/.claude` project.
  - The framework applies the global job files directly, as the job files of the `~/.claude`
    project. No per-project copy of a global job exists.
  - All projects share the one agent and the one session of a global job. Note (coordinator's
    reasoning): this is acceptable, because job independence is between jobs, not between
    projects.
- The job set of a Claude Code session has two parts:
  1. The jobs of the project of its cwd (section 5.3).
  2. The global jobs.
- For a job name in both parts:
  1. The project job wins. The global job does not observe that session.
  2. A project disables a global job with a line in `.claude/cc-session-scribe/disabled-jobs`
     (Lei's decision).
  3. `job-verify` reports a warning for each job name that both parts hold.
- Dispatch must be idempotent (coordinator's call). A hook that runs two times sends no second
  message for the same content. The manifest gives this property: the second sender finds no new
  or changed file and sends no message (section 5.8). A second message would also do no harm,
  because the agent continues from its own progress file (section 5.19). A plugin that is enabled
  at two scopes likely loads one time (TV-1).

### 5.5 Config keys

Local job file frontmatter (`<repo>/.claude/agents/<job>.md`):

| Key | New? | Meaning |
|---|---|---|
| `name`, `description` | native | Local subagent identity |
| `tools` | native | `[Bash]`, so the local subagent can run `cc-session-scribe send` |
| `cc-session-scribe` | kept | Identification. The value is the job name |
| `scribe-cadence` | kept | The scribe gate, same grammar |
| `dream-schedule` | kept | The dream schedule, same grammar |
| `sync` | new | Extra local paths to upload, for example `["~/.claude"]` |
| `sync-uncommitted` | new | `true` uploads a patch of the uncommitted changes. Default `false` |
| `write-back` | new | List of `{from, to, method}` entries (section 5.11) |
| `compact-after-dream` | new | `true` compacts after each successful dream turn |
| `compact-at` | new | Context fill that causes a compaction, for example `50%` |
| `session-budget-usd` | new | The budget of each job session, in US dollars |
| `skills` | new | The declared skills, by name, and the helpers that get each skill (section 5.18) |
| `allow-bash` | removed | The cloud sandbox has its own `bash`. Section 5.14 gives the new opt-ins |
| `dirs` | removed | `sync` and `write-back` replace it |
| `worktrees` | new | `merge` (default) or `separate` (section 5.3) |
| `template` | new | The source template and its version, for example `daily-journal@v3`. The install writes it (section 5.4) |
| `scope` | removed | The project that holds the job file sets the scope. A job in `~/.claude` is a global job (section 5.4) |

The local subagent body tells it to run one framework command and report the result:
`cc-session-scribe send <job> scribe|dream ["<note>"]`. The command only starts one of the two
pipelines early (Lei's decision, option A, section 7, item 2). How the subagent finds that
command is TV-16.

**The on-demand command** (Lei's decision, option A):

- `cc-session-scribe send <job> scribe` runs the scribe sender of section 5.8 at once.
- `cc-session-scribe send <job> dream` runs the dream trigger of section 5.9 at once, for that
  job only.
- The optional note goes into the header of that message, as one field. The phase passes it to its
  helpers as the lead prompt says.
- The command skips only the time gate: `scribe-cadence` or `dream-schedule`. Each other check
  applies: the managed-asset check, the monthly cap and the budget pause (sections 5.6 and 5.15).
- Proposal for Lei: an on-demand dream also skips the check that the job pair is dirty
  (section 5.9, step 2), because the user asks for the turn.
- The command accepts no other phase and no free-form request (Lei's decision).

Cloud `agent.md` frontmatter holds only Managed Agents fields: `name`, `description`, `model`,
`tools` and `metadata`. The `name` and the `metadata` hold the project-ID placeholder (section 5.4).

**Tools and permission policy** (Lei's decision):

- In the templates, the agent toolset `agent_toolset_20260401` has `permission_policy:
  always_allow`.
- `web_search` and `web_fetch` are off by default. A job turns them on by a declaration in the
  `tools` field of its cloud `agent.md`. `job-verify` flags that opt-in (section 5.14).
- Reason: the cloud container is isolated. The only step that affects the Mac is the write-back,
  and the framework runs it as the job declares (section 5.11).
The lead `agent.md` also holds the `multiagent` block. A helper `agent.md`
never holds `multiagent`, because a roster agent with its own `multiagent` fails the create
(`multiagent`). The user file holds no `skills` field. The framework writes it into the exported
copy of each helper that gets a declared skill (section 5.18).

The environment file holds `config: {type: cloud, networking: {type: limited}}` with no
`allowed_hosts`, unless the job opts in (section 5.14).

The `multiagent` block of the lead (Lei's decision for the roster, `multiagent` for the field
names). This example is the roster of insight-observer:

```yaml
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents:                                          # relative paths, ant 1.40.0 or later
      - ./scribe/agent.md
      - ./dream/agent.md
      - ./reviewer/agent.md
    inline_agents: {type: disabled}                             # only the listed helpers
  workflows: {type: disabled}                                   # Lei's decision (cost)
```

- `predefined_agents` lists one path for each helper of the job, at most 20 (`multiagent`). The
  job defines the list (Lei's decision, section 4.13).
- `inline_agents: {type: disabled}` keeps the lead to the listed helpers. Without it, the lead can
  define its own agents, and they run on the model of the lead (`multiagent`).
- `workflows` is on by default (`multiagent`). The plan turns it off, because the reason for
  option B is cost and a workflow run starts many agents (Lei's decision).
- The exact form of a relative path in `predefined_agents` is TV-23.

The bodies:

- **Lead.** The routing rules of the job only (Lei's decision, section 4.13). Read the phase in
  the header. For each phase, the prompt names the helpers, the order of the calls and what passes
  from one helper to the next. Send each follow-up to the helper thread of the earlier turns, so
  that the session does not reach 25 child threads (TV-24). Put the task, the mount paths and the
  output paths in each task, because a helper sees none of the conversation of the lead
  (`multiagent`). End the final message with the sentinel line of the last helper call, unchanged.
- **Each helper.** The job workflow of its role, with cloud paths. The scribe helper of each
  template also updates the progress file and reports its progress, as section 5.19 says.

### 5.6 Session lifecycle

0. **Check.** Before each create and each send, the sender reads the managed-asset list. When an
   apply of the job pair runs, the sender waits for its lock (section 5.17). When the list has no
   `applied` line for the job, the sender skips the job and writes the reason to the log. The sender
   never runs `ant apply` (coordinator's call). The sender also reads the monthly ledger and the
   `state` of the session. At the monthly cap, or for a `paused` session, the sender uploads nothing
   and sends nothing (section 5.15).
1. **Create.** The sender creates the job session when the `sessions` file holds no live session
   for the job pair. The create call names the lead agent ID from the managed-asset list and the
   environment ID from the lock file. It also sets a budget from `session-budget-usd`, the
   resources of section 5.7 and the title `<project-id>/<job>`. The roster comes from the config
   of the lead, so the create call needs nothing for the helpers (`multiagent`).
   On a new session, the sender also uploads the local copy of the progress file (section 5.19).
2. **Reuse.** Each later scribe message and dream message goes to the same session. A `paused`
   session stays the session of the job pair. After the budget reset, the same session continues
   (section 5.15).
3. **Rotate.** The framework creates a new session and stops the use of the old one in these cases:
   - A compaction is due and no client trigger for compaction exists (section 5.13).
   - The resource count of the session nears 999. Each part file counts as one resource
     (section 5.7, TV-34).
   - The child thread count of the session nears 25 (`multiagent`). The framework never archives a
     thread to make space (Lei's decision).
   - An apply changes the version of the lead or of a helper (Lei's decision). A session keeps
     its pinned version (`overview`, `multiagent`), so a contract change reaches the work only
     through a new session. How a helper change reaches the roster of the lead is TV-25. A change
     of a declared skill causes an apply too (section 5.17). Whether a pinned session keeps the old
     skill version is TV-32.
   - The session is `terminated`.
4. **Keep.** A rotated session stays in place as a debug record in the Console. The framework never
   archives or deletes it. A cleanup command runs only on an explicit request of the user.

Idle time does not add `active_seconds` (`core`, `events`, TV-8). The sources do not give a
maximum idle time or a container recycle rule (TV-7).

### 5.7 Sync in (to the cloud)

The sender uploads these inputs (Lei's decision):

1. **The project repository**, as `git bundle create <file> --all`. The bundle holds all branches
   and unpushed commits, and it needs no remote. The agent clones it into `/workspace/repo`. The
   uncommitted changes go up only when `sync-uncommitted: true`, as one patch file. The patch holds
   the uncommitted changes of the worktree in which the triggering Claude Code session runs
   (coordinator's call). No Claude Code session triggers a dream turn, so the patch of a dream turn
   uses the main repository root (Lei's decision).
2. **The Claude Code data of the project**: each directory of the sync list, as a whole
   (Lei's decision). That is the transcripts, the memory and each other file of the directory,
   minus the deny list. The transcript text goes up after the redaction (see below).
   - For a global job, the sync covers the transcript of each observed Claude Code session, from
     the project of that session (Lei's decision). The bundle is the bundle of `~/.claude`.
3. **Each extra path in `sync`**, and nothing else.

**The sync list** (Lei's decision). `~/.cc-session-scribe/<project-id>/sync-list` holds one line
for each directory of the project under `~/.claude/projects/`:

- Under `worktrees: merge`, the directory of the main root and the directory of each worktree of
  `git worktree list`.
- Under `worktrees: separate`, only the directory of that worktree.
- The sender writes the list again at the start of each sync. So a new worktree joins the sync
  with no user step.

**The manifest** (Lei's decision). `~/.cc-session-scribe/<project-id>/manifest` holds one TSV line
for each file that the framework uploaded or downloaded. A part file gets its own line.

| Column | Meaning |
|---|---|
| `direction` | `up` for an upload (local → cloud), `down` for a download (cloud → local) |
| `path` | The local path of an upload, or the output path of a download. A part file has its offset in its name |
| `size` | The byte count of the uploaded or downloaded file. For a transcript part, the byte count of the local byte range, before the redaction |
| `hash` | The hash of the file. For a part file, the hash of the transcript from byte 0 to the end of the part, so that the sender can check the uploaded prefix |
| `file-id` | The cloud file ID |

The `resources` file records which file is a resource of which session, with its mount path.

**Upload (local → cloud)** sends only the changes (Lei's decision):

1. The sender reads each file of the sync list directories and of the extra paths, minus the deny
   list. It compares each file with the manifest.
2. A transcript is append-only. For a transcript that the manifest holds, the sender uploads only
   the new byte range, as one part file, for example `<name>.jsonl.part-<offset>`. `<offset>` is
   the byte offset of the first byte of the part. The first upload of a transcript is the part at
   offset 0.
3. Each other file uploads whole when its hash differs from the hash in the manifest. An
   unchanged file never uploads again.
4. After a new commit, the sender uploads one incremental bundle.
5. The sender writes one manifest line for each upload.
6. The sender adds each manifest file that the session does not hold yet as a resource of the
   session, with the existing file ID (TV-4, TV-34). Each job session of the project uses the
   same upload. The sender records each resource in `resources`.

**The rewrite check** (coordinator's call). Before a part upload, the sender checks the uploaded
prefix of the transcript. The uploaded size is the offset plus the size of the last part file of
the transcript in the manifest. The transcript was rewritten when one of these is true:

- The current size is smaller than the uploaded size.
- The hash of the current bytes from 0 to the uploaded size differs from the `hash` of the last
  part file.

Then the sender uploads the whole transcript again as a new base, and writes the reason to the
log.

**In the container:**

- Each upload gets its own mount path under `/mnt/session/uploads/`, for example
  `projects/<dir>/<name>.jsonl.part-<offset>`. Uploads are read-only (`environments`), so the
  agent copies them into `/workspace/`.
- The agent joins the parts of a transcript in offset order, and reads the joined file as the full
  transcript. It starts from the newest base, and it uses only the parts after that base.
- The name form of a part file and of a new base is a builder choice (section 9). The agent must
  tell a new base from an older one by its name.

**File count.** Each upload, each part file included, is one resource of the session. A session
accepts at most 999 file resources (`environments`). So the part count is a rotation input
(section 5.6). A project whose sync list holds many files can also near the limit with no part
file. TV-34 measures the count. How a new session gets the files of the manifest is a builder
choice inside these rules (section 9).

**Download (cloud → local)** also takes only the changes. Section 5.10, step 4, gives the flow.

**The deny list** applies before each upload, and no job key can lift it (coordinator's call,
per the Safety principle). The base list is `.env*`, `*.pem`, `*.key`, `credentials*`, `id_rsa*`
and `*.p12`. A job can add patterns, but it cannot remove one.

- For a file, the sender leaves out each path that matches.
- For a bundle, the framework does not check the git history (Lei's decision). The bundle uploads
  as it is. Consequence: a sensitive file that a commit ever held goes to the cloud inside the
  bundle.
- The deny list matches paths only. The redaction below handles the text inside a transcript.

**The redaction** (Lei's decision). Before an upload, the sender scans the transcript text with a
fixed rule list. It replaces each secret-like string with `[REDACTED]`.

- The rule list holds patterns such as these:
  - the prefix `sk-ant-`
  - the prefixes `ghp_` and `github_pat_`
  - the prefix `AKIA`
  - a `-----BEGIN ... PRIVATE KEY-----` block
- The sender only redacts. It never refuses an upload because of a match.
- The framework maintains the rule list. A job cannot turn the redaction off (Lei's decision, per
  the Safety principle).
- The scan covers the transcripts, the part files included. The other files of the sync list go
  up as they are, minus the deny list.
- Caveat: fixed rules miss some secrets, and they can redact normal text.
- A redacted part can have a different size from the local byte range. The name of a part keeps
  the local offset, and the manifest keeps the size and the hash of the local bytes. So the rewrite
  check of the next sync stays correct.

### 5.8 Flow of a scribe turn

1. The `Stop` hook runs `hook.sh` in the cwd of the Claude Code session.
2. `hook.sh` reads the project ID of each job (section 5.3) and the effective job set
   (section 5.4).
3. `hook.sh` runs the apply gate for each job (section 5.17). When all hashes are equal, the gate
   does nothing more. A changed known job gets a background apply. A new job makes the hook return
   a message to Claude, and that job sends nothing on this turn.
4. For each job, `hook.sh` applies the `scribe-cadence` gate on the dispatch mark of the
   `(cc-session, job)` pair in `dispatch`. A skip runs nothing.
5. For each due job, under the `mkdir` lock of the pair, `hook.sh` sets the dispatch mark to the
   current end of the transcript. The dispatch mark only counts the turns for the cadence gate. It
   records no processed position (section 5.19).
6. `hook.sh` forks one sender for each due job and exits 0. In the ask case of step 3, its output
   holds the apply message (TV-27).
7. The sender checks the managed-asset list, the monthly cap and the session state, then creates or
   reuses the job session (sections 5.6 and 5.15).
8. The sender writes the sync list again, compares the synced files with the manifest, redacts the
   transcript text and uploads only the changes: part files for new transcript bytes, and whole
   files for other changed files. It adds each file that the session does not hold yet as a
   resource (section 5.7, TV-4). When no file is new or changed, the sender sends no message and
   exits.
9. The sender sends one `user.message`. Its text says: new files are synced, continue from your
   cursor. Its header holds the phase `scribe`, the triggering Claude Code session ID, the new mount
   paths, the date and `now`. All volatile content stays in this message.
10. The lead agent sends the task to the helper that its prompt names for a scribe message. In the
    templates, that is the scribe helper. The helper reads from its progress file, writes its notes,
    updates the progress file and reports its progress (section 5.19). The lead ends its final
    message with the sentinel line of the helper (section 5.5).
11. The sender runs a waiter for the job pair when no waiter for that pair runs, and exits.

A failed turn needs no special handling (Lei's decision). The progress file does not advance, so the
next turn processes the same content again, together with the new content.

Several Claude Code sessions of one project send to the same job session. The server queues the
messages and processes them in order (`core`, `events`). No local lock blocks a later turn, so the
`DROPPED` path of the current design is no longer necessary.

### 5.9 Flow of a dream turn

1. The scheduler (section 9.3) runs `dream-trigger.sh` on its interval. The interval fires after a
   wake, so a missed slot runs late.
2. For each project in `projects`, and each effective job with a due `dream-schedule`, the trigger
   reads `units` and `watermarks`. The job pair is due when `last_wrote_ts` exceeds
   `committed_through`.
3. The trigger runs the same checks as the sender (section 5.6, step 0): the managed-asset list,
   the monthly cap and the session state. On a failed check of the managed-asset list, it skips the
   job pair, writes the reason to the log and reports a warning. At the cap, or for a `paused`
   session, it skips the job pair, and a later cycle sends the dream message (section 5.15). The
   trigger never runs `ant apply`. The next `Stop` hook in the project runs the apply gate.
4. When the job session is new, the sender uploads the local pending notes and the local copy of
   the progress file of the job (sections 5.12 and 5.19).
5. The sender sends one dream `user.message`. Its header holds the phase `dream`, `since_epoch`
   (the watermark), the list of pending note paths and, for an on-demand dream, the note of the
   user (section 5.5).
6. The lead agent runs the dream chain that its prompt sets, and relays the sentinel line of the
   last helper call. In daily-journal and doc-updater, the chain is the dream helper only.
   insight-observer adds the reviewer (see below).
7. The waiter collects the result. On a `DREAM_RESULT` success, it runs the write-back, advances
   `committed_through` and handles the pending notes (section 5.12).
8. When `compact-after-dream: true`, the waiter runs the compaction step (section 5.13).

The dream turn runs in the same session and the same container as the scribe turns, but in a
different helper thread. No helper sees the conversation of a different helper (`multiagent`). The
dream helper reads the scribe output from the shared filesystem, for example
`/mnt/session/outputs/pending/`. A scribe message that arrives during a dream turn waits in the
server queue, not on the Mac.

**The insight-observer dream chain** (Lei's decision, option A, section 4.14):

1. The lead sends the dream task to the dream helper.
2. The dream helper drafts its proposals, each with its rationale and its diff. It returns them to
   the lead, and it stages nothing yet.
3. The lead sends each proposal to the reviewer. The reviewer returns a keep or drop verdict. The
   lead sends each later proposal to the same reviewer thread (TV-33).
4. The lead sends the kept proposals and the verdicts back to the dream helper. The dream helper
   stages only the kept proposals, writes its summary and ends with its `DREAM_RESULT` sentinel
   (Lei's decision: the dream helper stages, so that the lead writes no file).
5. The lead relays that sentinel line.

When the reviewer drops each proposal, the dream helper stages nothing and reports `noop`
(Lei's decision).

### 5.10 Waiter and sweep

The waiter is bash plus `ant`. It is never a `claude` process (Lei's decision, option B).

1. Take the `mkdir` lock of the job pair. When a live waiter holds it, exit.
2. Open the event stream, then read the event list, and merge the two by event ID (`events`).
3. On a tool call that waits for confirmation (`requires_action`), send a deny
   `user.tool_confirmation`. No human answers in unattended use. A call of a helper thread is
   cross-posted to the primary thread. The deny names only its `tool_use_id` (`multiagent`). The
   templates use `always_allow` (section 5.5), so this step is a safety net for a job that sets a
   different policy (TV-20).
4. On `session.status_idle` with `end_turn`:
   1. Read the event list. Each `user.message` with a set `processed_at` is processed.
   2. Read the last `agent.message` of the primary thread (the lead), and match the sentinel on its
      last line: `SCRIBE_RESULT: wrote|noop` or `DREAM_RESULT: wrote|noop`. The lead relays the
      sentinel of the helper. Whether the relay is reliable is TV-26. A scribe sentinel also holds
      the progress report of the agent, and the waiter runs the advance check of section 5.19.
   3. Read the session-level `usage.list_cost`, and add its growth since the `last-cost` of the
      session in `sessions` to the monthly ledger (section 5.15).
   4. List the outputs with `ant beta:files list --scope-id <session-id> --beta managed-agents-2026-04-01`.
      Retry one or two times, because the list can lag 1 to 3 seconds (`environments`).
   5. Compare the list with the `down` lines of the manifest (Lei's decision). A file is new or
      changed when the manifest holds no `down` line with its path, its file ID and its size
      (TV-10). Download only the new or changed files.
   6. Write each downloaded file back as the declarations of the job say (section 5.11), and
      mirror the pending notes (section 5.12). Write one `down` line to the manifest for each
      downloaded file.
   7. Update `events`, `last-cost` and `last-progress`, and touch `units` on a scribe `wrote`.
   8. Write the progress file to the local copy `progress/<job>/.cursor`, as a byte copy
      (section 5.19).
5. On `budget_reached`, write the class `over-budget` to the log, set the `state` of the session to
   `paused` and exit. A budget change resumes the session (`core`). The budget reset of
   section 5.15 makes that change.
6. On `session.error` or `terminated`, write the class `genuine-error` and mark the session for
   rotation.
7. Before exit, read the event list one more time. When a `user.message` has no `processed_at`,
   wait again. This closes the race with a sender that sent after step 4.
8. A loop-level wall clock bounds the wait (`events` warns that HTTP read timeouts are not wall
   clocks). At the hard cap, send `user.interrupt` and write the class `hang` or `over-budget`.

The server can process queued messages as one turn (`events`). So one sentinel can cover several
scribe messages (TV-12). The waiter keys its collection on the processed event IDs, not on a count
of sentinels.

The sweep runs from the scheduler every 10 minutes (Lei's decision, option C). For each job pair
with no live waiter, it runs steps 2 to 7 one time. It collects what a waiter missed because of
sleep or a kill. On its first run in a new month, the sweep also runs the budget reset of
section 5.15.

The CLI example of the event stream uses the bash 4 form `exec {fd}<`. The glue needs a bash 3.2
form, for example a named pipe (TV-14).

### 5.11 Write-back (to the local disk)

The job defines the write-back. A job can use more than one method (Lei's decision).

**(a) File copy.** The agent writes under `/mnt/session/outputs/<from>/`. The waiter copies each
file to the declared local path `<to>`. This works for a gitignored target.

```yaml
write-back:
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
```

**(b) Git branch.** For a dream result, this method needs the approved change of `dream.md`
intent 16 (section 7.1). The agent commits in its clone and writes a bundle to
`/mnt/session/outputs/git/<name>.bundle`. The waiter fetches the bundle into a dedicated branch of
the declared target repository:

```bash
git -C "<target>" fetch "<bundle>" "scribe/<job>:scribe/<job>"
```

- The target is the project repository or a declared repository such as `~/.claude`. The agent
  needs the base history of the target, so the target must also be in the sync input.
- The fetch never touches the working branch of the user. Git refuses a fetch into a checked-out
  branch, and the waiter reports that case.
- A fetch that is not a fast-forward goes into `scribe/<job>-<date>`. The waiter never forces a
  ref (Lei's decision).
- The user reviews and merges the branch. The framework never merges it (Lei's decision).

The waiter writes only to declared `to` paths and declared target repositories. The cloud cannot
write to the Mac in any other way. The framework enforces this boundary in its own glue.

Example templates (Lei's decision):

| Template | Scribe output | Dream write-back |
|---|---|---|
| daily-journal | pending notes | copy `journal` → `<project-root>/daily-journal/` (gitignored) |
| doc-updater | pending notes | copy `docs` → a declared patch dir, for example `~/.cc-session-scribe/<project-id>/doc-updater/` (a branch is the alternative) |
| insight-observer | pending notes | branch `scribe/insight-observer` in `~/.claude`, plus copy `proposals` → a declared dir |

### 5.12 Pending notes

No memory store holds the scribe notes (Lei's decision, section 4.4).

1. A scribe turn writes its notes under `/mnt/session/outputs/pending/`.
2. The waiter mirrors them to `~/.cc-session-scribe/<project-id>/pending/<job>/`. It downloads
   only the new or changed notes (section 5.10, step 4).
3. A dream turn processes the notes in the same session, and marks or removes each note in the cloud.
4. After a dream success, the waiter moves each local note that existed at dream dispatch to
   `pending/<job>/done/` (Lei's decision). This uses the dispatch time only. It reads no note.
5. On a new session or a recycled container, the sender uploads the local pending notes again.

Whether the file list holds a note that the agent removed is TV-10.

Output opacity (Lei's decision, section 7, item 9): the framework copies, mirrors and uploads job
output bytes to locations that the job declares, and it makes no judgment on them. That complies
with the principle. The `pending/` locations do not comply, because the framework chooses them: the
cloud path `/mnt/session/outputs/pending/` and the local mirror
`~/.cc-session-scribe/<project-id>/pending/<job>/`. The structural audit decides one of two
results (section 8.1):

- The job declares the pending locations.
- The design removes the pending mirror, when the audit shows that it is not necessary.

Until the audit, this section keeps the current flow as a placeholder of the design.

### 5.13 Compaction

The job configures two triggers (Lei's decision):

- `compact-after-dream: true` compacts after each successful dream turn.
- `compact-at: 50%` compacts when the context fill reaches the threshold. The waiter computes the
  fill from the token counts of `span.model_request_end` and the context size of the model (TV-17).
  Under option B, each thread has its own context (`multiagent`). So the waiter computes the fill
  for each helper thread and for the lead thread, against the model of that thread (TV-17).

Managed Agents compacts by itself near the maximum context and sends
`agent.thread_context_compacted` (`core`, `events`). The sources do not say whether a client can
request a compaction or lower its threshold (TV-9). The fallback is a rotation:

1. The waiter sends a message that tells the agent to write a summary to
   `/mnt/session/outputs/handoff/summary.md`.
2. The waiter downloads the summary.
3. The sender creates a new session with the resources of section 5.7, the summary and the
   pending notes, and a first message that names the summary path.

With no client trigger, `compact-after-dream: true` means one session for each dream period.

### 5.14 Safety envelope

The envelope moves from the `claude` flags to the Managed Agents settings (Lei's decision):

| Current guard | New guard |
|---|---|
| `--disallowed-tools Bash` | `bash` runs inside the cloud container, which is the boundary |
| `--add-dir` write scope | The cloud writes only in its container. The waiter writes only to declared paths |
| `--permission-mode acceptEdits` | `permission_policy: always_allow` on the agent toolset in the templates (Lei's decision, section 5.5). The waiter denies each ask that a different policy causes |
| No network rule | `limited` networking with no `allowed_hosts`. `web_search` and `web_fetch` off by default |
| `allow-bash` opt-in | Opt-ins: an `allowed_hosts` entry, web tools on, a `sync` path, a `write-back` target |
| No upload rule | The deny list and the redaction of transcript text. No job can lift either of them (section 5.7) |

`job-verify` reads the local job file and the cloud job dir. It flags each opt-in loudly, and it
rejects a job that removes a deny-list pattern or turns the redaction off.

`always_allow` is safe enough here (Lei's decision): the cloud container is isolated, and the
write-back is the only step that affects the Mac. The framework runs the write-back as the job
declares, in its own glue (section 5.11).

The data now leaves the Mac. The repository, all transcripts and the memory of the project go to
Anthropic (Lei's decision). Section 7 lists this under the scope test.

### 5.15 Cost control

- Each job session carries a budget from `session-budget-usd` (Lei's decision). The budget is
  create-only (`core`), so the sender sets it on each new session.
- The budget caps one session only. A rotation creates a new session with a new budget, so the
  budget does not cap the monthly spend. The monthly cap below covers the total.
- A budget cannot cover a model with no list price. A budgeted create for such a model gets a 400
  (`core`).
- **Model for each role** (Lei's decision, option B). Scribe turns run often, and dream turns run
  rarely. The lead only routes, so it uses a small model. Each other helper, for example the
  reviewer, has its own model too. The template defaults are Claude Haiku 5.5 for the lead, Claude
  Sonnet 5.5 for the scribe helper and the reviewer, and Claude Opus 5.5 for the dream helper
  (Lei's decision, section 4.8).
- Each thread costs the rates of its own model (`multiagent`). The session budget is one shared cap
  across the lead and the helpers, not a cap for each thread. The session-level `usage.list_cost`
  is the total. The thread figures do not add up to it, because the session figure also holds the
  running time (`multiagent`).
- The router adds tokens to each turn: the header, one `send_to_agent` call for each helper call,
  the report of each helper and the relayed sentinel. This overhead is the cost of option B. A
  longer chain, for example the insight-observer review, adds one helper call for each proposal.
- `workflows` and `inline_agents` stay off (section 5.5), so no turn starts agents that the
  template does not list (Lei's decision).
- The budget amount in the API is in cents. A `max_list_cost.amount` of `"2000"` is $20.00
  (`multiagent`). The sender converts `session-budget-usd` to cents.
- **Test budget** (Lei's decision). All VM test sessions together use at most $20 of the monthly
  API credit. Each test session gets a session budget that fits inside the rest of the $20. The
  test runner adds the `usage.list_cost` of each finished test session, and it starts no test
  session when the rest is too small (section 9.2).

**The monthly cap** (Lei's decision):

1. The framework keeps a local monthly ledger in `~/.cc-session-scribe/ledger`.
2. When a session turn ends, the waiter adds the reported list cost of the turn to the month total.
   The session-level `usage.list_cost` is a total for the session (`multiagent`). So the waiter
   adds only its growth since the `last-cost` of the session, and each turn counts one time
   (TV-35).
3. The global config `~/.cc-session-scribe/config` holds the monthly cap, `monthly-cap-usd`, with
   the default 150. The user can edit it.
4. At the cap, the framework sends no new work. The sender, the dream trigger and the on-demand
   command skip each job pair. Each of them writes the reason to the log and reports a warning.
5. A new month starts a new total. The work resumes automatically, with no user step.
6. Caveats:
   - The list cost is an estimate. It is not the exact bill.
   - While the framework is at the cap, it observes no session.

**At a budget** (Lei's decision). A session at its budget, or any session while the framework is at
the monthly cap, counts as a dead session:

1. The sync stops for that job, as if no new message came. The sender uploads nothing and sends
   nothing for it.
2. A send that fails does not count as progress. The progress file does not advance (section 5.19).
3. When quota is available again, the next trigger takes all content that the agent did not
   process, and the agent processes it together.

**The budget reset** (Lei's decision, option B). The single-session budget pauses a job until the
next month:

1. At `budget_reached`, the waiter sets the `state` of the session to `paused` (section 5.10).
2. On the 1st of each month, the framework resets the budget of each `paused` session. The sweep
   runs this step on its first run in the new month (section 5.10).
3. A budget change resumes the session (`core`). The waiter sets the `state` to `live` again.
4. The same session continues. No rotation occurs.

A session budget counts the whole spend of the session. So the reset likely sets the new cap to the
current `usage.list_cost` of the session plus `session-budget-usd` (TV-36).

### 5.16 Failure recovery

| Failure | Recovery |
|---|---|
| The waiter dies (sleep, kill) | The sweep collects the result |
| The sender fails before the send | No content is lost. The progress file does not advance, so the next send continues from it (Lei's decision, section 5.19) |
| A part upload fails | The sender writes no manifest line for the part and sends no message for that turn. The next sync uploads the same byte range again, from the uploaded size in the manifest. The next turn processes it, because the progress file did not advance |
| A transcript is rewritten, not appended | The rewrite check finds a size shrink or a hash mismatch of the uploaded prefix (coordinator's call, section 5.7). The sender uploads the whole transcript again as a new base and writes the reason to the log |
| The manifest is lost | Each file counts as new. The sender uploads each file whole, and each transcript as a new base. The agent uses only the newest base, so it reads no byte two times |
| A download fails | The manifest holds no `down` line for the file. The next waiter or sweep finds the file again as new and downloads it |
| The part files near 999 resources | The framework rotates the session (section 5.6) |
| The session reaches its budget | The waiter sets the session to `paused`. The sync stops for the job. A send that fails does not count as progress. The budget reset on the 1st of the month resumes the same session, and the next trigger takes all content that the agent did not process (Lei's decision, section 5.15) |
| The monthly cap is reached | The framework sends no new work and writes the reason to the log. The next month resumes the work automatically, and the next trigger takes all content that the agent did not process (Lei's decision, section 5.15) |
| The progress report does not advance after a turn with new content | The waiter writes the reason to the log and reports a warning (section 5.19). The next turn continues from the progress file |
| The session terminates | The next sender rotates the session and uploads the pending notes and the progress file again |
| The container is recycled | The agent clones the bundle again from `/mnt/session/uploads/`, and joins the transcript parts again. The sender uploads the pending notes and the progress file again (TV-7) |
| A dream turn fails | `committed_through` stays. The next cycle sends the dream message again |
| The lock file is lost | The apply gate does no background apply for the job pair. It takes the ask path, because an apply would create duplicate agents (Lei's decision). After a yes, the orphan report lists the duplicates (section 5.17) |
| A committed cloud file of a known job changed | The apply gate applies it in the background, updates the managed-asset list and marks the session for rotation |
| A cloud file changed, but the user did not commit it | Nothing applies. When a repository tracks the job files, the apply gate reads only the committed version |
| No repository tracks the job files, and a job file changed | The apply gate takes the ask path, for a new file and for an edited file. The yes of the user marks the edit as finished (Lei's decision, option A, section 5.17) |
| A new job, or a job with no committed version | The apply gate asks the user one time, and records `asked`. The job sends nothing until an apply |
| A local job file with no cloud job dir | The framework skips the job and writes the reason to the log. `job-verify` reports it. The apply gate never asks about it (Lei's decision, section 9.4) |
| The user says no to the apply question | The line stays `asked`. The gate does not ask again for the same hash. The user can run `cc-session-scribe apply <job>` later |
| A background apply fails | The line keeps its old hash and version. The log holds the `ant apply` output. The next `Stop` hook tries again (Lei's decision). The old session stays in use |
| The session nears 25 child threads | The framework rotates the session (section 5.6) |
| A declared skill changed in its current directory | The apply gate applies the job in the background, as for a committed edit, and marks the session for rotation (Lei's decision, section 5.17) |
| A declared skill is in no lookup directory | The apply gate does no apply for the job. The log holds the missing name, and the job keeps its applied version (Lei's decision) |
| `ant apply` refuses after a Console edit | The framework writes it to the log and reports it. It never adds `--force` (`cli`) |

### 5.17 Agent config with `ant apply`

**Owner.** Two paths run `ant apply` (Lei's decision):

1. The apply gate of the `Stop` hook, for a changed job that the managed-asset list already holds.
2. The framework command `cc-session-scribe apply <job>`, after a yes of the user.

The sender, the waiter, the sweep and the dream trigger never run `ant apply` (coordinator's call,
kept).

**The managed-asset list.** `~/.cc-session-scribe/<project-id>/assets` holds one TSV line for each
job (Lei's decision):

| Column | Meaning |
|---|---|
| `job` | The job name |
| `agent-id` | The ID of the lead agent |
| `version` | The applied version of the lead agent |
| `hash` | One hash over the content of each cloud file of the job (the lead `agent.md`, each helper `agent.md` and `environment.yaml`) from its source, plus the current content of each file of each declared skill (section 5.18) |
| `state` | `applied`, or `asked` when the gate asked the user and no apply followed |
| `source` | `git` when a repository tracks the job files, `disk` when no repository tracks them (see below) |

The lock file keeps the IDs and the versions of the helpers, of the environment and of the declared
skills.

**The apply gate.** On each turn, the `Stop` hook runs a cheap bash check for each job of the
effective job set (Lei's decision):

1. Find the cloud files of the job in the authoritative copy (section 5.3).
2. Find the source of the job files (Lei's decision, option A). Run `git` in
   `<repo>/.claude/cc-session-scribe/` to find the repository that tracks the files. For Lei, that
   is the dot-claude worktree on the branch `project/<name>`. For other users, it is usually the
   project repository (section 5.2).
   - **`git` source.** A repository holds each cloud file of the job in `HEAD`. Hash the committed
     version of each file, with `git show HEAD:<path>`. Never hash the working tree of a cloud
     file.
   - **`disk` source.** No repository holds the cloud files of the job in `HEAD`. Hash the files on
     the disk. Without git, the framework cannot tell a finished edit from a half edit. So each
     change of a job file, new or edited, takes the ask path, and the yes of the user marks the edit
     as finished.
   - Proposal for Lei: the source is one value for the whole job. A job with some files in `HEAD`
     and some files only on the disk has the `disk` source.
3. Find each declared skill in the lookup order of section 5.18. Add the current content of each
   of its files on the disk to the hash, for each source. Under the `git` source, this is an
   exception to the committed-only rule of the apply gate (Lei's decision). A skill is not job content: its current directory is the
   source, not a commit. Reason: a skill that APM deploys is gitignored in dot-claude, so no commit
   holds it. For example, `~/.claude/skills/.gitignore` excludes `asd-ste100-skill`.
4. Compare the hash with the line of the job in the managed-asset list. Then take one of three
   paths:

| Case | Path |
|---|---|
| All hashes equal | No action. The hook does its normal work. The check stays inside the 100 ms budget of the hook (TV-28) |
| The hash differs for a job with an `applied` line and the `git` source (an edit of an existing job, or a change of a declared skill) | The hook forks a background apply and continues. The apply runs `ant apply --yes`, updates the line and marks the session of the job pair for rotation (section 5.6) |
| The `disk` source, and only a declared skill changed | The same background apply as the row above. The job files are the same as at the last yes of the user |
| The job has no line (the first use in the project, or a new job), or the `disk` source with a changed job file | The hook asks the user. It returns a message, so that Claude shows the apply plan and asks. On the yes of the user, Claude runs `cc-session-scribe apply <job>`. The hook records `asked` in the list |

For the `disk` source, the gate must tell a change of a job file from a change of a declared skill.
So the managed-asset list keeps the two parts of the hash apart. The form is a builder choice
(section 9).

The ask path has three rules (Lei's decision):

- The hook reads `stop_hook_active` from its input. When it is true, the hook returns no message,
  so that the ask never loops.
- The `asked` state stops a repeat. After a "no", the gate does not ask again on each turn. A new
  hash of the job files asks again (Lei's decision).
- A new job, and each job file change under the `disk` source, always takes the ask path, and never
  the background apply.

The exact output that makes Claude show the message and ask, for example
`{"decision": "block", "reason": "..."}`, is to verify on the VM (TV-27).

**The background apply** does these steps under the `mkdir` apply lock of the job pair:

1. Export each cloud file to a temporary directory from its source. For the `git` source, use
   `git show HEAD:<path>`, so the apply never reads the working tree of a cloud file. For the
   `disk` source, copy the files on the disk.
2. In each exported `agent.md`, replace the project-ID placeholder in the `name` and the
   `metadata` with the project ID of the job pair (Lei's decision, section 5.4). The committed
   file keeps the placeholder.
3. Export each declared skill, as section 5.18 says.
4. Run `ant apply --yes` on each cloud file by name, with the lock file of the project (TV-2).
5. Read the agent IDs and the versions from the lock file. Write the new hash, the lead ID, the
   lead version and the source to the managed-asset list, with the state `applied`.
6. When a version of the lead or of a helper changed, mark the live session of the job pair for
   rotation (section 5.6).
7. Remove the lock. A sender that waits on the lock then sends to the new session.

When the lock file of the project is missing for a job with an `applied` line, the gate does no
background apply. It takes the ask path, because an apply with no lock file creates duplicate
agents (`cli`, Lei's decision).

**`cc-session-scribe apply <job>`** does these steps:

1. Export each cloud file of the authoritative copy (section 5.3) from its source, write
   the project ID into the exported copy, and export each declared skill, as in steps 1 to 3 of
   the background apply.
2. Run a dry run on each cloud file by name, with the lock file of the project (TV-2). The lead
   names its helpers by relative path, and `ant apply` applies what a file references (`onboarding
   §4`, `cli`). Whether the lead file alone is enough is TV-23. A helper names its skills by
   relative path in the same way (TV-29).
   ```bash
   ant apply --dry-run --lock-file ~/.cc-session-scribe/<project-id>/claude-lock.json \
     <src>/agent.md <src>/<helper>/agent.md ... <src>/environment.yaml
   ```
   `<src>` is the temporary directory of step 1. The command names the `agent.md` of each helper of
   the job.
3. Report the plan. In the ask path, Claude shows the plan to the user and asks.
4. Run again with `--yes` only after the user says yes (`cli`).
5. Do steps 5 to 7 of the background apply.
6. **Orphan report.** List the agents with `ant beta:agents list`, and match the `metadata` keys of
   the job pair. The report covers the lead and each helper. Report each agent of the job pair
   whose ID the lock file does not hold. The report also lists each custom skill of the job pair
   that the lock file does not hold (TV-30). The orphan report never archives an agent or a skill.

### 5.18 Declared skills

Lei's decision, option B (section 4.15). A job declares each skill by name in the `skills` key of
its local job file. The framework uploads the current skill files with the cloud agent at each
apply.

```yaml
skills:
  - {name: asd-ste100-skill, helpers: [dream]}
  - {name: asd-ste100-patches, helpers: [dream]}
```

- `helpers` names the helpers that get the skill. An entry with no `helpers` goes to each helper
  of the job (Lei's decision).
- The lead gets no declared skill, because it does no job work (Lei's decision).
- A session holds at most 500 skills, counted one time across all its agents (`tools`).

**Lookup order** (Lei's decision). The framework finds each name in this order, which matches the
inheritance of Claude Code:

1. `<project-root>/.claude/skills/<name>/`, for the project of the job (section 5.3).
2. `~/.claude/skills/<name>/`.

The first match wins. For a global job, the project is `~/.claude`, so both steps name the same
directory.

**Plugin skills.** A job can declare a plugin skill as `<plugin>:<skill>` (Lei's decision). The
source is the installed plugin copy in the plugin cache, for example
`~/.claude/plugins/cache/<marketplace>/<plugin>/<version>/skills/<skill>/`. That path and its
version choice are to verify (TV-31).

**The export.** For each apply, the framework does these steps. They are part of the export copy
that also writes the project ID (section 5.4):

1. Copy each declared skill directory to `<src>/skills/<name>/` in the temporary directory of the
   apply. A plugin skill gets a directory name with no `:` (to verify, TV-31).
2. Leave out each path that matches the deny list (section 5.7, Lei's decision).
3. In the exported `agent.md` of each helper that gets the skill, write the `skills` field with a
   relative path, for example `skills: [../skills/asd-ste100-skill]` (`cli`). The user file stays
   unchanged.
4. `ant apply` applies each skill directory that an agent file references (`cli`). Whether it
   uploads the skill as a custom skill of the workspace, and how two projects that declare the same
   name share the workspace, is TV-30.

**Companion skills.** A `*-patches` skill corrects its base skill. When the job declares the base
skill and not the companion, the cloud agent uses the unpatched skill. `job-verify` reports a
warning for each declared skill with a known companion that the job does not declare
(coordinator's call).

### 5.19 Progress file (the cursor in the cloud)

Lei's decision. The processed cursor moves to the cloud. This reverses the local cursor of the
earlier design, and `scribe.md` intent 11 (the cursor advances at dispatch). Section 7 lists the
spec impact.

1. The agent records its own progress in the progress file `/mnt/session/outputs/.cursor`: how
   far it processed each transcript.
2. The framework keeps only the upload state locally, in the manifest. It never keeps the
   processed cursor.
3. A scribe message says: new files are synced, continue from your cursor (section 5.8).
4. The waiter downloads the progress file as a byte copy to `progress/<job>/.cursor`. On a new
   session, the sender uploads that copy again (sections 5.6 and 5.10). The templates tell the
   agent to copy it from `/mnt/session/uploads/` to `/mnt/session/outputs/.cursor` at the start of
   the first turn.
5. A failure needs no special handling. A turn that fails does not advance the progress file, so the
   next turn processes the same content again, together with the new content.

**Fixed format** (coordinator's call, accepted by Lei). The framework sets the format of the
progress file, and the templates say how to update it:

- One line for each transcript: the transcript path and the count of JSONL lines that the agent
  processed.
- A line count survives the redaction of section 5.7. A byte offset of the local file does not,
  because a redacted part can have a different size.
- The agent updates the file at the end of each turn, also on a `noop` turn.
- The exact columns are a builder choice inside these rules (section 9).

**The advance check** (coordinator's call, accepted by Lei):

1. At the end of each scribe turn, the agent reports how far it processed. The report is one field
   of the sentinel line, for example `SCRIBE_RESULT: wrote progress=<n>`. `<n>` is the sum of the
   processed line counts of the progress file.
2. The waiter compares `<n>` with the `last-progress` of the session in `sessions`.
3. When the turn had new uploads and `<n>` did not grow, the waiter writes the reason to the log and
   reports a warning.
4. The waiter then writes `<n>` to `last-progress`.

The check reads no job output. The sentinel is a framework contract line, not job output. The
framework never reads or parses the content of the progress file. It only copies its bytes. The
check is to verify (TV-37).

The progress file has a location and a format that the framework sets. It is a framework contract
file, as the sentinel is, and not job output. Proposal for Lei: accept or reject this reading in the
structural audit (section 8.1).

## 6. Comparison: current design and new design

| Dimension | Current design | New design |
|---|---|---|
| Transport | Local `claude -p --resume`, stream-json on stdout | Managed Agents API through `ant`: send, stream, list, download |
| Where the worker runs | Local child process on the Mac | Anthropic orchestration plus a cloud container |
| Billing | Claude subscription | API tokens plus $0.08 for each active hour, from the monthly credit |
| Job definition location and format | `~/.claude/agents/<job>.md` or `<job>/main.md` plus role files, Claude Code agent format | Local job file in `<repo>/.claude/agents/`, plus a cloud job dir in `ant apply` format: a lead router and the helpers that the job defines (the templates: scribe and dream, plus a reviewer in insight-observer) |
| Install scope | User scope, one job set for all projects | Project scope. `~/.claude` is also a project, and its jobs are global jobs, with project-wins rules |
| Agent config | None. The worker reads the agent file at each spawn | The apply gate of the `Stop` hook compares the cloud files and the current declared skills with the managed-asset list. With a tracking repository, it reads the committed files, and a known job applies in the background. With no tracking repository, it reads the disk, and each change asks the user. A new job asks the user |
| Template drift | No templates. The examples are reference files | Each copy records its template and version. `job-verify` reminds the user of a newer template and its changes. It never merges |
| Skills | The local worker uses the skills of the local Claude Code config | The job declares each skill by name. Each apply uploads the current skill files with the cloud agent |
| Roles | A main agent and its role files, in the agent format of Claude Code | A lead router with a roster that the job defines. The framework knows only the scribe entry point and the dream entry point |
| Project identity | Resolved cwd. A worktree is a separate project (3ST-15) | Encoded project root. The job key `worktrees` picks the main repository root (`merge`, the default) or the worktree root (`separate`) |
| Session lifetime | One warm session for each Claude Code session × job. Dream is cold | One always-on session for each job pair, rotated when needed |
| Scribe input | A diff in the prompt, capped at `SS_DIFF_CAP` | Uploaded files (bundle, the directories of the sync list, declared paths). The message says that new files are synced, and the agent continues from its cursor |
| Cursor | A local `(session, job)` cursor that advances at dispatch. A failed turn loses its segment | The progress file of the agent in the cloud outputs dir. The framework keeps only the manifest and a dispatch mark for the cadence gate. A failed turn loses no content |
| On-demand | None | `cc-session-scribe send <job> scribe` or `cc-session-scribe send <job> dream`, with an optional note, starts one of the two pipelines early |
| Sync | Nothing syncs. The diff goes into the prompt | Files API in both directions, with a sync list and a manifest. Upload sends only changes: new transcript bytes as part files, other files whole on a hash change. Download takes only new or changed output. No tunnel to the Mac (section 4.16) |
| Store | `~/.cc-session-scribe/store/<project>`, written by the worker | Cloud outputs dir, plus a local pending mirror and declared write-back targets |
| Dream trigger | launchd runs `dream-trigger.sh`, which runs a cold worker | One framework scheduling command sets up launchd, cron or a systemd timer, which runs `dream-trigger.sh`. The trigger sends a message to the job session |
| Credential | The subscription login of `claude` | One credential step: the Keychain on macOS, a file outside the repository or an environment variable on the VM |
| Write-back | The worker writes local files directly | The waiter copies files or fetches a git bundle into a dedicated branch |
| Safety envelope | `--add-dir`, `--disallowed-tools`, `--permission-mode`, `allow-bash` | Container boundary, `always_allow` toolset policy, web tools off by default, `limited` networking, deny list, redaction of transcript text, declared write-back |
| Cost control | `scribe-cadence` and the hard caps | `scribe-cadence`, a model for each role, the session budget with a monthly reset, the monthly cap of the local ledger and the wall-clock cap of the waiter |
| Concurrency and queue block | Local processes, a turn lock and `DROPPED` sends. Dream runs one job at a time | The server queues the messages. No local process waits on a model |
| Failure recovery | Outcome classes and class-gated retry of the local process | The waiter classifies by session events. The sweep collects. Rotation recovers a dead session. A failed turn needs no retry, because the next turn continues from the progress file |
| What the principles say | The design conforms | Several principles need a decision of Lei (section 7) |

## 7. Principle impact

Each item quotes `docs/principles.md`. Each change is a proposal for Lei. The plan decides no
principle wording.

1. **Prime directive.** "The framework provides and runs the pipeline. The work inside it — the
   workflow — and every detail are the user's." Kept. The job workflow stays in the files of the
   user. The framework adds glue only. The helpers of a job, their call order and their models are
   in the files of the user. The framework knows only the two entry points (section 4.13).

2. **The two pipelines.** "Two pipelines. In both, the middle step ("user process") is the user's,
   expressed as a job-agent. The framework owns only the arrows: trigger, gate, dispatch, persist."
   Two changes touch this:
   - The on-demand path (Lei's decision, option A). `cc-session-scribe send <job> scribe` and
     `cc-session-scribe send <job> dream` only start the existing two pipelines early. An optional
     note passes to that phase. The command is not a third pipeline, so the principle needs no
     change. A free-form request path is out of scope (section 5.5).
   - Write-back, mirror and rotation extend "persist" from progress markers to output bytes. The
     processed cursor moves to the cloud (section 5.19), so the framework persists less progress
     state locally.

3. **The four provisions.** "1. Job structure + example jobs … 2. Frontmatter API … 3. Job creation /
   verification skill … 4. Hooks + scripts". The job structure now spans a local job file, a cloud
   job dir and a cloud agent object. The examples become templates that the install copies. The
   verification skill also reads the cloud files and runs the orphan report. The scripts add a
   sender, a waiter, a sweep, a `send` command, an `apply` command, the apply gate in the hook, the
   skill export, the redaction, the monthly ledger, the budget reset and a scheduling command. The
   frontmatter API adds the `skills` key and the `template` key. Proposal for
   Lei: decide whether these fit provisions 1, 2, 3 and 4, or name the growth.

4. **The test: user-ownable detail.** "puts user-ownable detail into the framework". The deny list
   and the `pending/` convention are framework detail. The deny list and the redaction are safety
   rules. The `pending/` path is a location convention, and item 9 handles it. The fixed format of
   the progress file is framework detail too (section 5.19).

5. **The test: permission or read scope.** "grants the framework broader permission or read scope
   than the work requires". The sync sends all branches, and each file of the sync list
   directories (all transcripts, all memory and each other file), to the cloud, whatever the job
   reads. The bundle also holds each file that a commit ever held, a deny-listed file included,
   because the framework does not check the git history (Lei's decision, section 5.7). Proposal for
   Lei: accept the broad sync as the cost of reason 1, or let each job narrow the sync. The skill
   upload is narrow: only the declared skills go up.

6. **The test: jobs stay independent.** "couples jobs to each other — jobs must stay independent".
   Kept. Each job pair has its own agent, environment, session and budget. A global job is one job
   pair of the `~/.claude` project, so all projects share its agent and its session. Note
   (coordinator's reasoning): the principle asks for independence between jobs, not between
   projects, so the shared agent keeps the principle.

7. **The test: user process.** "makes the user process anything other than a job-agent the user
   fully owns". The user owns the files. The running object is a versioned agent in the API,
   and its ID lives in a lock file and a managed-asset list outside the repository. The apply gate
   applies only what the user committed. Proposal for Lei: decide whether "fully
   owns" covers an API object that the files define.

8. **Safety principle.** "Safety guarantees are enforced by the framework's glue and the
   permission/tools model — never by instructions in a job's text … a user may lift it only by an
   explicit, declarative, `job-verify`-flagged opt-in (e.g. `allow-bash`)". The structure holds:
   the container, the toolset policy, the networking and the deny list are structural, and each
   opt-in is declarative. The example `allow-bash` no longer applies. The redaction of transcript
   text is structural too, and no job can turn it off (Lei's decision, section 5.7). The templates
   use `always_allow`, and the web tools are a declarative opt-in (Lei's decision, section 5.5).
   Proposal for Lei: replace the example with the new opt-ins, and add "a job can never lift the
   deny list or the redaction".

9. **Output-opacity principle.** "The framework is blind to a job's output. It never knows, reads,
   parses, or dictates where or what scribe and dream write". The principle stays unchanged (Lei's
   decision).
   - Lei's reading: the principle is about the independence of the parts. The job decides what
     and where. The framework provides a tool that writes any content to any location as the job
     declares, and it makes no judgment.
   - Under that reading, the download, the copy and the upload again of output bytes to
     job-declared locations comply.
   - The only violation in the design is a location that the framework itself chooses: the
     `pending/` locations (section 5.12). They must become job-declared. When the structural audit
     shows that the pending mirror is not necessary, the design removes it (section 8.1).
   - The progress file has a location and a format that the framework sets. The plan treats it as a
     framework contract file, as the sentinel is, not as job output (section 5.19). Proposal for
     Lei: accept or reject this reading in the structural audit.

Spec impact, for the builder. Each change passes the requirements gate of its spec.

- `core.md` intent 4: the persist step tracks only progress markers.
- `overview.md` intents 9, 11, 14, 15 and 19: the state dir, the store subtree grant, the drive
  primitive, warm resume and the turn lock.
- `scribe.md` intents 5, 6, 7, 17 and 19: one worker for each observed session, the delta resume,
  the scope, the cache prefix and no worker between turns.
- `scribe.md` intent 11: "The scribe cursor must advance at dispatch". Lei's decision reverses it.
  The processed cursor moves to the progress file of the agent in the cloud, and a failed turn
  loses no content (section 5.19). `scribe.md` intent 4 (the content after the local cursor, up to
  `SS_DIFF_CAP`) changes with it.
- `dream.md` intent 10 (cold one-shot dream) and intent 16. Section 7.1 holds the approved change
  of intent 16.
- `job-agent.md` intents 5, 7, 14, 15, 16, 17, 18 and 20. They cover the layouts under
  `~/.claude/agents/`, the `Bash` clamp, the permission mode, the write targets outside `~/.claude`
  and the agent registration rule.
- `distribution.md` intent 5: the install moves to project scope.
- `dream.md` intent 3 and the `scope` text of `scribe.md`: the `scope: global` key goes away. A
  global job is a job of the `~/.claude` project (section 5.4).
- The new `worktrees` key, the new `skills` key, the new `template` key, the roster that the job
  defines, the apply gate with its `disk` source, the progress file, the monthly cap and its
  ledger, the budget reset, the redaction, the template drift reminder and the on-demand command
  have no spec text yet. The spec phase adds them.

### 7.1 Approved spec change: `dream.md` intent 16

Lei's decision. Lei approved this exact change of `dream.md` intent 16: the framework may place a
dream result into a dedicated branch, and the framework never merges it.

- The current intent 16 says "The framework must never stage, branch, commit or merge the result
  of a dream act". The git-branch write-back of section 5.11 fetches a dream result into a
  dedicated branch. The approved change removes this conflict.
- This plan does not edit `dream.md`. The spec phase revises intent 16 through the spec-first
  process, with one audit log line for the change, in the same commit as the spec.
- The approval covers only this change. The other spec changes of section 7 still need their own
  approval.

## 8. Open questions and to-verify list

### 8.1 Open questions (not decided)

Lei answered the questions of the earlier revisions and the questions 1 to 9 and 11 of the last
revision. The sections hold the answers as Lei's decisions. This list holds only the questions that
are still open, with their old numbers.

10. **VM credential and workspace.** The mechanism is decided: one credential step reads a file
    outside the repository or an environment variable on the VM (Lei's decision, section 9.3).
    Still open: which API credential and which workspace the VM test sessions use. Lei answers this
    at test-setup time. No key goes into the repository.

Pending item (not a question):

- **Structural audit.** The dream watermark, the units ledger, the local `pending/` mirror and the
  dispatch mark are likely state of the same local kind as the old cursor. A later structural audit
  reviews them. It also decides the `pending/` locations (section 5.12) and the status of the
  progress file as a framework contract file (section 5.19).

### 8.2 To verify on the VM

| ID | Item |
|---|---|
| TV-1 | A plugin that is enabled at user scope and at project scope loads its `Stop` hook one time or two times. The user scope is necessary for the global jobs (section 5.4) |
| TV-2 | `ant apply --lock-file <path outside the repo>`: the form of the lock keys, and whether a run on files in a different temporary directory matches them. The apply exports the committed files to a temporary directory on each run (section 5.17) |
| TV-3 | The API or `ant apply` rejects an unknown frontmatter key in a cloud `agent.md` |
| TV-4 | `resources.add()` accepts a file resource on a live session, and the file appears in the container with no restart |
| TV-5 | A session can remove a resource, and a removed resource still counts against the 999-file limit or not |
| TV-6 | A new resource can use the mount path of a removed resource |
| TV-7 | The maximum idle time of a session, and the rule for a container recycle. What survives: `/workspace`, outputs, uploads |
| TV-8 | `usage.active_seconds` does not grow while the session is idle |
| TV-9 | A client can request a compaction or lower its threshold |
| TV-10 | The output file list: the subdirectory in the filename, the file ID after an overwrite, the size of each file, a removed file, a timestamp for incremental download. The manifest compare of the waiter uses the path, the file ID and the size (section 5.10) |
| TV-11 | The cloud container has `git`, and `git clone` works from a read-only bundle under `/mnt/session/uploads/` |
| TV-12 | Queued messages that merge into one turn: the number of sentinels, and the mapping from `processed_at` to the turn |
| TV-13 | How `ant` sends the workspace ID on each call (a flag or an environment variable) |
| TV-14 | A bash 3.2 form of the event stream loop, and the behavior of `ant` when the stream breaks |
| TV-15 | The command that enables the plugin at project scope, and the `Stop` hook that results from it in `.claude/settings.json` |
| TV-16 | How the local subagent finds the `cc-session-scribe send` command (a plugin `bin/` dir, or a path) |
| TV-17 | `span.model_request_end` gives enough token data to compute the context fill for `compact-at`, for each thread |
| TV-18 | The session object holds its pinned agent version, and the versions of the helpers, for the rotation rule |
| TV-19 | Storage limits and retention of uploaded files and output files in the Files API. The part files and each whole upload after a rewrite stay in the storage, so the stored bytes grow with each sync (section 5.7) |
| TV-20 | Under `permission_policy: always_allow`, no call of the agent toolset waits for a confirmation, for `bash` and `git` in an unattended sandbox (section 5.5) |
| TV-21 | `limited` networking with no `allowed_hosts` still lets the agent use `git` on local paths in the container |
| TV-22 | Each run of a scheduled deployment creates a new session |
| TV-23 | The org accepts `multiagent_20261001` with the `managed-agents-2026-04-01` header. `ant` 1.40.0 or later resolves the relative helper paths of the lead when the framework names the files and passes `--lock-file`. Whether the lead file alone applies its helpers |
| TV-24 | The lead sends each scribe task to the same scribe helper thread across turns, so the child thread count stays low. The helper threads survive an idle period and a container recycle |
| TV-25 | After a change of a helper file only, `ant apply` gives the lead a roster that points to the new helper version, or the lead needs a new version too |
| TV-26 | The lead relays the sentinel line of the helper unchanged as the last line of its final `agent.message`. The fallback is the `agent.thread_message_received` event of the helper report on the primary stream |
| TV-27 | The `Stop` hook output that makes Claude show the apply message and ask the user, for example `{"decision": "block", "reason": "..."}`. Also: `stop_hook_active` is true on the next `Stop` event, and the hook output with no message lets the session stop |
| TV-28 | The apply gate fits inside the 100 ms budget of the hook: one `git show HEAD:<path>` and one hash for each cloud file of each job, plus one hash over the files of each declared skill, for a project with three jobs and one global job. A faster form of the same content hash, for example `git rev-parse HEAD:<path>`, is a builder option |
| TV-29 | `ant apply` resolves `skills: [../skills/<name>]` in an exported helper file in a temporary directory, with `--lock-file`. A change of the skill files alone gives each helper that references the skill a new agent version, and the roster of the lead follows (TV-25) |
| TV-30 | `ant apply` uploads a skill directory as a custom skill of the workspace. Two projects that declare the same skill name get two separate skills, or collide. `ant` can list the custom skills for the orphan report |
| TV-31 | The source path of a plugin skill in the plugin cache, for example `~/.claude/plugins/cache/<marketplace>/<plugin>/<version>/skills/<skill>/`, and which version directory the framework reads when the cache holds more than one |
| TV-32 | A session that pins an agent version keeps the skill version of that agent version, or it resolves `latest` again. This sets whether a skill update needs a rotation |
| TV-33 | The lead of insight-observer sends each proposal to the same reviewer thread, so that a dream turn adds one reviewer thread at most |
| TV-34 | The file count of a session against the limit of 999 file resources. Each part file counts as one resource. Measure the part files that an active project adds in one day, and the file count of the sync list directories of a large project. Also check that one file ID can be a resource of a second session (a second job of the project, or a new session after a rotation) |
| TV-35 | The waiter can read the session-level `usage.list_cost` at each turn end, and the value is a running total for the session. The ledger adds only its growth (section 5.15) |
| TV-36 | A budget change on a session with `stop_reason: budget_reached` resumes the same session. The budget counts the whole spend of the session, so the reset sets the new cap to the current `usage.list_cost` plus `session-budget-usd` (section 5.15) |
| TV-37 | The advance check: the agent reports its progress in the sentinel at each scribe turn end, the value grows on a turn with new content, and the value agrees with the line counts of the progress file. The test may read the progress file. The framework never does (section 5.19) |
| TV-38 | A lead on Claude Haiku 5.5 routes each scribe message and each dream message to the correct helpers, in the correct order, and relays the sentinel line unchanged. On a fail, the template lead becomes Claude Sonnet 5.5 (Lei's decision, section 4.8) |

## 9. What is left to the builder

The builder decides these items inside the design. Each choice must agree with sections 5 and 7.

- The exact TSV columns of the new state files, directly under `~/.cc-session-scribe/`. No
  migration from the old files exists, and no old file is left there (sections 4.9 and 9.4).
- The names of the new scripts (sender, waiter, sweep, `send`, `apply`, the scheduling command)
  and the split of `lib.sh`.
- The hash form of the apply gate, inside the limits of section 5.17: committed content only for
  the `git` source, the two hash parts apart for the `disk` source, and the 100 ms budget of the
  hook (TV-28).
- The `git` command that finds the repository that tracks the job files (section 5.17).
- The form of the global config `~/.cc-session-scribe/config`, and the TSV columns of the monthly
  ledger. The time zone of the month boundary (section 5.15).
- The step that resets the budget of each `paused` session on the 1st of the month, inside the
  sweep (section 5.15, TV-36).
- The form of the redaction rule list, and the pattern of each rule (section 5.7). The rule list
  is part of the framework, not of a job.
- The exact columns of the progress file, and the form of the progress field in the sentinel,
  inside the rules of section 5.19.
- The form of the template version and of the record of template changes for each version
  (section 5.4).
- The argument form of `cc-session-scribe send` and the header field of the note (section 5.5).
- The text of the apply message that the hook returns, and the two steps of
  `cc-session-scribe apply` in a Claude Code session: the plan, then the apply after the yes.
- The `mkdir` apply lock of a job pair, and how long a sender waits on it.
- The name form of a part file and of a new base after a rewrite (section 5.7). The agent must
  tell a new base from an older one by its name.
- How a new session gets the files of the manifest: it attaches each existing file ID, or it
  uploads a transcript whole one time so that its old parts no longer count (section 5.7, TV-34).
- The form of the project-ID placeholder in the cloud job files, for example `{{project-id}}`
  (section 5.4).
- The resource count that causes a rotation, below 999, and the child thread count that causes a
  rotation, below 25.
- The wall-clock cap of the waiter and the sweep interval.
- The text of the scribe header and the dream header.
- The scheduler units for the dream trigger and the sweep, behind the scheduling command of
  section 9.3.
- The rewrite of the three templates into the new form: a local job file, plus a cloud job dir with
  a lead `agent.md`, one `<helper>/agent.md` for each helper of the roster of section 4.13 and
  `environment.yaml` (section 5.2). daily-journal declares `asd-ste100-skill` and
  `asd-ste100-patches` for its journal writing (section 5.18). Each template uses the default
  models of section 4.8, `permission_policy: always_allow` and no web tools (section 5.5). Each
  template carries a version number. Its scribe helper updates the progress file and reports its
  progress (section 5.19).
- The routing prompt of the lead in each template, the insight-observer dream chain included
  (sections 5.5 and 5.9).
- The skill export of section 5.18: the copy, the `skills` paths in the exported helper files and
  the directory name of a plugin skill.
- The `job-verify` rules for the new keys, the opt-ins, the deny list, the redaction, the template
  drift reminder and the roster. The roster
  rules: at most 20 entries, and no `multiagent` block in a helper file. The skill rules: each
  declared name resolves in the lookup order, and a warning for a known companion that the job does
  not declare (coordinator's call). How `job-verify` knows a companion is a builder choice, for
  example the `<name>-patches` naming.
- The cleanup command for rotated sessions, which runs only on an explicit request of the user.

The builder does not decide the items of section 8.1 or the principle changes of section 7. On a
failed check of the verification spike, the builder does not pick a fallback (section 9.1).

### 9.1 Verification spike (before any build phase)

Lei's decision. Before any build phase, a verification spike runs on the VM. It checks each TV
item whose failure breaks the always-on session model.

1. Run these items:
   - TV-4: `resources.add()` on a live session.
   - TV-7: the container recycle and the idle limits.
   - TV-11: `git clone` from a read-only bundle.
   - TV-8, TV-21, TV-23 and TV-24. The coordinator named TV-4, TV-7 and TV-11. This plan adds these
     four items by the same test. The coordinator or Lei can change the list.
   - TV-34: the part-file count against the 999-file limit, and whether one file ID can be a
     resource of more than one session (coordinator's call). A large project can reach the limit
     with no part file. So the limit is load-bearing for the always-on session.
   - TV-38: a Haiku lead routes reliably (Lei's decision). On a fail, the template lead becomes
     Claude Sonnet 5.5. This fallback is the decision of Lei, so it is not a builder fallback
     (step 5).
2. Record the result of each item as pass or fail, with the command and its output.
3. Stop at the decision gate, and report the results to Lei through the coordinator.
4. On a pass of all items, the build phases can start.
5. On a fail of any item, the work stops and returns to Lei. The builder does not pick a fallback
   alone.

The spike uses test sessions, so its spend counts against the test budget of section 9.2.

### 9.2 Test setup and test budget

- **Test budget** (Lei's decision). All VM test sessions together use at most $20 of the monthly API
  credit. This includes the verification spike and the acceptance tests.
- Each test session gets a session budget that fits inside the rest of the $20. The amount is in
  cents: `"2000"` is $20.00.
- The test runner records the session-level `usage.list_cost` of each finished test session. It
  starts no new test session when the rest of the $20 is smaller than the budget of that session.
- **Credential and workspace.** The credential step of section 9.3 reads the key on the VM. Which
  API credential and which workspace the VM uses stay an open setup item for Lei at test-setup time
  (section 8.1, question 10). No key, no workspace ID and no agent ID or session ID goes into the
  repository.

### 9.3 Platform items

The dev Mac runs macOS. The test VM runs Linux. The glue must run on both.

- **Scheduling command** (Lei's decision). The dream trigger and the sweep run from a scheduler.
  One framework scheduling command picks the scheduler of the platform:
  - macOS: launchd.
  - Linux VM: cron or a systemd timer.

  The scripts call the scheduling command, and they never call `launchctl` directly.
- **Credential step** (Lei's decision). One framework credential step reads the API key for each
  `ant` call:
  - macOS: the Keychain (`security ...`).
  - Linux VM: a file outside the repository, or an environment variable.

  No key goes into the repository. How each `ant` call sends the workspace ID is TV-13.
- **Shell forms.** Keep the bash 3.2 forms and the `mkdir` locks. Use only forms that work with the
  BSD tools of macOS and the GNU tools of Linux, for example for `stat`, `date` and `sed -i`.

### 9.4 Cutover

Lei's decision: start over (section 4.9). The new system starts from zero. It reads no old store,
no old state file and no registered `~/.claude/agents/` job of the old system.

**Record, 2026-11-27: the old system is cleared** (Lei's decision). These steps are done:

1. The old launchd dream job `io.tristone.cc-session-scribe-dream` was removed.
2. The old plugin `cc-session-scribe@cc-session-scribe-dev` and its marketplace were uninstalled.
3. `~/.cc-session-scribe/` and the old store data directory were deleted.
4. The old user-scope job agents in `~/.claude/agents/` (daily-journal, doc-updater and
   insight-observer) were removed in the dot-claude repository.

The journal files that the old daily-journal wrote into project repositories belong to those
projects. Nobody changed or removed them.

Results for the design:

- The new state uses `~/.cc-session-scribe/` directly (section 5.2). The plan drops the proposal of
  a `~/.cc-session-scribe/v2/` subdirectory, because no old file can collide with a new file.
- The guard "a global job counts only when its cloud job dir exists" loses its first reason, the
  old registered jobs in `~/.claude/agents/`. The guard stays for a different reason, and it now
  applies to each project, not only to `~/.claude`: a local job file with no cloud job dir has no
  file to apply. An ask would show an empty apply plan. So the framework skips that job, writes the
  reason to the log, and `job-verify` reports it. The apply gate never asks about it (Lei's
  decision). A cloud job dir with no commit still takes the ask path (section 5.17).
- Open question 16 of the earlier revision is answered and removed from section 8.1.

### 9.5 Acceptance tests

Run each test on the VM. Each test is pass or fail.

1. A `Stop` hook in a project with two due jobs and one global job exits 0 in less than 100 ms,
   with the apply gate on the "all hashes equal" path:
   `time bash scripts/hook.sh < stop-event.json` prints less than 0.1 s real time.
2. No `claude` process runs during a scribe turn: `pgrep -f 'claude -p'` prints nothing while a
   job session is `running`.
3. A second `Stop` hook with no new transcript bytes sends no second message. Run one `Stop` hook,
   then a second `Stop` hook with no change of any synced file. Then the event list of the job
   session holds one new `user.message`, and `manifest` holds no new `up` line.
4. Under `worktrees: merge`, a hook in a linked worktree uses the project ID of the main
   repository. The `sessions` file of that project ID gets the send. No other project ID directory
   appears.
5. A file that matches the deny list never uploads: after a turn, `manifest` holds no `up` path
   that matches `.env*`, `*.pem`, `*.key` or `credentials*`. A bundle whose history holds a
   deny-listed path still uploads: `manifest` holds an `up` line for the bundle, and `log` holds no
   refusal.
6. A daily-journal dream writes back into the gitignored target:
   `ls <project-root>/daily-journal/<date>.md` succeeds, and `git status --porcelain` prints no tracked change.
7. A git-branch write-back leaves the working branch alone: `git -C <target> rev-parse HEAD` is the
   same before and after, and `git -C <target> branch --list 'scribe/*'` prints the job branch.
8. A killed waiter loses no result: after `kill <waiter-pid>` and one sweep, `events` holds the ID
   of the last processed message.
9. A committed edit of a known job applies with no question and rotates the session. Commit a
   change of `scribe/agent.md`, and run one `Stop` hook. Then the hook returns no message, the
   `version` in `assets` changes, and the next send goes to a new session ID in `sessions`.
10. Each new session has a budget: `ant beta:sessions retrieve --session-id <id>` prints the
    `budget.max_list_cost` from `session-budget-usd`.
11. A failed dream keeps the watermark. After an interrupted dream turn, `committed_through` in
    `watermarks` has the old value. The next cycle sends the dream message again.
12. A removed lock file gives an orphan entry: the orphan report prints the agent ID that the old
    lock file held.
13. No background process other than the apply gate runs `ant apply`. Change the `hash` of a job
    in `assets` by hand, and run one sender, one sweep and one dream trigger, with no `Stop` hook.
    Then `shasum` of the lock file prints the same value as before, `assets` keeps the hand-set
    value, and `log` holds no `ant apply` line.
14. Each role runs on its own model. The thread list of the session
    (`GET /v1/sessions/{sid}/threads`) shows each helper thread with the `model` of its own
    `<helper>/agent.md`. In a template, the scribe helper shows `claude-sonnet-5-5`, and the dream
    helper shows `claude-opus-5-5`.
15. The lead reuses the helper threads. After three scribe turns and one dream turn, the thread list
    holds one scribe helper thread and one dream helper thread.
16. Under `worktrees: merge`, a worktree copy is never applied. After a committed change of
    `agent.md` in a linked worktree only, a `Stop` hook in that worktree leaves `assets` unchanged,
    and the dry-run plan of `cc-session-scribe apply` shows no change.
17. A global job runs as a job of the `~/.claude` project. A `Stop` hook in project P sends the
    scribe message to the session of the `~/.claude` project in `~/.cc-session-scribe/<claude-id>/sessions`.
    `~/.cc-session-scribe/<P-id>/sessions` holds no line for that job.
    `<claude-id>` is the project ID of `~/.claude`, and `<P-id>` is the project ID of P.
18. The test spend stays inside the test budget: the sum of the `usage.list_cost` of all VM test
    sessions is $20.00 or less.
19. Under `worktrees: separate`, a hook in a linked worktree uses the project ID of that worktree.
    `~/.cc-session-scribe/<worktree-id>/sessions` gets the send, and the uploaded Claude Code data
    holds only the `~/.claude/projects/` directory of that worktree.
20. A new job asks one time. Add and commit a new job, and run one `Stop` hook. Then the hook output
    holds the apply message, and `assets` holds the line of the job with the state `asked`. A second
    `Stop` hook with `stop_hook_active: true` returns no message. A third `Stop` hook after a "no"
    returns no message.
21. A yes to the ask applies the job. After the yes, Claude runs `cc-session-scribe apply <job>`.
    Then `assets` holds the state `applied`, and the lock file holds the agent ID of the job.
22. An edit that the user did not commit never applies. Change `scribe/agent.md` with no commit, and
    run one `Stop` hook. Then the hook returns no message, and the `hash` and the `version` in
    `assets` are unchanged.
23. A new job with no committed version takes the ask path. Create a cloud job dir with no commit,
    and run one `Stop` hook. Then the hook output holds the apply message, and the lock file holds
    no agent of that job.
24. A lost lock file never causes a background apply. Remove the lock file, commit a change of
    `scribe/agent.md`, and run one `Stop` hook. Then the hook output holds the apply message, and
    `ant beta:agents list` shows no new agent of the job pair.
25. The scheduling command picks the platform scheduler. On the VM, the command prints a cron entry
    or a systemd timer for the dream trigger and the sweep, and `launchctl` never runs.
26. The insight-observer reviewer gates the staging. Seed a dream turn with two proposals, and make
    the reviewer prompt drop one of them. Then the staged output under `proposals` holds only the
    kept proposal, and the thread list holds one reviewer thread.
27. A skill change applies the job again. On the VM, change one file of a declared skill in
    `~/.claude/skills/<name>/`, with no commit, and run one `Stop` hook. Then the hook returns no
    message, the `hash` in `assets` changes, and the lock file holds the new skill version.
28. The project skill wins the lookup. Put a skill with the same name in
    `<project-root>/.claude/skills/<name>/` and in `~/.claude/skills/<name>/`, with different
    content. Then the exported copy `<src>/skills/<name>/SKILL.md` of the next apply has the content
    of the project copy.
29. `job-verify` warns about a missing companion. Declare `asd-ste100-skill` with no
    `asd-ste100-patches`, and run `job-verify`. Then its output holds a warning that names
    `asd-ste100-patches`.
30. `job-verify` enforces the roster limits. A lead with 21 entries in `predefined_agents` fails
    `job-verify`. A helper file with a `multiagent` block fails `job-verify`.
31. A local job file with no cloud job dir is skipped. Add `<repo>/.claude/agents/<job>.md` with
    the `cc-session-scribe` key and no cloud job dir, and run one `Stop` hook. Then the hook returns
    no message, `assets` holds no line for the job, and `log` holds the skip reason.
32. A transcript append uploads only the new bytes. Record the size `S` of a synced transcript,
    append one line of `N` bytes, and run one scribe turn. Then the last `up` line of that
    transcript in `manifest` has a path that ends in `.part-<S>` and the size `N`.
33. A rewritten transcript uploads whole. Cut a synced transcript to half its size, and run one
    scribe turn. Then `manifest` holds a new base of that transcript with the full current size,
    and `log` holds the rewrite reason.
34. A new worktree joins the sync. Under `worktrees: merge`, run `git worktree add`, run one Claude
    Code session in the new worktree, and run one `Stop` hook. Then `sync-list` holds the
    `~/.claude/projects/` directory of the new worktree.
35. The export writes the project ID. Under `worktrees: separate`, run the dry run of
    `cc-session-scribe apply <job>` in a linked worktree. Then the `name` and the `metadata` of
    the exported `<src>/agent.md` hold the project ID of the worktree, and the committed
    `agent.md` holds the placeholder.
36. The waiter downloads only changes. Run two dream turns, where the second turn changes one
    output file only. Then the second turn adds `down` lines to `manifest` for that file only. The
    check excludes the `down` lines of pending notes, because the same download mirrors them
    (section 5.12, coordinator's call).
37. The monthly cap stops new work. Set `monthly-cap-usd` in `config` below the month total in
    `ledger`, and run one `Stop` hook and one dream trigger. Then the event list of each job session
    holds no new `user.message`, and `log` holds the cap reason. Set the month of `ledger` to the
    previous month, and run one `Stop` hook. Then the job session gets one new `user.message`.
38. The ledger counts each turn one time. Run two scribe turns. Then the month total in `ledger`
    grew by the growth of the session `usage.list_cost` over the two turns, within one cent.
39. The redaction replaces secret-like strings. Append a transcript line that holds a string with
    the prefix `sk-ant-`, a string with the prefix `ghp_`, a string with the prefix `AKIA` and a
    `-----BEGIN ... PRIVATE KEY-----` block, and run the redaction step of the sender on it. Then
    the output holds `[REDACTED]` four times, and it holds none of the four strings. The sender
    uploads the part.
40. A job cannot turn the redaction off. A job file with the key `redaction: false` fails
    `job-verify`. The next upload of that job still holds `[REDACTED]` in place of a test secret.
41. A session at its budget pauses and resumes. Give a test session a small budget, and run scribe
    turns until `budget_reached`. Then `sessions` holds the state `paused`, and a further `Stop`
    hook adds no `up` line to `manifest`. Run the budget reset step. Then the same session ID gets
    the next `user.message`, and the progress report of that turn covers the transcript lines of
    the paused period.
42. A failed turn loses no content. Interrupt a scribe turn with `user.interrupt`, append one
    transcript line, and run one scribe turn. Then the progress report of the second turn covers
    the lines of the interrupted turn and the new line.
43. The advance check warns. Make a test scribe helper that never updates the progress file, and
    run one scribe turn with new transcript bytes. Then `log` holds the advance warning.
44. The progress file survives a rotation. Run one scribe turn, then rotate the session. Then the
    new session holds the local copy `progress/<job>/.cursor` as an upload, and the first progress
    report of the new session is not smaller than the last report of the old session.
45. `job-verify` reports template drift. Set `template: daily-journal@v1` in a copy, with a
    template at `v2`. Then the output of `job-verify` holds a reminder with the changes of `v2`,
    and the copy is unchanged.
46. Untracked job files take the ask path. In a project where no repository tracks
    `.claude/cc-session-scribe/`, apply a job, edit one cloud file of it, and run one `Stop` hook.
    Then the hook output holds the apply message, and the `version` in `assets` is unchanged. After
    the yes, `assets` holds the new hash with the state `applied` and the source `disk`.
47. The on-demand command starts a phase early. Run `cc-session-scribe send <job> dream "test note"`
    outside the dream schedule. Then the event list holds one dream `user.message` whose header
    holds `test note`. Run `cc-session-scribe send <job> review`. Then the command fails, and the
    event list holds no new `user.message`.
48. The templates use `always_allow` and no web tools. For each template, the toolset entry of each
    cloud `agent.md` has `permission_policy: always_allow`, and no `agent.md` turns on
    `web_search` or `web_fetch`.
