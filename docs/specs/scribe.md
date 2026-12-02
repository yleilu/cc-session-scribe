---
title: cc-session-scribe Spec — Scribe
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - scribe
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/overview]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
---

# cc-session-scribe Spec — Scribe

## Requirements

### Purpose

This spec defines the mechanism of the scribe phase. When a Claude Code session of the user ends a
turn, or when a schedule entry runs, the framework uploads the new local data of each due job and
sends one scribe message to the job session in the cloud. The collect, the write-back and the
session lifecycle are in the dream spec. The job files, the apply gate, the locks and the budgets
are in other specs, and this spec does not repeat them.

### Intent

1. *(proposed)* The `Stop` hook must return exit 0 in less than 250 ms, must never wait for a send or a collect, and must do the scribe work in a background process.
3. *(proposed)* The framework must send a scribe message for a job only when the `scribe-cadence` of that job is due. A trigger that is not due, or that finds no new or changed file, must send no message, except the resend of intent 11.
4. *(proposed)* Each scribe send must give the job session the sync input of the job pair and nothing else. It must upload only the new or changed parts of that input.
5. *(proposed)* Each scribe message of a job pair must go to the one job session of that job pair, from each Claude Code session that the job observes.
8. *(proposed)* The advance check must read only the paths and the `content_sha256` values of the memory store, never the content of a memory.
11. *(proposed)* The framework must keep no scribe cursor, and a failed scribe turn must lose no content. After a failed turn, the next trigger must send a message also when no file is new or changed.
12. *(proposed)* A new trigger must never interrupt a running turn of the job session.
18. *(proposed)* The sender must remove the `dispatch` file of an ended Claude Code session only after a send uploaded the transcript of that session up to its current size.
20. *(proposed)* Each send of a global job must sync the transcript of each Claude Code session that has a `dispatch` file of that job, from each project.
21. *(proposed)* The sender must never upload a file of the Claude Code data or of a `sync` path that matches the deny list. A job can add a deny-list pattern, but it can never remove one.
22. *(proposed)* Before each upload, the sender must replace each secret-like string in a transcript with `[REDACTED]`. No job can turn the redaction off.
23. *(proposed)* The framework must keep the file resources of a job session below the limit of 500 with a resource lifecycle, not with a session rotation at a resource count. An upload must stay attached only until the collect of the turn that processed its message, and the sender must never attach a file past the limit.
24. *(proposed)* A job that sets `history-days` must give the sender a time window. The sender must leave out of the sync list each file of the Claude Code data of the project that is older than the window, so that a new session of a project with a long history uploads only the recent files. The window must never delete a file, release an upload, or apply to the repository bundle or to a `sync` path.

## Design

### Summary

Serves intents 1, 4 and 5.

The scribe flow is `trigger → due check → sender → upload → scribe message → waiter → collect`. A
bash sender uploads the changed local data of a job pair and sends one `user.message` to the job
session. The lead of the job routes the message to its helpers, as its prompt says. A bash waiter
then waits for the turn and collects it. The waiter, the collect and the write-back are in
[[cc-session-scribe/docs/specs/dream|dream]] → *Collect* and *Write-back*. The create, the reuse and
the rotation of the job session are in [[cc-session-scribe/docs/specs/dream|dream]] → *Session
lifecycle and rotation*.

Terms of this spec:

| Term | Meaning |
|---|---|
| job pair | One combination of a project and a job. Each job pair has its own cloud pieces and its own job session |
| job session | The one always-on Managed Agents session of a job pair |
| global job | A job of the `~/.claude` project. It observes the Claude Code sessions of all projects |
| sender | The background bash process that uploads the changed files and sends one message |
| waiter | The background bash process that waits for the job session to go idle, then collects |
| manifest | The TSV record of each upload and each download of a job pair |
| sync input | The local data that a send uploads (see *Sync in*) |

No local `claude` process runs for a turn. The sender and the waiter are bash plus the `ant` CLI.
They read the API key only from `ANTHROPIC_API_KEY`, and the workspace only from
`ANTHROPIC_WORKSPACE_ID`. The login shell of the sender (see overview → *The sender*) is a second
read of the environment. They never read the Keychain and never read a key from a file.

### Triggers and the hook

Serves intents 1 and 3.

