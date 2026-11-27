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
`anthropic-cli.md`, `managed-agents-onboarding-from-url.md` §4. The citations use the short names
`overview`, `core`, `environments`, `events`, `memory`, `multiagent`, `cli` and `onboarding §4`.

## Terms

| Term | Meaning in this plan |
|---|---|
| project | One git repository, identified by its main repository root (section 5.3) |
| job | One unit of work that the user defines, for example `daily-journal` |
| job pair | One (project × job) combination |
| job session | The one always-on Managed Agents session of a job pair |
| cloud agent | The Managed Agents agent objects of a job pair: one lead agent and its helper agents |
| lead agent | The agent that the job session runs. It is a thin router, and it does no job work itself |
| helper agent | An agent in the roster of the lead agent. The scribe helper and the dream helper are the two required helpers |
| helper thread | The session thread in which one helper agent runs |
| local job file | `<repo>/.claude/agents/<job>.md`: a local Claude Code subagent plus the job config |
| cloud job dir | `<repo>/.claude/cc-session-scribe/agents/<job>/`: the cloud agent files in `ant apply` format |
| render copy | A temporary per-project copy of the files of a global job, with the ID of that project (section 5.4) |
| verification spike | The VM test run that checks the load-bearing TV items before any build phase (section 9.1) |
| sender | The background bash process that uploads files and sends one message |
| waiter | The background bash process that waits for the job session to go idle and collects the result |
| sweep | The periodic local process that collects each result that a waiter did not collect |
| write-back | The copy of cloud output to a local path that the job declares |
| pending note | A scribe note that no dream turn processed yet |
| deny list | The path patterns that the framework never uploads |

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
6. The framework manages the cloud agent config with `ant apply` (Lei's decision).
7. A git worktree maps to its main repository, which fixes the 3ST-15 defect (Lei's decision).
8. A session budget caps the spend of each session (Lei's decision).
9. The scribe phase and the dream phase each run on their own helper agent, with their own prompt
   and their own model (Lei's decision, option B, section 4.8).
10. The new system starts from zero, with no dual run and no migration (Lei's decision,
    section 4.9).

### Non-goals

- A self-hosted sandbox. The cloud environment runs the tools.
- Managed Agents memory stores (section 4.4).
- Managed Agents scheduled deployments (section 4.6).
- A migration of the old system: no old store, no old state files and no registered
  `~/.claude/agents/` jobs move into the new system (Lei's decision, section 4.9). The first session
  of a job pair holds only the current repository and transcripts.
- The removal of the old artifacts. It needs an explicit request of Lei (Lei's decision).
- A change to the analysis of any job. The example templates keep their workflows.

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

### 3.2 Local constraints

- The glue runs on macOS bash 3.2, with BSD-safe forms and `mkdir` locks.
- The test VM runs Linux (Ubuntu 24.04, aarch64). The glue must also run there. Section 9 lists the
  platform items.
- The `Stop` hook returns in less than 100 ms.
- This repository is public. No document or committed file holds an agent ID, a session ID, a
  workspace ID or a key.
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
Section 8.1 holds this as an open question.

### 4.3 Session grain

| Option | For | Against |
|---|---|---|
| One session for each job pair | One context for scribe and dream. Jobs stay independent | Several Claude Code sessions of one project share one job session |
| One session for each project | Fewer sessions | Couples jobs, which the principles forbid |
| One session for each Claude Code session × job | The current scribe grain | Many cold sessions. A dream turn has no scribe context. More uploads |

Picked: one session for each job pair (Lei's decision, "reading 2"). Scribe turns and dream turns are
messages to the same session. Under option B of section 4.8, the two phases run in two different
helper threads of that session. They share the container and the filesystem, but not the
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

- The lead agent is a thin router. It reads the phase in the message header and sends the task to
  the matching helper with `send_to_agent` (`multiagent`). It does no job work itself.
- The scribe helper and the dream helper each have their own `model`, `system` and `tools`.
- The model of each role is in its own `agent.md`. The template default models are open
  (section 8.1, question 13).

### 4.9 Cutover

- **Dual run.** The old system and the new system run side by side for a time.
- **Migration.** The old store, the old state and the registered `~/.claude/agents/` jobs move into
  the new system.
- **Start over.** The new system starts from zero.

Picked: start over (Lei's decision). Reason: the old system is paused, and it stopped a long time
ago. No dual run occurs. The old store, the old state and the registered `~/.claude/agents/` jobs do
not move into the new system. The removal of the old artifacts is out of scope, and it needs an
explicit request of Lei.

## 5. The design

### 5.1 Overview

```
Claude Code session (project P, any worktree)
  Stop hook ─► hook.sh: gate, cut segment, advance cursor, fork sender, exit
                 sender ─► upload changed files ─► add resources ─► send user.message ─► fork waiter
                                                                         │
                                       Managed Agents job session (P × job) queues and runs
                                         lead agent (router) ─► scribe helper thread
                                                             └► dream helper thread
                                                                         │
                 waiter ─► wait for idle ─► read sentinel ─► download outputs ─► write-back ─► progress
scheduler (dream schedule) ─► dream-trigger.sh ─► send dream user.message to the same job session
scheduler (every 10 min)   ─► sweep.sh ─► collect what no waiter collected
user ─► cc-session-scribe apply ─► show the ant apply plan ─► apply after a yes ─► mark rotation
```

The scheduler is launchd on macOS, and cron or a systemd timer on the Linux VM (section 9.3).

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
        agent.md                        # lead agent: the thin router, with the multiagent roster
        environment.yaml                # cloud environment of this job pair
        scribe/agent.md                 # scribe helper: own model, prompt and tools
        dream/agent.md                  # dream helper: own model, prompt and tools
        <helper>/agent.md               # optional extra helper of the job (section 8.1, question 14)
```

Each `agent.md` holds its frontmatter config and, in its body, its system prompt. The lead lists
each helper by relative path in `multiagent.subagents.predefined_agents` (`onboarding §4`). A
global job has the same files under `~/.claude/agents/<job>.md` and
`~/.claude/cc-session-scribe/agents/<job>/`. These global files are a template only (section 5.4).

Template mapping (each current example to the new files):

| Current example file | New local job file | New cloud job dir |
|---|---|---|
| `daily-journal.md` (one file, both phases) | the job config | lead, plus the scribe part as `scribe/agent.md` and the dream part as `dream/agent.md` |
| `doc-updater/main.md` | the job config | lead `agent.md` |
| `doc-updater/scribe.md`, `doc-updater/dream.md` | none | `scribe/agent.md`, `dream/agent.md` |
| `insight-observer/main.md` | the job config | lead `agent.md` |
| `insight-observer/scribe.md`, `insight-observer/dream.md` | none | `scribe/agent.md`, `dream/agent.md` |
| `insight-observer/reviewer.md` | none | open: section 8.1, question 14 |

The examples live under `skills/job-author/examples/`.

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
  projects                              # TSV: project-id  main-root  last-seen
  <project-id>/
    claude-lock.json                    # ant apply --lock-file: agent and environment IDs
    render/<job>/                       # render copy of a global job for this project (section 5.4)
    sessions                            # TSV: job  session-id  agent-versions  created  state  resources  threads
    uploads                             # TSV: session-id  local-path  hash  mount-path  file-id
    cursors                             # TSV: cc-session  job  cursor  last-run
    units                               # TSV: job  last_wrote_ts
    watermarks                          # TSV: job  committed_through  last_run  status
    events                              # TSV: job  last-collected-event-id
    pending/<job>/                      # local mirror of pending notes
```

The lock file lives outside the repository because it holds the own agent IDs of the user, and
this repository is public (Lei's decision). A lost lock file makes `ant apply` create duplicate
agents (`cli`). Section 5.17 gives the orphan report.

### 5.3 Project identity

The project ID is the Claude Code encoding of the main repository root (Lei's decision):

1. Run `git rev-parse --path-format=absolute --git-common-dir` in the cwd of the hook.
2. Take the parent directory of the result. This is the main repository root, also from a worktree.
3. Replace each `/` and each `.` with `-`.

Example: `/Users/<user>/wip/cc-session-scribe` becomes `-Users-<user>-wip-cc-session-scribe`. The
worktree `/Users/<user>/wip/cc-session-scribe.worktrees/x` maps to the same project ID. Its own
transcript directory, `-Users-<user>-wip-cc-session-scribe-worktrees-x`, is part of the project
sync (section 5.7). A cwd outside a git repository uses the cwd itself as the root.

The authoritative copy of the job files is the copy in the main repository root (coordinator's
call). The framework never reads or applies the job files of a worktree or of a different branch.
This rule covers the local job file and the cloud job dir. A hook in a worktree reads the job set
of the main repository root.

### 5.4 Install and merge rules

- The install unit is the project (Lei's decision). The plugin is enabled at project scope in
  `<repo>/.claude/settings.json` (TV-15).
- A job install copies the template files: the local job file, the cloud job dir and its helpers
  (coordinator's call). The copy step writes the project ID into the `name` and the `metadata` of
  each cloud `agent.md`. So each job pair is its own cloud agent (Lei's decision).
- A global install into `~/.claude` is possible, but not recommended.
- When a global install and a project install both exist:
  1. The effective job set is the union of the two sets.
  2. For a job in both sets, the project entry wins.
  3. A project disables a global job with a line in `.claude/cc-session-scribe/disabled-jobs`
     (proposal for Lei).
  4. `job-verify` reports a warning for each job that both sets hold.
- A global job is a template. The framework never applies the global files directly
  (coordinator's call). For each project that uses a global job, the framework does these steps:
  1. Copy the global local job file and the global cloud job dir to
     `~/.cc-session-scribe/<project-id>/render/<job>/`.
  2. Write the project ID into the `name` and the `metadata` of each cloud `agent.md` in the copy.
  3. Apply the render copy with the lock file of that project (section 5.17).

  So a global job also gets one cloud agent for each project. The render copy is temporary. The
  framework creates it again for each `cc-session-scribe apply`.
- Dispatch must be idempotent (coordinator's call). A hook that runs two times sends each
  (session segment, job) one time only. The cursor gives this property: the second hook finds the
  cursor at the segment end and has nothing to send. A plugin that is enabled at two scopes likely
  loads one time (TV-1).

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
| `allow-bash` | removed | The cloud sandbox has its own `bash`. Section 5.14 gives the new opt-ins |
| `dirs` | removed | `sync` and `write-back` replace it |
| `scope` | open | Section 8.1, question 1 |

The local subagent body tells it to run one framework command and report the result:
`cc-session-scribe send <job> "<request>"`. How the subagent finds that command is TV-16.

Cloud `agent.md` frontmatter holds only Managed Agents fields: `name`, `description`, `model`,
`tools` (`agent_toolset_20260401` with its `permission_policy`, and `web_search` and `web_fetch`
off) and `metadata`. The lead `agent.md` also holds the `multiagent` block. A helper `agent.md`
never holds `multiagent`, because a roster agent with its own `multiagent` fails the create
(`multiagent`). The environment file holds `config: {type: cloud, networking: {type: limited}}`
with no `allowed_hosts`, unless the job opts in (section 5.14).

The `multiagent` block of the lead (Lei's decision for the roster, `multiagent` for the field
names):

```yaml
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents: [./scribe/agent.md, ./dream/agent.md]   # relative paths, ant 1.40.0 or later
    inline_agents: {type: disabled}                             # only the listed helpers
  workflows: {type: disabled}                                   # proposal for Lei (cost)
```

- `inline_agents: {type: disabled}` keeps the lead to the listed helpers. Without it, the lead can
  define its own agents, and they run on the model of the lead (`multiagent`).
- `workflows` is on by default (`multiagent`). The plan turns it off, because the reason for
  option B is cost and a workflow run starts many agents (proposal for Lei).
- The exact form of a relative path in `predefined_agents` is TV-23.

The bodies:

- **Lead.** The routing rules only. Read the phase in the header. Send the scribe task to the
  scribe helper, and the dream task to the dream helper. Send each follow-up to the helper thread of
  the earlier turns, so that the session does not reach 25 child threads (TV-24). Put the task, the
  mount paths and the output paths in each task, because a helper sees none of the conversation of
  the lead (`multiagent`). End the final message with the sentinel line of the helper, unchanged.
- **Scribe helper and dream helper.** The job workflow of that phase, with cloud paths.

### 5.6 Session lifecycle

0. **Check.** Before each create and each send, the sender checks the agent config of the job pair.
   When the lock file is missing, or a local `agent.md` differs from the applied version, the
   sender skips the job, writes the reason to the log and reports a warning (coordinator's call).
   The sender never runs `ant apply` (section 5.17). How the sender detects a difference is TV-2.
1. **Create.** The sender creates the job session when the `sessions` file holds no live session
   for the job pair. The create call names the lead agent ID from the lock file and the environment
   ID. It also sets a budget from `session-budget-usd`, the snapshot resources (section 5.7) and the
   title `<project-id>/<job>`. The roster comes from the config of the lead, so the create call
   needs nothing for the helpers (`multiagent`).
2. **Reuse.** Each later scribe message and dream message goes to the same session.
3. **Rotate.** The framework creates a new session and stops the use of the old one in these cases:
   - A compaction is due and no client trigger for compaction exists (section 5.13).
   - The resource count of the session nears 999.
   - The child thread count of the session nears 25 (`multiagent`). The framework never archives a
     thread to make space (proposal for Lei).
   - `cc-session-scribe apply` finds a version change of the lead or of a helper (coordinator's
     call). A session keeps its pinned version (`overview`, `multiagent`), so a contract change
     reaches the work only through a new session. How a helper change reaches the roster of the
     lead is TV-25.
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
   uses the main repository root (proposal for Lei).
2. **The Claude Code data of the project**: all transcripts and memory under
   `~/.claude/projects/<dir>/`. This covers the main root and each worktree of `git worktree list`.
3. **Each extra path in `sync`**, and nothing else.

Rules:

- The first upload of a session is a snapshot: one bundle, one archive of the Claude Code data,
  and one archive for each extra path. Archives keep the file count far below 999.
- Each later turn uploads only what changed. That is one delta archive and, after a new commit,
  one incremental bundle. The delta archive holds the new transcript lines, the changed memory
  files and the changed extra files.
  The `uploads` file holds the hash of each uploaded file, so an unchanged file never uploads again.
- Each upload gets a new mount path under `/mnt/session/uploads/`, for example `delta/<seq>.tar`.
  Uploads are read-only (`environments`), so the agent unpacks them into `/workspace/`.
- **The deny list** applies before each upload, and no job key can lift it (coordinator's call,
  per the Safety principle). The base list is `.env*`, `*.pem`, `*.key`, `credentials*`, `id_rsa*`
  and `*.p12`. A job can add patterns, but it cannot remove one.
  - For a file or an archive, the sender leaves out each path that matches.
  - For a bundle, a path filter is not possible. The sender lists each path in the reachable
    history (`git log --all --name-only --format=`). When one path matches, the sender refuses
    the bundle and writes the reason to the log. Section 8.1, question 6, holds this.
  - The deny list matches paths only. It does not find a secret inside a transcript line.

### 5.8 Flow of a scribe turn

1. The `Stop` hook runs `hook.sh` in the cwd of the Claude Code session.
2. `hook.sh` reads the project ID (section 5.3) and the effective job set (section 5.4).
3. For each job, `hook.sh` applies the `scribe-cadence` gate on the `(cc-session, job)` cursor. A
   skip runs nothing.
4. For each due job, under the `mkdir` lock of the pair, `hook.sh` cuts the segment `[a, b]` and
   advances the cursor to `b` at dispatch. The cursor stays lossy by design.
5. `hook.sh` forks one sender for each due job and exits 0.
6. The sender checks the agent config, then creates or reuses the job session (section 5.6).
7. The sender uploads the changed files and adds them as resources of the session (TV-4).
8. The sender sends one `user.message`. Its header holds the phase `scribe`, the Claude Code session
   ID, the segment bounds, the new mount paths, the date and `now`. All volatile content stays in
   this message.
9. The lead agent sends the task to the scribe helper thread. The scribe helper writes its notes,
   and the lead ends its final message with the sentinel line of the helper (section 5.5).
10. The sender runs a waiter for the job pair when no waiter for that pair runs, and exits.

Several Claude Code sessions of one project send to the same job session. The server queues the
messages and processes them in order (`core`, `events`). No local lock blocks a later turn, so the
`DROPPED` path of the current design is no longer necessary.

### 5.9 Flow of a dream turn

1. The scheduler (section 9.3) runs `dream-trigger.sh` on its interval. The interval fires after a
   wake, so a missed slot runs late.
2. For each project in `projects`, and each effective job with a due `dream-schedule`, the trigger
   reads `units` and `watermarks`. The job pair is due when `last_wrote_ts` exceeds
   `committed_through`.
3. The trigger runs the same agent config check as the sender (section 5.6, step 0). On a failed
   check, it skips the job pair, writes the reason to the log and reports a warning.
4. When the job session is new, the sender uploads the local pending notes of the job (section 5.12).
5. The sender sends one dream `user.message`. Its header holds the phase `dream`, `since_epoch`
   (the watermark) and the list of pending note paths.
6. The lead agent sends the task to the dream helper thread, and relays the sentinel line.
7. The waiter collects the result. On a `DREAM_RESULT` success, it runs the write-back, advances
   `committed_through` and handles the pending notes (section 5.12).
8. When `compact-after-dream: true`, the waiter runs the compaction step (section 5.13).

The dream turn runs in the same session and the same container as the scribe turns, but in a
different helper thread. The dream helper does not see the conversation of the scribe helper
(`multiagent`). It reads the scribe output from the shared filesystem, for example
`/mnt/session/outputs/pending/`. A scribe message that arrives during a dream turn waits in the
server queue, not on the Mac.

### 5.10 Waiter and sweep

The waiter is bash plus `ant`. It is never a `claude` process (Lei's decision, option B).

1. Take the `mkdir` lock of the job pair. When a live waiter holds it, exit.
2. Open the event stream, then read the event list, and merge the two by event ID (`events`).
3. On a tool call that waits for confirmation (`requires_action`), send a deny
   `user.tool_confirmation`. No human answers in unattended use. A call of a helper thread is
   cross-posted to the primary thread. The deny names only its `tool_use_id` (`multiagent`).
4. On `session.status_idle` with `end_turn`:
   1. Read the event list. Each `user.message` with a set `processed_at` is processed.
   2. Read the last `agent.message` of the primary thread (the lead), and match the sentinel on its
      last line: `SCRIBE_RESULT: wrote|noop` or `DREAM_RESULT: wrote|noop`. The lead relays the
      sentinel of the helper. Whether the relay is reliable is TV-26.
   3. List the outputs with `ant beta:files list --scope-id <session-id> --beta managed-agents-2026-04-01`.
      Retry one or two times, because the list can lag 1 to 3 seconds (`environments`).
   4. Download each new or changed file, and run the write-back (section 5.11).
   5. Update `events`, and touch `units` on a scribe `wrote`.
5. On `budget_reached`, write the class `over-budget` to the log and exit. Only a budget change of
   the user resumes the session (`core`).
6. On `session.error` or `terminated`, write the class `genuine-error` and mark the session for
   rotation.
7. Before exit, read the event list one more time. When a `user.message` has no `processed_at`,
   wait again. This closes the race with a sender that sent after step 4.
8. A loop-level wall clock bounds the wait (`events` warns that HTTP read timeouts are not wall
   clocks). At the hard cap, send `user.interrupt` and write the class `hang` or `over-budget`.

The server can process queued messages as one turn (`events`). So one sentinel can cover several
scribe messages (TV-12). The waiter keys progress on the processed event IDs, not on a count of
sentinels.

The sweep runs from the scheduler every 10 minutes (Lei's decision, option C). For each job pair
with no live waiter, it runs steps 2 to 7 one time. It collects what a waiter missed because of
sleep or a kill.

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
  ref (proposal for Lei).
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
2. The waiter mirrors them to `~/.cc-session-scribe/<project-id>/pending/<job>/`.
3. A dream turn processes the notes in the same session, and marks or removes each note in the cloud.
4. After a dream success, the waiter moves each local note that existed at dream dispatch to
   `pending/<job>/done/` (proposal for Lei). This uses the dispatch time only. It reads no note.
5. On a new session or a recycled container, the sender uploads the local pending notes again.

Whether the file list holds a note that the agent removed is TV-10.

Output opacity: the framework now moves job output bytes. It copies, mirrors and uploads them
again. It does not parse them and does not set their format. The `pending/` convention does name a
location for the output. Section 7 puts the judgment to Lei.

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
3. The sender creates a new session with the snapshot, the summary and the pending notes, and a
   first message that names the summary path.

With no client trigger, `compact-after-dream: true` means one session for each dream period.

### 5.14 Safety envelope

The envelope moves from the `claude` flags to the Managed Agents settings (Lei's decision):

| Current guard | New guard |
|---|---|
| `--disallowed-tools Bash` | `bash` runs inside the cloud container, which is the boundary |
| `--add-dir` write scope | The cloud writes only in its container. The waiter writes only to declared paths |
| `--permission-mode acceptEdits` | `permission_policy` on the toolset. The waiter denies each ask |
| No network rule | `limited` networking with no `allowed_hosts`. `web_search` and `web_fetch` off |
| `allow-bash` opt-in | Opt-ins: an `allowed_hosts` entry, web tools on, a `sync` path, a `write-back` target |
| No upload rule | The deny list, which no job can lift |

`job-verify` reads the local job file and the cloud job dir. It flags each opt-in loudly, and it
rejects a job that removes a deny-list pattern.

The data now leaves the Mac. The repository, all transcripts and the memory of the project go to
Anthropic (Lei's decision). Section 7 lists this under the scope test.

### 5.15 Cost control

- Each job session carries a budget from `session-budget-usd` (Lei's decision). The budget is
  create-only (`core`), so the sender sets it on each new session.
- The budget caps one session only. A rotation creates a new session with a new budget, so the
  budget does not cap the monthly spend. Section 8.1, question 4, holds this.
- A budget cannot cover a model with no list price. A budgeted create for such a model gets a 400
  (`core`).
- **Model for each role** (Lei's decision, option B). Scribe turns run often, so the scribe helper
  can use a smaller, cheaper model. Dream turns run rarely, so the dream helper can use a larger
  model. The lead only routes, so it can use a small model. The exact template defaults are open
  (section 8.1, question 13).
- Each thread costs the rates of its own model (`multiagent`). The session budget is one shared cap
  across the lead and the helpers, not a cap for each thread. The session-level `usage.list_cost`
  is the total. The thread figures do not add up to it, because the session figure also holds the
  running time (`multiagent`).
- The router adds tokens to each turn: the header, one `send_to_agent` call, the report of the
  helper and the relayed sentinel. This overhead is the cost of option B.
- `workflows` and `inline_agents` stay off (section 5.5), so no turn starts agents that the
  template does not list (proposal for Lei).
- The budget amount in the API is in cents. A `max_list_cost.amount` of `"2000"` is $20.00
  (`multiagent`). The sender converts `session-budget-usd` to cents.
- **Test budget** (Lei's decision). All VM test sessions together use at most $20 of the monthly
  API credit. Each test session gets a session budget that fits inside the rest of the $20. The
  test runner adds the `usage.list_cost` of each finished test session, and it starts no test
  session when the rest is too small (section 9.2).

### 5.16 Failure recovery

| Failure | Recovery |
|---|---|
| The waiter dies (sleep, kill) | The sweep collects the result |
| The sender fails before the send | The segment is lost. The cursor stays lossy by design |
| The send gets a 400 at the budget | The segment is lost. The log holds `over-budget` |
| The session terminates | The next sender rotates the session and uploads the pending notes again |
| The container is recycled | The agent clones the bundle again from `/mnt/session/uploads/`. The sender uploads the pending notes again (TV-7) |
| A dream turn fails | `committed_through` stays. The next cycle sends the dream message again |
| The lock file is lost | The background processes skip the job pair, write the reason to the log and report a warning. A later `cc-session-scribe apply` creates duplicate agents. The orphan report lists them (section 5.17) |
| A local `agent.md` differs from the applied version | The background processes skip the job pair, write the reason to the log and report a warning. The user runs `cc-session-scribe apply` |
| The session nears 25 child threads | The framework rotates the session (section 5.6) |
| `ant apply` refuses after a Console edit | The framework reports it. It never adds `--force` (`cli`) |

### 5.17 Agent config with `ant apply`

**Owner** (coordinator's call). Only the framework command `cc-session-scribe apply` runs
`ant apply`. The background processes (the sender, the waiter, the sweep and the dream trigger)
never run `ant apply`. When the lock file is missing, or a local `agent.md` differs from the
applied version, they skip the job pair, write the reason to the log and report a warning.

`cc-session-scribe apply <job>` does these steps:

1. Find the source files. For a project job, use the files of the main repository root
   (section 5.3). For a global job, create the render copy first (section 5.4), and use the render
   copy.
2. Run a dry run on each cloud file by name, with the lock file of the project (TV-2). The lead
   names its helpers by relative path, and `ant apply` applies what a file references (`onboarding
   §4`). Whether the lead file alone is enough is TV-23.
   ```bash
   ant apply --dry-run --lock-file ~/.cc-session-scribe/<project-id>/claude-lock.json \
     <src>/agent.md <src>/scribe/agent.md <src>/dream/agent.md <src>/environment.yaml
   ```
   `<src>` is `.claude/cc-session-scribe/agents/<job>` in the main repository root, or
   `~/.cc-session-scribe/<project-id>/render/<job>` for a global job.
3. Report the plan to the user. Run again with `--yes` only after the user says yes (`cli`).
4. Read the agent IDs and the versions of the lead and the helpers from the lock file. The sender
   uses them for new sessions.
5. When a version of the lead or of a helper changed, mark the live session of the job pair for
   rotation (section 5.6).
6. **Orphan report.** List the agents with `ant beta:agents list`, and match the `metadata` keys of
   the job pair. The report covers the lead and each helper, and the agents of the render copies of
   global jobs. Report each agent of the job pair whose ID the lock file does not hold. The orphan
   report never archives an agent.

## 6. Comparison: current design and new design

| Dimension | Current design | New design |
|---|---|---|
| Transport | Local `claude -p --resume`, stream-json on stdout | Managed Agents API through `ant`: send, stream, list, download |
| Where the worker runs | Local child process on the Mac | Anthropic orchestration plus a cloud container |
| Billing | Claude subscription | API tokens plus $0.08 for each active hour, from the monthly credit |
| Job definition location and format | `~/.claude/agents/<job>.md` or `<job>/main.md` plus role files, Claude Code agent format | Local job file in `<repo>/.claude/agents/`, plus a cloud job dir in `ant apply` format: a lead router, a scribe helper and a dream helper |
| Install scope | User scope, one job set for all projects | Project scope. Global is possible, with union and project-wins rules |
| Project identity | Resolved cwd. A worktree is a separate project (3ST-15) | Encoded main repository root. A worktree maps to its main repository |
| Session lifetime | One warm session for each Claude Code session × job. Dream is cold | One always-on session for each job pair, rotated when needed |
| Scribe input | A diff in the prompt, capped at `SS_DIFF_CAP` | Uploaded files (bundle, transcripts, memory, declared paths). The message names the segment |
| Store | `~/.cc-session-scribe/store/<project>`, written by the worker | Cloud outputs dir, plus a local pending mirror and declared write-back targets |
| Dream trigger | launchd runs `dream-trigger.sh`, which runs a cold worker | The scheduler (launchd, cron or a systemd timer) runs `dream-trigger.sh`, which sends a message to the job session |
| Write-back | The worker writes local files directly | The waiter copies files or fetches a git bundle into a dedicated branch |
| Safety envelope | `--add-dir`, `--disallowed-tools`, `--permission-mode`, `allow-bash` | Container boundary, toolset policy, `limited` networking, deny list, declared write-back |
| Cost control | `scribe-cadence` and the hard caps | `scribe-cadence`, a model for each role, the session budget and the wall-clock cap of the waiter |
| Concurrency and queue block | Local processes, a turn lock and `DROPPED` sends. Dream runs one job at a time | The server queues the messages. No local process waits on a model |
| Failure recovery | Outcome classes and class-gated retry of the local process | The waiter classifies by session events. The sweep collects. Rotation recovers a dead session |
| What the principles say | The design conforms | Several principles need a decision of Lei (section 7) |

## 7. Principle impact

Each item quotes `docs/principles.md`. Each change is a proposal for Lei. The plan decides no
principle wording.

1. **Prime directive.** "The framework provides and runs the pipeline. The work inside it — the
   workflow — and every detail are the user's." Kept. The job workflow stays in the files of the
   user. The framework adds glue only.

2. **The two pipelines.** "Two pipelines. In both, the middle step ("user process") is the user's,
   expressed as a job-agent. The framework owns only the arrows: trigger, gate, dispatch, persist."
   Two changes touch this:
   - The on-demand `cc-session-scribe send` path is a request from the user to the job session.
     It can count as a third trigger. Proposal for Lei: decide whether it is a third pipeline or a
     manual trigger of the existing two.
   - Write-back, mirror and rotation extend "persist" from progress markers to output bytes.

3. **The four provisions.** "1. Job structure + example jobs … 2. Frontmatter API … 3. Job creation /
   verification skill … 4. Hooks + scripts". The job structure now spans a local job file, a cloud
   job dir and a cloud agent object. The examples become templates that the install copies. The
   verification skill also reads the cloud files and runs the orphan report. The scripts add a
   sender, a waiter, a sweep, a `send` command and an `apply` command. Proposal for Lei: decide whether these fit
   provisions 1, 3 and 4, or name the growth.

4. **The test: user-ownable detail.** "puts user-ownable detail into the framework". The deny list
   and the `pending/` convention are framework detail. The deny list is a safety rule. The
   `pending/` path is a location convention.

5. **The test: permission or read scope.** "grants the framework broader permission or read scope
   than the work requires". The sync sends all branches, all transcripts and all memory of the
   project to the cloud, whatever the job reads. Proposal for Lei: accept the broad sync as the cost
   of reason 1, or let each job narrow the sync.

6. **The test: jobs stay independent.** "couples jobs to each other — jobs must stay independent".
   Kept. Each job pair has its own agent, environment, session and budget.

7. **The test: user process.** "makes the user process anything other than a job-agent the user
   fully owns". The user owns the files. The running object is a versioned agent in the API,
   and its ID lives in a lock file outside the repository. Proposal for Lei: decide whether "fully
   owns" covers an API object that the files define.

8. **Safety principle.** "Safety guarantees are enforced by the framework's glue and the
   permission/tools model — never by instructions in a job's text … a user may lift it only by an
   explicit, declarative, `job-verify`-flagged opt-in (e.g. `allow-bash`)". The structure holds:
   the container, the toolset policy, the networking and the deny list are structural, and each
   opt-in is declarative. The example `allow-bash` no longer applies. Proposal for Lei: replace the
   example with the new opt-ins, and add "a job can never lift the deny list".

9. **Output-opacity principle.** "The framework is blind to a job's output. It never knows, reads,
   parses, or dictates where or what scribe and dream write". The new design copies, mirrors and
   uploads output bytes, and it names the `pending/` location. It still parses nothing. The plan
   leaves the judgment to Lei. Options:
   - (a) Amend the principle to allow a byte copy to a declared path.
   - (b) Make the job declare the pending location too.
   - (c) Find a design that moves no bytes.

Spec impact, for the builder. Each change passes the requirements gate of its spec.

- `core.md` intent 4: the persist step tracks only progress markers.
- `overview.md` intents 9, 11, 14, 15 and 19: the state dir, the store subtree grant, the drive
  primitive, warm resume and the turn lock.
- `scribe.md` intents 5, 6, 7, 17 and 19: one worker for each observed session, the delta resume,
  the scope, the cache prefix and no worker between turns.
- `dream.md` intent 10 (cold one-shot dream) and intent 16. Section 7.1 holds the approved change
  of intent 16.
- `job-agent.md` intents 5, 7, 14, 15, 16, 17, 18 and 20. They cover the layouts under
  `~/.claude/agents/`, the `Bash` clamp, the permission mode, the write targets outside `~/.claude`
  and the agent registration rule.
- `distribution.md` intent 5: the install moves to project scope.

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

1. **insight-observer scope.** It is cross-project (`scope: global`). Under project scoping, it must
   install globally or become one job for each project. Which one? Note: a global install also gets
   one cloud agent and one session for each project, through the render copy (section 5.4). So a
   global install does not give one cross-project session.
2. **Output opacity.** Section 7, item 9.
3. **On-demand path.** Section 7, item 2.
4. **Monthly spend.** A session budget does not cap the total over rotated sessions. Must the
   framework add a monthly guard from the summed `usage.list_cost`?
5. **Secrets inside transcripts.** The deny list matches paths only. Must the sender scan the
   transcript text for secrets before an upload?
6. **A deny-listed path in the git history.** The sender refuses the whole bundle. Is that the
   wanted behavior, or must the job get a narrower input?
7. **Permission policy.** `auto` can pause on an indeterminate call, and the waiter then denies it.
   `always_allow` never pauses. Which policy do the templates use?
8. **Sends at the budget.** A send to a session at its budget gets a 400, and the segment is lost.
   Is that loss acceptable?
9. **Template drift.** A fix to a template does not reach the copies. Must `job-verify` report the
   drift from the template?
10. **Committed job config.** The job files live in the project repository. For a public project,
    the job config becomes public. Is that acceptable?
11. **Disable mechanism.** Is `.claude/cc-session-scribe/disabled-jobs` the right form to disable a
    global job?
12. **VM credential and workspace.** Which API credential and which workspace do the VM test
    sessions use? Lei answers this at test-setup time. No key goes into the repository. The
    Keychain pattern of the dev Mac does not work on the VM (section 9.3).
13. **Template default models.** Which model does each role use in the three templates: the lead,
    the scribe helper and the dream helper? Lei decided that each role has its own model
    (section 4.8), but not which model.
14. **Extra helpers of a job.** Only one level of delegation exists (`multiagent`). So the dream
    helper cannot call a helper of its own, for example the insight-observer reviewer. Options:
    - (a) The reviewer becomes a third roster entry of the lead, and the lead chains the dream
      helper and the reviewer. The lead is then more than a thin router.
    - (b) The dream helper does the review itself.
    - (c) The reviewer runs as a separate dream step that the framework sends.
15. **Proposals of this revision.** Lei can accept or reverse each one:
    - `workflows` and `inline_agents` are off on the lead (section 5.5).
    - The framework rotates a session near 25 child threads, and never archives a thread
      (section 5.6).
    - The `sync-uncommitted` patch of a dream turn uses the main repository root (section 5.7).
16. **Old artifacts next to the new system.** The old system and the new system use the same state
    root, `~/.cc-session-scribe/`, with the same names `log` and `locks/`. The old registered jobs
    in `~/.claude/agents/` carry the `cc-session-scribe` key (section 9.4). Proposal for Lei:
    - Put the new state under a new subdirectory, for example `~/.cc-session-scribe/v2/`.
    - Treat a global job as valid only when its cloud job dir exists under
      `~/.claude/cc-session-scribe/agents/<job>/`. The framework skips each other global local job
      file and reports it.

### 8.2 To verify on the VM

| ID | Item |
|---|---|
| TV-1 | A plugin that is enabled at user scope and at project scope loads its `Stop` hook one time or two times |
| TV-2 | `ant apply --lock-file <path outside the repo>`: the form of the lock keys, and whether a run from a different cwd matches them. Also: how a background process detects that a local `agent.md` differs from the applied version (a hash in the lock file, or a hash that `cc-session-scribe apply` records) |
| TV-3 | The API or `ant apply` rejects an unknown frontmatter key in a cloud `agent.md` |
| TV-4 | `resources.add()` accepts a file resource on a live session, and the file appears in the container with no restart |
| TV-5 | A session can remove a resource, and a removed resource still counts against the 999-file limit or not |
| TV-6 | A new resource can use the mount path of a removed resource |
| TV-7 | The maximum idle time of a session, and the rule for a container recycle. What survives: `/workspace`, outputs, uploads |
| TV-8 | `usage.active_seconds` does not grow while the session is idle |
| TV-9 | A client can request a compaction or lower its threshold |
| TV-10 | The output file list: the subdirectory in the filename, the file ID after an overwrite, a removed file, a timestamp for incremental download |
| TV-11 | The cloud container has `git`, and `git clone` works from a read-only bundle under `/mnt/session/uploads/` |
| TV-12 | Queued messages that merge into one turn: the number of sentinels, and the mapping from `processed_at` to the turn |
| TV-13 | How `ant` sends the workspace ID on each call (a flag or an environment variable) |
| TV-14 | A bash 3.2 form of the event stream loop, and the behavior of `ant` when the stream breaks |
| TV-15 | The command that enables the plugin at project scope, and the `Stop` hook that results from it in `.claude/settings.json` |
| TV-16 | How the local subagent finds the `cc-session-scribe send` command (a plugin `bin/` dir, or a path) |
| TV-17 | `span.model_request_end` gives enough token data to compute the context fill for `compact-at`, for each thread |
| TV-18 | The session object holds its pinned agent version, and the versions of the helpers, for the rotation rule |
| TV-19 | Storage limits and retention of uploaded files and output files in the Files API |
| TV-20 | The rate of indeterminate asks under `auto` for `bash` and `git` in an unattended sandbox |
| TV-21 | `limited` networking with no `allowed_hosts` still lets the agent use `git` on local paths in the container |
| TV-22 | Each run of a scheduled deployment creates a new session |
| TV-23 | The org accepts `multiagent_20261001` with the `managed-agents-2026-04-01` header. `ant` 1.40.0 or later resolves the relative helper paths of the lead when the framework names the files and passes `--lock-file`. Whether the lead file alone applies its helpers |
| TV-24 | The lead sends each scribe task to the same scribe helper thread across turns, so the child thread count stays low. The helper threads survive an idle period and a container recycle |
| TV-25 | After a change of a helper file only, `ant apply` gives the lead a roster that points to the new helper version, or the lead needs a new version too |
| TV-26 | The lead relays the sentinel line of the helper unchanged as the last line of its final `agent.message`. The fallback is the `agent.thread_message_received` event of the helper report on the primary stream |

## 9. What is left to the builder

The builder decides these items inside the design. Each choice must agree with sections 5 and 7.

- The exact TSV columns of the new state files. No migration from the old files exists
  (section 4.9).
- The names of the new scripts (sender, waiter, sweep, `send`, `apply`) and the split of `lib.sh`.
- The archive format and the naming of the delta files.
- The resource count that causes a rotation, below 999, and the child thread count that causes a
  rotation, below 25.
- The wall-clock cap of the waiter and the sweep interval.
- The text of the scribe header and the dream header.
- The scheduler units for the dream trigger and the sweep, behind the abstraction of section 9.3.
- The rewrite of the three templates into the new form: a local job file, plus a cloud job dir with
  a lead `agent.md`, `scribe/agent.md`, `dream/agent.md` and `environment.yaml` (section 5.2).
- The routing prompt of the lead (section 5.5).
- The `job-verify` rules for the new keys, the opt-ins, the deny list and the roster.
- The cleanup command for rotated sessions, which runs only on an explicit request of the user.

The builder does not decide the items of section 8.1 or the principle changes of section 7. On a
failed check of the verification spike, the builder does not pick a fallback (section 9.1).

### 9.1 Verification spike (before any build phase)

Coordinator's call. Before any build phase, a verification spike runs on the VM. It checks each TV
item whose failure breaks the always-on session model.

1. Run these items:
   - TV-4: `resources.add()` on a live session.
   - TV-7: the container recycle and the idle limits.
   - TV-11: `git clone` from a read-only bundle.
   - TV-8, TV-21, TV-23 and TV-24. The coordinator named TV-4, TV-7 and TV-11. This plan adds these
     four items by the same test. The coordinator or Lei can change the list.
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
- **Credential and workspace.** The API credential and the workspace of the VM stay an open setup
  item for Lei at test-setup time (section 8.1, question 12). No key, no workspace ID and no agent
  ID or session ID goes into the repository.

### 9.3 Platform items

The dev Mac runs macOS. The test VM runs Linux. The glue must run on both.

- **Scheduler abstraction.** The dream trigger and the sweep run from a scheduler. Put the scheduler
  behind a small abstraction:
  - macOS: launchd.
  - Linux VM: cron or a systemd timer.

  The scripts call the abstraction, and they never call `launchctl` directly.
- **Credential pattern.** The Keychain credential pattern (`security ...` in the env file) works
  only on macOS. The VM needs a different pattern (section 9.2).
- **Shell forms.** Keep the bash 3.2 forms and the `mkdir` locks. Use only forms that work with the
  BSD tools of macOS and the GNU tools of Linux, for example for `stat`, `date` and `sed -i`.

### 9.4 Cutover

Lei's decision: start over (section 4.9).

- The new system starts from zero. It reads no old store, no old state file and no registered
  `~/.claude/agents/` job of the old system.
- The new system never changes or removes an old artifact. The removal of the old artifacts needs
  an explicit request of Lei.
- The old state root is also `~/.cc-session-scribe/` (`cursors`, `watermarks`, `units`, `store/`,
  `log`, `locks/`). The new layout of section 5.2 uses the same names in the same root. Section 8.1,
  question 16, holds this.
- The old registered jobs in `~/.claude/agents/` carry the `cc-session-scribe` key, which the new
  local job file keeps. So the new system could read an old job as a global job. Section 8.1,
  question 16, holds this.

### 9.5 Acceptance tests

Run each test on the VM. Each test is pass or fail.

1. A `Stop` hook in a project with two due jobs exits 0 in less than 100 ms:
   `time bash scripts/hook.sh < stop-event.json` prints less than 0.1 s real time.
2. No `claude` process runs during a scribe turn: `pgrep -f 'claude -p'` prints nothing while a
   job session is `running`.
3. A second `Stop` hook for the same segment sends no second message: the event list of the job
   session holds one `user.message` for the segment.
4. A hook in a linked worktree uses the project ID of the main repository. The `sessions` file of
   that project ID gets the send. No other project ID directory appears.
5. A file that matches the deny list never uploads: after a turn, `uploads` holds no path that
   matches `.env*`, `*.pem`, `*.key` or `credentials*`.
6. A daily-journal dream writes back into the gitignored target:
   `ls <project-root>/daily-journal/<date>.md` succeeds, and `git status --porcelain` prints no tracked change.
7. A git-branch write-back leaves the working branch alone: `git -C <target> rev-parse HEAD` is the
   same before and after, and `git -C <target> branch --list 'scribe/*'` prints the job branch.
8. A killed waiter loses no result: after `kill <waiter-pid>` and one sweep, `events` holds the ID
   of the last processed message.
9. An agent version change rotates the session: after `cc-session-scribe apply` of a changed
   `scribe/agent.md` and a yes, the next send goes to a new session ID in `sessions`.
10. Each new session has a budget: `ant beta:sessions retrieve --session-id <id>` prints the
    `budget.max_list_cost` from `session-budget-usd`.
11. A failed dream keeps the watermark. After an interrupted dream turn, `committed_through` in
    `watermarks` has the old value. The next cycle sends the dream message again.
12. A removed lock file gives an orphan entry: the orphan report prints the agent ID that the old
    lock file held.
13. A background process never runs `ant apply`. Remove the lock file, and run one `Stop` hook.
    Then `log` holds a skip line for the job pair, the session has no new `user.message`, and
    the lock file stays absent.
14. Each role runs on its own model. The thread list of the session
    (`GET /v1/sessions/{sid}/threads`) shows the scribe helper thread with the `model` of
    `scribe/agent.md`, and the dream helper thread with the `model` of `dream/agent.md`.
15. The lead reuses the helper threads. After three scribe turns and one dream turn, the thread list
    holds one scribe helper thread and one dream helper thread.
16. A worktree copy is never applied. After a change of `agent.md` in a linked worktree only, the
    dry-run plan of `cc-session-scribe apply` shows no change.
17. A global job applies through its render copy.
    `ls ~/.cc-session-scribe/<project-id>/render/<job>/agent.md` succeeds, the `name` of the lead
    agent holds the project ID, and the orphan report covers that agent.
18. The test spend stays inside the test budget: the sum of the `usage.list_cost` of all VM test
    sessions is $20.00 or less.
