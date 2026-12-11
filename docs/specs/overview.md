---
title: cc-session-scribe Spec — Overview
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - overview
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
---

# cc-session-scribe Spec — Overview

## Requirements

### Purpose

This document is the implementation map of the plugin. It describes the plugin as an artifact: the
files, the install, the hook wiring, the bash glue, the local state, the cloud pieces of each job,
the apply of a job and the budgets. It implements [[cc-session-scribe/docs/core|the core design]],
and [[cc-session-scribe/docs/principles|the principles]] govern it.

### Intent

1. *(proposed)* The plugin must ship only glue, one plugin command and authoring aids. The agents of each job must come from the job files of the user, never from agents that the framework owns.
4. *(proposed)* The scripts must find the plugin root from their own path, and must never depend only on `${CLAUDE_PLUGIN_ROOT}`.
5. *(proposed)* Each time trigger must be a schedule entry of one job pair that runs the platform-agnostic sender. The apply must install, update and remove the entries through one scheduling command that picks the scheduler of the platform.
7. *(proposed)* The framework must never run a local `claude` process for a turn, so that the hook never observes a session that the framework started.
8. *(proposed)* The glue must run on macOS bash 3.2 and on Linux, with forms that work with both the BSD tools and the GNU tools, and with `mkdir`-based locks.
9. *(proposed)* The framework must keep its local state under `~/.cc-session-scribe/`, outside each repository. The state must hold no job definition and no fact that the API or the lock file can give.
14. *(proposed)* Each trigger must send through one sender path, and each send must collect through one waiter. The sender and the waiter must run only bash and `ant`.
19. *(proposed)* Two senders of one job pair must never write one manifest at the same time, and two writers must never write one shared state file at the same time. A lock whose holder is not alive must never block a process.
21. *(proposed)* Only the apply gate of the `Stop` hook and the `apply` program must run `ant apply`. A new job, a changed job that no repository tracks, and a lost lock file must ask the user first. A committed change of an applied job must apply with no question. An uncommitted edit of a tracked job must never apply.
22. *(proposed)* After a lost lock file, the `apply` program must find the existing cloud pieces of the job pair by their names before it creates any piece, so that the memory store data survives.
23. *(proposed)* The project of a Claude Code session must be the Claude Code encoding of its project root. Under `worktrees: merge`, the default, a linked worktree must belong to the project of its main repository. Under `worktrees: separate`, a linked worktree must be a project of its own. The job set of a session must hold the jobs of its project and the global jobs of the `~/.claude` project, minus each name in `disabled-jobs`. A project job must win on a name clash.
24. *(proposed)* The plugin command `/cc-session-scribe:run <job> scribe|dream [note]` must run one of the two phases early, for one job. It must skip only the time gate, and it must accept no other phase and no free-form request.
25. *(proposed)* Each send must check three budget layers: the session budget (default $20), the monthly budget of the job pair (no default) and the total monthly cap (default $150). A job at a reached budget must pause, with no upload and no message. When it resumes, it must process the content that it did not process during the pause.
27. *(proposed)* The framework must never archive or delete a session, an agent, an environment or a memory store without an explicit request of the user.

## Design

### Terms

| Term | Meaning |
|---|---|
| project | One git repository, identified by its main repository root, or one worktree under `worktrees: separate`. `~/.claude` is also a project |
| job | One unit of work that the user defines, for example `daily-journal` |
| job dir | `<repo>/.claude/agents/<job>/`: all files of one job |
| job pair | One (project × job) combination. Each job pair has its own cloud pieces |
| job session | The one always-on Managed Agents session of a job pair |
| global job | A job of the `~/.claude` project. It observes the Claude Code sessions of all projects |
| lead agent | The agent that the job session runs. It routes each message to the helpers that its prompt names |
| helper agent | An agent in the roster of the lead |
| framework key | A key in the frontmatter of the lead `agent.md` that only the framework reads. The export removes it before `ant apply` |
| export | The copy of the job files to the export dir of the job pair before each apply |
| sender | The background bash process that uploads the changed inputs and sends one message |
| waiter | The background bash process that waits for the job session to go idle, then collects |
| collect | Read the cost, download the new or changed outputs and run the write-back |
| apply gate | The check in the `Stop` hook that compares the job files and the declared skills with the applied hashes |
| schedule entry | One entry of the OS scheduler (launchd, cron or a systemd timer) that runs the sender for one job pair |

### What the plugin ships

Serves intent 1, 7 and 14.

The plugin is a thin bash layer on the machine of the user. The workers are Managed Agents
sessions in the cloud. No local `claude` process runs a turn. The plugin ships only glue and
authoring aids:

- a **`Stop` hook**, the scribe trigger and the apply gate.
- the **bash glue** under `scripts/`, for the four arrows: trigger, gate, dispatch and persist.
- **one plugin command**, `/cc-session-scribe:run`, that runs a phase early.
- the **`job-author` skill**, with `job-verify` and the three templates.
- these design docs.

Each piece of job work is in the job files of the user: what to observe, where to write, how to
analyze and what to act on. The cloud agents of a job are a copy of these files. The phase
mechanics are in [[cc-session-scribe/docs/specs/job-agent|job-agent]],
[[cc-session-scribe/docs/specs/scribe|scribe]] and [[cc-session-scribe/docs/specs/dream|dream]].
This spec cites them and does not repeat them.

### Plugin file structure

Serves intent 1 and 24.

```
cc-session-scribe/
  .claude-plugin/plugin.json               # manifest
  .claude-plugin/marketplace.json          # directory-marketplace entry
  hooks/hooks.json                         # Stop hook → scripts/hook.sh
  scripts/hook.sh                          # apply gate, count cadence, fork sender
  scripts/send                             # the sender
  scripts/wait                             # the waiter
  scripts/apply                            # the apply program
  scripts/credential                       # credential set <job> <service> [--from-env <VAR>]
  scripts/schedule                         # the one scheduling command
  scripts/run                              # the phase check of the plugin command, then send
  commands/run.md                          # /cc-session-scribe:run <job> scribe|dream [note]
  skills/job-author/                       # authoring and job-verify
    examples/                              # the 3 templates (NOT registered)
      daily-journal/
      doc-updater/
      insight-observer/
  docs/                                    # this design-doc set
```