The `scribe-cadence` key of the job sets the trigger. Its grammar is in
[[cc-session-scribe/docs/specs/job-agent|job-agent]]. With no key, the cadence is `5msg`.
`scribe-cadence: off` gives no scribe trigger.

- **Count form**, for example `5msg`. The `Stop` hook applies it.
- **Time form**, for example `30m` or `2h`. A schedule entry of the job pair runs the sender. The
  schedule entries are in [[cc-session-scribe/docs/specs/overview|overview]] → *Schedule entries*.
- **Union form.** Both triggers apply. The first trigger uploads the changes, so the second trigger
  finds no change and sends nothing.

The hook steps:

1. The `Stop` hook runs `hook.sh` in the cwd of the Claude Code session.
2. `hook.sh` finds the project ID and the job set of the session. The project identity and the job
   set are in [[cc-session-scribe/docs/specs/overview|overview]] → *Project identity and job set*.
3. For each job, `hook.sh` reports the lines of the `notice` file of the job pair, then runs the
   apply gate. The notices and the apply gate are in
   [[cc-session-scribe/docs/specs/overview|overview]] → *Local state* and *Apply gate*.
4. For each job, `hook.sh` reads the `dispatch` file of the session (see *The `dispatch` files*).
   For each job with a count-form cadence, `hook.sh` counts the messages in the new transcript
   lines and adds them to the unread count of the file. When the unread count reaches the
   cadence, the job is due.
5. `hook.sh` forks one sender for each due job, with the new line count as an argument. Then
   `hook.sh` exits 0.

The hook never waits for a send or a collect. On the ask path of the apply gate, the hook returns a
message that makes Claude show the apply plan and ask the user. The same message holds the notice
lines. When a message holds only notice lines, the hook shows them to the user and does not make
Claude continue the turn (see [[cc-session-scribe/docs/specs/overview|overview]] → *Local state*,
the notices). That message is the only output of the hook to the turn of the user.

The time budget of the hook is 250 ms. A hook with three project jobs and one global job takes
about 0.2 s on the test VM. Most of that time is the parse of the leads, the hashes, the `git`
calls and the load of the shared bash code.

The framework starts no Claude Code session and runs no local `claude` process
([[cc-session-scribe/docs/specs/overview|overview]] → *What the plugin ships*). So each `Stop`
event that `hook.sh` gets comes from a session of the user.

### The `dispatch` files

Serves intents 3, 18 and 20.

Each job has one `dispatch` file for each Claude Code session that it observes:
`~/.cc-session-scribe/<project-id>/<job>/dispatch/<cc-session-id>`. The file holds one line of
three integers: `<lines> <bytes> <unread>`. `<lines>` and `<bytes>` are the line count and the byte
count of the transcript up to the last complete line that the hook counted. `<unread>` is the count
of the messages in those lines after the last send that a hook started.

A message is one transcript line of a prompt that the person typed. The hook counts a line with
`"type":"user"` as a message, except a line with one of these:

- a `tool_result` block
- `"isMeta":true`
- `"isSidechain":true`
- `"isCompactSummary":true`
- an `origin` kind that is not `human`, for example a task notification.

The rules of the file:

- The hook creates a missing `dispatch` file with the value `0 0 0`, for a count-form cadence and
  for a time-form cadence.
- At each `Stop` event, the hook reads only the bytes after `<bytes>`, with one `awk` pass and no
  `jq`. It writes the new line before it forks a sender. A line with no newline at the end is not
  complete, so the hook counts it at a later event.
- A sender that the hook forked writes one integer to the `dispatch` file of the triggering
  session, after it sent the message: the line count of the send. One integer means that no
  message up to that line is unread. The hook reads the old lines past that line count with
  `tail`, and gets their byte count from the size of the file. Then it writes the three integers.
  An older `dispatch` file with one integer reads the same way.
- A dream send that first sends the unread content as a scribe message (dream → *The flush*)
  resets each `dispatch` file of the job pair after it sent the messages. The new line is the line
  count and the byte count of the uploaded end of the transcript in the manifest, and the unread
  count 0. So a hook after the dream does not count the sent messages again. It counts each line
  after the uploaded end again, so a line that no upload carried stays unread.
- A sender that skips the job, exits at a held lock or sends no message keeps the old line. So a
  skipped trigger loses no unread message.
