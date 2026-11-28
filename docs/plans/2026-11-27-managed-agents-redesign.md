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

- **Dn**: a decision in the decision log (appendix A). The log names who made it and why.
- **TV-n**: a fact to verify on the VM (section 8).

The Managed Agents facts come from the source files of the `claude-api` skill. The plan cites them
by short name: `overview`, `core`, `environments`, `events`, `memory`, `multiagent`, `tools`, `cli`
(`anthropic-cli.md`) and `onboarding §4` (`managed-agents-onboarding-from-url.md` §4).

## Terms

| Term | Meaning in this plan |
|---|---|
| project | One git repository, identified by its main repository root, or one worktree under `worktrees: separate` (section 2.4). `~/.claude` is also a project |
| job | One unit of work that the user defines, for example `daily-journal` |
| job dir | `<repo>/.claude/agents/<job>/`: all files of one job (section 2.2) |
| framework key | A key in the frontmatter of the lead `agent.md` that only the framework reads, for example `scribe-cadence` (section 4). The export removes each framework key before `ant apply` |
| export | The copy of the job files to a temporary directory before each apply. It writes the project ID, removes the framework keys and adds the skills and the services (section 3.4) |
| service | A third-party service that a job declares in `services`, for example Linear (section 3.12) |
| vault | The Managed Agents vault of a job pair. It holds the credentials of the services of the job |
| global job | A job of the `~/.claude` project. It observes the Claude Code sessions of all projects |
| job pair | One (project × job) combination. Each job pair has its own cloud pieces |
| job session | The one always-on Managed Agents session of a job pair |
| lead agent | The agent that the job session runs. It routes each message to the helpers that its prompt names. It does no job work itself |
| helper agent | An agent in the roster of the lead. The job sets which helpers exist |
| entry point | One of the two message kinds that the framework sends to the lead: a scribe message or a dream message |
| memory store | The Managed Agents memory store of a job pair. It holds the state that the agent keeps across sessions (section 2.3) |
| sender | The background bash process that uploads changed files and sends one message |
| waiter | The background bash process that waits for the job session to go idle, then collects |
| collect | Read the cost, download the new or changed outputs and run the write-back |
| write-back | The copy of cloud output to a local path or a git ref that the job declares |
| file lock | The short lock of one shared file, `ledger` or a `jobs` file. A writer holds it only around its read-modify-write of that file (section 2.1) |
| apply gate | The check in the `Stop` hook that compares the job files and the declared skills with the applied hashes (section 3.4) |
| schedule entry | One OS scheduler entry (launchd, cron or a systemd timer) that runs the sender for one job pair |
| verification spike | The VM test run that checks the load-bearing TV items before any build phase (section 8.2) |

## 1. Intent and why

Lei gave three reasons:

1. "I have free API credits." The org gets $200 of API credit each month, and unused credit
   expires.
2. "The local session always blocks queued processes." Workers that run locally on the Mac block the
   queue.
3. "Different projects can have different job-agents. Although they do a similar job, each project
   can have different requirements. That is why we make it a template, so that we can create
   different agents from it."

Lei's goal for this revision: the new structure must be extremely clear and simple.

The redesign moves each worker from a local `claude -p` process to a Claude Managed Agents session
in the cloud. The local side keeps the hook, the job config and a small amount of framework bash.
The install unit becomes the project. Each project gets its own copy of each job from a template.
The cloud platform does the work that the old local machinery did: it queues messages, reschedules
failed work, keeps the agent state and reports completion.

The design must never do these things (anti-goals):

- Run a local `claude` process for a turn.
- Share one session between two or more jobs.
- Let a job lift the deny list or turn the redaction off.
- Write a write-back result to a path or a git ref that the job does not declare.
- Archive or delete a session, an agent, an environment or a memory store without an explicit
  request of the user. Archive is permanent (`overview`, `core`, `memory`).

Out of scope: a self-hosted sandbox, scheduled deployments, a migration of the old system, a change
to the analysis of any job, a free-form request path to a job session, a check of the git history,
and any rule about the content of a job file (D1, D6, D10, D28, D31, D32).

## 2. The final structure

Each piece below has one responsibility and one reason that it cannot go.

### 2.1 Local tree

```
<plugin>/                                  # the cc-session-scribe plugin
  hooks/hooks.json                         # Stop hook → scripts/hook.sh
  scripts/hook.sh                          # apply gate, count cadence, fork sender
  scripts/send                             # the sender
  scripts/wait                             # the waiter
  scripts/apply                            # the apply program
  scripts/credential                       # cc-session-scribe credential set <job> <service>
  commands/run.md                          # /cc-session-scribe:run <job> scribe|dream [note]
  skills/job-author/                       # authoring + job-verify, with the 3 templates

~/.cc-session-scribe/                      # local state, never committed
  config                                   # global config: monthly-cap-usd (default 150)
  ledger                                   # TSV: month  project-id  job  cost
  log
  locks/                                   # sender lock and apply lock of each job pair,
                                           # file lock of ledger and of each jobs file
  <project-id>/
    claude-lock.json                       # ant apply --lock-file: IDs of all cloud pieces
    jobs                                   # TSV: one row for each job (see below)
    <job>/
      manifest                             # TSV: direction  path  size  hash  file-id
      dispatch/<cc-session-id>             # one integer: transcript line count at the last send
```

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| `hook.sh` | Runs the apply gate, applies a count-form `scribe-cadence` and forks the sender | The `Stop` hook is the only event that sees a Claude Code turn and a job file change |
| `send` | Runs the lazy housekeeping and the checks, uploads the changes, sends one message and forks the waiter | One send path serves the hook, the schedule entries and the on-demand command |
| `wait` | Waits for `session.status_idle`, then collects | Output files and cost exist only in the cloud until a local process reads them |
| `apply` | Exports the job files, recovers the cloud pieces after a lost lock file, runs `ant apply`, installs the schedule entries and reports orphans | `ant apply` is the only path that creates or changes a cloud piece |
| `credential` | Reads one secret from the Keychain or stdin and adds it to the vault of the job pair | A credential must never go into a file, and `ant apply` never manages a credential (`cli`) |
| `/cc-session-scribe:run` | Starts one of the two pipelines early, for one job | The user needs a way to start a phase outside its schedule |
| `job-author` skill | Helps the user write a job and runs `job-verify` | Principle provision 3 |
| schedule entries | Run `send` on the time-form `scribe-cadence` and on `dream-schedule` of one job pair | A time trigger needs a process that the OS starts when no Claude Code session runs |
| `config` | Holds the monthly total cap | The total cap has no job to hold it |
| `ledger` | Records the cost of each job pair for each month | The two monthly caps need the spend of the month, and the platform gives only a total for each session |
| `log` | Records each send, each collect, each raw session status and `stop_reason`, and each skip reason | The user and the builder need a record of what ran |
| `locks/` | Holds the three lock kinds (see below) | Two senders of one job pair must never write one manifest at the same time, and two writers must never write one shared file at the same time |
| `claude-lock.json` | Maps each job file to its cloud ID | Without it, `ant apply` creates a second copy of each piece (`cli`) |
| `jobs` | Holds the apply state and the session of each job | The apply gate and the sender need them on each turn |
| `manifest` | Records each upload and download of the job pair | The sender uploads only changes, and the waiter downloads only changes |
| `dispatch/` | Names each Claude Code session that the job observes, and records its transcript line count at the last send that a hook started | The count-form `scribe-cadence` needs a count from the last send, inside 100 ms. A send of a global job needs the list of the sessions to sync (D68) |

The `jobs` TSV has one row for each job of the project (D22):

| Column | Meaning |
|---|---|
| `job` | The job name |
| `job-hash` | The hash of the job files at the last apply or ask |
| `skill-hash` | The hash of the declared skills at the last apply |
| `state` | `applied`. `asked` when the gate asked the user and no apply followed. `needs-credential` when the apply succeeded and a declared credential is not set (section 3.12) |
| `session-id` | The live job session. Empty means "create a new session at the next send" |
| `last-cost` | The session-level `usage.list_cost` of the session in `session-id` at its last collect |

Rotation clears `session-id` and `last-cost` (section 3.6). The agent IDs, the versions and the
memory store ID stay in `claude-lock.json` only. The framework asks the API for each other fact,
for example the session status and the session budget. A job that needs the time of its last
dream keeps it in its own memory store state (D62).

The locks (D57). Each lock is a `mkdir` directory:

- **The sender lock** of a job pair. The sender, the waiter and the rotation step take it before
  they write the manifest (section 3.6). A sender that finds the lock held waits a short time, then
  exits. The next trigger sends the changes. A waiter that finds the lock held waits for it and
  never exits before its collect, because no other process collects its turn for it (coordinator's
  call, D81).
- **The apply lock** of a job pair. The background apply and the `apply` program take it. A sender
  that holds the sender lock and finds the apply lock held waits a short time. Then it removes the
  sender lock and exits, so that it never sends to a session of an old version.
- **The file lock** of each shared file: one for `ledger`, and one for each `jobs` file. A writer
  holds it only around its read-modify-write of that file. The writers of `jobs` are the hook (an
  `asked` row, a removed row), the apply (sections 3.4 and 3.6), the sender (a new `session-id`),
  the waiter (`last-cost`) and the `credential` script (section 3.12). The writers of `ledger` are
  the waiter and the rotation step. Each of them takes the file lock.

Lock order (D66). The apply holds the apply lock when its rotation step takes
the sender lock. A sender holds the sender lock when it checks the apply lock. The sender waits only
a short time for the apply lock, then removes its own lock, so these two never wait for ever. A
process that holds a file lock takes no other lock. A hook that finds a file lock held waits a short
time, then skips its write. The next hook runs the same check again.

The rotation step can hold the sender lock, and in the apply also the apply lock, for up to the
waiter bound of 30 minutes, while it waits for the current turn of the old session (D80). This
causes no deadlock:

- A sender that finds the sender lock held waits a short time, then exits.
- The waiter of the old session holds no lock while it waits for `session.status_idle`. When it
  then waits for the sender lock, it still holds no other lock.
- The rotation step holds no file lock while it waits.