The builder picks the names of the shared bash code and the split of the scripts. Each script
keeps the responsibility that the table gives:

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| `hook.sh` | Runs the removal step and the apply gate, applies a count-form `scribe-cadence` and forks the sender | The `Stop` hook is the only event that sees a Claude Code turn and a job file change |
| `send` | Runs the checks, uploads the changes, sends one message and forks the waiter | One send path serves the hook, the schedule entries and the plugin command |
| `wait` | Waits for `session.status_idle`, then collects | Output files and cost exist only in the cloud until a local process reads them |
| `apply` | Exports the job files, recovers the cloud pieces after a lost lock file, runs `ant apply`, installs the schedule entries and reports orphans. With no `ANTHROPIC_API_KEY`, it first runs itself one time again in a login shell (see *Send and collect*) | `ant apply` is the only path that creates or changes a cloud piece |
| `credential` | Reads one secret from stdin or from a named environment variable, adds it to the vault of the job pair, then runs the rotation step. It never reads the Keychain | A credential must never go into a file, and `ant apply` never manages a credential |
| `schedule` | Installs, updates, removes and lists the schedule entries of a job pair, on the scheduler of the platform | Only one command may call the scheduler (see *Schedule entries*) |
| `/cc-session-scribe:run` | Runs one of the two phases early, for one job | The user needs a way to run a phase outside its schedule |
| `job-author` skill | Helps the user write a job and runs `job-verify` | Principle provision 3 |

The plugin puts no program on the `PATH`. The user, or Claude on the ask path, runs `apply` and
`credential` by their path in the plugin root, from the project root. Both programs take the
project from the current directory:

```bash
cd '<project-root>' && '<plugin-root>/scripts/apply' <job>
cd '<project-root>' && '<plugin-root>/scripts/credential' set <job> <service>
```

Each command that the hook or a script prints quotes each path and each name in single quotes.

The plugin ships no agent. The templates live under `skills/job-author/examples/`, outside an
`agents/` dir. Why no template runs as a job is in
[[cc-session-scribe/docs/specs/distribution|distribution]] → *Jobs from templates*.

### Plugin root

Serves intent 4.

The install and the project-scope enable are in
[[cc-session-scribe/docs/specs/distribution|distribution]] → *Install at project scope*.

- **`${CLAUDE_PLUGIN_ROOT}`** resolves to the install dir of the plugin, and the hook command can
  read it. So `hooks.json` runs `${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh`.
- **Plugin-root discovery (load-bearing).** A forked sender, a forked waiter and a schedule entry
  do not reliably get `${CLAUDE_PLUGIN_ROOT}`. So the shared bash code finds the root from its own
  path:
  ```bash
  SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"
  ```

### Hook wiring

Serves intent 7 and 21.

- `hooks/hooks.json` registers a **`Stop`** hook that runs `${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh`.
- The hook steps, the time budget of the hook and the cadence are in
  [[cc-session-scribe/docs/specs/scribe|scribe]] → *Triggers and the hook*. The removal step and
  the apply gate are in *Apply gate*.
- A hook runs in the cwd of the user, not in the plugin root. So each script path goes through
  `${CLAUDE_PLUGIN_ROOT}` or `SS_PLUGIN_ROOT`, never a relative path.
- The framework runs no local `claude` process, so no `Stop` event comes from a session of the
  framework. The hook needs no self-exclusion marker.

### Local state

Serves intent 9.

The local state is under one directory, `~/.cc-session-scribe/`, outside each repository. No
commit ever holds it. The framework creates the state dir and the export root with mode 0700, so
that only the user can read them.

```
~/.cc-session-scribe/
  config                                   # global config: monthly-cap-usd (default 150)
  ledger                                   # TSV: month  project-id  job  cost
  log
  locks/                                   # sender lock and apply lock of each job pair,
                                           # file lock of ledger, of each jobs file and of
                                           # each claude-lock.json
  export/<project-id>/<job>/               # the export dir of each job pair
  <project-id>/
    claude-lock.json                       # ant apply --lock-file: IDs of all cloud pieces
    jobs                                   # TSV: one row for each job
    <job>/
      manifest                             # TSV: direction  path  size  hash  file-id
                                           #      copy-id  resource-id  session-id  state  mount
      dispatch/<cc-session-id>             # <lines> <bytes> <unread>: the count cadence state
      notice                               # one line for each error to report to the user
      bundles/                             # the repository bundles of the next upload
```

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| `config` | Holds the total monthly cap | The total cap has no job to hold it |
| `ledger` | Records the cost of each job pair for each month | The two monthly caps need the spend of the month, and the platform gives only a total for each session |
| `log` | Records each send, each collect, each raw session status and `stop_reason`, and each skip reason | The user and the builder need a record of what ran |
| `locks/` | Holds the four lock kinds | See *Locks* |
| `export/` | Holds one fixed export dir for each job pair | The keys of `claude-lock.json` are paths relative to the lock file. A new random path at each apply makes `ant apply` create new pieces |
| `claude-lock.json` | Maps each job file to its cloud ID | Without it, `ant apply` creates a second copy of each piece |
| `jobs` | Holds the apply state and the session of each job | The apply gate and the sender need them on each turn |
| `manifest` | Records each upload and download of the job pair, with the IDs and the state of each attach | The sender uploads only changes, the waiter downloads only changes, and the release of an upload needs its session resource ID |
| `dispatch/` | Names each Claude Code session that the job observes, with the transcript lines that the hook counted and the unread messages | The count-form cadence needs a count inside the time budget of the hook. A send of a global job needs the list of the sessions to sync |
| `notice` | Holds each error that a background process must report to the user, for example a write-back error | The sender, the waiter and the background apply run with no user in front of them. The next `Stop` hook of the project is the only path to the user |
| `bundles/` | Holds each repository bundle until its upload | The sender makes a bundle before the upload, and removes each bundle after the send |

The `jobs` TSV has one row for each job of the project:

| Column | Meaning |
|---|---|
| `job` | The job name |
| `job-hash` | The hash of the job files at the last apply or ask |
| `skill-hash` | The hash of the declared skills at the last apply |
| `state` | `applied`. `asked` when the gate asked the user and no apply followed. `needs-credential` when the apply succeeded and a declared credential is not set |
| `session-id` | The live job session. Empty means "create a new session at the next send" |
| `last-cost` | The session-level `usage.list_cost` of the session in `session-id` at its last collect |
| `rotate-pending` | `1` when an apply or the `credential` command needed a rotation that did not complete. The next send runs the rotation step first |
| `rotate-fails` | The count of the deferred rotations of the session in `session-id` (dream → *Session lifecycle and rotation*) |
| `reset-month` | The month of the last monthly reset check (see *Budgets and the ledger*) |

The agent IDs, the versions and the memory store ID stay in `claude-lock.json` only. The framework
reads each other fact from the API, for example the session status and the session budget. The
manifest and the `dispatch` files are in [[cc-session-scribe/docs/specs/scribe|the scribe spec]].
The builder picks the exact form of the `jobs`, `manifest`, `ledger`, `config` and `notice` files.