- The hook and the sender each write the file with an atomic rename. Before its rename, the hook
  reads the file again. When a sender changed the file after the hook read it, the hook writes
  nothing and forks no sender. Each Claude Code session has its own file, so two hooks never write
  the same file, and the file needs no lock.
- The scribe message does not name the triggering session.

The `dispatch` cleanup. At its start, the sender checks each `dispatch` file of a Claude Code
session that ended. A session counts as ended when its transcript got no write for a set time. The
builder picks the time. The sender removes the file only when the manifest shows that a send
already uploaded the transcript of that session up to its last complete line. Otherwise it keeps
the file, so that this send or a later send uploads the last bytes first. A `dispatch` file whose
transcript is gone has nothing left to sync, so the sender removes it. The other steps of the housekeeping at the start
of a send, the monthly reset and the stale-lock rule, are in
[[cc-session-scribe/docs/specs/overview|overview]] → *Budgets and the ledger* and *Locks*.

### The sender

Serves intents 3, 4, 11 and 12.

1. The sender takes the sender lock of the job pair and runs the housekeeping (see *The `dispatch`
   files*). The lock rules are in [[cc-session-scribe/docs/specs/overview|overview]] → *Locks*.
   When `ANTHROPIC_API_KEY` is empty, the sender first runs itself one time again in a login shell
   (see *The sender* in overview). When the key is still empty, the sender writes the reason to the
   log and one notice line, and exits.
2. While the apply lock of the job pair is held, the sender waits a short time only. Then it runs
   the checks: the `jobs` row of the job is `applied`, and no budget layer is reached. On a failed
   check, the sender writes the reason to the log and exits. The `jobs` states and the budget
   layers are in [[cc-session-scribe/docs/specs/overview|overview]] → *Local state* and *Budgets and the ledger*.
3. The sender retrieves the session in `session-id`. When the session is `terminated` or not
   found, when the `jobs` row holds `rotate-pending`, or when the child thread count nears 25, the
   sender runs the rotation step first. When the rotation step defers, the sender sends nothing.
   When `session-id` is empty, the sender creates a job session. The rotation cases and the create
   are in dream → *Session lifecycle and rotation*.
4. The sender computes the sync list in memory and uploads only the changes (see *Sync in*). When
   no file is new or changed, it sends no message and exits. The one exception is the resend of
   *A failed turn*.
5. The sender records the store fingerprint (see *The advance check*).
6. The sender sends one `user.message`. The header holds these lines, in this order:
   - `phase: scribe`.
   - `date:` and `time:`, the local date and the local time of the send.
   - `utc-offset:`, the UTC offset of the host at the send, as `+HHMM` or `-HHMM`. An agent adds it
     to a UTC event timestamp to find the local date of the event.
   - `history-since:`, only when the lead sets `history-days`. The value is the local date
     `history-days` days before the send date. An agent writes no note for an event before this date.
   - `branch:`, the checked-out branch of the project root. The value is empty when `HEAD` is
     detached or when the project has no repository.
   - `uploads:`, the list of the mount paths. After a failed turn, the list first names each upload
     of the session that the manifest still marks `attached`, then the new uploads (see *A failed
     turn*). With no upload, the line is `uploads: []`.

   The text after the header says that new files are synced, or that no new files are synced.
7. A sender that the hook forked writes the new line count to the `dispatch` file of the
   triggering session.
8. The sender forks a waiter, with the session ID of the send as an argument, and exits.

A schedule entry runs steps 1 to 8 for its job pair. After step 1, it first collects the earlier
results of the job pair (dream → *Collect*).

The framework text of the message never names a cursor. The lead prompt of the job holds each
instruction about the cursor, because the cursor is the own state of the agent.

The sender lock protects the manifest. What a second sender does when it finds the lock held is in
overview → *Locks*. A send never interrupts a running turn. Several
Claude Code sessions of one project send to the same job session. The server queues the messages
and processes them in order, and it can merge queued messages into one turn.

### Sync in

Serves intents 4, 20, 23 and 24.

The sync input of a job pair holds these inputs, and nothing else:

1. **The repository**, as `git bundle create <file> --branches --tags HEAD`: all local branches,
   the tags and `HEAD`, with the unpushed commits. `HEAD` tells the agent the checked-out branch.
   The bundle holds no stash, because a stash can hold uncommitted and untracked files, and no
   remote ref. After a new commit or a change of the branch of `HEAD`, the sender uploads one
   incremental bundle. The agent clones the first bundle into `/workspace/repo`, and fetches each
   later bundle into that clone (see *Resource lifecycle*). The cloud sees committed content only.
   No uncommitted change goes up.
2. **The Claude Code data of the project**: each directory of the project under
   `~/.claude/projects/`, minus the deny list. Under `worktrees: merge`, that is the directory of the
   main repository root and of each worktree that `git worktree list` shows. Under
   `worktrees: separate`, it is only the directory of that worktree. The sender computes this list
   at each sync, so a new worktree joins with no user step. When the lead sets `history-days: <n>`,
   the sender also leaves out each file of this data, of each kind, whose modification time is
   `<n>` days old or older at the time of the send. The test is `find -mtime`, so that it works
   with the BSD tools and the GNU tools. The rule does not apply to the bundle, to item 3 or to a
   `sync` path. It never deletes a file and never releases an upload. It only stops a new upload.
   A file that it leaves out and that changes later has a new modification time, so the normal
   change check uploads it. The sender logs one line for each sync,
   `sync-history-skip days=<n> count=<k>`, with the count of files that it left out. With no key,
   the list holds each file.
3. **For a global job, the transcript of each observed session**: each Claude Code session that
   has a `dispatch` file of the job, the triggering session included, from each project. The input
   holds the transcript file of the session and each file of the session directory next to it, in
   each directory under `~/.claude/projects/`. This rule
   applies to a send that a hook starts and to a scheduled send, for a count-form and for a
   time-form cadence.
4. **Each extra path of the `sync` key**.

Each job pair keeps its own manifest and uploads its own copy of each file. No upload is shared
between the jobs of a project. An upload costs no tokens, because tokens count only when the agent
reads a file.

The manifest is `~/.cc-session-scribe/<project-id>/<job>/manifest`, with one line for each upload
and each download of the job pair:

| Column | Meaning |
|---|---|
| `direction` | `up` or `down` |
| `path` | The local path of an upload, or the output path of a download. A part file has its offset in its name |
| `size` | The byte count. For a transcript part, the byte count of the local byte range, before the redaction |
| `hash` | The hash of the file. For a part file, the hash of the transcript from byte 0 to the end of the part |
| `file-id` | For an upload, the workspace file ID that the upload returns. For a download, the file ID of the output |
| `copy-id` | For an upload, the session-scoped file ID that the attach makes. Empty for a download |
| `resource-id` | For an upload, the session resource ID (`sesrsc_…`) of the attach. Empty for a download |
| `session-id` | The job session of the attach or of the download |
| `state` | The state of the line. See the state table below |
| `mount` | For an upload, its mount path under `/mnt/session/uploads/`. Empty for a download |

| Direction | State | Meaning |
|---|---|---|
| `up` | `attached` | The session resource of the upload exists. The upload holds one slot of the session |
| `up` | `released` | The waiter or the rotation step deleted the session resource (see *Resource lifecycle*) |
| `up` | `orphan` | A session resource of a send that failed, which the sender could not delete or could not record in a normal line. The line has no path. The next release and the rotation step delete it. The next successful send of the job pair deletes each `orphan` line of a session other than the current one, because no release of the current session reaches it. The change check ignores it |
| `down` | empty | The waiter downloaded the output and its write-back succeeded |
| `down` | `failed` | One download of the output failed. The next collect downloads it again |
| `down` | `skipped` | The download of the output failed three times. The collect no longer downloads it (dream → *Collect*) |

Each attach makes a new session-scoped file ID, so a file ID never identifies a local file. The
change check uses the path and the hash. The builder picks the exact form of each field.

Each file of the sync list has one of four kinds:

| Kind | Files | Upload |
|---|---|---|
| `bundle` | The repository bundle | Whole |
| `transcript` | Each `*.jsonl` file under `~/.claude/projects/` | In parts, redacted line by line |
| `text` | Each other file under `~/.claude/projects/`, and each `*.jsonl` file of a `sync` path | Whole, redacted |
| `file` | Each other file of a `sync` path | Whole |

The upload rules:

