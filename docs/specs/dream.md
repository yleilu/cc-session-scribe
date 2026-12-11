---
title: cc-session-scribe Spec — Dream
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - dream
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/overview]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
---

# cc-session-scribe Spec — Dream

## Requirements

### Purpose

This spec defines the mechanism of the dream phase. On the schedule of each job pair, or on a
request of the user, the framework sends one dream message to the job session in the cloud. Before
it, the framework sends the content that no scribe message carried as one scribe message, in its
own turn. The lead of the job decides whether the dream has work. This spec also defines the
parts that both phases share: the collect, the write-back, the session lifecycle with its
rotation, and the compaction. The sender and the sync in are in the scribe spec.

### Intent

3. *(proposed)* Each job pair must dream on its own. A global job must dream once for all projects, as a job of the `~/.claude` project.
4. *(proposed)* The framework must keep no dream due-ness state and must send each scheduled dream.
7. *(proposed)* A failed dream must leave the pending notes in the memory store, so that the next dream processes them.
8. *(proposed)* A failure of one job pair must never block a different job pair or cause its reprocessing.
9. *(proposed)* A job that appends or rewrites output in its dream phase must write idempotently, so that a dream that runs again over the same notes never duplicates an entry or a fact of an entry.
10. *(proposed)* The dream helper must run in one persistent thread of the job session, so that it keeps its understanding of the repository across dreams. A compaction (intent 23) can start the thread again. Then the handoff note of the job carries that understanding.
12. *(proposed)* The framework must treat a turn as done only at `session.status_idle`, with each sent `user.message` processed. It must never read a completion line from the text of the agent.
13. *(proposed)* A waiter that dies, or that reaches its wall-clock bound, must lose no result. The next waiter or the next scheduled trigger of the job pair must collect the results. The default bound is 30 minutes. The one exception: when the download of one file fails 3 times, the collect skips that file, and writes a WARN line to the log and one notice line.
14. *(proposed)* The waiter must write the raw session status, the `stop_reason` and each `session.error` event of each turn to the log.
17. *(proposed)* Review helpers, review rounds and consensus must stay in the workflow of the job, never in the framework.
19. *(proposed)* A clock time in `dream-schedule` must use the local time zone of the host.
20. The write-back must do only what the job declares in `write-back`, and the job contract must decide where a merge happens. The framework must merge in the local repository only for a git entry that grants `allow: [merge]`. With no `allow`, it must only create or fast-forward the declared ref. It must never force a ref.
21. *(proposed)* A rotation must lose no output and no cost of the old session. The rotation step must wait for the current turn of the old session, collect that session one time, and only then clear `session-id`. The one exception: after 3 failed rotation tries for one session, the rotation step clears `session-id`, and writes a WARN line to the log and one notice line.
22. *(proposed)* Each job pair must have one always-on job session, which its scribe messages and its dream messages share.
23. *(proposed)* The framework must compact a thread only when the `compact` key of the job sets a threshold for that thread. To compact a thread, the framework must first send a handoff message, so that the thread writes its handoff note. Then it must start the thread again with an empty context: it archives the thread of a helper, and it rotates the session for the lead. The job prompts must decide the content and the place of each handoff note.
24. The framework must catch each write-back error, for each method. On an error, it must undo its partial action, write nothing partial, write the error to the log and report it to the user. It must leave the result not written back, so that the next collect tries again. It must never guess a target and never invent a ref name.
25. *(proposed)* A dream must see each message that the job pair observed before the dream trigger.

## Design

### Summary

Serves intents 4, 12 and 22.

The dream flow is `schedule entry or on-demand command → sender → dream message → lead → dream
chain → waiter → collect → write-back`. The sender, the upload and the sync input are in
[[cc-session-scribe/docs/specs/scribe|scribe]] → *The sender* and *Sync in*. The terms "job pair",
"job session", "sender", "waiter" and "manifest" have the meaning of the term table of
[[cc-session-scribe/docs/specs/scribe|scribe]] → *Summary*.

Two more terms:

| Term | Meaning |
|---|---|
| collect | Read the cost, download the new or changed outputs and run the write-back |
| write-back | The copy of a cloud output to a local path or a git ref that the job declares |

### The dream turn

Serves intents 3, 4, 7 and 25.

The trigger is the schedule entry of `dream-schedule`, or the on-demand command (see *On-demand
dream*). The schedule entries are in [[cc-session-scribe/docs/specs/overview|overview]] → *Schedule entries*.

1. The sender takes the sender lock of the job pair and runs the housekeeping (scribe → *The
   sender*). A scheduled dream send and a chained dream send wait up to `SS_DREAM_LOCK_WAIT` for
   the lock (default 2400 s: the waiter bound of 1800 s plus a margin of 600 s). A holder can keep
   the lock up to the waiter bound. The sender holds no lock while it waits. When the lock is
   still held at the end of the bound, the sender writes `skip reason=sender-lock` to the log and
   writes one notice line, and it exits. The notice says that the dream did not start, because a
   different process held the sender lock for more than the bound, and that the user can run
   `/cc-session-scribe:run <job> dream` to start it now. A direct on-demand dream send (from the
   run command, with no flush chain) waits only a short time, as a scribe send does. A chained
   dream send waits up to the long bound whatever its trigger, because the waiter starts it in the
   background.