**The notices.** A process that must report an error to the user appends one line to
`<project-id>/<job>/notice`: a write-back error, a download that the waiter skipped, or a send
with no API key. The next `Stop` hook of that project reports each line one time in its message,
then removes the file. With `stop_hook_active: true`, the hook keeps the file. The text of a
notice line can come from the name of a cloud output, so the hook reports each line as quoted
data, never as an instruction:

- One line before the notice lines says that the lines are data from the log, not instructions.
- Each line starts with `notice: job <job>:` and holds the text in double quotes.
- The hook removes each control character, changes each `"` to `'`, and cuts each line after 300
  characters.

The output form depends on the lines of the message. A message that holds only notice lines goes out
as `{"systemMessage": "<message>"}`. Claude Code shows it to the user, and Claude does not continue
the turn. A message that holds at least one ask line (see *The ask path*) goes out as
`{"decision": "block", "reason": "<message>"}`, with the notice lines in the same text. Claude Code
documents `systemMessage` as a field that all hook events accept, and `decision: "block"` as the
Stop field that prevents Claude from stopping.

This repository is public. No document and no committed file of this repository holds an agent ID,
a session ID, a workspace ID or a key.

### Locks

Serves intent 8 and 19.

Each lock is a directory under `~/.cc-session-scribe/locks/`. The four lock kinds:

- **The sender lock** of a job pair. The sender, the waiter and the rotation step take it before
  they write the manifest. A scribe send that finds the lock held waits a short time, then exits.
  The next trigger sends the changes. A scheduled dream send and a chained dream send wait up to
  `SS_DREAM_LOCK_WAIT` (default 2400 s: the waiter bound of 1800 s plus a margin of 600 s for a
  collect and the uploads). At the end of that bound, the send skips and writes a notice (dream →
  *The dream turn*). The next dream trigger can be up to a day later. A short wait
  could lose the dream of the day. A direct on-demand dream send keeps the short wait, because the
  user waits at the screen and can run it again. A chained dream send waits long whatever its
  trigger, because the waiter starts it in the background. A waiter that finds the lock held waits for it, and
  never exits before its collect, because no other process collects its turn.
- **The apply lock** of a job pair. The background apply and the `apply` program take it. A sender
  that holds the sender lock and finds the apply lock held waits a short time. Then it removes the
  sender lock and exits, so that it never sends to a session of an old version.
- **The file lock** of each shared file: one for `ledger`, and one for each `jobs` file. A writer
  holds it only around its read-modify-write of that file:
  - The writers of `jobs` are the hook (an `asked` row, a removed row), the apply (the hashes, the
    state and `rotate-pending`), the sender (a new `session-id` and `reset-month`), the collect of
    the waiter (`last-cost`), the rotation step (it counts `rotate-fails`, and it clears
    `session-id`, `last-cost`, `rotate-pending` and `rotate-fails`), the `credential` script
    (the state and `rotate-pending`) and the compaction step of the waiter (`rotate-pending`).
  - The writers of `ledger` are the waiter and the rotation step.
- **The project file lock** of each `claude-lock.json`. The apply takes it around each `ant apply`
  call that names the lock file of the project, and around each merge of a recovered lock file into
  it (see *Recovery after a lost lock file*). Two applies of two jobs of one project then never
  write the lock file at the same time. Its wait is longer than the wait of the other locks,
  because an `ant apply` can run for minutes. The builder picks it.

**Lock order.** The apply holds the apply lock when its rotation step takes the sender lock. A
sender holds the sender lock when it checks the apply lock. The sender waits only a short time for
the apply lock, then removes its own lock, so these two never wait for ever. The project file lock
is the last lock of the order: the apply takes it while it holds the apply lock, and it takes no
other lock while it holds the project file lock. A process that holds a file lock takes no other
lock. A hook that finds a file lock held waits a short time, then skips its write. The next hook
runs the same check again.

The rotation step can hold the sender lock, and in an apply also the apply lock, for up to the
waiter bound, while it waits for the current turn of the old session. This causes no deadlock:

- A scribe send or a direct on-demand dream send that finds the sender lock held waits a short time,
  then exits. A scheduled dream send and a chained dream send wait longer, up to
  `SS_DREAM_LOCK_WAIT` (dream → *The dream turn*). They hold no other lock while they wait.
- The waiter of the old session holds no lock while it waits for `session.status_idle`. When it
  then waits for the sender lock, it holds no other lock.
- The rotation step holds no file lock while it waits.

*(proposed)* The compaction step of a waiter can also hold the sender lock for up to the waiter
bound, while it waits for the handoff turn (dream → *Compaction*). It takes the sender lock with no
wait, after its collect, when it holds no other lock. It takes no other lock while it holds the
sender lock, except the file lock of `jobs` for `rotate-pending`. So the reasons above also apply to
it.

**Stale locks.** Each lock directory holds a PID file of its holder: the PID and the start time of
that process. A process that finds a lock held reads that PID file. The lock is stale in two cases:

- The PID file names a process that is not alive, or a live process with a different start time
  (the PID was used again). The lock is stale only when the PID file still holds the same line
  after this check. A live process with no readable start time is in its exit, and its lock is not
  stale yet.
- The lock directory holds no valid PID file and is older than 60 seconds. A lock directory always
  gets its PID file before it appears (see the takeover), so only a damaged directory has none.

The takeover of a stale lock:

1. A holder removes its lock in one atomic move of the lock directory out of the lock path, then
   removes the moved directory. So no reader sees a lock directory that is half removed. A process
   removes a lock only when its PID file holds the line of that process. A lock of a different
   holder stays.
2. A process that finds a stale lock takes a claim directory next to the lock directory. Only one
   process holds the claim. The claim holds the PID file of its claimer, in the form of a lock.
3. A claim is stale by the same rules as a lock. A claimer that stalls is alive, so its claim is
   not stale, whatever its age. A process removes a stale claim with one move to a private name.
   When the moved directory holds a different PID line than the stale one, a new claimer made it
   after the check, and the process moves it back. A claim that holds the PID line of the process
   is the own claim of that process.
4. Under the claim, the process checks the lock again. When it is still stale, the process moves it
   away in the same way.
5. The process removes the claim, then takes the lock the same way as a free lock.

A process takes a free lock or a claim in one step. It writes its PID file into a new private
directory, then renames that directory to the lock path. `mv` never replaces a directory that
exists: it moves the new directory into it. The loser of a race then removes its directory from
there. The process holds the lock only when the lock path holds its own PID line after the
rename. So no process ever writes into a lock directory that it did not make, and no process
counts a directory that a different holder removed as its lock.