1. Read each file of the sync list, minus the deny list. Compare it with the `up` lines of the
   current job session in the manifest. A file with no `up` line of that session counts as new.
2. A transcript is append-only. For a known transcript, upload only the new byte range as one part
   file, for example `<name>.jsonl.part-<offset>`. The first upload is the part at offset 0. The
   part rule applies only to the kind `transcript`.
3. Each part ends at a line boundary. The sender cuts the range after the last complete line, and
   the next part starts at the rest. So the redaction never sees a split line.
4. Upload each file of the other kinds whole when its hash differs from the manifest.
5. Write one manifest line for each upload.
6. Attach each upload to the job session, as *Resource lifecycle* says. The sender stops the batch
   at the first failed upload, so that each mount path of a send stays unique.

The rewrite check. The uploaded size of a transcript is the offset plus the size of its last part.
The transcript was rewritten when its current size is smaller than the uploaded size, or when the
hash of its bytes from 0 to the uploaded size differs from the manifest. Then the sender uploads the
whole transcript again as a new base, with a new name of the form `<name>.r<epoch>.part-0`, and
writes the reason to the log.

In the container, each upload mounts read-only under `/mnt/session/uploads/`. In the turn of its
message, the agent copies the parts of a transcript into `/workspace/`, joins them in offset order
from the newest base, and reads the result as the full transcript. The agent tells a new base from
an older one by its name.

A failed part upload writes no manifest line and sends no message. The next sync uploads the same
range again. A lost manifest makes each file count as new, so each transcript goes up as a new base,
and the agent uses only the newest base.

### Resource lifecycle

Serves intents 4, 23 and 24.

A job session holds at most 500 file resources, at create and through `resources.add()`. The API
refuses the 501st with `400`. A delete of a session resource frees one slot. The framework keeps
the count low with a lifecycle, so it needs no rotation at a resource count:

1. **Upload and attach.** The sender uploads each changed file to the Files API of the workspace.
   It attaches the file to the job session with `resources.add()`, at a mount path that is new for
   each upload. The attach adds the file to the running container with no restart. The sender
   writes the file ID, the session-scoped file ID and the session resource ID into the manifest
   line of the upload, with the state `attached`.
2. **Remove the workspace file.** After the attach succeeds, the sender deletes the workspace file.
   The session copy is independent of it and stays readable. The sender also uploads each file with
   an expiry (`--expires-in-seconds`), so that a failed delete never keeps the file for ever. The
   builder picks the expiry, from 3,600 to 7,776,000 seconds.
3. **Copy in the turn.** The agent copies each new upload into `/workspace` in the turn of its
   message. It joins the transcript parts and copies the other files. It fetches each new bundle
   into `/workspace/repo` from the mount path of that bundle, for example
   `git fetch /mnt/session/uploads/<new bundle> '+refs/heads/*:refs/remotes/origin/*'`. The
   `origin` of an earlier clone names the mount path of an earlier bundle, and that path is gone
   after its release, so a plain `git fetch` fails. The job prompts hold this step
   ([[cc-session-scribe/docs/specs/job-agent|job-agent]] → *The two entry points and the lead*).
4. **Release.** After the collect of the turn, the waiter deletes the session resource of each
   upload that the turn processed, and marks the upload `released` in the manifest. The release
   rules are in [[cc-session-scribe/docs/specs/dream|dream]] → *Collect*. After a delete, the mount
   file is gone at once, and the copy in `/workspace` stays, also across a container recycle. Only
   the unread uploads stay attached.
5. **Batches.** The sender never attaches a file past the limit. Before it attaches, it counts the
   uploads that the manifest marks `attached` for the session. When the changed files need more
   slots than the session has free, minus a margin that the builder picks, the sender attaches one
   batch that fits and sends the message for that batch. The other files stay unsent. The parts of
   one transcript go in offset order, and a part never goes in a batch before its base. After the
   release of a batch, the waiter forks one sender for the next batch (dream → *Collect*). So the
   first sync of a large project goes up in batches, and the agent reads each batch before the
   framework releases it and attaches the next. When the session has no free slot, a scribe send
   sends no message, unless the last turn failed. A dream send and the resend of a failed turn
   send their message with no new upload, so that a full session never stops the job pair.
6. **Before a rotation.** The rotation step deletes each remaining session resource of the old
   session before it clears `session-id` (dream → *Session lifecycle and rotation*). An archived
   session refuses a resource delete.