2. The sender collects the earlier results of the job pair (see *Collect*).
3. The sender runs the checks of step 2 of scribe → *The sender*.
4. The sender uploads the changes (scribe → *Sync in*).
5. When the job has a scribe cadence that is not `off`, and the upload holds new content that no
   scribe message carried, the send is a flush (see *The flush*). The sender then sends one scribe
   `user.message` in place of the dream message, with the header and the `uploads:` list that a
   scribe send of the same content sends (scribe → *The sender*). The waiter of that scribe turn
   starts the dream send. With no such content, the sender goes to step 6.
6. The sender sends one dream `user.message`. The header holds the phase `dream`, the date, the
   time, the `branch:` line and the `uploads:` list, as the scribe header does (scribe → *The
   sender*). The header of an on-demand dream also holds the line `trigger: on-demand` and the
   optional `note:` line. A dream send always sends its message, also with no new upload. After a
   failed turn, the `uploads:` list first names each upload that the manifest still marks
   `attached`, the same as a scribe resend (scribe → *A failed turn*). The lead copies each listed
   upload in each turn, also in a dream turn. So the release after a good dream turn frees no
   upload that no turn copied.
7. The sender forks a waiter, with the session ID of the send as an argument.
8. The lead checks whether the pending notes in the memory store are empty, as its prompt says.
   What the lead of each template does with empty notes is in
   [[cc-session-scribe/docs/specs/fixtures|fixtures]].
9. Otherwise the lead runs the dream chain of its prompt. The dream helper processes each pending
   note, then removes or marks it in the store. It writes each result that must land locally in
   `/mnt/session/outputs/` (see *Write-back*).
10. The waiter collects and runs the write-back.

The framework keeps no due-ness state: no units ledger, no watermark and no time of the last dream.
A job that needs the time of its last dream keeps it in its own memory store state. The pending
notes, their paths and their format are the own state of the agent, and the job prompts set them.

A failed dream leaves the pending notes in the store. The next trigger processes them. A dream that
runs again can see a note that a failed dream already used, so an append-style job keys each entry,
for example by the ISO timestamp of its source, and a new run overwrites the entry. This serves
intent 9.

A global job is a job of the `~/.claude` project. All projects share its cloud pieces, its schedule
entries and its job session. Its results and its state belong to the `~/.claude` project.

#### The flush

Serves intents 12 and 25.

A dream sees only the notes that a scribe turn wrote. A count-form cadence counts the unread
messages of each Claude Code session separately. So work that is spread across sessions, each
below the count, gets no scribe send before the dream. The flush of step 5 closes this gap: the
dream send first becomes a scribe send, and the dream follows after that turn.

The unread content is one of these:

- A new transcript part in the upload of the dream send. No scribe message carried these lines.
  This applies to each cadence form. A time-form cadence counts no message, so for that form the
  new transcript lines are the only unread content.
- A `dispatch` file with an unread count above 0, when its `<bytes>` value is past the uploaded end
  of its transcript in the manifest. The count of a count-form or union-form cadence then holds
  messages that no upload carried. An unread count of lines that an earlier send uploaded is no
  unread content, because a scribe message carried those lines. This holds because, for a job
  with a scribe cadence, no dream message carries a transcript part that no scribe message
  carried: a dream send with a new transcript part flushes, and the chained dream send uploads
  no transcript part (see below).

The flush applies only when the upload of the dream send holds at least one item. A job with
`scribe-cadence: off` gets no flush.

The rules of the flush:

- Each turn gets one message. The flush send sends only the scribe message. In the normal case,
  the waiter starts the dream only after the scribe turn is done, so the dream does not depend on
  the order or the merge of queued messages. Two cases can still queue the dream message behind a
  scribe turn that runs: the wall-clock bound of the waiter (`after=bound`) and an early exit of the
  waiter (`after=exit`). The log line names the case.
- The trigger and the note of an on-demand dream stay off the scribe message. The sender gives them
  to the waiter, together with the mark that a dream follows.
- After the send, the sender resets each `dispatch` file of the job pair (scribe → *The `dispatch`
  files*).
- The waiter waits for the scribe turn and collects it (see *Collect*). The waiter has the phase
  `scribe`, so it runs the advance check. Then it starts the dream send one time, with the trigger
  and the note. It does not wait for that send. The dream send takes the sender lock again and runs
  *The dream turn* from step 1, with no flush at step 5. So the dream never starts a second flush,
  and the chain has no loop.
- The chained dream send uploads no transcript part. Other kinds, for example the repository
  bundle and the `sync` files, still go in its `uploads:` list. A message that arrives during the
  scribe turn stays past the uploaded end of its transcript in the manifest. So the next scribe
  send or the next flush carries it, and the next dream sees it.
- The chained dream send waits for the sender lock as a scheduled dream send does (see *The dream
  turn*), because a collect or an upload of a different send can hold the lock when the chain
  starts.