So two processes never hold one lock at the same time, also when a holder exits during the check.
The builder picks the form of the PID file and the short wait of each lock.

A `dispatch` file needs no lock. The hook and the sender write it with an atomic rename, and each
Claude Code session has its own `dispatch` file. The hook writes only when the file holds the line
that it read (scribe → *The `dispatch` files*).

### Per-job tree

Serves intent 1.

A job is one job dir in the `.claude/agents/` dir of a project. The job dir, its files, the
framework keys and `disabled-jobs` are in [[cc-session-scribe/docs/specs/job-agent|job-agent]] →
*The job dir*. The framework never passes a directory to `ant apply`. It names each exported job
file.

### Cloud pieces

Serves intent 1 and 27.

Each job pair has its own cloud pieces. `ant apply` creates the agents, the environment, the memory
store and the custom skills from the exported job files. The vault exists only when the job
declares a service. The sender creates the session.

| Piece | Responsibility | Why it cannot go |
|---|---|---|
| Lead agent | Routes each message to the helpers | The job sets its roster, and the framework knows only two entry points |
| Helper agents | Do the job work of one role each | Each role needs its own prompt and model |
| Environment | Sets a cloud container with `limited` networking | A session needs one |
| Memory store | Holds the pending notes, the cursor and the other state of the agent, mounted at `/mnt/memory/<store>/`. `<store>` is the store name with each `/` changed to `-`, for example `/mnt/memory/cc-session-scribe-<project-id>-<job>/` | The state must survive a session rotation with no download and no upload again |
| Custom skills | Carry the declared skills to the helpers | A cloud agent cannot read the local skills |
| Vault | Holds the credentials of the services of the job, one vault for each job pair | A credential must never go into a file, a prompt or a message, and the sandbox must never see it |
| Job session | Runs the lead and the helper threads, and queues the messages | One context for each job pair, and the server queue replaces a local queue |
| Uploaded files | Give the agent the repository bundle, the transcripts and the declared sync paths, read-only under `/mnt/session/uploads/`. Each upload stays attached only until the collect of the turn that processed it, and the session holds at most 500 file resources ([[cc-session-scribe/docs/specs/scribe\|scribe]] → *Resource lifecycle*) | The agent has no other path to the local data |
| Output files | Carry each result that must land locally, under `/mnt/session/outputs/` | The write-back has no other source |

The memory store holds the own files of the agent. The job prompts set their paths and their
format inside the store. The framework reads only the list of the memory paths and their
`content_sha256` values, for the advance check. It never reads the content of a memory (core
intent 4).

The memory store API uses its own beta header. `ant` sends the correct header itself. A user who
wants to read the notes downloads them with `ant beta:memory-stores:memories`.

Each cloud piece that the framework creates carries the project ID and the job name in its name
and its `metadata`:

- The name form is `cc-session-scribe/<project-id>/<job>` for the lead, the environment and the
  memory store, and `cc-session-scribe/<project-id>/<job>/<helper>` for a helper.
- A vault file accepts no `name`. The export writes the same form into the `display_name` and the
  `metadata` of `vault.yaml`.
- Each committed cloud file holds a project-ID placeholder in its `name` and its `metadata`. The
  export writes the project ID of the job pair in place of the placeholder. So one set of job files
  gives a correct name in the main repository, in each worktree and in `~/.claude`.

The builder picks the exact name form, the `metadata` keys and the form of the placeholder.

**Keep the pieces.** The framework never archives or deletes an agent, an environment, a memory
store, a custom skill, a vault or a session. It deletes only the workspace files and the session
resources of the uploads, as the resource lifecycle says
([[cc-session-scribe/docs/specs/scribe|scribe]] → *Resource lifecycle*). A rotated session stays
in the Console as a debug record. A job that leaves the project keeps its cloud pieces. A cleanup
command runs only on an explicit request of the user.

### Project identity and job set

Serves intent 23.

The project ID is the Claude Code encoding of a project root. The framework key `worktrees` of a
job sets the root:

1. Run `git rev-parse --path-format=absolute --git-common-dir` in the cwd of the hook. The parent
   directory of the result is the main repository root.
2. Run `git rev-parse --show-toplevel`. The result is the worktree root.
3. Under `worktrees: merge` (the default), the project root is the main repository root.
4. Under `worktrees: separate`, the project root is the worktree root.
5. Use the canonical path of the root, with each symbolic link resolved.
6. Replace each character of the root outside `[A-Za-z0-9-]` with `-`. The replacement gives one
   `-` for each UTF-16 code unit of the character, the same as Claude Code. So a character outside
   the Basic Multilingual Plane gives `--`. The result does not depend on the locale of the host.

A cwd outside a git repository uses the cwd as the root. Examples: `/Users/<user>/wip/cc-session-scribe`
becomes `-Users-<user>-wip-cc-session-scribe`, and `/Users/<user>/.claude` becomes
`-Users-<user>--claude`.

The authoritative copy of the job files:

- Under `merge`, the copy in the main repository root wins. The framework never reads or applies
  the copy of a worktree for that job.
- Under `separate`, each worktree uses its own job dir.
- The framework reads the `worktrees` key from the copy in the main root first. A job whose
  main-root copy says `merge`, or has no key, uses the main-root copy. Each other job of a worktree
  uses the worktree copy when that copy says `separate`.

The job set of a Claude Code session:

1. The jobs of the project of its cwd.
2. The global jobs, minus each name in `<repo>/.claude/agents/disabled-jobs`.
3. For a job name in both parts, the project job wins. `job-verify` reports a warning.

A global job is a job of the `~/.claude` project, at `~/.claude/agents/<job>/`. In the `~/.claude`
project, the job dirs are directly under `~/.claude/agents/`, not under `~/.claude/.claude/agents/`.
All projects share
its cloud pieces and its session. Its results and its state belong to the `~/.claude` project. Its
`jobs` row is in the `jobs` file of the `~/.claude` project. A job for the work of one project, for
example daily-journal, belongs in that project. A job that observes all projects, for example
insight-observer, belongs in `~/.claude`.

The jobs stay independent of each other. Each job pair has its own agents, environment, memory
store, session, manifest and budget. A global job shares its pieces between projects, not between
jobs.

### Send and collect

Serves intent 7 and 14.

Each trigger runs the same sender: the `Stop` hook for a count-form `scribe-cadence`, a schedule
entry, and the plugin command. In short, the sender:

1. takes the sender lock and runs the lazy housekeeping.
2. waits a short time while the apply lock of the job pair is held.
3. runs the checks: the `jobs` row is `applied`, and no budget is reached (see *Budgets and the
   ledger*).