7. **A new session or a lost `/workspace`.** A new job session starts with an empty `/workspace`.
   The change check counts only the `up` lines of the current session, so the first sends of a new
   session upload the whole sync input again, in batches: a full bundle, and each transcript as a
   new base. With `history-days`, the sync input holds only the files inside the window, so a new
   session uploads again only those files. When the agent finds its `/workspace` copy missing, for example after a full rebuild
   of the container, it reports it. The sender then counts the session as new for the change check,
   and uploads a full base again.
8. **The size limit.** One upload holds at most 499 MiB. The Files API refuses a request of
   500 MiB with `413`. The sender never uploads a larger file. It writes the path and the size to
   the log, and skips the file.

A container recycle during an idle period restarts the processes and keeps the filesystem:
`/workspace`, `/tmp`, the outputs, the uploads and the memory store mount. So the copy in
`/workspace` is the working copy of the agent between turns. The framework still treats it as a
copy that can go (step 7).

### Upload safety: the deny list and the redaction

Serves intents 21 and 22.

The deny list and the redaction run before each upload. They apply to each upload of the sender,
for a scribe send and for a dream send.

**The deny list** matches paths only. The base list is `.env*`, `*.pem`, `*.key`, `credentials*`,
`.credentials*`, `id_rsa*`, `id_ed25519*`, `id_ecdsa*`, `id_dsa*`, `.netrc`, `.pgpass`, `*.p12`
and `*.pfx`. A job adds patterns with its `deny` key. No key removes a base pattern, and
`job-verify` rejects a job that tries to remove one.

The deny list applies to the Claude Code data of the project and to the `sync` paths. It does not
apply to the repository bundle. The bundle holds each committed file as it is, and the framework
does not check the git history. So a sensitive file that a commit ever held goes to the cloud
inside the bundle. *Principle reading: read scope* accepts this broad sync.

**The redaction** covers each upload of the kinds `transcript` and `text`: each file of the Claude
Code data under `~/.claude/projects/`, and each `*.jsonl` file of a `sync` path. It does not scan
the repository bundle or the other files of the `sync` paths. For those other `sync` files, only
the deny list guards the upload.

1. Before an upload, the sender scans the text with a fixed rule list.
2. The sender replaces each secret-like string with `[REDACTED]`. Example rules: the prefixes
   `sk-ant-`, `ghp_`, `github_pat_` and `AKIA`, and a `-----BEGIN ... PRIVATE KEY-----` block.
3. The sender only redacts. It never refuses an upload.

A private key block has two modes:

- **Line mode**, for each `*.jsonl` file: a transcript part and each `*.jsonl` file of the kind
  `text`. A JSONL line holds no raw newline, so a block matches only inside one line. A `BEGIN`
  marker with no `END` marker on its line is redacted from the marker to the end of that line. Each
  other line stays unchanged and stays valid JSON. So an open block never holds the end of a part.
- **Block mode**, for each other file of the kind `text`. A block runs from its `BEGIN` marker to
  its `END` marker, on one line or across lines, and becomes one `[REDACTED]`. When the next 200
  lines after a `BEGIN` marker hold no `END` marker, the marker is a mention, not a block: only its
  line is redacted from the marker on.

The framework maintains the rule list. No job key turns the redaction off, and `job-verify` rejects
a key that tries to. The fixed rules miss some secrets and can redact normal text. A part name keeps
the local offset, and the manifest keeps the size and the hash of the local bytes, so the rewrite
check stays correct after a redaction.

A secret that reaches the memory store stays in its memory versions until someone redacts them. The
redaction of the transcripts lowers this risk.

### Principle reading: read scope

Serves intents 4, 21 and 22.

The principles reject a design that "grants the framework broader permission or read scope than the
work requires". The sync input holds all branches and each file of the project directories under
`~/.claude/projects/`, whatever the job reads. The bundle holds each file that a commit ever held.

This spec accepts the broad sync as the cost of full agent context, with two conditions:

1. The redaction removes secret-like strings from each file of the Claude Code data and from each
   `*.jsonl` file of a `sync` path before the upload.
2. Each job pair runs in its own private sandbox.