- After a failed scribe turn, at the wall-clock bound of the waiter, when the session is not
  found, or at another exit of the waiter, the waiter still starts the dream send one time. It
  writes `dream-chain after=<reason>` to the log. The reasons are `done`, `failed`, `bound`,
  `session-gone` and `exit`. So each dream trigger still gives one dream message (intent 4).
- When the release frees slots and files stay unsent, the dream send takes the place of the next
  scribe batch. The dream send uploads the next batch itself, except the transcript parts. Those
  wait for the next scribe send or the next flush.
- When the scribe message fails, the sender sends no dream. A dream on unsent content would not see
  it. The send fails as a whole: the sender writes `dream-skipped reason=flush-failed` to the log,
  deletes the uploads of the send, keeps each `dispatch` line and forks no waiter. The next dream
  trigger sends again.

### On-demand dream

Serves intent 4.

`/cc-session-scribe:run <job> dream [note]` runs the sender of *The dream turn* at once. The
command, its note field and its checks are in
[[cc-session-scribe/docs/specs/overview|overview]] → *Plugin command*.

What a lead does on an on-demand dream with no pending note is prompt text of the job, not a
framework rule. The behavior of the template leads is in
[[cc-session-scribe/docs/specs/fixtures|fixtures]].

### The dream chain and the threads

Serves intents 10 and 17.

The dream helper runs in one persistent thread, so it keeps its understanding of the repository
across dreams. A compaction can start the thread again, with the handoff note of the job as its
first context (see *Compaction*). The scribe helper and the dream helper share the container and the memory store, but
not the conversation. A scribe message that arrives during a dream turn waits in the server queue.

The roster of the lead, the order of the calls and each review step are the design of the job. The
framework sends only the two entry points, the scribe message and the dream message. The
insight-observer template shows one dream chain with a reviewer:

1. The lead sends the dream task to the dream helper.
2. The dream helper drafts its proposals, each with its rationale and its diff, and returns them to
   the lead. It stages nothing yet.
3. The lead sends each proposal to the reviewer, in the same reviewer thread. The reviewer returns
   keep or drop.
4. The lead sends the kept proposals and the verdicts back to the dream helper. The dream helper
   stages only the kept proposals. When the reviewer drops each proposal, it stages nothing.

### Collect

Serves intents 12, 13 and 14, and scribe intent 23.

The waiter is bash plus `ant`. It is never a `claude` process.

1. Open the event stream, then read the event list, and merge the two by event ID.
2. On a tool call that waits for confirmation, send a deny `user.tool_confirmation`. The call of a
   helper is cross-posted to the primary thread, and the deny names only its `tool_use_id`. The
   templates use `always_allow`, so this step is a safety net.
3. Wait for `session.status_idle`. Before the collect, read the event list. When a `user.message`
   has no `processed_at`, wait again. When the retrieve of the session reports that the session is
   not found, write `session-gone` to the log and exit with no collect.
4. Write the raw session status, the `stop_reason` and each `session.error` event to the log. An
   invalid vault credential does not stop the session. It gives a `session.error` event.
5. Collect, under the sender lock of the job pair. The waiter waits for the sender lock with no
   bound, because no other process collects its turn. The stale-lock rule frees the lock of a dead
   holder (overview → *Locks*). The waiter uses the session ID that the sender passed to it, never
   the `session-id` of the `jobs` row.
   1. Read the session-level `usage.list_cost` of that session, and write the cost to the ledger
      as overview → *Budgets and the ledger* says.
   2. List the outputs with
      `ant beta:files list --scope-id <session ID> --beta managed-agents-2026-04-01`. Retry one or
      two times, because the list can lag 1 to 3 seconds. The list also holds the session copy of
      each attached input, with `downloadable: false`. Keep only the files with
      `downloadable: true`.
   3. Download each kept file that has no written or skipped `down` line with the same path, file
      ID and size. Process the files in the order of their creation, so that the newest output of
      one name wins. A failed download writes a `down` line with the state `failed`. The third
      failed download of one file writes a `down` line with the state `skipped`, a warning to the
      log and one notice line. The collect then no longer downloads that file.
   4. Run the write-back of each downloaded file (see *Write-back*). When the write-back
      succeeds, write one `down` line for the file. On a write-back error, write no `down` line
      (see *Write-back errors*).
   5. Release the uploads (scribe → *Resource lifecycle*). Read the event list again. When the
      session is idle, each `user.message` has `processed_at`, and the last turn did not fail
      (scribe → *A failed turn*), delete the session resource of each upload that the manifest
      marks `attached` for this session, and mark the upload `released`. Otherwise release
      nothing, so that the resend of a failed turn finds its uploads, and a later collect releases
      them.
   6. When a resource delete fails, keep the upload `attached`, and the next collect tries again.
      An archived session refuses each resource delete. For an archived session, delete the
      session copy with `files delete` of its `copy-id`, then mark the upload `released`. A
      resource or a session copy that the API reports as not found is gone already, so the upload
      counts as released. The release also deletes each `orphan` line of the session (scribe →
      *Sync in*).
   7. When the release freed slots and the sync list still holds files that no batch sent, fork
      one sender for the next batch (scribe → *Resource lifecycle*).
6. After a scribe send with new uploads, run the advance check (scribe → *The advance check*).
7. A wall-clock bound limits the waiter, by default 30 minutes. At the bound, the waiter writes the
   raw status to the log and exits. The next trigger collects.