4. retrieves the session in `session-id`. It runs the rotation step first in three cases: the
   session is `terminated` or not found, the `jobs` row holds `rotate-pending`, or the child thread
   count nears 25. Then it creates a session when `session-id` is empty. The rotation step is in
   [[cc-session-scribe/docs/specs/dream|dream]] → *Session lifecycle and rotation*.
5. uploads only the changed inputs, and attaches them in batches that stay under the limit of 500
   file resources. The waiter releases each upload after the collect of its turn
   ([[cc-session-scribe/docs/specs/scribe|scribe]] → *Resource lifecycle*).
6. sends one `user.message` with a header that names the phase. A dream send whose upload holds
   content that no scribe message carried sends a scribe `user.message`, and its waiter starts the
   dream send after that turn ([[cc-session-scribe/docs/specs/dream|dream]] → *The flush*).
7. forks one waiter, with the session ID of the send as an argument, and exits.

On a failed check, the sender writes the reason to the log and exits. The scribe flow, the sync and
the housekeeping are in [[cc-session-scribe/docs/specs/scribe|the scribe spec]]. The dream flow is in
[[cc-session-scribe/docs/specs/dream|the dream spec]].

The sender and the waiter read the API key only from `ANTHROPIC_API_KEY`, and the workspace only
from `ANTHROPIC_WORKSPACE_ID`. A `Stop` hook gives the sender the environment of Claude Code,
which can lack a key that the profile of the user exports. So a sender that finds `ANTHROPIC_API_KEY`
empty, before any other work, runs itself one time again as `$SHELL -lc` (`/bin/sh` when `SHELL` is
empty), with the same arguments and stdout, and no stdin. It does this only when the name of `$SHELL` is `sh`, `bash`, `zsh`, `dash`, `ksh` or `ash`, because a different shell can parse the script wrong. It sets `SS_LOGIN_ENV=1` first, so the second run
never runs a third. The sender writes one `send-login-env` line to the log and no value. The login
shell is a second read of the environment, never a Keychain read. It supplies
`ANTHROPIC_WORKSPACE_ID` too. The re-run happens in the sender, so the hook stays fast. A sender
that still finds `ANTHROPIC_API_KEY` empty sends nothing. It writes the reason to the log and one
notice line that says that a login shell found no key (or that no login shell ran), and names the profile files (see *Schedule
entries*).

The `apply` program (the plan, `--yes` and `--background`) reads the key the same way. The
background apply gets the environment of the `Stop` hook, and the foreground apply gets the
environment of the Bash tool of Claude Code. Both can lack the key. So an `apply` that finds
`ANTHROPIC_API_KEY` empty, before any other work, runs itself one time again in a login shell. It
follows the rules of the sender: the same list of `$SHELL` names, `SS_LOGIN_ENV=1` to stop a second
run, the same arguments and stdout, no stdin, and one `apply-login-env` line in the log with no
value. Both programs use one shared function for this run. An `apply` that still finds the key
empty calls `ant` never. The background apply writes the reason to the log and one notice line, with the same
wording style as the sender, then exits. It keeps the old `jobs` row, so the next `Stop` hook tries
again. The foreground apply prints the reason to stderr and exits with code 1.

The waiter is bash plus `ant`. It is never a `claude` process. It waits for the turn, then
collects. The collect, its wall-clock bound and the write-back are in
[[cc-session-scribe/docs/specs/dream|dream]] → *Collect* and *Write-back*.

Each `ant` call of the scripts, except the event stream of the waiter, runs through one wrapper that
sets a wall-clock limit. The limit is `SS_ANT_TIMEOUT`, 300 seconds. The calls `files upload`,
`files download` and `apply` use `SS_ANT_TIMEOUT_LONG`, 1800 seconds. When the limit ends, the
wrapper sends TERM to `ant`. It sends KILL after 5 seconds if `ant` still runs. Then it returns the
exit code 124 and writes the log line `ant-timeout cmd=<command> secs=<limit>`. A caller treats the
code 124 like any other `ant` error. The limit stops a hung `ant` process from holding the sender
lock. A signal that ends the script (INT, TERM or HUP) stops `ant` and the watcher first. The event
stream of the waiter has no limit of this kind, because the wall-clock bound of the waiter ends it.

The platform queues the messages, reschedules a failed turn and reports completion. The framework
has no outcome class, no watchdog and no retry rule.

### Session lifecycle

Serves intent 27.

The job session, its create call, its rotation and the cases that cause a rotation are in
[[cc-session-scribe/docs/specs/dream|dream]] → *Session lifecycle and rotation*. A rotated session
stays in the Console (see *Keep the pieces* under *Cloud pieces*).

### Apply gate

Serves intent 21 and 27.

Two paths run `ant apply`: the apply gate of the `Stop` hook, for a changed job that has an
applied row, and the `apply` program, after a yes of the user. No other process runs it. A
scheduled send and a send of the plugin command never run it.

**The removal step.** On each turn, the hook first compares the rows of the `jobs` file of the
project with the job set:

- For each row whose job dir is gone, or whose lead no longer holds the `cc-session-scribe` key,
  the hook removes the schedule entries of the job pair and removes the row under the file lock. It
  writes the removal to the log. The cloud pieces stay in place.
- A global job that `disabled-jobs` lists has no row in the `jobs` file of this project. The hook
  leaves it out of the job set of this project only. Its schedule entries and its row stay, because
  the other projects still use it.

**The gate.** Then the hook runs these steps for each job of the job set:

1. Find the job dir in the authoritative copy (see *Project identity and job set*).
2. Find the source of the job files with a `git` command in the job dir:
   - **`git` source.** A repository holds each job file in `HEAD`. Hash the committed version with
     `git show HEAD:<path>`. Never hash the working tree of a job file, so an uncommitted edit of a
     tracked job never applies.
   - **`disk` source.** No repository holds all job files in `HEAD`. Hash the files on the disk.
     Each change of a job file takes the ask path, because the framework cannot tell a finished
     edit from a half edit.
3. Hash each declared skill from its current directory, for both sources. A skill is not job
   content, and a deployed skill can be gitignored.
4. Compare the two hashes with `job-hash` and `skill-hash` of the `jobs` row. Check the cases in
   the order of the table, and take the path of the first case that matches. In the table, "an
   applied row" means a row with the state `applied` or `needs-credential`.