The redaction does not cover the repository bundle or the files of the `sync` paths that are not
`*.jsonl` files. The deny list guards the Claude Code data and the `sync` paths. Nothing guards the
committed files of the bundle.
The repository, the transcripts and the memory of the project go to Anthropic.

### A failed turn

Serves intent 11.

The framework keeps no scribe cursor. The scribe helper keeps its own cursor in the memory store
of the job pair. It reads the cursor, writes its notes, and then advances the cursor. The job
prompts set the path and the format of the cursor.

The last turn failed when the events after the last `user.message` show one of these cases:

- A `user.interrupt` event. The platform ends an interrupted turn with the stop reason `end_turn`,
  so the stop reason alone does not show it.
- A last `session.status_idle` with a stop reason other than `end_turn`.
- No `session.status_idle`, and a `session.error` event while the session does not run.

A `session.error` event before an idle with the stop reason `end_turn` is not a failure. For
example, an invalid vault credential gives a `session.error` event while the turn continues.

A failed turn needs no other handling:

1. The agent did not advance its cursor.
2. The next sender reads from the job session whether the last turn of the job pair failed.
3. When it failed, the sender sends the scribe message also when no file is new or changed.
4. The message lists again each upload of the session that the manifest still marks `attached`,
   because the agent may not have copied it before the failure. The text says that the last turn
   failed. The job prompts skip a listed part that the agent already appended (fixtures → *Shared
   facts*). A dream message after a failed turn also lists them, because the release after a good
   dream turn frees each attached upload (dream → *The dream turn*).
5. The agent processes the same content again, together with any new content.

The platform reschedules a failed turn by itself. The framework adds no retry and no outcome
class.

### The advance check

Serves intent 8.

1. Before the message (step 5 of *The sender*), the sender lists the memory store and records the
   store fingerprint: one hash over the list of the memory paths and their `content_sha256` values.
2. After the collect of a scribe send with new uploads, the waiter lists the store again and
   computes the fingerprint.
3. When the fingerprint did not change, the waiter writes a warning to the log. The cursor of the
   agent did not advance, and the next turn continues from it.

The check uses only the memory list. It never reads the content of a memory. The principle
reading of output opacity is in [[cc-session-scribe/docs/core|core]] → *Principle readings*.

## Acceptance criteria