8. After a flush send, start the dream send one time, also after a failed turn, at the bound or
   when the session is not found (see *The flush*). It takes the place of the fork of step 5.7.

The ledger, `last-cost`, the file locks and the budget layers are in
[[cc-session-scribe/docs/specs/overview|overview]] → *Local state*, *Locks* and *Budgets and the ledger*. On `stop_reason: budget_reached`, the waiter
writes it to the log, and the next send sees the budget and skips the job.

The waiter takes the sender lock only for step 5. Its lock rules are in overview → *Locks*. Two
waiters of one job pair do no harm, because each collect runs under the sender lock and depends
only on the manifest and the session ID of that waiter.

When a waiter dies, the next waiter of the job pair or the next scheduled trigger collects the
results of the session in `session-id`, because the collect depends only on the manifest and the
session ID. A failed download writes only a `failed` line, so the next collect downloads the file
again, up to the third failure.
The platform reschedules a failed turn by itself. The session then shows
`session.status_rescheduled`, and the waiter keeps its wait.

The collect reads only the file list, the cost and the events. The output-opacity reading is in
[[cc-session-scribe/docs/core|core]] → *Principle readings*.

### Write-back

Serves intents 20 and 24.

The `write-back` key of the job holds a list of `{from, to, method}` entries. A job can use more
than one method. The write-back does what the job declares, because the framework cannot know what
the user wants:

The file list of the collect gives only the file name of an output, with no subdirectory:
`/mnt/session/outputs/journal/summary.md` lists as `summary.md`. So the agent writes each output
file directly in `/mnt/session/outputs/`, with the name `<from>--<name>`. The `from` of an entry is
a name prefix, never a directory. An output belongs to the entry whose `from` is the part of its
name before the first `--`. The waiter never reads a subdirectory from the list.

- **File copy** (`method: copy`). The agent writes `/mnt/session/outputs/<from>--<name>`. The
  waiter copies each file of the entry to `<to>/<name>`. It writes each file under a temporary name in
  the target directory, then renames it, so that a failed copy leaves no partial file. This method
  works for a gitignored target.
- **Git** (`method: git`). The agent commits in its clone and writes a bundle to
  `/mnt/session/outputs/<from>--<name>.bundle`. The entry declares the target repository in `to` and
  the target ref in `ref`. The framework fixes no ref name. `to` must be the root of a repository.
  The branch of the bundle is its branch named `ref`, else its one branch. A bundle with more than
  one branch and no branch named `ref` is a write-back error. The waiter fetches the branch of the
  bundle into `ref`:
  - When `ref` does not exist, the fetch creates it as a new branch.
  - When the fetch is a fast-forward, `ref` gets the new commits of the agent.
  - When `ref` already holds each commit of the bundle, the write-back changes nothing and
    succeeds. It is not an error, so an old bundle that the collect downloads again never gives an
    error.
  - When the fetch is not a fast-forward and the entry grants `allow: [merge]`, the waiter merges
    the branch of the bundle into `ref` in a temporary worktree of the target repository. The merge
    never uses the working tree of the user.
  - When the fetch is not a fast-forward and the entry has no `allow`, the waiter does not merge.
    This case is a write-back error (see *Write-back errors*).

**Where to merge** is part of the job contract. The job chooses one of two places:

- **In the cloud.** The job prompt tells the agent to merge in its clone. Then the bundle
  fast-forwards `ref`, and the framework only moves the commits.
- **In the local repository.** The git entry grants `allow: [merge]`. `allow` is a permission, in
  the same way as the `permission_policy` of a tool. With no `allow`, the waiter only creates or
  fast-forwards `ref`.

A git entry with `allow: [merge]` is an opt-in that `job-verify` flags, as the Safety principle
requires. The `job-verify` rules are in [[cc-session-scribe/docs/specs/job-agent|job-agent]].

The job prompt holds the rules about a branch, a commit and a merge, in natural language. These
rules prevent most errors. The framework catches each error that still occurs.

The target of a git entry must also be in the sync input. The waiter never forces a ref.

**No `..` part in `to`.** A `to` path with a `..` part is a write-back error: the waiter writes
nothing and appends one notice line. A `..` part can climb out of each check of the target. Two
dots inside a name, for example `a..b`, are no `..` part. `job-verify` rejects an entry whose `to`
has a `..` part (job-agent → *job-verify*).

**The framework state is no target.** A write-back never writes into the state of the framework
under `~/.cc-session-scribe/`. The waiter refuses a target in these cases. Each case is a write-back
error:

- The target is the state dir, a project dir `<project-id>/` or a job dir `<project-id>/<job>/`
  of it. These dirs hold the manifest, the notice and the `dispatch` files.
- A part of the target path below the state dir is a reserved name: `manifest`, `notice`,
  `dispatch`, `claude-lock.json`, `jobs`, `ledger`, `log`, `locks`, `config`, `export` or
  `bundles`.
- The name of the written file below the state dir is `manifest`, `notice` or `dispatch`.

A target in a sub dir of a job dir, for example `<project-id>/<job>/patches/`, is allowed.
`job-verify` rejects an entry whose `to` breaks this rule (job-agent → *job-verify*).