| # | Case | Path |
|---|---|---|
| 1 | `claude-lock.json` holds no lead agent of this job pair, and the row is an applied row | Ask the user. The apply plan shows which pieces the recovery finds and which pieces are new (see *Recovery after a lost lock file*) |
| 2 | No row | Ask the user |
| 3 | `git` source, an applied row, and a hash differs | Fork a background apply |
| 4 | `git` source, an `asked` row, and `job-hash` differs from the row | Ask the user again |
| 5 | `disk` source, an applied row, and only `skill-hash` differs | Fork a background apply |
| 6 | `disk` source, and `job-hash` differs from the row | Ask the user |
| 7 | A `needs-credential` row, and both hashes equal | Ask the user, with the credential reminder |
| 8 | Each other case | No action. The check stays inside the time budget of the hook ([[cc-session-scribe/docs/specs/scribe\|scribe]] intent 1) |

Case 1 is per job. The lock file is lost for a job pair when it holds no lead agent of that job
pair: the file is missing, or only the applies of other jobs of the project wrote it.

**The ask path.** The hook returns a message, so that Claude shows the apply plan and asks. The
message names the full `apply` command by its path, from the project root (see *Plugin file
structure*). On a yes, Claude runs that command with `--yes`. When the `Stop` event holds `stop_hook_active: true`, the hook
returns no message, so that the ask path never starts a loop of `Stop` events. The hook never waits
for a send, a collect or an apply. The hook writes the row with the new `job-hash` and the state
`asked`, under the file lock. After a "no", the row stays `asked`, and the gate asks again only for
a new `job-hash` (cases 4 and 6).

The credential reminder names the `credential set <job> <service>` command, by its path from the
project root, for each declared credential that is not set. It also names the `apply <job>`
command, for a user who changes the services of the job instead. The services and the vault are in [[cc-session-scribe/docs/specs/job-agent|the
job-agent spec]].

**The background apply** gets the environment of the `Stop` hook. Before any step, it does the
one-time login-shell run of the sender (see *Send and collect*). When the key is still empty, it
runs no step and calls `ant` never. Then it runs under the apply lock:

1. Export each job file to the export dir of the job pair, `~/.cc-session-scribe/export/<project-id>/<job>/`:
   `git show HEAD:<path>` for the `git` source, a copy for the `disk` source. Read the job hash of
   the exported files at this step. Read the skill hash of the declared skill files before step 4
   copies them. A change during the apply then shows as a change at the next `Stop` hook.
2. Write the project ID in place of the placeholder in each exported `agent.md`,
   `environment.yaml` and `memory_store.yaml`.
3. Read the framework keys from the exported lead. Then remove each framework key from the
   exported lead. The file of the user stays unchanged.
4. Export each declared skill.
5. Add the services of the job to the exported files, and write `vault.yaml`.
6. Run `ant apply --yes --lock-file ~/.cc-session-scribe/<project-id>/claude-lock.json` on each
   exported file by name, under the project file lock. Leave `memory_store.yaml` out when the lock
   file holds no memory store of the job pair and the cloud already holds a store with its name.
   Before the call, under the same lock, remove each entry of the job pair whose key is under an
   export root other than the current one. Such an entry holds the ID of a piece of the current
   root with an old version, and `ant apply` then refuses the update as an edit outside the config.
7. Write the hashes of step 1 to the `jobs` row, under the file lock. List the credentials of the
   vault, minus the archived credentials. When each declared credential is set, write the state
   `applied`. Otherwise write `needs-credential`.
8. When the lock file shows a new version of the lead or of a helper, run the rotation step (see
   [[cc-session-scribe/docs/specs/dream|the dream spec]], section *Session lifecycle and rotation*).
   When the rotation step does not complete, write `rotate-pending` to the `jobs` row, so that the
   next send runs the rotation step first.
9. Install, update or remove the schedule entries of the job pair (see *Schedule entries*).
10. Remove the locks.

When the lock file holds no lead agent of the job pair, the background apply applies nothing and
writes the skip to the log. Only the `apply` program runs the recovery. A failed background apply
keeps the old row. The log holds the `ant apply` output. The next `Stop`
hook tries again, and the old session stays in use. When `ant apply` refuses after a Console edit,
the framework writes the refusal to the log and appends one line to the `notice` file of the job
pair. The line names the cause and the next step: check the change, or move the lock file of the
project aside and run the apply again, so that the recovery finds each piece by its name. It never
adds `--force`.

**The `apply <job>` program** does steps 1 to 5. When `claude-lock.json` holds no lead agent of
the job pair, it runs the recovery. Then it runs `ant apply --dry-run` on each exported file by name and reports the plan. It
holds no lock while it waits for the user. After the yes of the user, it takes the apply lock, runs
again with `--yes` and does steps 7 to 10. Then it runs the orphan report:

- List the agents, the environments, the memory stores, the vaults and the custom skills, and
  match the name or the `metadata` keys of the job pair.
- Report each piece of the job pair whose ID the lock file does not hold.
- The report never archives or deletes a piece.

The export of the skills, the framework keys and the vault file are in
[[cc-session-scribe/docs/specs/job-agent|the job-agent spec]].

### Recovery after a lost lock file

Serves intent 22.

A lock file with no lead agent of the job pair takes the ask path (case 1). Before it creates any
piece, the `apply` program searches for the existing pieces of the job pair:

1. List the agents, the environments, the memory stores and the vaults with the `ant` list
   commands.
2. Match each piece by its name form `cc-session-scribe/<project-id>/<job>`. For a vault, match the
   `display_name` and the `metadata`.
3. For each piece that it finds, write the ID into a new lock file.
4. For each piece that it does not find, write nothing. The apply creates that piece.
5. Run the dry run with the new lock file. The plan reports each recovered piece and each new
   piece.
6. After the yes of the user, merge the new lock file into
   `~/.cc-session-scribe/<project-id>/claude-lock.json`, under the project file lock. The merge
   keeps each entry of the other job pairs of the project and replaces each entry of this job pair,
   also an entry under an earlier export root.
   When the project has no lock file, the new lock file becomes it. Then continue the apply.

A recovered memory store keeps its data, so the agent continues from its cursor and its pending
notes. A recovered vault keeps its credentials.

When the lock file cannot hold the IDs that the framework writes, the recovery falls back:

- Recover only the memory store, because it holds the data.
- Create the agents, the environment and the vault again. A new vault needs each credential again.
- The export leaves `memory_store.yaml` out of `ant apply`, as step 6 of the background apply
  says. The framework records the found store ID nowhere. The session create and the advance check
  find the store by its name, when the lock file holds no store of the job pair.
- The orphan report lists the old agents, the old environment and the old vault.

### Budgets and the ledger

Serves intent 25.