- [ ] A `Stop` hook in a project with three jobs and one global job exits 0 in less than 250 ms on the "both hashes equal" path: `time bash scripts/hook.sh < stop-event.json` prints less than 0.25 s — intent 1.
- [ ] Run one `Stop` hook, then a second one with no change of a synced file. The event list holds one new `user.message`, and the manifest holds no new `up` line — intent 3.
- [ ] Hold the sender lock of the job pair, and run one `Stop` hook that makes a count-form job due. The `dispatch` file still holds the unread count. Remove the lock, and run one `Stop` hook. The sender sends one message, and the `dispatch` file holds the line count of the send — intent 3.
- [ ] Run one scribe send while a turn of the job session runs. The event list holds no `user.interrupt` event, and the new `user.message` gets its `processed_at` after the running turn ends — intent 12.
- [ ] Record the size `S` of a synced transcript, append one line of `N` bytes, and run one scribe send. The last `up` line of the transcript ends in `.part-<S>` with the size `N` — intent 4.
- [ ] Cut a synced transcript to half, and run one scribe send. The manifest holds a new base with the full current size, and the log holds the reason — intent 4.
- [ ] Under `worktrees: merge`, run `git worktree add`, run one Claude Code session there, and run one `Stop` hook. The manifest holds an `up` line from the `~/.claude/projects/` directory of the new worktree — intent 4.
- [ ] Under `worktrees: separate`, a hook in a linked worktree gives a manifest that holds only transcripts from the `~/.claude/projects/` directory of that worktree — intent 4.
- [ ] Run one `Stop` hook in each of two Claude Code sessions of one project. The event list of the one job session of the job pair holds both scribe messages, and `ls ~/.cc-session-scribe/<project-id>/<job>/dispatch/` prints the two session IDs — intents 5 and 20.
- [ ] Use a test scribe helper that never writes to the store, and run one scribe send with new bytes. The log holds the advance warning, and the waiter made no memory retrieve call — intent 8.
- [ ] Interrupt a scribe turn, change no synced file, and run one trigger. The event list holds one new scribe `user.message`, and the manifest holds no new `up` line — intent 11.
- [ ] Interrupt a scribe turn, append one transcript line, and run one scribe send. The notes of the second turn cover the lines of the interrupted turn and the new line. The test may read the store. The framework never does — intent 11.
- [ ] Leave a `dispatch` file of an ended session whose transcript the manifest holds up to its current size, and run one send. The file is gone. A `dispatch` file of an ended session with bytes that no send uploaded is still there after that send, and is gone after the next send — intent 18.
- [ ] Give a global job a `dispatch` file of one Claude Code session in project P and one in project Q. Run the schedule entry of the job. The manifest holds an `up` line for the transcript of each of the two sessions — intent 20.
- [ ] For a time-form global job with no `dispatch` file, run one `Stop` hook in a session of P and one in a session of Q. Each session now has a `dispatch` file of the job, and the next run of the schedule entry gives an `up` line for each of the two transcripts — intent 20.
- [ ] The manifest holds no `up` path that matches a pattern of the base deny list. A bundle whose history holds such a path still uploads, and the log holds no refusal — intent 21.
- [ ] Commit a file, leave one untracked `.env` file, run `git stash -u`, and run one scribe send. `git bundle list-heads` of the uploaded bundle lists the branches, the tags and `HEAD`, and no `refs/stash` — intent 4.
- [ ] A job whose `deny` key tries to remove a base pattern fails `job-verify` — intent 21.
- [ ] Append a transcript line with strings that start with `sk-ant-`, `ghp_` and `AKIA`, and a `-----BEGIN ... PRIVATE KEY-----` block, and run the redaction step. The output holds `[REDACTED]` four times and none of the four strings. The sender uploads the part — intent 22.
- [ ] A lead with an extra frontmatter key that tries to turn the redaction off fails `job-verify`, and the next upload of that job still holds `[REDACTED]` in place of a test secret — intent 22.
- [ ] Append one complete line and one half line with no newline, and run one scribe send. The new part ends with a newline and holds no byte of the half line — intent 22.
- [ ] Append a JSONL line with a `-----BEGIN ... PRIVATE KEY-----` marker and no `END` marker, then three more JSONL lines, and run one scribe send. The part holds all four lines, the first line holds `[REDACTED]` from the marker on, and `jq -c .` reads each line of the part — intent 22.
- [ ] Run one scribe send with new bytes, and wait for its collect. `ant beta:sessions:resources list` of the job session holds no resource of that send, the manifest marks each upload of the send as released, the workspace file of each upload returns `404`, and a test turn reads the new transcript lines from `/workspace` — intent 23.
- [ ] Give the sync list 600 new files, and run one send. At each send of the batches, `ant beta:sessions:resources list` holds at most 500 file resources, and the log holds no `400` of an attach. After the last batch, the manifest holds one `up` line for each of the 600 files — intent 23.
- [ ] Interrupt a scribe turn with new uploads. After its collect, the uploads of that turn are still attached and marked `attached`. The next message lists each of them under `uploads:`. After the next turn succeeds, they are released — intents 11 and 23.
- [ ] Commit a change of `scribe/agent.md` while uploads are attached, and run one `Stop` hook. Before `jobs` holds an empty `session-id`, `ant beta:sessions:resources list` of the old session is empty — intent 23.
- [ ] Set `history-days: 7` on a job. Give the Claude Code data of the project one transcript that is 10 days old and one that is 1 day old. Run one send. The manifest holds an `up` line for the new transcript and none for the old one, and the log holds `sync-history-skip days=7 count=1`. Append one line to the old transcript and run one send. The manifest then holds an `up` line for it — intent 24.
- [ ] Add a file of 500 MiB to a `sync` path, and run one send. The manifest holds no `up` line for it, and the log holds its path and its size — intent 23.

## Open questions

- **How the agent reports a missing `/workspace`.** Step 7 of *Resource lifecycle* needs a report
  from the agent that the framework can read. The framework never reads a completion line or other
  text of the agent (dream → *Collect*), and it reads no output content. Which channel carries the
  report: an output file with a reserved name, a custom tool call, or a different event?
- **A repository bundle above 499 MiB.** One upload holds at most 499 MiB. How does the sender give
  the agent a larger repository: a split into several bundles, or a different input form?