```yaml
write-back:
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
  - {from: insight, to: "~/.claude", method: git, ref: scribe/insight-observer}
```

Each template declares its own write-back. A ref in a template is a template default, not a
framework rule:

| Template | Dream write-back |
|---|---|
| daily-journal | copy `journal` → `<project-root>/daily-journal/` (gitignored) |
| doc-updater | copy `docs` → a declared patch dir, for example `~/.cc-session-scribe/<project-id>/doc-updater/patches/` (a git entry is the alternative) |
| insight-observer | git `insight`, `ref: scribe/insight-observer` in `~/.claude`, plus copy `proposals` → a declared dir |

### Write-back errors

Serves intent 24.

The waiter catches each error of each method. Examples:

- A fetch that is not a fast-forward, for an entry with no `allow: [merge]`.
- A merge conflict.
- A target branch that is checked out. Git refuses a fetch into a checked-out branch.
- A failed fetch.
- A missing path, for example a target repository that does not exist.
- A target in the framework state (see *Write-back*).
- A `to` path with a `..` part (see *Write-back*).

On an error, the waiter does these steps:

1. Undo its partial action. On a merge conflict, it aborts the merge and removes the temporary
   worktree. The target stays as it was before the write-back.
2. Write nothing partial.
3. Write the error to the log, and append one line to the `notice` file of the job pair. The next
   `Stop` hook of the project reports it to the user (overview → *Local state*).
4. Write no `down` line for the file. So the next collect downloads the file again and tries the
   write-back again.

The waiter never guesses a target, never invents a ref name and never forces a ref. An error that
the next collect cannot clear, for example a merge with no `allow`, occurs again at each collect
until the user changes the job or the target.

### Session lifecycle and rotation

Serves intents 8, 21 and 22.

Each job pair has one always-on job session. Its scribe messages and its dream messages go to it.

1. **Create.** The sender creates the job session when `session-id` is empty.
   - The create call names the lead agent ID and the environment ID from the lock file of the
     project.
   - It sets the budget from `session-budget-usd`, in cents (`"2000"` is $20.00).
   - It attaches the memory store and the first batch of uploads, and sets the title
     `<project-id>/<job>`.
   - The roster comes from the lead, so the create call needs nothing for the helpers.
   - When the job declares a service, the create call also sets `vault_ids` to the vault of the job
     pair. `vault_ids` attaches only at session create.
   - The sender writes the new ID to `session-id`, under the file lock of `jobs`.
2. **Reuse.** Each later message goes to the same session.
3. **Rotate.** The rotation step runs under the sender lock of the job pair:
   1. Wait for `session.status_idle` of the old session, as step 3 of *Collect* says. The wait has
      the same wall-clock bound as the waiter, by default 30 minutes.
   2. Collect the old session one time: read its cost and add the growth to the ledger, then list
      and download its outputs and run their write-back (step 5 of *Collect*).
   3. Delete each remaining session resource of the old session (scribe → *Resource lifecycle*).
      When the old session refuses a delete, delete the session copy with `files delete` of its
      `copy-id`. Mark each upload of the old session `released`.
   4. Only then clear `session-id`, `last-cost`, `rotate-pending` and `rotate-fails`, under the
      file lock of `jobs`.
4. **Keep.** A rotated session stays in the Console, with no session resource. The keep rule is in
   overview → *Cloud pieces*.

The wait of step 3 ends early when the old session has no running turn and can get none: the
session is `terminated` or archived, or its last turn failed (scribe → *A failed turn*). The
rotation step then collects at once. The platform refuses to archive a session while a turn runs,
so an archived session never has a running turn.

A session that the API reports as not found counts as terminated. The rotation step writes
`rotate-session-gone` to the log, skips the collect and the release, and clears `session-id`.

**A deferred rotation.** An `ant` error or a network error can stop the rotation step. Examples
are a failed retrieve of the old session, an `ant` error of the collect, and a failed resource
delete. Then the rotation step clears nothing, counts the deferral in `rotate-fails` and writes it
to the log. The next send runs the rotation step again. So a short outage loses no output. The
third deferral of one session clears `session-id` anyway. The log then holds a warning, and the
`notice` file of the job pair holds one line: outputs, cost and uploads of the old session may be
missed. So one error that always repeats never stops the job pair.

When the wait reaches the bound, the rotation step collects the outputs and the cost that exist,
then clears `session-id` and `last-cost`. It writes to the log that outputs and cost that the old
session writes after the clear may be missed.

The next send creates a new session.

**When to rotate.** Before each send, the sender retrieves the session in `session-id`. In these
cases, the sender runs the rotation step first, then creates a new session:

- The session is `terminated`.
- The child thread count nears 25. The count holds only the threads that are not archived. The
  framework archives a thread only in the compaction step (see *Compaction*).

The builder picks the margin below the thread limit. The limit of 500 file resources causes no
rotation: the resource lifecycle keeps the count low (scribe → *Resource lifecycle*). Two more cases run the rotation step outside a send:

- An apply changes the version of the lead or of a helper (overview → *Apply gate*). A session
  keeps its pinned versions.