| Layer | Key | Default | Scope |
|---|---|---|---|
| Session budget | `session-budget-usd` in the lead frontmatter | $20 | One session. It guards against a runaway session |
| Job monthly budget | `monthly-budget-usd` in the lead frontmatter | none | The month total of one job pair, from the ledger |
| Total monthly cap | `monthly-cap-usd` in `~/.cc-session-scribe/config` | $150 | The sum of all ledger rows of the month |

The check of the sender, in this order:

1. Read the session. When it is at its budget, skip the job.
2. Sum the ledger rows of the job pair for the month. At `monthly-budget-usd`, skip the job.
3. Sum all ledger rows of the month. At `monthly-cap-usd`, skip each job.

A skipped job counts as a dead session. The sender uploads nothing and sends nothing, and the
cursor of the agent does not advance. When the budget allows again, the next trigger sends all
content that the agent did not process, and the agent processes it together. Each skip writes its
reason to the log. The plugin command obeys the same checks.

**The ledger.** The waiter reads the session-level `usage.list_cost` of its session at each
collect. When `session-id` in `jobs` still equals that session ID, it adds the growth since
`last-cost` to the ledger row of the job pair and the month, and writes the new value to
`last-cost`. When `session-id` differs, a rotation already collected that session, and the waiter
writes no cost. Each write of `ledger` and of `jobs` holds the file lock of that file.

**The monthly reset.** The housekeeping of the sender runs the reset check one time in each month,
before its collect. The `reset-month` column of the `jobs` row records the month of the last check,
so a ledger row that a waiter writes after midnight never skips the check. When `reset-month`
differs from the current month and the session is at its budget, the sender raises the budget to
the current `usage.list_cost` plus `session-budget-usd`. Then it writes the current month to
`reset-month`. A budget change resumes the same session. The two monthly caps reset by themselves, because a new month has no ledger rows. The
month boundary uses the local time zone of the host.

The list cost is an estimate, not the exact bill. While a cap stops the work, the framework
observes nothing for the jobs that it stops.

### Schedule entries

Serves intent 5.

Each job pair has at most two schedule entries:

- One for `dream-schedule`.
- One for a time-form `scribe-cadence`, for example `30m` or `2h`. A count-form cadence, for
  example `5msg`, has no entry, because the hook applies it. A union form uses both. The first
  trigger uploads the changes, so the second trigger finds no change and sends nothing.

Each entry runs `send <project-root> <job> scribe|dream` in a login shell of the user,
`<shell> -lc`. `<shell>` is the value of `$SHELL` when `schedule install` runs, else `/bin/sh`.
A scheduler does not give an entry the environment of the shell of the user. The login shell reads
the login profile, so the export of `ANTHROPIC_API_KEY` in that profile reaches the entry
(distribution → *First run*). The framework writes the key to no file.

A login shell can lack the `PATH` directories that only an interactive profile adds, for example
the Homebrew directory of `ant`. So `schedule install` records the `PATH` of its own process in
each entry. The entry sets `SS_PATH` to that value before it runs `send`, and a launchd entry also
holds it as the `PATH` of its `EnvironmentVariables`. At its start, `send` prepends `SS_PATH` to
`PATH` when `SS_PATH` is set. This keeps the directories of `ant`, `jq`, `git` and `shasum` on
`PATH` when a profile reorders it. A quote rule keeps a space, a quote or an `&` in the value safe.
The framework logs no `PATH` value. Each apply installs the entries again, so it refreshes the
recorded `PATH`.

A launchd entry sets `AbandonProcessGroup` to true. Without the key, launchd kills each process of
the process group of the entry when the main process exits, so the waiter that `send` starts in
the background would die with `send`. Each apply installs the entries again, so it adds the key to
an existing entry. A cron entry needs no such key, because cron does not kill the children of a job.

The apply installs, updates
and removes the entries. The removal step of the hook removes the entries of a job that leaves the project.
One framework scheduling command picks the scheduler of the platform: launchd on macOS, cron or a
systemd timer on Linux. The scripts never call `launchctl` directly. A clock time of
`dream-schedule` uses the local time zone of the host (dream → *Time zone*). The builder picks the scheduler units behind the scheduling command.

A missed slot, for example while the host sleeps, follows the native behavior of the scheduler.
The framework adds no catch-up run. The next slot sends all content that the agent did not
process.

### Plugin command

Serves intent 24.

`/cc-session-scribe:run <job> scribe|dream [note]` is one plugin command for all jobs. Claude can
run it when the user asks in plain words.

- `scribe` runs the scribe sender at once.
- `dream` runs the dream sender at once. The dream header also holds the trigger `on-demand`.
- The optional note goes into the message header as one field. The lead passes it on, as its
  prompt says.
- The command skips only the time gate. Each other check applies, the three budget layers
  included.
- The command accepts no other phase and no free-form request.

The command runs one of the two phases early, so it is not a third pipeline. What the lead does
with an on-demand dream is prompt text of the job (see [[cc-session-scribe/docs/specs/dream|the
dream spec]]).

### Compaction

The `compact` key, the handoff message and the compaction step of the waiter are in
[[cc-session-scribe/docs/specs/dream|dream]] → *Compaction*.

### Read scope

The read scope of the sync, the deny list, the redaction and the principle reading of the read
scope are in [[cc-session-scribe/docs/specs/scribe|scribe]] → *Sync in*, *Upload safety: the deny
list and the redaction* and *Principle reading: read scope*.

## Acceptance criteria