Stale locks (coordinator's call, D67). Each lock directory holds a PID file of its holder. A process
that acquires any lock first reads that PID file. When the holder is not alive, the process removes
the lock directory, then takes the lock.

The hook creates a missing `dispatch` file, and a sender that the hook forked writes the new count
into it (section 3.1). Both use an atomic rename, so a `dispatch` file needs no lock. Each Claude
Code session has its own `dispatch` file in the dir of each job, so two hooks of different Claude
Code sessions never write the same file (D48).

Each job pair keeps its own manifest and uploads its own copy of each file (D43). No upload is
shared between the jobs of a project. So two jobs of one project upload the same transcript two
times. An upload costs no tokens, because tokens count only when the agent reads a file. Revisit
this choice when the uploads prove slow.

### 2.2 Per-job tree

```
<repo>/.claude/
  settings.json                            # enables the plugin at project scope (the Stop hook)
  agents/
    disabled-jobs                          # optional: one global job name per line
    <job>/
      agent.md                             # the lead: framework keys (section 4), cloud fields,
                                           # multiagent roster and routing prompt
      environment.yaml                     # the cloud environment of the job pair
      memory_store.yaml                    # the memory store of the job pair
      <helper>/agent.md                    # one dir for each helper, for example
                                           # scribe/, dream/, reviewer/
```

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| `agent.md` (lead) | Holds the framework keys in its frontmatter, next to its cloud fields. Maps the scribe message and the dream message to the helpers, in the order that the job wants | The framework needs the cadence, the schedule, the sync, the write-back, the budgets, the skills and the services (D45). The framework knows only the two entry points (D14) |
| `<helper>/agent.md` | Holds the prompt, the model and the tools of one role. Its frontmatter holds only cloud fields | Each role has its own prompt and its own model (D9) |
| `environment.yaml` | Sets the cloud container and its networking | A session needs an environment |
| `memory_store.yaml` | Defines the store that holds the agent state across sessions | The state must survive a session rotation (D4) |
| `disabled-jobs` | Lists each global job that this project does not want | A project needs a way to turn off a global job for itself (D27) |

Rules for the job dir (D27):

- A job is a job dir whose lead `agent.md` holds the `cc-session-scribe` key in its frontmatter
  (D45). The framework ignores each other directory. `job-verify` reports a directory that holds
  cloud job files, for example `environment.yaml`, but no lead `agent.md` with that key.
- No cloud `agent.md` has a `description` field. Claude Code registers a file in `.claude/agents/`
  only when it has `name` and `description`, so it skips each cloud file, also a lead with
  framework keys (TV-35).
- The export removes each framework key from the lead before `ant apply`, so the API never sees a
  framework key (D45).
- The lead prompt names which helper handles which message: scribe → the scribe helper, dream → the
  dream helper, and in insight-observer each dream proposal → the reviewer.
- The framework never passes a directory to `ant apply`, because `.claude/agents/` also holds the
  own agents of the user. It names each job file.
- A global job lives at `~/.claude/agents/<job>/`, in the `~/.claude` repository.
- A job dir holds no skill. The `skills` key of the lead names each declared skill (section 3.4.1).
- A job dir holds no `vault.yaml` and no credential. The export writes `vault.yaml` (section 3.12).
- What a user writes in a job file, and whether the user publishes it, is the business of the user
  (D32).

Template mapping. The templates live under `skills/job-author/examples/`:

| Template | Roster of the lead | Template default models (D34) |
|---|---|---|
| daily-journal | scribe, dream | lead Claude Haiku 5.5, scribe Claude Sonnet 5.5, dream Claude Opus 5.5 |
| doc-updater | scribe, dream | the same |
| insight-observer | scribe, dream, reviewer | the same, reviewer Claude Sonnet 5.5 |

The model IDs are `claude-haiku-5-5`, `claude-sonnet-5-5` and `claude-opus-5-5`. When TV-32
fails, the template lead becomes Claude Sonnet 5.5 (D9).

### 2.3 Cloud pieces

Each job pair has its own cloud pieces. `ant apply` creates the first six pieces from the exported
job files. The vault exists only when the job declares a service. The sender creates the session.

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| Lead agent | Routes each message to the helpers | The job sets its roster, and the framework knows only two entry points |
| Helper agents | Do the job work of one role each | Each role needs its own prompt and model |
| Environment | Sets a cloud container with `limited` networking | A session needs one |
| Memory store | Holds the pending notes, the cursor and the other state of the agent, mounted at `/mnt/memory/<store>/` | The state must survive a session rotation with no download and no upload again |
| Custom skills | Carry the declared skills to the helpers | A cloud agent cannot read the local skills |
| Vault | Holds the credentials of the services of the job, one vault for each job pair (D46) | A credential must never go into a file, a prompt or a message, and the sandbox must never see it |
| Job session | Runs the lead and the helper threads, and queues the messages | One context for each job pair, and the server queue replaces the local queue |
| Uploaded files | Give the agent the repository bundle, the transcripts and the declared sync paths, read-only under `/mnt/session/uploads/` | The agent has no other path to the local data |
| Output files | Carry each result that must land locally: a journal, a patch, a branch bundle, under `/mnt/session/outputs/` | The write-back has no other source |

Memory store facts (`memory`, `cli`):

- A memory store is a workspace-scoped set of text files. Each file is at most 100 KB, so the agent
  keeps many small notes.
- `ant apply` manages a memory store file, for example `memory_store.yaml`, and records its ID in
  the lock file (`cli`, TV-31).
- A memory store attaches only at session create, in `resources[]`. `resources.add()` does not
  accept it. Each new session of the job pair attaches the same store.
- The agent reads and writes the mount with its ordinary file tools. Each write persists to the
  store and makes an immutable memory version.
- A memory list gives the `content_sha256` of each memory. The framework uses only this hash
  (section 3.5).
- The memory store API uses the beta header `agent-memory-2026-07-22`, not
  `managed-agents-2026-04-01`. A request with both headers gets a 400. `ant` sends the correct
  header itself.
- The notes no longer appear on the local disk. A user who wants to read them downloads them with
  `ant beta:memory-stores:memories`.

The pending notes, the cursor and each other file in the store are the own files of the agent, for
example a dream summary or the time of the last dream, when a job keeps one. The job prompts set
their paths and their format inside the store. The framework never reads them (D21, D61, D62).

### 2.4 Project identity and job set

The project ID is the Claude Code encoding of a project root (D13). The job key `worktrees` sets
the root:

1. Run `git rev-parse --path-format=absolute --git-common-dir` in the cwd of the hook. The parent
   directory of the result is the main repository root.
2. Run `git rev-parse --show-toplevel`. The result is the worktree root.
3. Under `worktrees: merge` (the default), the project root is the main repository root.
4. Under `worktrees: separate`, the project root is the worktree root.
5. Replace each `/` and each `.` of the root with `-`.

A cwd outside a git repository uses the cwd as the root. Example: `/Users/<user>/wip/cc-session-scribe`
becomes `-Users-<user>-wip-cc-session-scribe`.

The authoritative copy of the job files (D13). The precedence rule of the third item is the
coordinator's call (D79):

- Under `merge`, the copy in the main repository root wins. The framework never reads or applies the
  copy of a worktree for that job.
- Under `separate`, each worktree uses its own job dir.
- The framework reads the `worktrees` key from the main root copy first. A job whose main-root copy
  says `merge`, or has no key, uses the main root copy. Each other job of a worktree uses the
  worktree copy when that copy says `separate`.

The job set of a Claude Code session (D12):

1. The jobs of the project of its cwd.
2. The global jobs, minus each name in `<repo>/.claude/agents/disabled-jobs`.
3. For a job name in both parts, the project job wins. `job-verify` reports a warning.

A global job is a job of the `~/.claude` project. All projects share its cloud pieces and its
session. Its results and its state belong to the `~/.claude` project. A job for the work of one
project, for example daily-journal, belongs in that project. A job that observes all projects, for
example insight-observer, belongs in `~/.claude`.

Each cloud `agent.md`, `environment.yaml` and `memory_store.yaml` holds a project-ID placeholder in
its `name` and its `metadata`. The export of each apply writes the project ID of the job pair in
place of the placeholder (D41). So one set of job files gives a correct name in the main
repository, in each worktree and in `~/.claude`.

Each cloud piece that the framework creates carries the project ID and the job name (D44):

- The name form is `cc-session-scribe/<project-id>/<job>` for the lead, the environment and the
  memory store, and `cc-session-scribe/<project-id>/<job>/<helper>` for a helper. The builder fixes
  the exact form.
- A vault file accepts no `name`, only `display_name` and `metadata` (`onboarding §4`). The export
  writes the same form into the `display_name` and the `metadata` of `vault.yaml`.
- The recovery after a lost lock file finds the pieces by this name (section 3.4.2).

## 3. Flows

### 3.1 Scribe turn

Triggers: the `Stop` hook for a count-form `scribe-cadence` (`5msg`), a schedule entry for a
time-form `scribe-cadence` (`30m`, `2h`), or both for the union form (D8).

1. The `Stop` hook runs `hook.sh` in the cwd of the Claude Code session.
2. `hook.sh` finds the project ID and the job set (section 2.4).
3. `hook.sh` runs the apply gate for each job (section 3.4).
4. For each job, count form and time form alike, `hook.sh` reads the `dispatch` file of the
   session. When the file is missing, `hook.sh` creates it with the value 0, with an atomic rename.
   The file tells a send of a global job which Claude Code sessions to sync (D68). For each job
   with a count-form cadence, `hook.sh` also reads the line count of the transcript. When the count
   minus the value of the `dispatch` file reaches the cadence, the job is due.
5. `hook.sh` forks one sender for each due job, with the new line count as an argument, and exits 0.
6. The sender takes the sender lock and runs the lazy housekeeping (section 3.8).
7. The sender waits while the apply lock of the job pair is held, for a short time only (section
   2.1). Then it runs the checks: the `jobs` row is `applied`, and no budget is reached (section
   3.7). On a failed check, it writes the reason to the log and exits.
8. The sender creates a session when `session-id` is empty (section 3.6).
9. The sender computes the sync list in memory and uploads only the changes (section 3.1.1). When
   no file is new or changed, it sends no message and exits. One exception: when the last turn of
   the job pair failed, the sender sends the message also with no new or changed file, so that the
   agent processes the same content again (coordinator's call, D74).
10. The sender records the store fingerprint: one hash over the list of memory paths and their
    `content_sha256` values (section 3.5).
11. The sender sends one `user.message`. The header holds the phase `scribe`, the new mount paths,
    the date and the time. The text says that new files are synced. The framework text never names
    a cursor. The lead prompt of the job, for example the template text, holds each instruction
    about the cursor (coordinator's call, D70). After the message, a sender that the hook forked
    writes the new line count to the `dispatch` file of the triggering session, with an atomic
    rename. A sender that skips the job, exits at a held lock or sends no message keeps the old
    count (coordinator's call, D75).
12. The sender forks a waiter with the session ID of the send as an argument, and exits. Two waiters
    of one job pair do no harm, because each collect runs under the sender lock and depends only on
    the manifest and the session ID of that waiter (D65).
13. The lead sends the task to the scribe helper. The helper reads its cursor in the memory store,
    writes its notes there and advances its cursor.
14. The waiter collects (section 3.5).

A schedule entry runs steps 6 to 12 for its job pair. After step 6, it collects the earlier results
of the job pair (section 3.5). For the union form, the first trigger wins:
it uploads the changes, so the second trigger finds no change and sends nothing.

For a global job, each send syncs the transcript of each Claude Code session that has a `dispatch`
file of the job, from whichever project the session belongs to (D49, D68). This holds for a send
that a hook starts and for a scheduled send, and for a count-form and a time-form cadence.

Several Claude Code sessions of one project send to the same job session. The server queues the
messages and processes them in order (`core`, `events`). The server can merge queued messages into
one turn (`events`, TV-9).

A failed turn needs no other handling (D19). The agent did not advance its cursor. The next trigger
sends a message also when no file is new or changed (step 9), so the agent processes the same
content again, together with any new content (D74).

#### 3.1.1 Sync in

The sender uploads these inputs (D17):

1. **The repository**, as `git bundle create <file> --all`, with all branches and unpushed commits.
   After a new commit, the sender uploads one incremental bundle. The agent clones the bundle into
   `/workspace/repo`. The cloud sees committed content only. No uncommitted change goes up (D60).
2. **The Claude Code data of the project**: each directory of the project under
   `~/.claude/projects/`, minus the deny list. Under `merge`, that is the directory of the main
   root and of each worktree of `git worktree list`. Under `separate`, only the directory of that
   worktree. The sender computes this list at each sync, so a new worktree joins with no user step.
3. **For a global job, the transcript of each observed session**: each Claude Code session that
   has a `dispatch` file of the job, the triggering session included, from whichever project it
   belongs to (D68).
4. **Each extra path in `sync`**, and nothing else.

The manifest records each upload and download of the job pair:

| Column | Meaning |
|---|---|
| `direction` | `up` or `down` |
| `path` | The local path of an upload, or the output path of a download. A part file has its offset in its name |
| `size` | The byte count. For a transcript part, the byte count of the local byte range, before the redaction |
| `hash` | The hash of the file. For a part file, the hash of the transcript from byte 0 to the end of the part |
| `file-id` | The cloud file ID |

Upload rules:

1. Read each file of the sync list, minus the deny list. Compare it with the manifest.
2. A transcript is append-only. For a known transcript, upload only the new byte range as one part
   file, for example `<name>.jsonl.part-<offset>`. The first upload is the part at offset 0. This
   part-file design is provisional until TV-28 measures the file rate (D29). Each part ends at a
   line boundary: the sender cuts the range after the last complete line, and the next part starts
   at the rest. So the redaction never sees a split line (coordinator's call, D76).
3. Upload each other file whole when its hash differs from the manifest.
4. Write one manifest line for each upload.
5. Add each upload as a resource of the session, with `resources.add()` (TV-3).

The rewrite check (D29). The uploaded size is the offset plus the size of the last part. The
transcript was rewritten when its current size is smaller than the uploaded size, or the hash of
its bytes from 0 to the uploaded size differs. Then the sender uploads the whole transcript again as
a new base and writes the reason to the log.

In the container, each upload mounts read-only under `/mnt/session/uploads/`. The agent copies the
parts of a transcript into `/workspace/`, joins them in offset order from the newest base, and reads
the result as the full transcript. The agent tells a new base from an older one by its name.

The deny list and the redaction run before each upload (section 5.1).

### 3.2 Dream turn

Trigger: the schedule entry of `dream-schedule`, or the on-demand command.

1. The sender takes the sender lock and runs the lazy housekeeping (section 3.8).
2. The sender collects the earlier results of the job pair (section 3.5).
3. The sender runs the checks of section 3.1, step 7.
4. The sender uploads the changes (section 3.1.1).
5. The sender sends one dream `user.message`. The header holds the phase `dream`, the date and the
   time, as the scribe header does (D62). The header of an on-demand dream also holds the trigger
   `on-demand` and the optional note (section 3.3).
6. The sender forks a waiter with the session ID of the send as an argument (D65).
7. The lead (Haiku) checks whether the pending notes in the memory store are empty. When they are
   empty on a scheduled dream, the lead ends the turn and calls no helper (D20). TV-34 measures the
   cost of such a turn. On an on-demand dream, the template lead runs the dream helper also when
   the pending notes are empty (section 3.3, D50).
8. Otherwise the lead runs the dream chain of its prompt. The dream helper processes each pending
   note, then removes or marks it in the store. It writes each result that must land locally under
   `/mnt/session/outputs/`.
9. The waiter collects and runs the write-back.

A failed dream leaves the pending notes in the store. The next trigger processes them (D20).

The dream helper runs in one persistent thread, so it keeps its understanding of the repository
across dreams (D24). The scribe helper and the dream helper share the container and the memory
store, but not the conversation (`multiagent`). A scribe message that arrives during a dream turn
waits in the server queue.

The insight-observer dream chain (D15):

1. The lead sends the dream task to the dream helper.
2. The dream helper drafts its proposals, each with its rationale and its diff, and returns them to
   the lead. It stages nothing yet.
3. The lead sends each proposal to the reviewer, in the same reviewer thread (TV-27). The reviewer
   returns keep or drop.
4. The lead sends the kept proposals and the verdicts back to the dream helper. The dream helper
   stages only the kept proposals. When the reviewer drops each proposal, it stages nothing.

### 3.3 On-demand

`/cc-session-scribe:run <job> scribe|dream [note]` is one plugin command for all jobs (D28). Claude
can run it when the user asks in plain words (TV-13).

- `scribe` runs the sender of section 3.1 at once, from step 6.
- `dream` runs the sender of section 3.2 at once.
- The optional note goes into the message header as one field. The lead passes it on as its prompt
  says.
- The command skips only the time gate. Each other check applies, the three budget layers included
  (coordinator's call, D79).
- The command accepts no other phase and no free-form request.

The template lead runs the dream helper on an on-demand dream also when the pending notes are
empty, because the user asked for the turn (D50). This rule is prompt text of the template lead,
not a framework mechanism. Each job can change it in the prompt of its lead.

### 3.4 Apply gate

Two paths run `ant apply` (D11): the apply gate of the `Stop` hook, for a changed job that has an
`applied` row, and the `apply` program, after a yes of the user. No other process runs it.

On each turn, the hook first runs the removal step (D78):

- Compare the job names of the rows of the `jobs` file of the project with the job set (section
  2.4). For each row whose job dir is gone, or whose lead no longer holds the `cc-session-scribe`
  key, remove the schedule entries of the job pair, remove the row under the file lock, and write
  the removal to the log. The cloud pieces stay in place.
- A global job that `disabled-jobs` lists has no row in the `jobs` file of this project, because
  its row is in the `~/.claude` project. The hook leaves it out of the job set of this project
  only. Its schedule entries and its row stay, because the other projects still use it.

Then the hook runs these steps for each job of the job set:

1. Find the job dir in the authoritative copy (section 2.4).
2. Find the source of the job files with a `git` command in the job dir (D26):
   - **`git` source.** A repository holds each job file in `HEAD`. Hash the committed version with
     `git show HEAD:<path>`. Never hash the working tree of a job file, so an uncommitted edit of a
     tracked job never applies (coordinator's call, D79). For Lei, each `<repo>/.claude/` is a
     worktree of the dot-claude repository, so that worktree is the source.
   - **`disk` source.** No repository holds all job files in `HEAD`. Hash the files on the disk.
     Each change of a job file takes the ask path, because the framework cannot tell a finished edit
     from a half edit.
3. Hash each declared skill from its current directory, for both sources (section 3.4.1). A skill
   is not job content. A skill that APM deploys is gitignored, so no commit holds it.
4. Compare the two hashes with `job-hash` and `skill-hash` of the `jobs` row. Check the cases in
   the order of the table, and take the path of the first case that matches (coordinator's call,
   D72). In the table, "an applied row" means a row with the state `applied` or `needs-credential`.

| # | Case | Path |
|---|---|---|
| 1 | `claude-lock.json` is missing, and the row is an applied row | Ask the user. An apply with no lock file creates duplicates of each cloud piece, the memory store included (`cli`). The apply plan shows which pieces the recovery finds and which pieces are new (section 3.4.2). This recovery path comes before each hash case |
| 2 | No row | Ask the user (the ask path below) |
| 3 | `git` source, an applied row, and a hash differs | Fork a background apply. The apply writes the state again (section 3.12) |
| 4 | `git` source, an `asked` row, and `job-hash` differs from the row | Ask the user again (coordinator's call, D64) |
| 5 | `disk` source, an applied row, and only `skill-hash` differs | Fork a background apply |
| 6 | `disk` source, and `job-hash` differs from the row | Ask the user |
| 7 | A `needs-credential` row, and both hashes equal | Ask the user, with the reminder of section 3.12 |
| 8 | Each other case, for example both hashes equal, or an `asked` row with an unchanged `job-hash` | No action. The check stays inside the 100 ms budget of the hook (TV-22) |

The ask path: the hook returns a message, so that Claude shows the apply plan and asks. On a yes,
Claude runs `apply <job>`. The hook writes the row with the new `job-hash` and the state `asked`,
under the file lock. The ask path has three rules:

- When `stop_hook_active` in the hook input is true, the hook returns no message, so that the ask
  never loops.
- After a "no", the row stays `asked`. The gate asks again only for a new `job-hash` (cases 4 and
  6).
- The exact hook output that makes Claude ask, for example `{"decision": "block", "reason": "..."}`,
  is TV-21.

The background apply runs under the apply lock:

1. Export each job file to a temporary directory: `git show HEAD:<path>` for the `git` source, a
   copy for the `disk` source.
2. Write the project ID in place of the placeholder in each exported `agent.md`,
   `environment.yaml` and `memory_store.yaml`.
3. Read the framework keys from the exported lead. Then remove each framework key from the
   exported lead (D45). The user file stays unchanged.
4. Export each declared skill (section 3.4.1).
5. Add the services of the job to the exported files, and write `vault.yaml` (section 3.12).
6. Run `ant apply --yes --lock-file ~/.cc-session-scribe/<project-id>/claude-lock.json` on each
   exported file by name (TV-2, TV-18).
7. Write the new hashes to the `jobs` row, under the file lock. List the credentials of the vault.
   When each declared credential is set, write the state `applied`. Otherwise write
   `needs-credential` (section 3.12).
8. When the lock file shows a new version of the lead or of a helper, run the rotation step
   (section 3.6): take the sender lock, wait for the current turn of the old session, collect the
   old session one time, then clear `session-id` and `last-cost` (D65, D80).
9. Install, update or remove the schedule entries of the job pair from `scribe-cadence` and
   `dream-schedule` (section 3.10).
10. Remove the locks.

A failed background apply keeps the old row. The log holds the `ant apply` output. The next `Stop`
hook tries again, and the old session stays in use (D39). When `ant apply` refuses after a Console
edit, the framework writes it to the log and reports it. It never adds `--force` (`cli`).

The `apply <job>` program does steps 1 to 5. When `claude-lock.json` is missing, it runs the
recovery (section 3.4.2). Then it runs `ant apply --dry-run` on each exported file by name and
reports the plan. It holds no lock while it waits for the user. After the yes of the user, it takes
the apply lock, runs again with `--yes` and does steps 7 to 10.
Then it runs the orphan report:

- List the agents with `ant beta:agents list`, and match the `metadata` keys of the job pair.
- Report each agent, memory store and custom skill of the job pair whose ID the lock file does not
  hold (TV-24).
- The report never archives or deletes a piece.

A job leaves the project when its job dir or its `cc-session-scribe` key goes away. Then the
removal step of the hook removes its schedule entries and its `jobs` row (D78). Its cloud pieces
stay in place.

#### 3.4.1 Declared skills

A job declares each skill by name in the `skills` key of the lead frontmatter (D16, D45):

```yaml
skills:
  - {name: asd-ste100-skill, helpers: [dream]}
  - {name: asd-ste100-patches, helpers: [dream]}
  - linear-workflow                # a bare name: an entry with no helpers
```

- `helpers` names the helpers that get the skill. An entry with no `helpers` goes to each helper.
  The lead gets no declared skill.
- In the lead, `skills` is a framework key, and the export removes it. A helper file holds no
  `skills` field. The export writes it (step 2 below).
- Lookup order: `<project-root>/.claude/skills/<name>/`, then `~/.claude/skills/<name>/`. The first
  match wins.
- A plugin skill is `<plugin>:<skill>`. Its source is the installed plugin copy in the plugin cache
  (TV-25).
- A declared skill that resolves in no directory stops the apply of the job (coordinator's call,
  D79). The log holds the missing name, and the job keeps its applied version.

The export:

1. Copy each declared skill directory to `<src>/skills/<name>/`, minus the deny list. A plugin skill
   gets a directory name with no `:`.
2. In each exported helper `agent.md` that gets the skill, write `skills: [../skills/<name>]`
   (`cli`, TV-23). The user file stays unchanged.
3. `ant apply` applies each skill directory that an agent file references (`cli`).

`job-verify` checks that each declared skill resolves in the lookup order above. It gives no
warning about a skill that the job does not declare (D63).

#### 3.4.2 Recovery after a lost lock file

A lost lock file already takes the ask path (section 3.4). Before it creates any piece, the `apply`
program searches for the existing pieces of the job pair (D44):

1. List the agents, the environments, the memory stores and the vaults with `ant` list commands
   (TV-38).
2. Match each piece by its name form `cc-session-scribe/<project-id>/<job>` (section 2.4). For a
   vault, match the `display_name` and the `metadata`.
3. For each piece that it finds, write the ID into a new lock file in the temporary directory.
4. For each piece that it does not find, write nothing. The apply creates that piece.
5. Run the dry run with the new lock file. The plan reports each recovered piece and each new piece.
6. After the yes of the user, move the new lock file to
   `~/.cc-session-scribe/<project-id>/claude-lock.json`, and continue the apply.

A recovered memory store keeps its data, so the agent continues from its cursor and its pending
notes. A recovered vault keeps its credentials.

`ant apply` cannot adopt a piece that it did not create (`cli`). So the framework queries the pieces
with other `ant` commands and writes the lock file itself. TV-38 checks that the lock-file format
accepts IDs that the framework writes.

The fallback, when TV-38 fails:

- Recover only the memory store, because it holds the data.
- Create the agents, the environment and the vault again. A new vault needs each credential again
  (section 3.12).
- The export leaves `memory_store.yaml` out of `ant apply`, and the session create attaches the
  found store ID. The builder picks where the framework records that ID.
- The orphan report lists the old agents, the old environment and the old vault.

### 3.5 Collect and write-back

The waiter is bash plus `ant`. It is never a `claude` process.

1. Open the event stream, then read the event list, and merge the two by event ID (`events`).
2. On a tool call that waits for confirmation, send a deny `user.tool_confirmation`. A call of a
   helper is cross-posted to the primary thread, and the deny names only its `tool_use_id`
   (`multiagent`). The templates use `always_allow`, so this step is a safety net (TV-16).
3. Wait for `session.status_idle`. Before the collect, read the event list. When a `user.message`
   has no `processed_at`, wait again (TV-9).
4. Write the raw session status, the `stop_reason` and each `session.error` event to the log. An
   invalid vault credential does not stop the session. It gives a `session.error` event (`tools`).
5. Collect, under the sender lock. When the lock is held, the waiter waits for it (coordinator's
   call, D81). After a rotation of its session, the waiter writes no cost, because `session-id`
   differs, and it finds no new files, because the rotation step already downloaded them. The
   waiter uses the session ID that the sender passed to it as an argument, never the `session-id`
   of the `jobs` row (D65):
   1. Read the session-level `usage.list_cost` of that session. When `session-id` in `jobs` still
      equals that ID, add the growth since `last-cost` to the ledger row of the job pair and the
      month, and write the new value to `last-cost` (TV-29). When `session-id` differs, a rotation
      already collected that session (section 3.6), and the waiter writes no cost. Each write of
      `ledger` and of `jobs` holds the file lock of that file.
   2. List the outputs with
      `ant beta:files list --scope-id <session ID> --beta managed-agents-2026-04-01`. Retry one or
      two times, because the list can lag 1 to 3 seconds (`environments`).
   3. Download each file that has no `down` line with the same path, file ID and size (TV-7).
   4. Run the write-back of each downloaded file, and write one `down` line for it.
6. After a scribe send with new uploads, compare the store fingerprint with the fingerprint of the
   send. When it did not change, write a warning to the log (D21). The cursor of the agent did not
   advance, and the next turn continues from it.
7. A wall-clock bound limits the waiter, default 30 minutes. At the bound, the waiter writes the raw
   status to the log and exits. The next trigger collects (D19, TV-33).

On `stop_reason: budget_reached`, the waiter writes it to the log. The next send sees the budget
and skips the job (section 3.7).

When a waiter dies, the next waiter of the job pair or the next scheduled trigger collects the
results of the session in `session-id`, because the collect depends only on the manifest and the
session ID (D7). A rotation clears `session-id`, so no later waiter or trigger lists the old
session. For this reason the rotation step collects the old session one time before it clears
`session-id` (section 3.6, D65). The rotation step first waits for the current turn of the old
session, so that it collects the outputs and the cost of that turn too (section 3.6, D80).

The write-back methods (D33, D58). A job can use more than one. The write-back does what the job
declares:

- **File copy** (`method: copy`). The agent writes under `/mnt/session/outputs/<from>/`. The waiter
  copies each file to the declared local path `<to>`. This works for a gitignored target.
- **Git** (`method: git`). The agent commits in its clone and writes a bundle to
  `/mnt/session/outputs/git/<name>.bundle`. The entry declares the target repository in `to` and
  the target ref in `ref`. The framework fixes no ref name. The waiter fetches the branch of the
  bundle into `ref`:
  - When `ref` does not exist, the fetch creates it as a new branch.
  - When the fetch is a fast-forward, `ref` gets the new commits of the agent.
  - When the fetch is not a fast-forward and the entry holds `merge: true`, the waiter merges the
    branch of the bundle into `ref`. On a merge conflict, the waiter writes the branch into
    `<ref>-<date>` and reports the conflict.
  - When the fetch is not a fast-forward and the entry holds no `merge: true`, the waiter writes the
    branch into `<ref>-<date>`.

  The target must also be in the sync input. Git refuses a fetch into a checked-out branch, and the
  waiter reports that case and writes nothing. The waiter never forces a ref.

A git entry with `merge: true` is an opt-in that `job-verify` flags, per the Safety principle. The
job may still declare it (coordinator's call, D59).

The waiter writes only to declared `to` paths and declared refs of declared target repositories.

```yaml
write-back:
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
  - {from: git/insight.bundle, to: "~/.claude", method: git, ref: scribe/insight-observer}
```

The template defaults below are the coordinator's call (D79). Each template declares its own
`ref`. A ref in a template is a template default, not a framework rule:

| Template | Dream write-back |
|---|---|
| daily-journal | copy `journal` → `<project-root>/daily-journal/` (gitignored) |
| doc-updater | copy `docs` → a declared patch dir, for example `~/.cc-session-scribe/<project-id>/doc-updater/` (a git entry is the alternative) |
| insight-observer | git, `ref: scribe/insight-observer` in `~/.claude`, plus copy `proposals` → a declared dir |

### 3.6 Session lifecycle and rotation

1. **Create.** The sender creates the job session when `session-id` is empty. The create call names
   the lead agent ID and the environment ID from the lock file. It sets the budget from
   `session-budget-usd`, in cents (`"2000"` is $20.00). It attaches the memory store and the
   uploads, and sets the title `<project-id>/<job>`. The roster comes from the lead, so the create
   call needs nothing for the helpers (`multiagent`). When the job declares a service, the create
   call also sets `vault_ids` to the vault of the job pair. `vault_ids` attaches only at session
   create (`tools`, `cli`). The sender writes the new ID to `session-id`, under the file lock of
   `jobs`.
2. **Reuse.** Each later message goes to the same session.
3. **Rotate.** The rotation step runs under the sender lock (D65, D80):
   1. Wait for `session.status_idle` of the old session, as step 3 of section 3.5 describes. The
      wait has the same wall-clock bound as the waiter, default 30 minutes.
   2. Collect the old session one time: read its cost and add the growth to the ledger, then list
      and download its outputs and run their write-back (section 3.5, step 5).
   3. Only then clear `session-id` and `last-cost`, under the file lock of `jobs`.

   The wait ends early when the old session has no running turn and can get none: the session is
   `terminated` or archived, or it shows a `session.error` event and no running turn. The rotation
   step then collects at once (coordinator's call, D81).

   When the wait reaches the bound, the rotation step collects the outputs and the cost that exist,
   then clears `session-id` and `last-cost`. It writes to the log that outputs and cost that the
   old session writes after the clear may be missed (D80, coordinator's call D81). The lock order
   of section 2.1 shows that this wait causes no deadlock.

   The next send creates a new session. The framework rotates in these cases:
   - An apply changes the version of the lead or of a helper. A session keeps its pinned versions
     (`overview`, `multiagent`, TV-20, TV-26).
   - The resource count nears 999. Each part file counts as one resource (`environments`, TV-28).
   - The child thread count nears 25 (`multiagent`). The framework never archives a thread.
   - The session is `terminated`.
   - A credential of the vault changed, and TV-37 shows that the change does not reach a running
     session.
4. **Keep.** A rotated session stays in the Console as a debug record. A cleanup command runs only on
   an explicit request of the user.

The memory store survives a rotation, so the new session continues from the cursor of the agent
with no restore step. The new session gets the files of the manifest again (section 9.1).

### 3.7 Budget pause and resume

Three budget layers (D25):

| Layer | Key | Default | Scope |
|---|---|---|---|
| Session budget | `session-budget-usd` in the lead frontmatter | $20 | One session. It guards against a runaway session |
| Job monthly budget | `monthly-budget-usd` in the lead frontmatter | none | The month total of one job pair, from the ledger |
| Total monthly cap | `monthly-cap-usd` in `~/.cc-session-scribe/config` | $150 | The sum of all ledger rows of the month |

The check of the sender (section 3.1, step 7):

1. Retrieve the session. When it is at its budget, skip the job (TV-29).
2. Sum the ledger rows of the job pair for the month. At `monthly-budget-usd`, skip the job.
3. Sum all ledger rows of the month. At `monthly-cap-usd`, skip each job.

A skipped job counts as a dead session. The sync stops, and the sender uploads nothing and sends
nothing. The cursor of the agent does not advance. When the month ends, the next trigger sends all
content that the agent did not process, and the agent processes it together. Each skip writes its
reason to the log.

The list cost is an estimate, not the exact bill. While a cap stops the work, the framework observes
nothing for the jobs that it stops.

### 3.8 Monthly reset and lazy housekeeping

The sender runs the housekeeping at its start, under the sender lock (D8):

1. **Monthly reset.** When the ledger has no row for the job pair in the current month, this is the
   first send of the month. When the session is at its budget, raise the budget to the current
   `usage.list_cost` plus `session-budget-usd` (TV-30). A budget change resumes the same session
   (`core`). The two monthly caps reset by themselves, because a new month has no ledger rows.
2. **Stale locks.** No separate step. Each acquisition of a lock removes a stale lock first, by the
   PID file of its holder (section 2.1, D67). So the sender lock of step 6 of section 3.1 already
   removes a stale sender lock.
3. **`dispatch` cleanup.** Remove the `dispatch` file of a Claude Code session that ended, only
   when the manifest shows that a send already uploaded the transcript of that session up to its
   current size. Otherwise keep the file, so that this send or a later send syncs the last bytes
   first (coordinator's call, D68).

The time zone of the month boundary is the local time zone of the host.

### 3.9 Compaction

The job sets two triggers (D24, D61):

- `compact-after-dream: true` compacts the dream helper thread after each dream.
- `compact-at: 50%` compacts a helper thread when its context fill reaches the threshold. The waiter
  computes the fill from the token counts of `span.model_request_end` and the context size of the
  model of that thread (TV-14).

A clean context is good to have, but the dream helper must keep its context. The dream helper keeps
one persistent thread. The mechanism:

1. When a client can compact a given thread (TV-6), the waiter triggers the native compaction per
   `compact-after-dream` and `compact-at`.
2. When no client can, the framework does nothing. Managed Agents compacts by itself near the
   maximum context (`core`, `events`).

The framework never starts a new thread from a summary, because a new thread drops the context
(D61).

### 3.10 Schedule entries

Each job pair has at most two schedule entries (D8):

- One for `dream-schedule`.
- One for a time-form `scribe-cadence`. A count-form cadence has no entry, because the hook applies
  it.

Each entry runs `send <project-root> <job> scribe|dream`. The apply installs, updates and removes
the entries (section 3.4). One framework scheduling command picks the scheduler of the platform:
launchd on macOS, cron or a systemd timer on Linux (D35). The scripts never call `launchctl`
directly. A clock time uses the local time zone of the host. Whether a missed slot runs after a wake
is TV-36.

### 3.11 Failure cases

| Failure | Result |
|---|---|
| A send or a turn fails | The cursor of the agent does not advance. The next trigger sends a message also with no new file, so the agent processes the same content again (D19, D74) |
| A rotation finds a turn that no waiter collected | The rotation step collects the old session one time before it clears `session-id` (section 3.6, D65) |
| A rotation starts while a turn of the old session runs | The rotation step waits for `session.status_idle` up to the waiter bound, then collects. A `terminated` or archived session, or one with a `session.error` event and no running turn, ends the wait at once. At the bound, the step collects what exists and writes to the log that outputs and cost written after the clear may be missed (section 3.6, D80, D81) |
| A lock holder dies | The next process that acquires the lock finds the holder not alive and removes the lock first (section 2.1, D67) |
| The platform reschedules a turn | The session shows `session.status_rescheduled`. The waiter keeps its wait |
| The waiter dies | The next waiter or scheduled trigger collects (section 3.5) |
| A part upload fails | The sender writes no manifest line and sends no message. The next sync uploads the same range again |
| The manifest is lost | Each file counts as new. Each transcript goes up as a new base. The agent uses only the newest base |
| A download fails | The manifest has no `down` line, so the next collect downloads the file again |
| A dream fails | The pending notes stay in the store. The next trigger processes them |
| The lock file is lost | The gate asks. The recovery finds the existing pieces by name and writes their IDs into a new lock file. After a yes, the apply creates only the pieces that the recovery did not find. The memory store data survives (section 3.4.2) |
| A declared credential is not set | The row is `needs-credential`. The sender skips the job, and the gate asks with a reminder (section 3.12) |
| A vault credential is invalid | The session runs. The waiter writes the `session.error` event to the log (section 3.5) |
| A job file changed and the user did not commit it | Nothing applies under the `git` source (coordinator's call, D79) |
| The user says no to the apply question | The row stays `asked`. The user can run `apply <job>` later |
| The container is recycled | The agent clones the bundle again and joins the transcript parts again. The memory store stays (TV-4) |

### 3.12 Services and the vault

A job declares each third-party service in the `services` key of the lead frontmatter (D46):

```yaml
services:
  - name: linear
    mcp: https://mcp.linear.app/mcp      # optional: an MCP server
    credential: env:LINEAR_API_KEY       # the credential kind and its name
    hosts: [api.linear.app]              # the credential goes only to these hosts
skills: [linear-workflow]                # extra skills for the service (section 3.4.1)
```

The `credential` value has one of three forms:

| Form | Vault credential (`tools`) |
|---|---|
| `env:<NAME>` | `environment_variable` with `secret_name: <NAME>`. The sandbox sees an opaque placeholder. The real secret replaces it at egress, only on requests to `hosts` |
| `mcp_oauth` | An MCP OAuth credential for the `mcp` URL. Anthropic refreshes the token |
| `static_bearer` | An MCP bearer credential for the `mcp` URL |

A hosted MCP server usually needs an OAuth token, not the REST API key of the service (`tools`).

The MCP server of each service entry goes to each helper. A service entry has no `helpers` field,
because each helper already runs in the private sandbox of its job pair (D51).

At apply, the export does these steps (section 3.4, step 5):

1. Write `vault.yaml` with `type: vault`, the `display_name` and the `metadata` (section 2.4). The
   file holds no secret. One vault serves one job pair.
2. Add `hosts` to the `allowed_hosts` of the exported `environment.yaml`, under `limited`
   networking. Also add the host of each `mcp` URL. Without it, the session create fails with a 400
   (`environments`).
3. For each service with `mcp`, add the server to `mcp_servers` and one `mcp_toolset` with
   `permission_policy: always_allow` to each helper (D47, D51).

A host in `allowed_hosts` is also open to the sandbox and to the web tools (`environments`).

Credentials never go into a file. The `credential` script sets them:

1. The user runs `cc-session-scribe credential set <job> <service>`.
2. The script reads the secret from the Keychain or from stdin.
3. It runs `ant beta:vaults:credentials create` on the vault of the job pair. For an `env:` form,
   the credential gets `hosts` as its own `allowed_hosts`.
4. When each declared credential of the job is set, it writes the state `applied` to the `jobs` row,
   under the file lock.

`ant apply` manages the vault as a container only. It never reads or diffs a credential (`cli`).
The vault returns only metadata, because a secret is write-only (`tools`).

A declared credential that is not set gives the state `needs-credential` (section 3.4, step 7). The
sender skips the job. The gate asks with a reminder (coordinator's call, D73):

- The reminder names `cc-session-scribe credential set <job> <service>` for each credential that is
  not set.
- The reminder also names `apply <job>`, for a user who changes the services of the job instead.
- The gate evaluates the state again when the job changes. Each apply writes the state again at
  step 7, so a removed service clears `needs-credential` at the next apply (section 3.4, case 3).

The session create sets `vault_ids` (section 3.6). TV-37 checks whether a credential that the user
adds or rotates reaches a running session. When it does not, a credential change rotates the
session.

Each job pair has its own vault, so the user sets the same key one time for each job that uses it
(D46).

## 4. Config keys

The framework keys live in the frontmatter of the lead `agent.md`, next to its cloud fields (D45).
The export removes each of them before `ant apply`:

| Key | Meaning |
|---|---|
| `cc-session-scribe` | Identification. The value is the job name |
| `scribe-cadence` | The scribe trigger, same grammar as before: count form (`5msg`), time form (`30m`, `2h`) or both |
| `dream-schedule` | The dream schedule, same grammar as before |
| `worktrees` | `merge` (default) or `separate` (section 2.4) |
| `sync` | Extra local paths to upload, for example `["~/.claude"]` |
| `write-back` | A list of `{from, to, method}` entries. `method` is `copy` or `git`. A `git` entry also holds `ref`, the target ref, and can hold `merge: true` (section 3.5) |
| `skills` | The declared skills, by name, and the helpers that get each one (section 3.4.1) |
| `services` | The third-party services: name, optional MCP server, credential kind and name, hosts (section 3.12) |
| `compact-after-dream` | `true` compacts the dream thread after each dream, when a client can trigger the native compaction (section 3.9) |
| `compact-at` | The context fill that causes a native compaction, for example `50%` (section 3.9) |
| `session-budget-usd` | The budget of each job session. Default 20 |
| `monthly-budget-usd` | The monthly budget of the job pair. No default |
| `template` | The source template and its version, for example `daily-journal@v3`. The install writes it |
| `deny` | Extra deny-list patterns. A job can add a pattern, never remove one |

The old keys `allow-bash`, `dirs` and `scope` are gone. The cloud sandbox replaces `allow-bash`.
`sync` and `write-back` replace `dirs`. The project that holds the job sets the scope.

`~/.cc-session-scribe/config`: `monthly-cap-usd`, default 150.

Cloud fields in the `agent.md` frontmatter:

- The lead holds the framework keys and the Managed Agents fields `name`, `model`, `tools`,
  `metadata` and `multiagent`. After the export, it holds only the Managed Agents fields.
- A helper holds only the Managed Agents fields `name`, `model`, `tools` and `metadata`. The export
  writes its `skills` field and its MCP servers.
- No cloud `agent.md` holds a `description`.
- A helper `agent.md` never holds `multiagent`, because a roster agent with its own `multiagent`
  fails the create (`multiagent`).

An earlier claim of the coordinator said that the API rejects unknown frontmatter keys. Nobody
verified it. The export removes each framework key, so the claim does not matter (D45).

Tools in the templates (D30): the agent toolset `agent_toolset_20260401` with
`permission_policy: always_allow`, and `web_search` and `web_fetch` off. A job turns the web tools
on in the `tools` field. `job-verify` flags that opt-in. The `mcp_toolset` of each service also uses
`always_allow` (D47).

`environment.yaml`: `config: {type: cloud, networking: {type: limited}}` with no `allowed_hosts`,
unless the job opts in. This default is the coordinator's call (D79). The export adds the hosts of
each service (section 3.12). A networking mode other than `limited` is an opt-in that `job-verify`
flags (D71).

The `multiagent` block of the lead. This example is the roster of insight-observer:

```yaml
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents:              # relative paths, ant 1.40.0 or later (TV-18)
      - ./scribe/agent.md
      - ./dream/agent.md
      - ./reviewer/agent.md
    inline_agents: {type: disabled} # only the listed helpers
  workflows: {type: disabled}       # cost (D42)
```

A roster holds at most 20 entries. Only one level of delegation exists, so each chain goes through
the lead (`multiagent`). A lead that enables `workflows` or `inline_agents` makes an opt-in that
`job-verify` flags (D71).

The lead prompt holds the routing of the job: for each phase, the helpers, the order of the calls
and what passes from one helper to the next. It sends each follow-up to the helper thread of the
earlier turns (TV-19). It puts the task, the mount paths and the output paths in each task, because
a helper sees none of the conversation of the lead (`multiagent`).

## 5. Safety and cost

### 5.1 Safety envelope

| Old guard | New guard |
|---|---|
| `--disallowed-tools Bash` | `bash` runs inside the cloud container, which is the boundary |
| `--add-dir` write scope | The cloud writes only in its container and its memory store. The waiter writes only to declared paths |
| `--permission-mode acceptEdits` | `permission_policy: always_allow` in the templates. The waiter denies each ask that a different policy causes |
| No network rule | `limited` networking with no `allowed_hosts`. Web tools off by default |
| `allow-bash` opt-in | Opt-ins: an `allowed_hosts` entry, a networking mode other than `limited`, web tools on, `workflows` or `inline_agents` on, a `sync` path, a `write-back` target, a git write-back with `merge: true`, a `services` entry |
| No upload rule | The deny list and the redaction. No job can lift either |
| No third-party credential rule | One vault for each job pair. No credential goes into a file. An `env:` credential reaches only its `hosts` |

`always_allow` is safe enough here, because the container is isolated and the write-back is the only
step that affects the Mac (D30).

The accepted risk of the services (D47): each `mcp_toolset` also uses `always_allow`. So a wrong
decision of the agent acts on the external service, for example it creates issues, and nothing
blocks it.

**The deny list** (D31) applies before each upload. The base list is `.env*`, `*.pem`, `*.key`,
`credentials*`, `id_rsa*` and `*.p12`. A job can add patterns with `deny`. It cannot remove one.
The deny list matches paths only. The framework does not check the git history, so a sensitive
file that a commit ever held goes to the cloud inside the bundle.

**The redaction** (D31). The redaction covers the transcripts only. It does not scan the repository
bundle or the `sync` paths. Only the deny list guards those (D69). Before an upload, the sender
scans the transcript text with a fixed rule
list and replaces each secret-like string with `[REDACTED]`. Example rules: the prefixes `sk-ant-`,
`ghp_`, `github_pat_` and `AKIA`, and a `-----BEGIN ... PRIVATE KEY-----` block. The sender only
redacts. It never refuses an upload. The framework maintains the rule list, and a job cannot turn it
off. Fixed rules miss some secrets and can redact normal text. A part name keeps the local offset,
and the manifest keeps the size and the hash of the local bytes, so the rewrite check stays correct.

A secret that reaches the memory store stays in its memory versions until someone redacts them
(`memory`). The redaction of the transcripts lowers this risk.

`job-verify` reads the job dir. It flags each opt-in of the table above loudly, also a networking
mode other than `limited` and an enabled `workflows` or `inline_agents` (coordinator's call, D71).
It rejects a job that removes a deny-list pattern. No job key turns the redaction off: section 4
has no such key, and `job-verify` rejects a key that tries to (D77).

The data leaves the Mac. The repository, all transcripts and the memory of the project go to
Anthropic (Lei's decision, section 7.1 item 5, D53).

### 5.2 Cost

- The spend uses the monthly API credit: tokens at the list price, plus $0.08 for each hour of
  `active_seconds` (`core`). Idle time adds no `active_seconds` (TV-5).
- Each role uses a model that fits its cost (D9). Each thread costs the rates of its own model
  (`multiagent`).
- The router adds tokens to each turn: the header, one `send_to_agent` call for each helper call and
  the report of each helper. A longer chain, for example the insight-observer review, adds one
  helper call for each proposal.
- An empty dream costs one short lead turn (TV-34).
- `workflows` and `inline_agents` stay off, so no turn starts agents that the job does not list.
- The session budget is one shared cap across all threads (`multiagent`). The three budget layers
  of section 3.7 limit the spend.
- A budget cannot cover a model with no list price. A budgeted create for such a model gets a 400
  (`core`).

## 6. Comparison: old design and new design

| Dimension | Old design | New design |
|---|---|---|
| Where the worker runs | Local `claude -p --resume` child process | Managed Agents session in the cloud |
| Billing | Claude subscription | API credit: tokens plus active hours |
| Job location | `~/.claude/agents/<job>.md` or `<job>/main.md` plus role files | One job dir `<repo>/.claude/agents/<job>/` with a lead that holds the framework keys, helpers, an environment and a memory store |
| Install scope | User scope | Project scope. `~/.claude` is a project, and its jobs are global jobs |
| Agent config | The worker reads the agent file at each spawn | The apply gate runs `ant apply` from committed files. A new job asks the user |
| Roles | A main agent and its role files | A lead router with a roster that the job defines |
| Project identity | Resolved cwd. A worktree is a separate project (3ST-15) | Encoded project root. `worktrees: merge` (default) or `separate` |
| Session | One warm session for each Claude Code session × job. Dream is cold | One always-on session for each job pair |
| Scribe input | A diff in the prompt, capped at `SS_DIFF_CAP` | Uploaded files: bundle, transcript parts, declared paths |
| Cursor | Local, advances at dispatch. A failed turn loses its segment | The own cursor of the agent in the memory store. A failed turn loses no content |
| Dream due-ness | Units ledger and watermark | The lead checks the pending notes in the memory store |
| Completion | `SCRIBE_RESULT` and `DREAM_RESULT` sentinels | `session.status_idle` |
| Failure handling | Outcome classes, watchdogs, class-gated retry, time caps | The platform reschedules. The next trigger catches up. One wall-clock bound on the waiter |
| Triggers | Stop hook plus one launchd dream job | Stop hook for a count cadence, plus up to two OS schedule entries for each job pair |
| Collection | The local worker writes the store | The waiter of each send, plus a collect at the start of each scheduled trigger |
| Local state | Cursors, watermarks, units, store, locks | `config`, `ledger`, `log`, `locks/`, and for each project `claude-lock.json`, `jobs`, `manifest`, `dispatch/` |
| On-demand | None | `/cc-session-scribe:run <job> scribe\|dream [note]` |
| Skills | The local Claude Code skills | Declared by name, uploaded at each apply |
| Safety envelope | `--add-dir`, `--disallowed-tools`, `--permission-mode`, `allow-bash` | Container, `always_allow`, web tools off, `limited` networking, deny list, redaction, declared write-back |
| Third-party services | None | Declared in `services`. One vault for each job pair. Credentials set by a command, never in a file |
| Lost lock file | Not applicable | The recovery finds the pieces by name, so the memory store data survives |
| Cost control | `scribe-cadence` and the hard caps | Model for each role, session budget, job monthly budget, total monthly cap |
| Concurrency | Local turn lock and `DROPPED` sends | The server queues the messages |

## 7. Principle impact and spec impact

### 7.1 Principle impact

Each item quotes `docs/principles.md`. Lei decided each item (D52 to D56). Items 3, 5, 7 and 9
keep the principle text, and the spec states the reading. Item 8 records the approved text of a
principle edit. This plan does not edit `docs/principles.md`. That edit goes through the 3ST
proposal process later.

1. **Prime directive.** "The framework provides and runs the pipeline. The work inside it — the
   workflow — and every detail are the user's." Kept. The helpers, their order, their models, the
   paths and the format of the agent state are in the files of the user.
2. **The two pipelines.** "The framework owns only the arrows: trigger, gate, dispatch, persist."
   The on-demand command only starts the two pipelines early, so it is not a third pipeline. The
   dream gate moves into the job: the lead checks the pending notes. The framework persists less:
   no cursor, no watermark and no units ledger.
3. **The four provisions.** "2. Frontmatter API — the knobs a job declares". Kept. The job config
   stays in the frontmatter of the lead `agent.md` (D45). The scripts add a sender, a waiter, an
   `apply` program, the apply gate, the skill export, the recovery, the `credential` command, the
   redaction, the ledger, the schedule entries and a plugin command. Decided (D52): the deploy
   scripts (`apply`, the skill export, the recovery and the `credential` command) count as
   provision-4 glue, because no pipeline runs before the job is in place in the cloud. No principle
   edit. The spec states this reading.
4. **The test: user-ownable detail.** The deny list and the redaction are framework detail. They are
   safety rules. The old `pending/` convention and the fixed progress format are gone.
5. **The test: permission or read scope.** "grants the framework broader permission or read scope
   than the work requires". The sync sends all branches and each file of the project directories
   under `~/.claude/projects/`, whatever the job reads. The bundle holds each file that a commit
   ever held. Decided (D53): Lei accepts the broad sync as the cost of full agent context. Two
   conditions apply: the redaction removes secret-like strings from each transcript before the
   upload, and each job runs in its own private sandbox. The redaction does not cover the
   repository bundle or the `sync` paths. Only the deny list guards those (coordinator's call,
   D69). No principle edit. The spec states the reason. A per-job narrowing key can come later,
   when a job needs it.
6. **The test: jobs stay independent.** Kept. Each job pair has its own agents, environment, memory
   store, session, manifest and budget. All projects share the cloud pieces of a global job. The
   principle asks for independence between jobs, not between projects.
7. **The test: user process.** "makes the user process anything other than a job-agent the user
   fully owns". The user owns the files. The running objects are versioned API objects whose IDs
   live in a lock file outside the repository. Decided (D54): "fully owns" covers the API objects
   that the files of the user define. The files are the source. The cloud objects are a copy of
   them in the own account of the user. No principle edit. The spec states this reading.
8. **Safety principle.** The structure holds. The example `allow-bash` no longer applies. Lei
   approved this exact edit (D55). This plan does not edit `docs/principles.md`. The edit goes
   through the 3ST proposal process later.

   Old text:

   > a user may lift it only by an **explicit, declarative, `job-verify`-flagged opt-in** (e.g.
   > `allow-bash`), never by what a job's text says or does.

   Approved new text:

   > a user may lift it only by an **explicit, declarative, `job-verify`-flagged opt-in** (e.g. a
   > `services` entry or enabled web tools), never by what a job's text says or does. No opt-in
   > lifts the deny list or the secret redaction.
9. **Output-opacity principle.** "It never knows, reads, parses, or dictates where or what scribe
   and dream write". Kept unchanged (Lei's decision). Under the reading of Lei, the framework can
   move output bytes to the locations that the job declares and make no judgment on them. The old
   violations are gone: the framework chooses no pending location and no progress format. One new
   point: the advance check reads only the paths and the `content_sha256` list of the memory store,
   never its content. Decided (D56): Lei accepts this reading. No principle edit. The spec states
   this reading.

### 7.2 Spec impact

Each change passes the requirements gate of its spec. The intents below are all `*(proposed)*` in
the current specs.

- `core.md` intent 4: the persist step tracks only progress markers.
- `overview.md` intents 9, 11, 14, 15 and 19 (state dir, store subtree grant, drive primitive, warm
  resume, turn lock), 10 (the units ledger as the source of dirtiness), 13 (the dream watermark), 16
  (outcome class) and 18 (retry). Intent 5 (one dream entry point that each platform scheduler
  starts) stays compatible.
- `scribe.md` intents 4, 5, 6, 7, 17 and 19 (diff input, one worker for each observed session,
  delta resume, scope, cache prefix, no worker between turns), 9 (sentinel), 10 (dirty on
  `SCRIBE_RESULT: wrote`), 11 (cursor at dispatch, reversed), 13, 14 and 15 (timeouts, outcome
  class, retry) and 18 (the recycle step becomes the lazy housekeeping).
- `dream.md` intents 1 and 2 (one schedule, one cycle at a time: now one entry for each job pair),
  3 (`scope: global`), 4 to 7 (units and watermark), 10 (cold one-shot dream), 12 (sentinel), 13 to
  15 (timeouts, outcome class, retry), 16 (removed, section 7.3) and 18 (one job at a time).
- `job-agent.md` intents 2 and 3 (sentinel), 4 (class-gated retry), 12 (units registry), and 5, 7,
  14, 15, 16, 17, 18 and 20 (layouts under `~/.claude/agents/`, the `Bash` clamp, the permission
  mode, the write targets and the registration rule).
- `distribution.md` intent 5: the install moves to project scope.
- `fixtures.md` intent 7: `scope: global` and `dirs` go away.
- New items with no spec text yet: the job dir, the framework keys in the lead frontmatter and
  their removal at export, the memory store, the roster, the apply gate with its `disk` source, the
  recovery after a lost lock file, the services and the vault of each job pair, the `credential`
  command, the schedule entries, the three budget layers and the ledger, the three lock kinds with
  the stale-lock rule, the rotation step that waits for and collects the old session, the
  `dispatch` file of each observed session, the git write-back with a declared `ref` and an optional merge, the
  redaction of the transcripts, the template drift reminder, the native compaction with no
  fallback and the plugin command.
- Readings of the principles, with no principle edit. The spec revision states each reading in the
  spec set:
  - Provision 4 (section 7.1 item 3, D52): the deploy scripts (`apply`, the skill export, the
    recovery and the `credential` command) are provision-4 glue, because no pipeline runs before
    the job is in place in the cloud.
  - Read scope (section 7.1 item 5, D53, D69): the broad sync is the cost of full agent context.
    The spec states this reason and the two conditions: the redaction of secret-like strings in the
    transcripts before the upload, and the private sandbox of each job. The spec also states that
    the redaction does not cover the repository bundle or the `sync` paths.
  - User process (section 7.1 item 7, D54): "fully owns" covers the API objects that the files of
    the user define. The files are the source, and the cloud objects are a copy in the own account
    of the user.
  - Output opacity (section 7.1 item 9, D56): the advance check reads only the paths and the
    `content_sha256` list of the memory store, never its content.
- Principle edit (section 7.1 item 8, D55): the Safety principle gets the approved text through a
  3ST proposal. The spec revision does not edit `docs/principles.md`.

### 7.3 Approved spec change: remove `dream.md` intent 16

Lei decided to remove `dream.md` intent 16 (D58). The framework respects what the job declares.

- The current intent 16 says "The framework must never stage, branch, commit or merge the result of
  a dream act". The git write-back of section 3.5 conflicts with it.
- The spec phase removes intent 16 with one audit log line (`remove`), in the same commit as the
  spec. This plan does not edit `dream.md`.
- After the removal, the git write-back does what the job declares: a branch, a commit or a merge
  (section 3.5). No spec text says that the framework never merges a write-back.
- The job declares the target ref in the `ref` field of its git write-back entry. The framework
  fixes no ref name. A ref in a template is a template default, not a framework rule.
- An earlier approval allowed a dedicated branch and no merge. D58 replaces that approval.

## 8. To verify and verification spike

### 8.1 To verify on the VM

| ID | Item |
|---|---|
| TV-1 | A plugin that is enabled at user scope and at project scope loads its `Stop` hook one time or two times |
| TV-2 | `ant apply --lock-file <path outside the repo>`: the form of the lock keys, and whether a run on exported files in a new temporary directory matches them |
| TV-3 | `resources.add()` accepts a file resource on a live session, and the file appears in the container with no restart |
| TV-4 | The maximum idle time of a session and the rule of a container recycle. What survives: `/workspace`, outputs, uploads, the memory store mount |
| TV-5 | `usage.active_seconds` does not grow while the session is idle |
| TV-6 | A client can trigger the native compaction of one given thread, or lower its compaction threshold. When no client can, `compact-after-dream` and `compact-at` have no effect, and the platform compacts only near the maximum context (D61) |
| TV-7 | The output file list: the subdirectory in the file name, the file ID after an overwrite, the size, a hash field, a removed file |
| TV-8 | The container has `git`, and `git clone` works from a read-only bundle under `/mnt/session/uploads/` |
| TV-9 | Queued messages that merge into one turn give one `session.status_idle`, and each `user.message` gets a `processed_at` |
| TV-10 | How `ant` sends the workspace ID on each call (a flag or an environment variable) |
| TV-11 | A bash 3.2 form of the event stream loop (the CLI example uses `exec {fd}<`), and the behavior of `ant` when the stream breaks |
| TV-12 | The command that enables the plugin at project scope, and the `Stop` hook that results in `.claude/settings.json` |
| TV-13 | Claude runs `/cc-session-scribe:run` when the user asks in plain words, and Claude finds the `apply` program after an ask |
| TV-14 | `span.model_request_end` gives enough token data to compute the context fill of each thread |
| TV-15 | The storage limits and the retention of uploaded files and output files. The part files stay stored, so the stored bytes grow with each sync |
| TV-16 | Under `always_allow`, no call of the agent toolset waits for a confirmation, for `bash` and `git` |
| TV-17 | `limited` networking with no `allowed_hosts` still lets the agent use `git` on local paths |
| TV-18 | The org accepts `multiagent_20261001`. `ant` 1.40.0 or later resolves the relative helper paths when the framework names the files and passes `--lock-file`. Whether the lead file alone applies its helpers |
| TV-19 | The lead sends each task to the same helper thread across turns. The helper threads survive an idle period and a container recycle |
| TV-20 | After a change of a helper file only, `ant apply` gives the lead a roster that points to the new helper version |
| TV-21 | The `Stop` hook output that makes Claude show the apply message and ask. `stop_hook_active` is true on the next `Stop` event |
| TV-22 | The apply gate and the line count fit inside the 100 ms of the hook, for a project with three jobs and one global job. `git rev-parse HEAD:<path>` is a faster hash option |
| TV-23 | `ant apply` resolves `skills: [../skills/<name>]` in an exported helper file. A change of the skill files alone gives each helper that references it a new version |
| TV-24 | `ant apply` uploads a skill directory as a custom skill of the workspace. Two projects that declare the same name get two skills or collide. `ant` can list the custom skills and the memory stores for the orphan report |
| TV-25 | The source path of a plugin skill in the plugin cache, and which version directory the framework reads when the cache holds more than one |
| TV-26 | A session that pins an agent version keeps the skill version of that agent version, or it resolves `latest` again |
| TV-27 | The insight-observer lead sends each proposal to the same reviewer thread |
| TV-28 | The file count of a session against the 999 limit. Measure the part files that an active project adds in one day, and the file count of the project directories of a large project. Check that a removed resource frees a slot, and that one file ID can be a resource of a new session after a rotation |
| TV-29 | The waiter can read the session-level `usage.list_cost` at each idle as a running total. A session retrieve shows the budget and the current cost, for the check of the sender |
| TV-30 | A budget change on a session at `budget_reached` resumes the same session |
| TV-31 | `ant apply` creates a memory store from `memory_store.yaml` and records it in the lock file. The store attaches at create next to file resources, mounts at `/mnt/memory/<store>/`, and keeps each agent write. A memory list through `ant` gives `content_sha256` for each memory |
| TV-32 | A lead on Claude Haiku 5.5 routes each scribe message and each dream message to the correct helpers in the correct order, ends an empty scheduled dream with no helper call, and runs the dream helper on an empty on-demand dream |
| TV-33 | A session can stay `running` with no events past the waiter bound. When it can, add an interrupt rule |
| TV-34 | The cost of a dream turn with no pending notes |
| TV-35 | Claude Code registers no agent from a cloud `agent.md` with no `description` in `.claude/agents/<job>/`, also a lead whose frontmatter holds the framework keys, and reports no error |
| TV-36 | A launchd entry runs a missed slot after a wake. The cron form or the systemd timer form on the VM |
| TV-37 | A credential that the user adds to a vault, or rotates in it, reaches a session that is already running with that vault. The docs say only that an `injection_location` update takes effect on the next operation of a running session (`tools`) |
| TV-38 | The `ant` list commands of agents, environments, memory stores and vaults return the name or the `display_name` and the `metadata` of each piece. `ant apply` accepts a lock file that the framework writes with found IDs, and then updates those pieces and creates no duplicate |

### 8.2 Verification spike (before any build phase)

Before any build phase, a verification spike runs on the VM. It checks each TV item whose failure
breaks the always-on session model.

1. Run TV-3, TV-4, TV-5, TV-8, TV-17, TV-18, TV-19, TV-28, TV-31, TV-32, TV-33, TV-34 and TV-35.
2. Record the result of each item as pass or fail, with the command and its output.
3. Stop at the decision gate, and report the results to Lei through the coordinator.
4. On a pass of all items, the build phases can start.
5. On a fail of any item, the work stops and returns to Lei. The builder does not pick a fallback
   alone. Two fallbacks are already Lei's decisions:
   - TV-32 fails: the template lead becomes Claude Sonnet 5.5 (D9).
   - TV-31 fails, or the memory store does not fit: the job declares a write-back of its state and a
     `restore: true` upload to each new session (D4).
6. After TV-28, Lei picks part files or one archive for each sync (D29).

The spike spend counts against the test budget (section 9.2).

### 8.3 Open questions

1. **VM credential and workspace.** The mechanism is decided: the credential step reads a file
   outside the repository or an environment variable on the VM (D35). Still open: which API
   credential and which workspace the VM test sessions use. Lei answers at test-setup time.

## 9. Builder notes and acceptance tests

### 9.1 Builder notes

The builder decides these items inside the design. Each choice must agree with sections 2 to 5.

- The exact form of the `jobs`, `manifest`, `ledger` and `config` files.
- The script names and the split of the shared bash code.
- The hash form of the apply gate: committed content only for the `git` source, `job-hash` and
  `skill-hash` apart, and 100 ms (TV-22).
- The `git` command that finds the repository that tracks the job files.
- How a `<n>msg` value of `scribe-cadence` maps onto the transcript line count of `dispatch`.
- When a Claude Code session counts as ended for the `dispatch` cleanup.
- The form of the PID file in each lock directory, and the short wait of each lock (section 2.1).
- How the sender reads whether the last turn of the job pair failed, for example from the last
  `stop_reason` or a `session.error` event in the event list (section 3.1, step 9).
- How the sender finds the last complete line of a transcript range (section 3.1.1).
- The merge form of the git write-back with no working tree of the user, for example
  `git merge-tree --write-tree` and `git update-ref` (section 3.5).
- The form of the store fingerprint (section 3.5).
- The form of the redaction rules.
- The form of the template version and of the change record of each version. `job-verify` reports a
  newer template with its changes, and never merges (D2).
- The text of the scribe header, the dream header and the apply message of the hook.
- The name form of a part file and of a new base.
- How a new session gets the files of the manifest: attach each existing file ID, or upload a
  transcript whole one time (TV-28).
- The form of the project-ID placeholder, for example `{{project-id}}`.
- The exact name form of each cloud piece (section 2.4), and the `metadata` keys of the vault.
- The YAML parse of the lead frontmatter, and the removal of the framework keys at export. The
  removal keeps each cloud field and the prompt body unchanged.
- The input form of the `credential` command for each credential kind. An `mcp_oauth` credential
  needs an access token and, for a refresh, a refresh token, a client ID and a token endpoint
  (`tools`).
- How the `jobs` row records that the gate already reminded the user of a missing credential, so
  that the reminder comes one time for each `job-hash`.
- Under the recovery fallback, where the framework records the found memory store ID (section
  3.4.2).
- The resource count below 999 and the thread count below 25 that cause a rotation.
- The scheduler units behind the scheduling command.
- The rewrite of the three templates into the job dir form, with the framework keys in the lead
  frontmatter, the default models, `always_allow`,
  no web tools and a version number. daily-journal declares `asd-ste100-skill` and
  `asd-ste100-patches`. Each helper prompt keeps its state in the memory store. The insight-observer
  template declares its git write-back with `ref: scribe/insight-observer`.
- The routing prompt of each template lead, the insight-observer chain and the empty-pending check
  included.
- The `job-verify` rules: the keys, the opt-ins (a networking mode other than `limited`, an enabled
  `workflows` or `inline_agents`, and a git write-back with `merge: true` included), the deny list,
  a key that tries to turn the redaction off, the template drift, the roster (at most 20 entries,
  no `multiagent` in a helper), the skills (each name resolves), the job dir (a lead `agent.md` with the `cc-session-scribe` key, no
  `description` field, a report of a directory with cloud job files and no such lead) and the
  services (each `credential` form, a `mcp` URL for `mcp_oauth` and `static_bearer`, at least one
  host for an `env:` form, and a loud flag for each service).
- The cleanup command for rotated sessions, which runs only on an explicit request of the user.

The builder does not decide the open questions or the principle changes.

Platform items (D35):

- The glue runs on macOS bash 3.2 and on Linux. Use only forms that work with the BSD tools of macOS
  and the GNU tools of Linux, for example for `stat`, `date` and `sed -i`. Keep the `mkdir` locks.
- The credential step reads the API key for each `ant` call: the Keychain on macOS, a file outside
  the repository or an environment variable on the VM. No key goes into the repository.
- This repository is public. No document or committed file of it holds an agent ID, a session ID, a
  workspace ID or a key. This rule covers the framework repository only.

Cutover record, 2026-11-27 (D10). The old system is cleared:

1. The old launchd dream job `io.tristone.cc-session-scribe-dream` was removed.
2. The old plugin `cc-session-scribe@cc-session-scribe-dev` and its marketplace were uninstalled.
3. `~/.cc-session-scribe/` and the old store data directory were deleted.
4. The old user-scope job agents in `~/.claude/agents/` were removed in the dot-claude repository.

The journal files that the old daily-journal wrote into project repositories belong to those
projects. Nobody changed or removed them. The new state uses `~/.cc-session-scribe/` directly.

### 9.2 Test budget

- All VM test sessions together use at most $20 of the monthly API credit (D36). This includes the
  spike and the acceptance tests.
- Each test session gets a session budget that fits inside the rest of the $20.
- The test runner records the `usage.list_cost` of each finished test session. It starts no new
  test session when the rest is smaller than the budget of that session.

### 9.3 Acceptance tests

Run each test on the VM. Each test is pass or fail.

1. A `Stop` hook in a project with two due jobs and one global job exits 0 in less than 100 ms on
   the "both hashes equal" path: `time bash scripts/hook.sh < stop-event.json` prints less than 0.1 s.
2. No `claude` process runs during a turn: `pgrep -f 'claude -p'` prints nothing while a job
   session is `running`.
3. A second trigger with no change sends nothing. Run one `Stop` hook, then a second one with no
   change of a synced file. The event list holds one new `user.message`, and the manifest holds no
   new `up` line.
4. Under `worktrees: merge`, a hook in a linked worktree uses the project ID of the main repository.
   No other project ID directory appears.
5. A deny-listed file never uploads: the manifest holds no `up` path that matches `.env*`, `*.pem`,
   `*.key` or `credentials*`. A bundle whose history holds such a path still uploads, and the log
   holds no refusal.
6. A daily-journal dream writes back into the gitignored target:
   `ls <project-root>/daily-journal/<date>.md` succeeds, and `git status --porcelain` prints no
   tracked change.
7. A git write-back with a new `ref` leaves the working branch alone: `git -C <target> rev-parse
   HEAD` is the same before and after, and `git -C <target> branch --list <ref>` prints the
   declared ref.
8. A killed waiter loses no result. Kill the waiter during a dream turn, then run the next scheduled
   trigger. The manifest holds a `down` line for each output of that dream.
9. A committed edit of a known job applies with no question and rotates. Commit a change of
   `scribe/agent.md`, and run one `Stop` hook. The hook returns no message, the lock file shows a new
   helper version, and the next send goes to a new session ID in `jobs`.
10. Each new session has a budget: `ant beta:sessions retrieve` prints the `budget.max_list_cost`
    from `session-budget-usd`.
11. A failed dream keeps the pending notes. Interrupt a dream turn. The memory list still holds the
    pending notes, and the next dream trigger processes them.
12. A removed lock file recovers the pieces. Apply a job, copy its lock file, remove the lock file,
    and run `apply <job>`. The plan reports each piece as recovered and none as new. After the yes,
    the new lock file holds the same agent IDs, environment ID, memory store ID and vault ID as the
    copy. `ant beta:agents list` shows no new agent of the job pair, and the orphan report is empty.
13. Only the apply gate and the `apply` program run `ant apply`. Change `job-hash` in `jobs` by hand,
    and run one scheduled scribe send and one scheduled dream send with no `Stop` hook. The lock
    file is unchanged (`shasum`), and the log holds no `ant apply` line.
14. Each role runs on its own model: the thread list (`GET /v1/sessions/{sid}/threads`) shows the
    scribe helper on `claude-sonnet-5-5` and the dream helper on `claude-opus-5-5`.
15. The lead reuses the helper threads: after three scribe turns and one dream turn, the thread list
    holds one scribe thread and one dream thread.
16. Under `worktrees: merge`, a worktree copy is never applied. After a committed change of a job
    file in a linked worktree only, a `Stop` hook there leaves `jobs` unchanged.
17. A global job runs as a job of the `~/.claude` project. A `Stop` hook in project P sends to the
    session in `~/.cc-session-scribe/<claude-id>/jobs`. `~/.cc-session-scribe/<P-id>/jobs` holds no
    row for that job.
18. The test spend stays inside the test budget: the sum of the `usage.list_cost` of all VM test
    sessions is $20.00 or less.
19. Under `worktrees: separate`, a hook in a linked worktree uses the project ID of that worktree,
    and the manifest holds only transcripts from the `~/.claude/projects/` directory of that
    worktree.
20. A new job asks one time. Add and commit a new job, and run one `Stop` hook. The hook output
    holds the apply message, and `jobs` holds the row with `asked`. A second hook with
    `stop_hook_active: true` returns no message. A third hook after a "no", with no change of a job
    file, returns no message.
21. A yes applies the job. After the yes, `jobs` holds `applied`, the lock file holds the agent IDs
    and the memory store ID, and the scheduler lists the schedule entries of the job.
22. An uncommitted edit never applies. Change `scribe/agent.md` with no commit, and run one `Stop`
    hook. The hook returns no message, and `job-hash` is unchanged.
23. A new job with no commit takes the ask path. Create a job dir with no commit, and run one `Stop`
    hook. The hook output holds the apply message, and the lock file holds no piece of the job.
24. A lost lock file never causes a background apply. Remove the lock file, commit a change of
    `scribe/agent.md`, and run one `Stop` hook. The hook output holds the apply message, and
    `ant beta:agents list` shows no new agent of the job pair.
25. The apply installs the schedule entries. For a job with `scribe-cadence: 2h` and a
    `dream-schedule`, the VM scheduler lists two entries, and `launchctl` never runs. For
    `scribe-cadence: 5msg`, it lists one entry. After the removal of the job dir and one `Stop` hook,
    it lists none, `jobs` holds no row for the job, and the log holds the removal (D78).
26. The insight-observer reviewer gates the staging. Seed a dream with two proposals, and make the
    reviewer drop one. The staged output under `proposals` holds only the kept proposal, and the
    thread list holds one reviewer thread.
27. A skill change applies the job again. Change one file of a declared skill in
    `~/.claude/skills/<name>/` with no commit, and run one `Stop` hook. The hook returns no message,
    `skill-hash` changes, and the lock file holds the new skill version.
28. The project skill wins the lookup. With a skill of the same name and different content in
    `<project-root>/.claude/skills/` and `~/.claude/skills/`, the exported `<src>/skills/<name>/SKILL.md`
    has the content of the project copy.
29. `job-verify` checks that each declared skill resolves. A job that declares a skill name that
    resolves in no directory gets an error that names the skill, and the next apply of the job
    stops with that name in the log. A job that declares `asd-ste100-skill` with no
    `asd-ste100-patches` gets no warning (D63).
30. `job-verify` enforces the roster limits. A lead with 21 entries fails. A helper file with a
    `multiagent` block fails.
31. A directory with no lead `agent.md` is not a job. Create `.claude/agents/<name>/` with an
    `environment.yaml` and no `agent.md`, and run one `Stop` hook. The hook returns no message, and
    `jobs` holds no row for it. `job-verify` reports the directory.
32. A transcript append uploads only the new bytes. Record the size `S`, append one line of `N`
    bytes, and run one scribe send. The last `up` line of the transcript ends in `.part-<S>` with
    the size `N`.
33. A rewritten transcript uploads whole. Cut a synced transcript to half, and run one scribe send.
    The manifest holds a new base with the full current size, and the log holds the reason.
34. A new worktree joins the sync. Under `merge`, run `git worktree add`, run one Claude Code
    session there, and run one `Stop` hook. The manifest holds an `up` line from the
    `~/.claude/projects/` directory of the new worktree.
35. The export writes the project ID. Under `separate`, run the dry run of `apply <job>` in a linked
    worktree. The exported `agent.md` holds the project ID of the worktree, and the committed file
    holds the placeholder.
36. The waiter downloads only changes. Run two dream turns, where the second changes one output
    file. The second collect adds a `down` line for that file only.
37. The total cap stops new work. Set `monthly-cap-usd` below the month total of the ledger, and run
    one `Stop` hook and one dream trigger. No job session gets a new `user.message`, and the log
    holds the cap reason. Change the month of the ledger rows to the previous month, and run one
    `Stop` hook. The job session gets one new `user.message`.
38. The ledger counts each turn one time: after two scribe turns, the ledger row grew by the growth
    of the session `usage.list_cost`, within one cent.
39. The redaction replaces secret-like strings. Append a transcript line with strings that start
    with `sk-ant-`, `ghp_` and `AKIA`, and a `-----BEGIN ... PRIVATE KEY-----` block, and run the
    redaction step. The output holds `[REDACTED]` four times and none of the four strings. The
    sender uploads the part.
40. No job key turns the redaction off. Section 4 lists no key for the redaction. A lead with an
    extra frontmatter key that tries to turn the redaction off fails `job-verify`, and the next
    upload of that job still holds `[REDACTED]` in place of a test secret (D77).
41. A session at its budget pauses and resumes. Give a test session a small budget, and run scribe
    turns until `budget_reached`. A further `Stop` hook adds no `up` line. Delete the ledger rows of
    the current month, and run one send. The same session ID gets the next `user.message`, and its
    notes cover the transcript lines of the paused period.
42. A failed turn loses no content. Interrupt a scribe turn, append one transcript line, and run one
    scribe send. The notes of the second turn cover the lines of the interrupted turn and the new
    line. The test may read the store. The framework never does.
43. The advance check warns. Use a test scribe helper that never writes to the store, and run one
    scribe send with new bytes. The log holds the advance warning.
44. The cursor survives a rotation. Run one scribe turn, clear `session-id`, and run one scribe send.
    The new session has the same memory store attached, and the new turn does not process the lines
    of the first turn again.
45. `job-verify` reports template drift. With `template: daily-journal@v1` in a copy and the template
    at `v2`, the output holds a reminder with the changes of `v2`, and the copy is unchanged.
46. Untracked job files take the ask path. Where no repository tracks the job dir, apply a job,
    edit one job file, and run one `Stop` hook. The hook output holds the apply message, and
    `jobs` holds the new `job-hash` with the state `asked`. A second `Stop` hook with no change
    returns no message. After the yes, the state is `applied` (D64).
47. The on-demand command starts a phase early. Run `/cc-session-scribe:run <job> dream test note`
    outside the dream schedule. The event list holds one dream `user.message` whose header holds
    `test note`. Run `/cc-session-scribe:run <job> review`. The command fails, and the event list
    holds no new `user.message`.
48. The templates use `always_allow` and no web tools: each template `agent.md` has
    `permission_policy: always_allow`, and none turns on `web_search` or `web_fetch`.
49. A job monthly budget stops only that job. Set `monthly-budget-usd` of job A below its ledger
    total, and run one `Stop` hook. Job A gets no new `user.message`, and job B gets one.
50. An empty scheduled dream calls no helper. With no pending notes, run one scheduled dream send.
    The thread list holds no new dream thread, and the event list holds no `send_to_agent` call of
    the lead.
51. No compaction step starts a new thread. With `compact-after-dream: true` and no native trigger
    (TV-6), run two dream sends. No header holds a compaction field, and the thread list holds one
    dream thread (D61).
52. The waiter has a wall-clock bound. Set the bound to one minute, and send a long dream task. The
    waiter exits after one minute, and the log holds the raw status. The next trigger collects the
    outputs.
53. The housekeeping runs at a send. Leave a stale sender lock of the job pair, with a PID file that
    names a process that is not alive. Also leave a `dispatch` file of an ended session whose
    transcript the manifest holds up to its current size. Run one send. Both are gone. A
    `dispatch` file of an ended session with bytes that no send uploaded is still there after
    that send, and is gone after the next send (D67, D68).
54. The export removes the framework keys. Run the dry run of `apply <job>`. The exported lead holds
    no framework key of section 4, and its other frontmatter fields and its body are the same as
    the committed file. The committed lead still holds the framework keys.
55. A recovery with no match creates new pieces. Remove the lock file of a job pair whose pieces
    have different names, and run `apply <job>`. The plan reports each piece as new.
56. A declared credential that is not set takes the ask path. Apply a job with one `env:` service
    and no credential. `jobs` holds `needs-credential`, a scribe send adds no `up` line, and the
    next hook output holds the reminder with `cc-session-scribe credential set <job> <service>` and
    `apply <job>`. After that command, `jobs` holds `applied`. In a second run, remove the service
    from the job instead, commit, and run one `Stop` hook: `jobs` holds `applied` (D73).
57. No secret goes into a file. After test 56, `grep -r` for the test secret in the job dir, in the
    temporary export directory and in `~/.cc-session-scribe/` prints nothing. The exported
    `vault.yaml` holds only `type`, `display_name` and `metadata`.
58. Each job pair gets its own vault. Apply two jobs of one project that declare the same service.
    The lock files hold two different vault IDs. `ant beta:sessions retrieve` of each job session
    shows only the vault ID of its own job pair in `vault_ids`.
59. The export adds the service hosts and the MCP toolset. The exported `environment.yaml` holds
    each `hosts` entry and the host of the `mcp` URL in `allowed_hosts`. Each exported helper holds
    the MCP server and an `mcp_toolset` with `permission_policy: always_allow`.
60. An empty on-demand dream runs the dream helper of a template job. With no pending notes, run
    `/cc-session-scribe:run <job> dream`. The header of the dream `user.message` holds `on-demand`,
    and the event list holds one `send_to_agent` call of the lead to the dream helper.
61. A scheduled send of a global job syncs each session of the job. Give the global job a
    `dispatch` file of one Claude Code session in project P and one in project Q. Run the schedule
    entry of the job. The manifest holds an `up` line for the transcript of each of the two sessions.
    Repeat with a time-form global job (`scribe-cadence: 30m`) and no `dispatch` file: run one
    `Stop` hook in a session of P and one in a session of Q. Each session now has a `dispatch` file
    of the job, and the next run of the schedule entry gives an `up` line for each of the two
    transcripts (D68).
62. Each Claude Code session writes its own `dispatch` file. Run one `Stop` hook in each of two
    Claude Code sessions of one project. `ls ~/.cc-session-scribe/<project-id>/<job>/dispatch/`
    prints the two session IDs, and each file holds one integer.
63. A failed scribe turn is sent again with no new content. Interrupt a scribe turn, change no
    synced file, and run one trigger. The event list holds one new scribe `user.message`, and the
    manifest holds no new `up` line (D74).
64. A rotation with an uncollected turn collects the old session. Run one dream turn that writes one
    output, and kill its waiter before the collect. Commit a change of `dream/agent.md`, and run one
    `Stop` hook. The manifest holds a `down` line for the output of the old session. The ledger row
    of the month grew by the `usage.list_cost` of the old session, within one cent, and the ledger
    holds one row for the job pair and the month. `jobs` holds an empty `session-id` and an empty
    `last-cost` (D65).

    Then check a running turn. Send a long dream task that writes one output at its end. While the
    turn runs, commit a change of `dream/agent.md` and run one `Stop` hook. The log shows that the
    rotation step waited for `session.status_idle` of the old session before the collect. The
    manifest holds a `down` line for the output of that turn. The ledger row grew by the final
    `usage.list_cost` of the old session, within one cent. `jobs` holds an empty `session-id` and
    an empty `last-cost`.

    Then check the bound. Set the bound to one minute, and repeat the running-turn check with a turn
    that runs longer than one minute. The rotation step clears `session-id` and `last-cost` after
    one minute. The log holds the warning that outputs and cost written after the clear may be
    missed (D80, D81).

    Then check a terminated session. Send a long dream task. While the turn runs, archive the test
    session with `ant beta:sessions archive <session ID> --beta managed-agents-2026-04-01`. Then
    commit a change of `dream/agent.md` and run one `Stop` hook. The log shows that the rotation
    step ended its wait within one minute and did not wait for the bound. `jobs` holds an empty
    `session-id` and an empty `last-cost` (D81).
65. A git write-back with `merge: true` merges into the declared ref. Give the declared `ref` in the
    target a commit that the bundle does not hold, and run one dream turn. `git -C <target> log -1
    --format=%P <ref>` prints two parents, and the output of `job-verify` flags the merge opt-in
    (D58, D59).
66. A `git` source asks again for a new `job-hash`. Add and commit a new job, run one `Stop` hook,
    and answer "no". Commit a change of `scribe/agent.md`, and run one `Stop` hook. The hook output
    holds the apply message, and `jobs` holds the new `job-hash` with `asked` (D64).
67. The file lock keeps `jobs` whole. Run the `credential` script and a waiter collect of a
    different job of the same project at the same time, 20 times. After each run, `jobs` holds each
    row with each column, and the two new values are both present (D57).
68. A skipped trigger keeps the old count. Hold the sender lock of the job pair, and run one `Stop`
    hook that makes a count-form job due. The `dispatch` file holds the old count. Remove the lock,
    and run one `Stop` hook. The sender sends one message, and the `dispatch` file holds the new
    count (D75).
69. Each transcript part ends at a line boundary. Append one complete line and one half line with
    no newline, and run one scribe send. The new part ends with a newline and holds no byte of the
    half line (D76).
70. `job-verify` flags the networking and the agent opt-ins. A job with a networking mode other than
    `limited`, and a lead with `workflows` or `inline_agents` enabled, each get a loud flag in the
    `job-verify` output (D71).

## Appendix A. Decision log

"Lei" means Lei's decision. "Coordinator" means the coordinator's call, which Lei can reverse.

| # | Question | Options | Picked | By | Why |
|---|---|---|---|---|---|
| D1 | Where the tools run | Cloud (`config.type: cloud`). Self-hosted worker | Cloud | Lei | A self-hosted worker is a local process again, and it brings back the queue block of reason 2 |
| D2 | Job install | Copy of the template. Versioned reference plus overrides | Copy, option A. Each copy records `template: <name>@v<n>`, and `job-verify` reminds of a newer template with its changes and never merges | Lei | Reason 3 asks for per-project requirements. Cost: a template fix does not reach the copies |
| D3 | Session grain | One session for each job pair. One for each project. One for each Claude Code session × job | One for each job pair ("reading 2") | Lei | One context for scribe and dream, and jobs stay independent. One for each project couples jobs. One for each Claude Code session gives many cold sessions |
| D4 | Cross-session state | Outputs dir plus a local `pending/` mirror and a progress file download (the earlier pick). Memory store. Job-declared write-back with `restore: true` | Memory store for each job pair. Fallback after the spike: job-declared write-back with `restore: true` | Lei (reverses the earlier "no memory store") | The store survives a rotation with no download and no upload again. The earlier objections: attach at create only (each new session attaches it), workspace scope (the framework attaches only the ID of the lock file), immutable versions (the redaction lowers the risk), a second beta header (`ant` sends it) |
| D5 | Repository input | GitHub repository resource. `git bundle` upload | Bundle | Lei | No remote is needed, unpushed commits and all branches go up, and a bundle is one file |
| D6 | Dream trigger | Scheduled deployment. Local trigger | Local trigger | Coordinator | A deployment makes a new session for each run (the sources suggest it, not verified), which breaks D3 |
| D7 | Result collection | A. The next hook collects. B. A waiter for each send. C. A periodic sweep (the earlier safety net) | B, plus a collect at the start of each scheduled trigger. C is deleted | Lei | A puts work in the 100 ms hook. C needs a global tick. Accepted consequence: when a waiter dies, its results arrive at the next trigger of the job |
| D8 | Time triggers | A global tick (`tick.sh`) that runs the dream trigger, the sweep and the housekeeping. Schedule entries for each job pair | Schedule entries for each job pair. The apply installs them. A count-form cadence stays in the hook. The union form uses both, first one wins. Housekeeping runs lazily at each send | Lei | No global process. Each job owns its triggers |
| D9 | Roles and models | A. One agent for both phases. B. A router lead plus a helper for each role | B. Defaults: Haiku lead, Sonnet scribe and reviewer, Opus dream. When TV-32 fails, a Sonnet lead | Lei | Scribe runs often and dream rarely, so each role uses a model that fits its cost |
| D10 | Cutover | Dual run. Migration. Start over | Start over. The old system was cleared on 2026-11-27 | Lei | The old system stopped a long time ago |
| D11 | Who runs `ant apply` | A. Only a manual command. B. An apply gate in the `Stop` hook | B, plus the `apply` program after a yes. No other process runs it | Lei (the "no other process" rule: coordinator, kept) | A committed edit applies with no user step, and a new job asks one time |
| D12 | Global jobs | A render copy in each project. `~/.claude` as a project | `~/.claude` as a project. Project wins on a name clash | Lei | The user-scope hook sees all sessions. Independence is between jobs, not projects (coordinator's reasoning) |
| D13 | Worktrees | Merge into the main repository. Separate projects | Key `worktrees: merge \| separate`, default `merge`. The main-root copy is authoritative under `merge` | Lei | A feature branch is part of the project. In dot-claude, each worktree is the config of a different project. Fixes 3ST-15 |
| D14 | Helpers | A fixed scribe and dream pair. A roster that the job defines | Roster. The framework knows only the two entry points | Lei | The order and the helpers are the design of the job |
| D15 | insight-observer review | A. Reviewer helper in the roster. B. Outcomes grader. C. Self-review by the dream helper | A. The dream helper stages, so the lead writes no file | Lei | B fits one deliverable for each session. C is not independent |
| D16 | Skills | A. Copy into the job. B. Declare by name and upload at each apply | B. Companion warning in `job-verify`. Partly superseded by D63: no companion warning | Lei (the warning: coordinator) | A skill update reaches the cloud agent with no job edit |
| D17 | Sync transport | A. Files API, incremental. B. A tunnel from the cloud to the Mac | A | Lei | The container cannot reach the Mac, and a tunnel exposes the Mac |
| D18 | Completion | The `SCRIBE_RESULT` and `DREAM_RESULT` sentinels, relayed by the lead, with a `progress=` field. `session.status_idle` | `session.status_idle` | Lei | The platform reports completion. The relay was a failure point |
| D19 | Failure handling | Outcome classes, watchdogs, retry rules and time caps. Platform rescheduling plus catch-up | The platform reschedules (`session.status_rescheduled`). A failed turn does not advance the cursor, so the next trigger catches up. Log the raw status and `stop_reason`. One wall-clock bound on the waiter, about 30 minutes. When TV-33 shows hangs, add an interrupt rule | Lei | The cloud model makes the local machinery unnecessary |
| D20 | Dream due-ness | The units ledger and the dream watermark. The lead checks the pending notes | The lead checks, and ends with no helper call when pending is empty. The dream removes or marks each note it processes | Lei | The pending notes in the cloud are the state. A failed dream leaves them for the next trigger |
| D21 | Cursor | A local cursor at dispatch (old). The agent cursor in the outputs dir, with a format and a location that the framework fixes (earlier pick). The own cursor of the agent in the memory store | The own cursor of the agent. The framework reads only the `content_sha256` list of the store for the advance check | Lei. The earlier fixed format was a coordinator's call, now deleted | A failed turn loses no content. The framework chooses no location and no format |
| D22 | Local state | Separate files: `assets`, `sessions`, `sync-list`, `resources`, `events`, `units`, `watermarks`, `progress/`, `pending/`, `projects`. One `jobs` TSV | One `jobs` TSV for each project. The sync list is computed in memory. Each other fact comes from the API or the lock file. Rotation clears `session-id` | Lei | Duplicate and derivable state goes |
| D23 | Locks and dispatch | Many locks, a `dispatch` row with several columns. Two locks and one integer | The sender lock and the apply lock (superseded in part by D57: three lock kinds, and by D67: the stale-lock rule). `dispatch` holds one integer for each Claude Code session × job, with a cleanup of ended sessions. The scribe header no longer names the triggering session | Lei | The sender lock protects the manifest, which the old plan did not do |
| D24 | Dream context | A new thread for each dream. One persistent dream thread with compaction | Persistent thread. `compact-after-dream: true` and `compact-at: 50%`. Native compaction when a client can trigger it, else a summary in the memory store and a new thread that starts from it. Revised by D61: no fallback, and no new thread from a summary | Lei | The dream helper must keep its understanding of the repository to read the notes. A new thread each time loses it |
| D25 | Budgets | A session budget only. A monthly cap only. Both | Three layers: `session-budget-usd` (default $20), `monthly-budget-usd` (no default), total `monthly-cap-usd` (default $150). A reached budget pauses the job until next month. The reset raises the session budget at the first send of the month | Lei | A runaway session and the month total need separate guards |
| D26 | Untracked job files | Option A: read the files on the disk, and each change takes the ask path. The other options of the review are not recorded here | A | Lei | Without git, the framework cannot tell a finished edit from a half edit |
| D27 | Job location | A local subagent `.claude/agents/<job>.md` plus a cloud job dir `.claude/cc-session-scribe/agents/<job>/`. One job dir `.claude/agents/<job>/` | One job dir. D45 replaces its `job.yaml` with the frontmatter of the lead. No `cc-session-scribe` dir in `.claude`. Disabled global jobs: the plain file `.claude/agents/disabled-jobs` | Lei. The `disabled-jobs` location: coordinator | One place for each job. Claude Code registers only `.md` files with `name` and `description`, so it ignores `disabled-jobs` and each cloud `agent.md` |
| D28 | On-demand | A local subagent that runs `cc-session-scribe send`. One plugin command for all jobs. A free-form request path | `/cc-session-scribe:run <job> scribe\|dream [note]` | Lei | The local subagent is gone. A free-form path would be a third pipeline |
| D29 | Transcript upload form and the 999-file limit | A. Part files plus rotation. B. One archive for each sync. C. Decide after the spike | C. Part files stay as the provisional design. The rewrite check is a coordinator's call | Lei | TV-28 measures the file rate first |
| D30 | Tool policy | Not recorded | `always_allow`, web tools off by default | Lei | The container is isolated, and the write-back is the only step that affects the Mac |
| D31 | Upload safety | Deny list. Redaction. A git-history check | Deny list (coordinator, per the Safety principle). Redaction that no job can turn off (Lei). No git-history check (Lei) | Lei and coordinator | Paths and text need separate guards. The history check was rejected |
| D32 | Rules for job file content | A rule, a check or a README warning. None | None | Lei | What a user writes and publishes is the business of the user |
| D33 | Write-back | Copy, git branch, both | Both, as the job declares. Never force a ref. Never merge. Superseded in part by D58: the "never merge" part goes, and the job declares the ref | Lei | A gitignored target needs a copy. A reviewable change needs a branch |
| D34 | Template default models | Not recorded | Haiku 5.5 lead, Sonnet 5.5 scribe and reviewer, Opus 5.5 dream | Lei | Cost for each role |
| D35 | Platform | Not recorded | Both, through one scheduling command and one credential step | Lei | The test VM runs Linux |
| D36 | Test budget | Not recorded | At most $20 for all VM test sessions | Lei | The test spend uses the same credit |
| D37 | Dispatch idempotence | Not recorded | A trigger with no new or changed file sends nothing. The manifest gives this. Exception: D74 | Coordinator | A double hook or a union cadence must not send twice |
| D38 | Old sessions | Archive. Keep | Keep as a debug record. Cleanup only on a request of the user | Lei | Archive is permanent |
| D39 | Failed background apply | Not recorded | Retry at the next hook. The old session stays in use | Lei | A transient failure needs no user step |
| D40 | Lock file location | In the repository. Outside | `~/.cc-session-scribe/<project-id>/claude-lock.json` | Lei | The framework repository is public |
| D41 | Project ID in the cloud files | Written in the job files. A placeholder that the export fills | Placeholder | Lei | One set of job files serves the main repository, each worktree and `~/.claude` |
| D42 | `workflows` and `inline_agents` | On (the default). Off | Off | Lei | The reason for D9 is cost, and a workflow run starts many agents |
| D43 | Manifest scope | A. One manifest for each job pair, and each job uploads its own copy. B. One upload that the jobs of a project share | A. Revisit when the uploads prove slow | Lei | An upload costs no tokens, because tokens count only when the agent reads. So the second copy costs little, and independent jobs are simpler |
| D44 | Recovery after a lost lock file | Not recorded | At apply, write the project ID and the job name into the name or the metadata of each cloud piece. On a lost lock file, find the pieces by that name before the apply creates any piece, and write their IDs into a new lock file. The ask-path plan shows the recovered pieces and the new pieces. Fallback when TV-38 fails: recover only the memory store, create the agents, the environment and the vault again, and list the old pieces in the orphan report | Lei (accepted) | The memory store data survives a lost lock file |
| D45 | Job config location | A. Framework keys in the frontmatter of the lead `agent.md`. `job.yaml` | A. The export removes each framework key before `ant apply`. Replaces the `job.yaml` part of D27. Consequence: a directory is a job only when its lead `agent.md` holds the `cc-session-scribe` key | Lei | Principle provision 2 "Frontmatter API" stays true. The earlier claim that the API rejects unknown keys was not verified, and the removal makes it irrelevant |
| D46 | Third-party credentials | A. One vault for each job pair. B. One vault that the jobs share by name | A. Credentials only through the `credential` command, never in a file. A credential that is not set takes the ask path | Lei | Isolation: with B, a leak affects all jobs. Accepted cost: the user sets the same key one time for each job |
| D47 | Permission of the service tools | A. `always_allow` on each `mcp_toolset`. B. An allow list for each service | A | Lei | The same policy as the agent toolset (D30). Accepted risk: a wrong decision of the agent acts on the external service, and nothing blocks it |
| D48 | `dispatch` file grain | Accept or reject the proposal: one `dispatch` file for each Claude Code session, written by atomic rename | Accepted. The hook needs no lock | Lei | Two hooks of different Claude Code sessions never write the same file |
| D49 | Scheduled send of a global job | Accept or reject the proposal: the send syncs the transcript of each Claude Code session that has a `dispatch` file of the job | Accepted. Extended by D68: each send of a global job, from a hook or a schedule entry | Lei | Lei accepted the proposal of section 3.1. The `dispatch` files of the job name the Claude Code sessions that it observes |
| D50 | On-demand dream with no pending notes | Accept or reject the proposal: the template lead runs the dream helper also when the pending notes are empty | Accepted. Prompt text of the template lead, not a framework mechanism. Each job can change it. D20 stays true for a scheduled dream | Lei | The user asked for the turn |
| D51 | Service MCP servers and the helpers | A. An optional `helpers` field on a service entry. B. No field: each MCP server goes to each helper | B. The `helpers` field is rejected | Lei | Lei's words: "There is no need. They are already in a private sandbox." |
| D52 | Deploy scripts and provision 4 | A. The deploy scripts count as provision-4 glue. B. They do not fit provision 4 | A: `apply`, the skill export, the recovery and the `credential` command. No principle edit. The spec states the reading | Lei | No pipeline runs before the job is in place in the cloud |
| D53 | Read scope of the sync | A. Accept the broad sync. B. Each job narrows it | A. Conditions: the redaction of secrets before the upload, and a private sandbox for each job. No principle edit. The spec states the reason. A per-job narrowing key can come later, when a job needs it | Lei | The broad sync is the cost of full agent context |
| D54 | "Fully owns" and the API objects | A. It covers the API objects that the files of the user define. B. It does not | A. No principle edit. The spec states the reading | Lei | The files are the source. The cloud objects are a copy of them in the own account of the user |
| D55 | Safety principle wording | Keep the example `allow-bash`. Replace the example and add the deny-list rule | The approved text of section 7.1 item 8. `docs/principles.md` changes later through a 3ST proposal, not in this plan | Lei | `allow-bash` is gone. No opt-in lifts the deny list or the secret redaction |
| D56 | Output opacity and the advance check | A. Accept the reading. B. Reject it | A: the advance check reads only the paths and the `content_sha256` list of the memory store, never content. No principle edit. The spec states the reading | Lei | The check reads no output content |
| D57 | Writers of the shared files `ledger` and `jobs` | A. One short `mkdir` file lock for each shared file. B. No lock | A. A writer holds the file lock only around its read-modify-write of that file. Three lock kinds: the sender lock and the apply lock of each job pair, and the file lock of each shared file. Each writer takes it: the hook (`asked`), the apply, the waiter, the sender and the `credential` script for `jobs`, and the waiter and the rotation step for `ledger`. Supersedes the "two locks" part of D23 | Lei | Lei's words: "A." Two writers of one shared file must never write it at the same time |
| D58 | `dream.md` intent 16 and the git write-back | A. Keep intent 16 with a dedicated branch and no merge (the earlier approval). B. Remove intent 16 | B. The spec phase removes intent 16. The git write-back does what the job declares: a branch, a commit or a merge. The git entry declares its target ref in `ref`. The framework fixes no ref name, and a template ref is a template default. Supersedes the "never merge" part of D33 and the earlier approval of section 7.3 | Lei | Lei's words: "I think we should remove it. We should respect what is written in the job. Some jobs will create a branch and make changes there but never merge. But I think we should allow them to merge or to do whatever the job says." |
| D59 | A write-back that merges into an existing branch | A. An opt-in that `job-verify` flags. B. No flag | A. The job may still declare it | Coordinator | The Safety principle asks for a `job-verify`-flagged opt-in for each lift of the envelope |
| D60 | `sync-uncommitted` | A. Remove the key. B. Keep it | A. The cloud sees committed content only, through the bundle. The key, the patch upload and the worktree and main-root rule of the patch go | Lei | Lei's words: "A." |
| D61 | Compaction when no client can trigger it | A. The summary fallback with a new thread (D24). B. No fallback | B. Keep the persistent dream thread. Trigger the native compaction per `compact-after-dream` and `compact-at` when a client can. Otherwise do nothing, and rely on the automatic compaction of the platform near the maximum context. Never start a new thread from a summary. A dream summary, when a job keeps one, is job-owned state. Revises D24 | Lei | Lei's words: "B. A clean context is good to have. If we need to drop the context to get a clean context, then don't." |
| D62 | `last-dream` | A. Remove it. B. Keep it | A. The `jobs` column, the waiter write and the dream header field go. The dream header holds the date and the time, as the scribe header does. A job that needs the time of its last dream keeps it in its own memory store state | Lei | Lei's words: "A." |
| D63 | The companion-skill warning | A. Remove it. B. Keep it | A. `job-verify` gives no companion warning. It still checks that each declared skill resolves. Supersedes the warning part of D16 | Lei | Lei's words: "A." |
| D64 | The `asked` state of the apply gate | Not recorded | After an ask, `jobs` holds the new `job-hash` with `asked`. A `git` source with an `asked` row and a new `job-hash` asks again. Test 46 follows this rule | Coordinator | The review found that test 46 and the gate table disagreed, and that the table had no case for a `git` source with an `asked` row |
| D65 | Rotation and the waiter | Not recorded | The sender passes the session ID to the waiter as an argument. The waiter lists the outputs and reads the cost of that ID. It writes `last-cost` only when `session-id` in `jobs` still equals that ID. The rotation step takes the sender lock, collects the old session one time, and only then clears `session-id` and `last-cost` | Coordinator | Without it, a rotation loses the outputs and the cost of a turn that no waiter collected, and a late waiter writes a wrong `last-cost` |
| D66 | Lock order | Not recorded | A sender waits only a short time for the apply lock, then removes the sender lock and exits. A process that holds a file lock takes no other lock. A hook that finds a file lock held skips its write | Lei (the coordinator proposed it) | The rotation step of the apply takes the sender lock while it holds the apply lock, so a sender that waited for ever for the apply lock would cause a deadlock. Lei's words: "OK." |
| D67 | Stale locks | A lazy housekeeping step (section 3.8). A check at each acquisition | Each acquisition of any lock removes the lock first when its holder is not alive. The holder writes a PID file inside the lock directory. Supersedes the stale-lock part of D23 and of the housekeeping | Coordinator | The housekeeping ran under the sender lock, so it could never remove a stale sender lock |
| D68 | `dispatch` files and the sessions that a global job observes | Not recorded | The hook creates the `dispatch` file of a session for each job, count form and time form. Each send of a global job uploads the transcript of each session that has a `dispatch` file of the job, from whichever project, the triggering session included. The housekeeping removes the `dispatch` file of an ended session only after a send uploaded the last bytes of that session. Extends D49 | Coordinator | A time-form global job had no `dispatch` file, and the cleanup could drop the last bytes of a session |
| D69 | Scope of the redaction | Not recorded | The redaction covers the transcripts only. It does not scan the repository bundle or the `sync` paths. Only the deny list guards those. Section 7.1 item 5 and D53 state it | Coordinator | The earlier text said that the redaction removes each secret before the upload, which claimed more than the design does |
| D70 | Wording of the scribe message | Not recorded | The framework text says only that new files are synced, and never names a cursor. The lead prompt of the job holds each instruction about the cursor | Coordinator | The cursor is the own state of the agent (D21), so the framework text must not assume it |
| D71 | More `job-verify` opt-ins | Not recorded | `job-verify` also flags a networking mode other than `limited`, and an enabled `workflows` or `inline_agents` | Coordinator | The job files can set these, and each one widens the envelope or the cost (D42) |
| D72 | Precedence of the apply gate | Not recorded | The gate checks the cases in table order. A missing lock file comes first, before each hash case. "Both hashes equal: no action" applies only when the lock file exists | Coordinator | Two rows of the old table could match one state |
| D73 | `needs-credential` | Not recorded | The gate evaluates the state again when the job changes, so a removed service clears it at the next apply. The reminder names the `credential set` command and `apply <job>` | Coordinator | A state that only the `credential` command clears blocks a job that drops its service |
| D74 | A failed scribe turn | A. The sender sends also with no new bytes when the last turn of the pair failed. B. The next send waits for new content | A | Coordinator | With B, a failed turn waits for new content, and a quiet project never processes it |
| D75 | When the `dispatch` count advances | Not recorded | Only after the sender sent a message. A skipped or locked-out trigger keeps the old count | Coordinator | When the hook advanced the count, a skipped trigger lost the lines until the cadence came again |
| D76 | Boundary of a transcript part | Not recorded | Each part ends at a line boundary | Coordinator | A split line can hide a secret from the redaction rules |
| D77 | A job key for the redaction | Not recorded | No job key turns the redaction off. `job-verify` rejects a key that tries to. Test 40 checks this, in place of an undefined `redaction: false` key | Coordinator | Section 4 never defined a redaction key |
| D78 | Removal of a job from the project | Not recorded | An explicit removal step of the hook. A job dir that is gone, or a lead with no `cc-session-scribe` key, has its schedule entries and its `jobs` row removed, and the log holds the removal. A global job in `disabled-jobs` only leaves the job set of that project | Lei (the coordinator proposed it) | Test 25 needs the step. A global job keeps its entries, because other projects still use it. Lei's words: "OK." |
| D79 | Earlier coordinator's calls, now marked | Not recorded | No change of behavior. The template write-back defaults of section 3.5. An on-demand run obeys the budget caps. `limited` networking with no extra hosts is the default. A declared skill that resolves in no directory stops the apply of that job. The `worktrees` precedence rule of section 2.4. An uncommitted edit of a tracked job never applies (D11, D26) | Coordinator | The review asked that each of these show as a call that Lei can reverse |
| D80 | Rotation while a turn of the old session runs | A. Wait for the turn, then collect. B. Collect at once | A. The rotation step waits for `session.status_idle` of the old session, up to the waiter bound (30 minutes). Then it collects the outputs and the cost, and clears `session-id` and `last-cost`. At the bound, it collects what exists, clears, and writes to the log that the cost may be under-counted | Lei | A collect at once misses the outputs and the cost of the running turn. The wait causes no deadlock (section 2.1). Lei's words: "A." |
| D81 | Three gaps in the rotation wait of D80 | Not recorded | 1. At the bound, the log says that outputs and cost that the old session writes after the clear may be missed, not only the cost. The behavior of D80 does not change. 2. The wait ends early, with a collect at once, when the old session is `terminated` or archived, or shows a `session.error` event and no running turn. 3. A waiter that finds the sender lock held waits for it and never exits before its collect. After a rotation, it writes no cost and finds no new files | Coordinator | 1. The turn can still write outputs after the clear. 2. Such a session never becomes idle, so the wait would last the full bound. 3. No other process collects the turn of a waiter that exits, and the wait causes no deadlock (section 2.1) |