- The `credential` command adds or changes a credential of the vault. A credential change may not
  reach a running session, so the next send creates a new session that attaches the vault
  (job-agent → *Services and the vault*).

The apply and the `credential` command take the sender lock for their rotation step, with the wait
of the waiter bound. When their rotation step does not complete, they write `rotate-pending` to the
`jobs` row. The next send then runs the rotation step before it sends.

A rotation clears `session-id`, so no later waiter or trigger lists the old session. For this
reason the rotation step collects the old session one time before it clears `session-id`. After a
rotation, a late waiter of the old session writes no cost, because `session-id` differs, and finds
no new files, because the rotation step already downloaded them.

The rotation step can hold the sender lock for up to the waiter bound. Why this wait causes no
deadlock is in [[cc-session-scribe/docs/specs/overview|overview]] → *Locks*.

The memory store survives a rotation, so the new session continues from the cursor and the pending
notes of the agent with no restore step. The new session starts with an empty `/workspace`, so it
gets the whole sync input again, in batches (scribe → *Resource lifecycle*).

Each job pair has its own agents, environment, memory store, session, manifest and budget. So a
failure of one job pair never blocks a different job pair. The stale-lock rule is in overview →
*Locks*.

### Compaction

Serves intents 10 and 23.

*(proposed)* A thread keeps each earlier turn in its context, so its context grows in each turn.
Turns of a job pair are usually hours apart, so the 5-minute prompt cache is gone at the start of a
turn. Each turn then writes the whole context to the cache again, and the cost of each turn grows
with the size of the context, not with the new content. Managed Agents compacts a thread by itself,
but the docs do not state the threshold, and a scribe thread of 460,000 tokens showed no
compaction. No API call triggers that compaction or sets its threshold (checked 2026-12-09). So the framework compacts a thread with the help of the job:

- **The handoff note.** The thread writes the context that it must keep into its handoff note in
  the memory store. The job prompts decide what the note holds, its path and its format. The
  framework never reads, writes or names the note.
- **The restart.** The framework then starts the thread again with an empty context. The new
  thread reads its handoff note first.

So the handoff note does the work of a native compaction, with a threshold, a time and a content
that the job controls.

**The key.** The `compact` key of the lead sets a threshold for each thread, in tokens:

```yaml
compact: {lead: 150000, scribe: 80000, dream: 80000}
```

- A name is `lead` or a helper name of the roster.
- A thread with no entry is never compacted by the framework.
- With no `compact` key, the framework compacts no thread.
- The context size of a thread is the sum of `input_tokens`, `cache_creation_input_tokens` and
  `cache_read_input_tokens` of the last `span.model_request_end` event of that thread.
- The price of a model can change at a prompt size, for example Haiku 5.5 above 100,000 tokens.
  A job can set its threshold below that size.

**The compaction step.** The waiter runs the compaction step after the collect of each scribe turn
and each dream turn, when it holds no lock. It runs no compaction step after a handoff turn. The
step works only on the current session of the job pair. A rotation can collect the session of the
waiter and clear `session-id` while the waiter waits, and a handoff turn in that old session gets no
collect. So the step reads the `session-id` of the `jobs` row two times: before step 1, and again
after step 5, under the sender lock. The rotation step also holds the sender lock, so the second
read is final. When the `session-id` differs from the session of the waiter, the step writes
`compact-skip reason=rotated` to the log, releases the lock when it holds it, and stops. The step:

1. Read the context size of each thread that `compact` names, from the thread list and the thread
   events. A helper thread matches a helper by the last part of its agent name. The primary thread
   is the `lead`. An archived thread does not count.
2. When no context size is at or above its threshold, stop.
3. When the lead is at or above its threshold, the list of the step holds the lead and each helper
   that has a thread that is not archived, because the rotation starts each thread again. Else the
   list holds each helper at or above its threshold.
4. Run the budget checks of the sender. On a reached budget, write the reason to the log and stop.
5. Take the sender lock with no wait. When a different process holds it, write
   `compact-skip reason=sender-lock` to the log and stop. The waiter of the next turn tries again.
6. Send one handoff message (see *The handoff message*). Write `compact-handoff` with the names and
   the context sizes to the log.
7. Wait for `session.status_idle`, with the waiter bound. When the turn fails (scribe → *A failed
   turn*) or the wait reaches the bound, write a WARN line to the log, archive nothing, release the
   lock and stop. The waiter of the next turn tries again.
8. Archive the thread of each helper in the list with `beta:sessions:threads archive`. Write
   `compact-archive` with the helper name and the thread ID to the log. A failed archive writes a
   WARN line to the log, and the waiter of the next turn tries again.
9. When the list holds the lead, write `rotate-pending` to the `jobs` row. The next send runs the
   rotation step (see *Session lifecycle and rotation*).
10. Release the sender lock.

The next delegation of the lead to an archived helper starts a new thread with an empty context. A
test on 2026-12-09 showed this behavior. The Managed Agents docs do not state it (see *Open
questions*). The cost of the handoff turn goes into the ledger at the next collect, or at the
collect of the rotation step.

**The handoff message.** The header of a handoff message holds these lines, in this order:

- `phase: handoff`.
- `date:`, `time:` and `utc-offset:`, as in a scribe message (scribe → *The sender*).
- `threads:`, the list of the names, for example `threads: [scribe]` or
  `threads: [lead, scribe, dream]`.

The text after the header says that each named thread writes its handoff note now, and that the
framework then starts each named thread again with an empty context. The message holds no upload.

**The job side.** A job that sets `compact` holds this prompt text (job-agent → *The two entry
points and the lead*):

- The lead routes a handoff message to each named helper, as a handoff task. When the list names
  the lead, the lead also writes its own handoff note.
- Each named thread writes its handoff note, in the path and the format of the job.
- A new thread reads its handoff note before its first task, when the note exists.

A rotation for an other cause (an apply, a credential change, a terminated session or the thread
count) sends no handoff message.

### Time zone

Serves intent 19.

A clock time of `dream-schedule` uses the local time zone of the host. `08:00` means 08:00 on the
host that runs the schedule entry. The `dream-schedule` grammar is in [[cc-session-scribe/docs/specs/job-agent|job-agent]].

## Acceptance criteria

- [ ] A `Stop` hook in project P sends to the session in `~/.cc-session-scribe/<claude-id>/jobs` for a global job. `~/.cc-session-scribe/<P-id>/jobs` holds no row for that job — intent 3.
- [ ] Run one scheduled dream send with no new or changed file. The event list holds one new dream `user.message`, and `~/.cc-session-scribe/` holds no file with the time of the last dream — intent 4.
- [ ] Hold the sender lock in a second process at the time of a scheduled dream, and release it before `SS_DREAM_LOCK_WAIT` ends. The dream send waits, then sends after the release. Hold the lock past the bound. The log holds `skip reason=sender-lock`, and a notice exists — intent 4.
- [ ] Write a `dispatch` file with 10 unread messages for each of two Claude Code sessions of one count-form job with the count 20, and run one scheduled dream send. The event list holds one scribe `user.message` with the new transcript parts. A dream `user.message` follows only after the `session.status_idle` of that scribe turn. Each `dispatch` file holds the unread count 0 — intent 25.
- [ ] Interrupt a dream turn. The memory list still holds the pending notes, and the next dream trigger processes them — intent 7.
- [ ] Set `monthly-budget-usd` of job A below its ledger total, and run one dream trigger for each job. Job A gets no new `user.message`, and job B gets one — intent 8.
- [ ] Two dreams of the daily-journal template over the same pending notes give a journal file with the same set of facts, and the kept notes of the date hold no line two times — intent 9.
- [ ] With no `compact` key, after three scribe turns and one dream turn, the thread list holds one scribe thread and one dream thread — intent 10.
- [ ] When the event list holds a `user.message` with no `processed_at` at `session.status_idle`, the waiter waits again and does not collect — intent 12.
- [ ] Kill the waiter during a dream turn, then run the next scheduled trigger. The manifest holds a `down` line for each output of that dream — intent 13.
- [ ] Set the waiter bound to one minute, and send a long dream task. The waiter exits after one minute, the log holds the raw status, and the next trigger collects the outputs — intent 13.
- [ ] After each turn, the log holds the raw session status and the `stop_reason` of that turn — intent 14.
- [ ] Seed an insight-observer dream with two proposals, and make the reviewer drop one. The staged output under `proposals` holds only the kept proposal, and the thread list holds one reviewer thread. No framework script holds a review step — intent 17.
- [ ] With `dream-schedule: 08:00`, the schedule entry runs at 08:00 in the local time zone of the host — intent 19.
- [ ] A daily-journal dream writes back into the gitignored target: `ls <project-root>/daily-journal/<date>.md` succeeds, and `git status --porcelain` prints no tracked change — intent 20.
- [ ] A git write-back with a new `ref` leaves the working branch alone: `git -C <target> rev-parse HEAD` is the same before and after, and `git -C <target> branch --list <ref>` prints the declared ref — intent 20.
- [ ] Give the declared `ref` in the target a commit that the bundle does not hold, and run one dream turn with `allow: [merge]`. `git -C <target> log -1 --format=%P <ref>` prints two parents — intent 20.
- [ ] Repeat that check with no `allow`. `git -C <target> rev-parse <ref>` prints the same value before and after, `git -C <target> branch --list '<ref>-*'` prints nothing, the log holds the error, and the manifest holds no `down` line for the bundle. The next collect downloads the bundle again and writes the error to the log again — intents 20 and 24.
- [ ] With `allow: [merge]`, give the declared `ref` a commit that conflicts with the bundle, and run one dream turn. `git -C <target> rev-parse <ref>` prints the same value before and after, the target holds no merge in progress, the log holds the conflict, and the manifest holds no `down` line for the bundle — intent 24.
- [ ] Check out the declared `ref` in the target, and run one dream turn that writes a git bundle. `ref` is unchanged, the log holds the error, and the manifest holds no `down` line for the bundle — intent 24.
- [ ] Point a git entry at a target repository that does not exist, and run one dream turn. No directory appears at the `to` path, the log holds the error, and the manifest holds no `down` line for the bundle — intent 24.
- [ ] Run two dream turns, where the second changes one output file. The second collect adds a `down` line for that file only — intent 20.
- [ ] Run one dream turn that writes one output, and kill its waiter before the collect. Commit a change of `dream/agent.md`, and run one `Stop` hook. The manifest holds a `down` line for the output of the old session, the ledger row of the month grew by the `usage.list_cost` of the old session within one cent, and `jobs` holds an empty `session-id` and an empty `last-cost` — intent 21.
- [ ] Send a long dream task that writes one output at its end. While the turn runs, commit a change of `dream/agent.md` and run one `Stop` hook. The log shows that the rotation step waited for `session.status_idle` of the old session before the collect, and the manifest holds a `down` line for the output of that turn — intent 21.
- [ ] Set the bound to one minute, and repeat the running-turn check with a turn that runs longer than one minute. The rotation step clears `session-id` and `last-cost` after one minute, and the log holds the warning that outputs and cost written after the clear may be missed — intent 21.
- [ ] Run one dream turn, wait for `session.status_idle`, archive the test session, then commit a change of `dream/agent.md` and run one `Stop` hook. The log shows that the rotation step ended its wait at once. `jobs` holds an empty `session-id` and an empty `last-cost` — intent 21.
- [ ] Make the resource delete of a rotation fail two times with a network error, and run two sends. `jobs` still holds the old `session-id`, and `rotate-fails` holds 2. Make it fail a third time. `jobs` holds an empty `session-id`, the log holds the warning, and the `notice` file holds one line — intent 21.
- [ ] Commit a change of `scribe/agent.md`, and run one `Stop` hook. The next send goes to a new session ID in `jobs`. Between rotations, each scribe message and each dream message of the job pair goes to the same session ID — intent 22.
- [ ] Bring a test job session to the status `terminated`, and run one send. The log shows the rotation step before the send, and the `user.message` goes to a new session ID in `jobs` — intents 21 and 22.
- [ ] Give a test job session 400 attached uploads that its turns processed, and run one send. The log shows no rotation step, and the `user.message` goes to the same session ID in `jobs` — intent 22.
- [ ] Run one turn with attached uploads, then rotate the session. Before `jobs` holds an empty `session-id`, `ant beta:sessions:resources list` of the old session is empty, and the manifest marks each upload of the old session as released — intent 21.
- [ ] Run one dream turn that writes one output. The collect downloads no file with `downloadable: false`, and the manifest holds no `down` line for the session copy of an input — intent 12.
- [ ] Run one git write-back, then make the next collect download the same bundle again. The log holds no error, and the manifest holds a `down` line for the bundle — intent 24.
- [ ] Declare a copy entry with `to: "~/.cc-session-scribe/<project-id>/<job>"`, and run one dream turn that writes an output of that entry. The job dir holds no new file, the log holds the error, the `notice` file holds one line, and the manifest holds no `down` line for the output — intent 24.
- [ ] Run one daily-journal dream that writes `/mnt/session/outputs/journal--<date>.md`. The waiter writes `<project-root>/daily-journal/<date>.md` — intent 20.
- [ ] Run `credential set` for a job pair with a live session. After the command, `jobs` holds an empty `session-id`, and the log holds the rotation step. The next send creates a session whose `vault_ids` holds the vault of the job pair — intent 22.
- [ ] *(proposed)* With no `compact` key, run three scribe turns and one dream turn. The event list holds no handoff `user.message`, and the thread list holds no archived thread — intent 23.
- [ ] *(proposed)* Set `compact: {scribe: 20000}`, and run scribe turns until the scribe thread reaches 20,000 tokens. After the collect of that turn, the event list holds one handoff `user.message` with `threads: [scribe]`, the old scribe thread is archived, and the log holds `compact-handoff` and `compact-archive`. The next scribe turn runs in a new scribe thread whose first model request holds less than 20,000 tokens — intent 23.
- [ ] *(proposed)* Set `compact: {lead: 20000}`, and run turns until the primary thread reaches 20,000 tokens. The handoff message names the lead and each helper with a live thread, the `jobs` row holds `rotate-pending`, and the next send goes to a new session ID — intent 23.
- [ ] *(proposed)* Hold the sender lock in a second process when a thread reaches its threshold. The log holds `compact-skip reason=sender-lock`, no handoff message goes out, and the waiter of the next turn sends it — intent 23.
- [ ] *(proposed)* Make the handoff turn fail. The log holds a WARN line, and no thread is archived — intent 23.

## Open questions

- **Flat output names.** The collect relies on the full file name of each output in the file list.
  Does the list keep each name of the form `<from>--<name>` in full?
- **A new thread after an archive.** The compaction step relies on this behavior: after an
  archive of a helper thread, the next delegation of the lead to that helper starts a new thread
  with an empty context. One test on 2026-12-09 showed it. The Managed Agents docs do not state it.
  When the platform changes it, the compaction of a helper fails.
- **A native trigger.** When an API call can trigger the native compaction of a thread with a
  threshold, the compaction step can use it in place of the handoff and the archive. The `compact`
  key can stay the same.
- **A handoff before each rotation.** A rotation for an other cause also starts each thread again,
  with no handoff note. Must the rotation step send a handoff message first, when the job sets
  `compact`?