- [ ] The plugin registers no Claude Code agent: no file of the plugin tree is under an `agents/` dir, and `.claude-plugin/plugin.json` declares no agent. A skill `SKILL.md` with `name` and `description` is allowed. The template `agent.md` files under `skills/job-author/examples/` are allowed. (Intent 1)
- [ ] With `CLAUDE_PLUGIN_ROOT` unset, the shared bash code sets `SS_PLUGIN_ROOT` to the plugin root. (Intent 4)
- [ ] For a job with `scribe-cadence: 2h` and a `dream-schedule`, the scheduler lists two entries after the apply, and `launchctl` never runs from a script. For `scribe-cadence: 5msg`, it lists one entry, and that entry runs `send <project-root> <job> dream`. After the removal of the job dir and one `Stop` hook, it lists none, `jobs` holds no row for the job, and the log holds the removal. (Intent 5)
- [ ] `grep -rn 'claude ' scripts/` finds no command that starts a Claude Code session, and `pgrep -f 'claude -p'` prints nothing while a job session is `running`. (Intent 7)
- [ ] The scripts run under `/bin/bash` 3.2 on macOS and under bash on Linux. They use no `flock` binary, and no flag that only the BSD tools or only the GNU tools accept. (Intent 8)
- [ ] `find ~/.cc-session-scribe` lists only `config`, `ledger`, `log`, `locks/`, `export/`, for each project `claude-lock.json`, `jobs` and the job dirs with `manifest`, `dispatch/`, `notice` and `bundles/`, and the write-back targets that a job declares under `~/.cc-session-scribe/`. No state file holds a job definition. `ls -ld ~/.cc-session-scribe ~/.cc-session-scribe/export` shows the mode `drwx------` for both. (Intent 9)
- [ ] The hook, a schedule entry and the plugin command each run `send`. The waiter of each send is a bash process, and `pgrep -f 'claude -p'` prints nothing during the collect. (Intent 14)
- [ ] Run the `credential` script and a waiter collect of a different job of the same project at the same time, 20 times. After each run, `jobs` holds each row with each column, and the two new values are both present. (Intent 19)
- [ ] Leave a sender lock with a PID file that names a process that is not alive, and run one send. After the send, the stale lock is gone, and the log holds the send. (Intent 19)
- [ ] Run 8 processes that take one lock at the same time, each one with a mark while it holds the lock, and repeat with two stale locks that two processes take over at the same time. No two marks overlap. (Intent 19)
- [ ] Run `apply <job> --yes` for two jobs of one project at the same time. After both, `claude-lock.json` holds the entries of both jobs. (Intent 19)
- [ ] Change `job-hash` in `jobs` by hand, and run one scheduled scribe send and one scheduled dream send with no `Stop` hook. The lock file is unchanged (`shasum`), and the log holds no `ant apply` line. (Intent 21)
- [ ] Commit a change of `scribe/agent.md` of an applied job, and run one `Stop` hook. The hook returns no message, the lock file shows a new helper version, and the next send goes to a new session ID in `jobs`. (Intent 21)
- [ ] Add and commit a new job, and run one `Stop` hook. The hook output holds the apply message, and `jobs` holds the row with `asked`. A second hook with `stop_hook_active: true` returns no message. A third hook after a "no", with no change of a job file, returns no message. After a yes, `jobs` holds `applied`, and the lock file holds the agent IDs and the memory store ID. (Intent 21)
- [ ] After a "no" to a new job, commit a change of `scribe/agent.md`, and run one `Stop` hook. The hook output holds the apply message, and `jobs` holds the new `job-hash` with `asked`. (Intent 21)
- [ ] Change `scribe/agent.md` of a tracked job with no commit, and run one `Stop` hook. The hook returns no message, and `job-hash` is unchanged. (Intent 21)
- [ ] Where no repository tracks the job dir, apply a job, edit one job file, and run one `Stop` hook. The hook output holds the apply message, and `jobs` holds the new `job-hash` with `asked`. A second `Stop` hook with no change returns no message. (Intent 21)
- [ ] Remove the lock file, commit a change of `scribe/agent.md`, and run one `Stop` hook. The hook output holds the apply message, and `ant beta:agents list` shows no new agent of the job pair. (Intent 21)
- [ ] Apply job A, remove the lock file, apply job B of the same project, and run one `Stop` hook. The hook output holds the recovery message for job A, and no message for job B. (Intent 21)
- [ ] Apply a job, copy its lock file, remove the lock file, and run `apply <job>`. The plan reports each piece as recovered and none as new. After the yes, the new lock file holds the same agent IDs, environment ID, memory store ID and vault ID as the copy. `ant beta:agents list` shows no new agent of the job pair, and the orphan report is empty. (Intent 22)
- [ ] Remove the lock file of a job pair whose pieces have different names, and run `apply <job>`. The plan reports each piece as new. (Intent 22)
- [ ] Under `worktrees: merge`, a hook in a linked worktree uses the project ID of the main repository, and no other project ID directory appears. After a committed change of a job file in the linked worktree only, a `Stop` hook there leaves `jobs` unchanged. (Intent 23)
- [ ] Under `worktrees: separate`, a hook in a linked worktree uses the project ID of that worktree. (Intent 23)
- [ ] A `Stop` hook in project P sends a global job to the session in `~/.cc-session-scribe/<claude-id>/jobs`, and `~/.cc-session-scribe/<P-id>/jobs` holds no row for that job. With the job name in `<P>/.claude/agents/disabled-jobs`, the hook in P sends nothing for that job. (Intent 23)
- [ ] With a project job and a global job of the same name, the hook sends only to the session of the project job, and `job-verify` reports a warning. (Intent 23)
- [ ] Run `/cc-session-scribe:run <job> dream test note` outside the dream schedule. The event list holds one dream `user.message` whose header holds `test note` and `on-demand`. Run `/cc-session-scribe:run <job> review`. The command fails, and the event list holds no new `user.message`. (Intent 24)
- [ ] Set `monthly-cap-usd` below the month total of the ledger, and run `/cc-session-scribe:run <job> dream`. The job session gets no new `user.message`, and the log holds the cap reason. (Intent 24)
- [ ] Each new session has a budget: `ant beta:sessions retrieve` prints the `budget.max_list_cost` from `session-budget-usd`. (Intent 25)
- [ ] Set `monthly-cap-usd` below the month total of the ledger, and run one `Stop` hook and one dream trigger. No job session gets a new `user.message`, and the log holds the cap reason. Change the month of the ledger rows to the previous month, and run one `Stop` hook. The job session gets one new `user.message`. (Intent 25)
- [ ] Set `monthly-budget-usd` of job A below its ledger total, and run one `Stop` hook. Job A gets no new `user.message`, and job B gets one. (Intent 25)
- [ ] Give a test session a small budget, and run scribe turns until `budget_reached`. A further `Stop` hook adds no `up` line. Delete the ledger rows of the current month, and run one send. The same session ID gets the next `user.message`. (Intent 25)
- [ ] After two scribe turns, the ledger row grew by the growth of the session `usage.list_cost`, within one cent. (Intent 25)
- [ ] After a rotation and after an orphan report, `ant beta:sessions list` and `ant beta:agents list` still show each old session and each old agent of the job pair, not archived. (Intent 27)

## Open questions

- **The ask output of the hook.** The ask lines use `{"decision": "block", "reason": "..."}`,
  which makes Claude continue the turn so that it shows the apply plan and asks. Is there a Stop
  output that gives Claude the ask with no hook error mark, for example
  `hookSpecificOutput.additionalContext`?
- **A submodule with an absorbed git dir.** In a submodule whose git dir is under
  `.git/modules/` of its parent, step 1 of *Project identity and job set* gives a directory under
  that path, not the root of the submodule. Which root must a submodule use: the root of the
  submodule, or the root of its parent project?
