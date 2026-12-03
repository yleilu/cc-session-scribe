---
title: cc-session-scribe Spec — Reference Fixtures
created: 2026-06-01T19:19:32+08:00
tags:
  - spec
  - cc-session-scribe
  - fixtures
type: spec
related:
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
  - "[[cc-session-scribe/docs/specs/distribution]]"
---

# cc-session-scribe Spec — Reference Fixtures

## Requirements

### Purpose
This spec traces three reference jobs end to end through the scribe and dream pipeline. The traces are the test harness of the design. The three jobs are also the templates that the plugin ships.

### Intent
1. *(proposed)* The reference fixtures must together cover both job placements, both roster shapes, the three acts and both write-back methods of the coverage matrix.
2. *(proposed)* Each fixture must trace end to end through the current scribe and dream mechanism. A step that the mechanism cannot express must be recorded as a design gap.
3. *(proposed)* A change to a fixture must pass a dedicated fixture review for design validation before the change lands in a commit.
5. *(proposed)* The daily-journal fixture must be a project job. Its dream must write one date-keyed journal entry into a gitignored directory of the project through a copy write-back, and a re-run over the same notes must not duplicate a fact of the entry.
6. *(proposed)* The doc-updater fixture must be a project job. Its dream must deliver a reviewable patch through a copy write-back to a declared patch directory, and it must never edit the working tree of the project.
7. *(proposed)* The insight-observer fixture must be the only global fixture. Its dream must stage only the proposals that its reviewer helper keeps, as a git write-back to a declared ref of `~/.claude`, so that the user reviews them with their own git.
8. *(proposed)* Each fixture must keep the template defaults of the safety envelope: `always_allow`, web tools off, `workflows` and `inline_agents` off, and `limited` networking with no `allowed_hosts`. Its declared write-back entries must be its only opt-ins.
9. *(proposed)* Each fixture must use the template default models: Claude Haiku 5.5 for the lead, Claude Sonnet 5.5 for the scribe helper and the reviewer helper, and Claude Opus 5.5 for the dream helper.
10. *(proposed)* Each fixture lead must end a scheduled dream with no helper call when the pending notes are empty. On an on-demand dream, it must run the dream helper also when the pending notes are empty.
11. *(proposed)* Each fixture lead must pass to a helper only the message header, the task and the paths, and must add no instruction of its own to a task.

## Design

### How to use this doc

Serves intents 1 and 2.

This doc is the walkthrough of the three reference jobs. The pipeline that each trace uses is in
[[cc-session-scribe/docs/specs/job-agent|job-agent]] (the job dir and the framework keys),
[[cc-session-scribe/docs/specs/scribe|scribe]] (the scribe turn and the sync),
[[cc-session-scribe/docs/specs/dream|dream]] (the dream turn and the write-back) and
[[cc-session-scribe/docs/specs/overview|overview]] (the local state, the locks and the cloud
pieces). The templates under `skills/job-author/examples/` implement the three jobs.

The three jobs span the surface of the design: placement × roster × act × write-back method. The
coverage matrix is at the end. Each trace follows this path:

```
Stop hook → apply gate → cadence → sender → upload → scribe message → lead → scribe helper → memory store
schedule entry → sender → collect → upload → dream message → lead → dream helper (→ reviewer) → outputs → waiter → write-back
```

To review the design with the fixtures, walk each trace. A step that the mechanism cannot express
is a design gap. Examples are a key that the framework cannot read, an input that the sync cannot
upload, and a write-back that the waiter cannot do. Record each design gap under *Design checks*
or *Open questions*. The frontmatter and the prompts in this doc are illustrative. They hold
enough to trace the mechanism. They are not the production text of the templates.

### Shared facts

Serves intents 2 and 11.

These facts apply to each trace, so the traces do not repeat them:

- **The job dir.** Each fixture is one job dir: a lead `agent.md`, one dir for each helper with its
  own `agent.md`, an `environment.yaml` and a `memory_store.yaml`. A project job lives at
  `<repo>/.claude/agents/<job>/`. A global job lives at `~/.claude/agents/<job>/`.
- **The lead frontmatter.** The lead holds the framework keys next to its cloud fields. The export
  removes each framework key before `ant apply`, so the API never sees one. No cloud `agent.md`
  holds a `description`, so Claude Code registers none of them as a local agent.
- **Placeholders.** `<project-id>` is the encoded project root of the job pair. The export writes it
  in place of the placeholder in each `name` and `metadata` field. `<project-root>` is the project
  root. `<date>` is the date from the message header. `<store>` is the mount name of the memory
  store under `/mnt/memory/`: the store name with each `/` changed to `-`
  ([[cc-session-scribe/docs/specs/job-agent|job-agent]] → *The memory store*). The builder fixes
  the exact form of each other placeholder.
- **The inputs.** Each send uploads only the changes: the repository bundle (committed content
  only), the Claude Code data of the project and, for a global job, the transcript of each observed
  session. No fixture declares a `sync` path. Each upload mounts read-only under
  `/mnt/session/uploads/`, and the framework releases it after the collect of its turn.
- **The copy in the turn.** In each turn, the lead first copies each new upload that the header
  names into `/workspace`. It appends each transcript part to its transcript in
  `/workspace/transcripts/`, and fetches each new bundle into the clone in `/workspace/repo` from
  the mount path of that bundle. The first bundle of a session clones into `/workspace/repo`. The
  lead does this also on a dream turn that calls no helper. The helpers read `/workspace`, never an
  earlier mount path ([[cc-session-scribe/docs/specs/scribe|scribe]] → *Resource lifecycle*).
- **The parts that a resend lists again.** After a failed turn, the header lists again each upload
  that is still attached (scribe → *A failed turn*). The lead records the mount path of each part
  that it copied or appended in `/workspace/transcripts/.parts`, and skips a part that this file
  already holds. So a part that the lead appended before the failure never goes into the transcript
  two times.
- **The checked-out branch.** When the `branch:` line of the header is not empty, the lead writes
  its value to `/workspace/repo-head`. When the line is empty, the lead reads the branch of `HEAD`
  from the bundle (`git bundle list-heads`) and writes that branch. A dream helper that needs a base
  branch reads `/workspace/repo-head`.
- **The task text.** The lead passes to a helper only the message header, the task and the paths.
  It adds no instruction of its own. The platform adds its own memory guidance to the system prompt
  of each agent that sees the store mount, and a lead can copy that guidance into a task. The
  helper then obeys it. So each lead prompt holds this rule, and each helper prompt names the files
  that it writes in the store. The lead prompt fixes the exact form of a task:
  1. Each header line of the message, copied with no change.
  2. One empty line.
  3. The task line that the phase step names, for example `Task: record the new transcript lines.`
  4. One path on each line, with no bullet and no label.

  A task holds no other line: no label, no note, no explanation and no instruction. The
  insight-observer lead also passes the text of a proposal and the reply of a helper with no change.
- **The scribe end rule.** A header can list uploads with no transcript among them. Then the lead
  ends the scribe turn with `no new transcript` and calls no helper.
  Otherwise it sends one task to the scribe helper, with the path of each `*.jsonl` file under
  `/workspace/transcripts/`. The task never names `/workspace/transcripts/.parts`.
- **No questions.** No person reads a reply during a turn, and no person answers a question. A
  helper never asks a question, never offers a choice and never waits for an answer. Its rules can
  leave a case open. Then it keeps the pending notes of that case and writes no output for it. It
  names the case in its reply. A lead never answers a question of a helper, never tells a helper to wait
  and never asks the user. When a reply asks a question, the lead ends the turn with the line
  `helper asked: <the question>`.
- **The note line.** A dream header can hold a `note:` line. Each dream helper treats it as an
  extra request of the user for this dream only, inside the rules of its prompt. It does not obey a note that its
  rules do not allow, and it names that note in its reply.
- **The agent state.** The pending notes and the cursor are the own files of the agent in the
  memory store. The fixture prompts set their paths, for example `pending/` and `cursor`. The
  framework never reads them. It reads only the paths and the `content_sha256` list of the store
  for the advance check.
- **The outputs.** A dream helper writes each result that must land locally as
  `/mnt/session/outputs/<from>--<name>`, with no subdirectory (dream → *Write-back*). The waiter collects at `session.status_idle` and runs the
  declared write-back. It writes only to the declared `to` paths and the declared refs.
- **A failed turn.** The agent does not advance its cursor, and a failed dream leaves the pending
  notes in the store. The next trigger sends again, so the agent processes the same content again.

### Review workflow

Serves intent 3.

The fixtures live in the repo as templates, so a change to a fixture is a code change. It passes a
review gate before it lands in a commit: draft the change, review it, fix the findings, then
commit with approval.

A dedicated fixture reviewer with its own rule set reviews each fixture. It is separate from a
generic code review or prose review. A fixture review judges design validation: does the fixture
exercise the current mechanism, and does a step that it needs show a design gap? It does not judge
the quality of the writing. The reviewer and its rules are defined separately. This section
records only that the gate and the dedicated fixture reviewer exist.

---

### 1 — daily-journal

Serves intents 2, 5, 8, 9 and 10.

**What and why.** A work journal for one project. The scribe helper records what each session
does. Once a day, the dream helper writes one journal entry for each date into the project. This
fixture tests the simplest path: a project job, a roster with no reviewer, a rewrite act, one copy
write-back into a gitignored directory, and date-keyed idempotency. It belongs in the
project, because it records the work of that project only.

**Job dir.** `<repo>/.claude/agents/daily-journal/`:

```
daily-journal/
  agent.md              # the lead: framework keys, cloud fields, roster, routing prompt
  scribe/agent.md       # the scribe helper
  dream/agent.md        # the dream helper
  environment.yaml      # limited networking, no allowed_hosts
  memory_store.yaml     # the store of the job pair
```

```yaml
# agent.md (the lead)
---
cc-session-scribe: daily-journal      # framework key: identification
template: daily-journal@v3            # framework key: the install writes it
scribe-cadence: 5msg                  # framework key: count form, the hook applies it
dream-schedule: "02:00"               # framework key: one schedule entry
write-back:                           # framework key: the only opt-in of this job
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
skills:                               # framework key: declared by name
  - {name: asd-ste100-skill, helpers: [dream]}
  - {name: asd-ste100-patches, helpers: [dream]}
name: cc-session-scribe/<project-id>/daily-journal
model: claude-haiku-5-5
tools:
  - type: agent_toolset_20260401
    default_config: {permission_policy: {type: always_allow}}
    configs: [{name: web_search, enabled: false}, {name: web_fetch, enabled: false}]
metadata: {project: <project-id>, job: daily-journal}
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents: [./scribe/agent.md, ./dream/agent.md]
    inline_agents: {type: disabled}
  workflows: {type: disabled}
---
First copy each new upload of the header into /workspace. Then route the message by its phase.
Pass each helper only the header, the task and the paths. Add no instruction of your own.
- scribe: send the task to the scribe helper, with the /workspace paths and the date.
- dream: read /mnt/memory/<store>/pending/. On a scheduled dream with no pending note,
  end the turn and call no helper. Otherwise, and on each on-demand dream, send the task
  to the dream helper. The dream helper reads a `note: rebuild` line from the header.
```

The scribe helper (`model: claude-sonnet-5-5`) reads its cursor, reads the transcript lines after
the cursor, and writes notes to `pending/<date>/<cc-session-id>.md` in the store. It records the
work, not each event. Each note has the form `- <timestamp> [<session-id>] <task>: <kind>: <text>`.
`<task>` is the code or the name of the task as the transcript gives it, or `workflow` for work
that belongs to no task. `<kind>` is `done` (a piece of work and its result), `decision` (a choice
of the user) or `open` (an item that is not done, or a blocker). The helper writes no note for a
routine event: a git command, a message between agents, the start of a subagent, or a routine
approval such as "merge and push". `<date>` is the local date of the event of the note: the helper
adds the `utc-offset:` line of the header to the UTC timestamp of the event. With a
`history-since:` line in the header, the helper writes no note for an event before that date. Then
the helper advances its cursor. The notes are input of the dream, not text of the entry.

The dream helper (`model: claude-opus-5-5`) does these steps for each date of the pending notes:

1. Read the kept notes of the date from `notes/<date>/` in the store. When the date has a
   `journal/<date>.md` entry, no marker `notes/<date>/from-v2.done` and no kept file other than
   the from-v2 files, the entry is from v2. The helper then writes the from-v2 files again from the
   start: it copies the bullets of the entry and of each split file `journal/<date>-<n>.md` to
   `notes/<date>/from-v2.md`, and continues in `from-v2-<n>.md` near 100 KB. After the full copy,
   it writes the marker. Only then does it remove the split files. A dream that stops part way
   leaves no marker, so the next dream copies all bullets again. A split file that is left after
   the marker is removed with no second copy.
2. Add each pending note to the kept notes of its session in `notes/<date>/`, unless the kept notes
   of the date already hold the same line.
3. Write the whole entry again from all kept notes of the date, in the entry format below, to
   `journal/<date>.md` in the store and to `/mnt/session/outputs/journal--<date>.md`.
4. Write `/mnt/session/outputs/journal--.gitignore` with the one line `*`. The write-back copies it
   to `<project-root>/daily-journal/.gitignore`, so that git ignores the journal directory with no
   edit of a file of the project.
5. Remove the processed notes from `pending/`.

An on-demand dream with the note `rebuild` (`/cc-session-scribe:run daily-journal dream rebuild`)
also does steps 1, 3 and 4 for each date of `journal/` that has no pending note.

**The entry format.** The entry is in English, in ASD-STE100 Strict, and about one or two screens
long for a busy day. It groups the work by task:

```markdown
# 2026-12-01

The car control buttons and the new newbie car look went to test slot t2. The car handling test
found why the car floats and flips at high speed. The top speed is now 200.

## Car control UI and newbie car (P6)
- Dynamic button styles from the new Figma design are in. The 4 new icons are uploaded.
- The build is on test slot t2.
- Decisions:
  - The "Special 2" button sits directly above "Special 1".
  - The cooldown fill covers the full bar.
- Open: re-export the dodge icon in a flat frame, 24 px high.

## Car norms (P7)
- The test found why the car floats and then flips at high speed.
- Decision: the engine limit is 200.

## Tools and workflow
- Studio windows now open hidden and never take focus.
```

- The first paragraph has 2 or 3 sentences about what moved forward on the date. It covers only
  the date of the entry.
- Each task heading is the real name of the task from the project files, then its code in
  parentheses. The helper finds the name in the repository clone, for example the `# P6 — <name>`
  title of `docs/prds/p6-*.md`, or of a milestone or a POC doc. With no doc for the task, the
  heading is a short descriptive name with no code.
- Each task group holds its done items (two to four), then `Decisions:`, then `Open:`. An empty
  sub-list is left out. A decision states what the user chose, not the question.
- Work that belongs to no task goes in `## Tools and workflow`.
- The entry holds no session ID, no timestamp and no tool name.

**Scribe trace.** A Claude Code session stops → `hook.sh` finds the project ID and the job set →
the apply gate finds both hashes equal → the transcript has 5 or more new lines since the
`dispatch` count → the sender uploads and attaches the new transcript part and the new bundle, then
sends one scribe message → the lead copies the part and fetches the bundle into `/workspace` →
the lead sends the task to the scribe helper → the helper writes its notes in the store and
advances its cursor → the waiter collects at `session.status_idle`, finds no output and releases
the two uploads.

**Dream trace.** The 02:00 schedule entry runs the sender → the sender collects the earlier
results, uploads the changes and sends one dream message. When the upload holds new transcript
lines, it first sends them as one scribe message, and the waiter of that turn starts the dream send
(dream → *The flush*) → the lead reads `pending/` → with no
pending note, the lead ends the turn → otherwise the dream helper adds the notes to the kept
notes and writes `journal/<date>.md` again from all kept notes of the date in the store, and `journal--<date>.md` and `journal--.gitignore` in the outputs
→ the waiter collects and copies each `journal--<date>.md` to `<project-root>/daily-journal/<date>.md`,
and `journal--.gitignore` to `<project-root>/daily-journal/.gitignore`.

**Design checks.**

- **The minimal job is minimal.** Past the identification, the template, the cadence and the
  schedule, its only keys are one write-back entry and two declared skills. It declares no `sync`,
  no `services` and no `worktrees`.
- **Output in the project, outside git.** The dream writes the `.gitignore` file of the target
  `<project-root>/daily-journal/` with the line `*`, so the target ignores itself. So the copy
  write-back changes no tracked file, and the next bundle never holds the journal.
- **Date-keyed idempotency.** A failed dream leaves the notes pending. The next dream adds them
  again, and the key of each note (the whole line) stops a duplicate in the kept notes. The entry
  is written again from all kept notes of the date, so two dreams over the same notes give the
  same set of facts. The words can differ. The kept notes hold the notes of earlier dreams of the
  same date, so a late note does not replace them.
- **An empty dream is cheap.** The lead checks `pending/` and calls no helper on a scheduled dream
  with no note.

---

### 2 — doc-updater

Serves intents 2, 6, 8, 9 and 10.

**What and why.** It keeps the docs of a project in step with what its sessions do. This fixture
tests a reviewable-patch act, per-project convention discovery, and a copy write-back to a patch
directory outside the project. Each project has its own doc location and doc format, so the dream
helper reads them from the project. It belongs in the project, because it changes the docs of that
project only.

**Job dir.** `<repo>/.claude/agents/doc-updater/`, with the same files as daily-journal.

```yaml
# agent.md (the lead): framework keys only, cloud fields as in daily-journal
---
cc-session-scribe: doc-updater
template: doc-updater@v1
scribe-cadence: 5msg
dream-schedule: "6h"
write-back:
  - {from: docs, to: "~/.cc-session-scribe/<project-id>/doc-updater/patches", method: copy}
---
```

The routing prompt of the lead is the same as in daily-journal.

The scribe helper (`model: claude-sonnet-5-5`) writes doc-relevant notes to `pending/` in the
store: new commands, renamed files and changed behavior. Then it advances its cursor.

The dream helper (`model: claude-opus-5-5`) does these steps:

1. Use the clone in `/workspace/repo`, which the lead keeps current.
2. Select the base branch: `origin/<branch>` of `/workspace/repo-head` when it exists, else
   `origin/main`, else `origin/master`, else the branch under `origin/` with the newest commit.
3. Reset the clone to the base with a forced checkout and `git clean -fdx`.
4. Read the doc conventions of the project: its `CLAUDE.md`, its `docs/` and its README.
5. Edit only the docs in the clone, from the pending notes.
6. Stage each change, also each new doc file, with `git add -A`. Write `git diff --cached --binary`
   of the clone to `/mnt/session/outputs/docs--<date>.patch`. With an empty diff, write no output.
7. Reset the clone to the base again.
8. Remove the processed notes from `pending/`.

Each dream starts from a clean clone of the base. So a dream that runs again with the same notes
and the same base writes the same patch.

**Scribe trace.** The same as daily-journal. The scribe helper writes doc-relevant notes.

**Dream trace.** The `6h` schedule entry runs the sender → collect, upload, dream message → the
lead reads `pending/` → the dream helper reads the conventions in `/workspace/repo`, edits the clone
and writes the patch → the waiter copies `docs--<date>.patch` to
`~/.cc-session-scribe/<project-id>/doc-updater/patches/<date>.patch`. The user reviews the patch, then
applies it.

**Design checks.**

- **Shell in the container.** The dream helper runs `git` and `bash` in the cloud container. The
  container is the boundary, so the job needs no key to lift a local clamp.
- **The working tree stays unchanged.** The helper edits only its clone, and the write-back target
  is outside the project. So nothing changes the working tree of the user.
- **The patch dir is a sub dir of the job dir.** The waiter refuses a target that is the job dir
  `~/.cc-session-scribe/<project-id>/doc-updater/` itself, because that dir holds the framework
  state of the job pair (dream → *Write-back*). So the template writes to `patches/` below it.
- **Per-project location and format belong to the job.** The bundle gives the helper the committed
  docs of the project. The helper reads the conventions there. The framework knows nothing about
  where the docs live.
- **A git write-back is the alternative.** A copy of this template can declare a `git` entry with
  its own `ref` in place of the patch copy. The template default is the patch copy.
- **Minor: "doc-relevant" is a judgment of the scribe helper.** The `5msg` cadence can trigger on
  turns with nothing doc-relevant. The helper then writes no note. The cadence controls cost only.
  The relevance is the judgment of the helper.

---

### 3 — insight-observer

Serves intents 2, 7, 8, 9 and 10.

**What and why.** It finds patterns across projects and proposes changes to the global `~/.claude`
config. This fixture tests what the other two do not: a global job, a roster with a reviewer, a
dream chain through the lead, a git write-back to a declared ref, and a second copy write-back. It
belongs in `~/.claude`, because it observes the sessions of all projects.

**Job dir.** `~/.claude/agents/insight-observer/`, in the `~/.claude` repository:

```
insight-observer/
  agent.md              # the lead
  scribe/agent.md
  dream/agent.md
  reviewer/agent.md
  environment.yaml
  memory_store.yaml
```

```yaml
# agent.md (the lead): framework keys and roster, other cloud fields as in daily-journal
---
cc-session-scribe: insight-observer
template: insight-observer@v1
scribe-cadence: 5msg
dream-schedule: "08:00, 20:00"
write-back:
  - {from: insight, to: "~/.claude", method: git, ref: scribe/insight-observer}
  - {from: proposals, to: "~/.cc-session-scribe/<project-id>/insight-observer/proposals", method: copy}
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents: [./scribe/agent.md, ./dream/agent.md, ./reviewer/agent.md]
    inline_agents: {type: disabled}
  workflows: {type: disabled}
---
First copy each new upload of the header into /workspace. Then route the message by its phase.
Pass each helper only the header, the task and the paths. Add no instruction of your own.
- scribe: send the task to the scribe helper.
- dream: read /mnt/memory/<store>/pending/. On a scheduled dream with no pending note,
  end the turn. Otherwise send the task to the dream helper. Send each proposal that it
  returns to the reviewer. Send the kept proposals and the verdicts back to the dream helper.
```

The scribe helper (`model: claude-sonnet-5-5`) writes friction and patterns of each session to
`pending/` in the store, with the project of the session. Then it advances its cursor.

The dream helper (`model: claude-opus-5-5`) runs in two calls of one dream:

1. First call: read the pending notes of all projects. Use the clone of `~/.claude` in
   `/workspace/repo`, reset to a fixed base: `origin/scribe/insight-observer` when it exists, else
   `origin/<branch>` of `/workspace/repo-head`, else `origin/main`, then `origin/master`, else the
   branch under `origin/` with the newest commit. The reviewer reads the same tree. Draft each
   proposal with its rationale, its pending files and its diff against the base. Return the
   proposals to the lead. Stage nothing.
2. Second call: get the kept proposals and the verdicts. Check out `scribe/insight-observer` on the
   base, and commit each kept proposal on it. Write the bundle of the new commits,
   `git bundle create ... scribe/insight-observer ^<base>`, to
   `/mnt/session/outputs/insight--branch.bundle`. Write the rationale of each kept proposal to
   `/mnt/session/outputs/proposals--<date>.md`. Remove the processed notes, but keep the notes of
   each kept proposal whose diff did not apply, so that a later dream tries it again. When the
   reviewer drops each proposal, write no output and remove the notes.

The reviewer helper (`model: claude-sonnet-5-5`) gets one proposal at a time in one reviewer
thread. It returns keep or drop for each.

**Scribe trace.** A Claude Code session in any project stops → `hook.sh` finds the job set: the
jobs of the project plus the global jobs, minus `disabled-jobs` → `hook.sh` creates the `dispatch`
file of the session for insight-observer when it is missing → the count reaches 5 → the sender of
the `~/.claude` job pair uploads the transcript of each session that has a `dispatch` file of the
job, from each project → scribe message → the scribe helper writes its notes.

**Dream trace.** The 08:00 or 20:00 schedule entry runs the sender → collect, upload, dream message
→ the lead reads `pending/` → the dream helper drafts the proposals → the lead sends each proposal
to the reviewer → the lead sends the kept proposals back → the dream helper commits them and writes
the bundle and the proposal file → the waiter fetches the branch of the bundle into
`scribe/insight-observer` of `~/.claude`, and copies `proposals--<date>.md` to `<date>.md` in the
proposals dir. The user reviews the
ref with their own git.

**Design checks.**

- **One job pair for all projects.** All projects share the cloud pieces and the session of the
  global job. Its results and its state belong to the `~/.claude` project. A project can turn the
  job off for itself with `disabled-jobs`.
- **The reviewer gates the staging.** The dream helper stages nothing before the verdicts. Each
  chain goes through the lead, because only one level of delegation exists.
- **The working branch stays unchanged.** The waiter fetches into a ref that is not checked out.
  When the ref does not exist, the fetch creates it.
- **The merge happens in the cloud.** The entry grants no `allow: [merge]`, so the waiter only
  creates or fast-forwards the ref. The dream helper commits each kept proposal on top of the
  `scribe/insight-observer` branch of the uploaded bundle, so that the fetch is a fast-forward. When
  the user moves the ref locally after the last upload, the fetch is not a fast-forward. The waiter
  then writes nothing, writes the error to the log, reports it and writes no `down` line, so the
  next collect tries again. The waiter never forces a ref.
- **The git target is in the input.** `~/.claude` is the repository of the project, so each send
  uploads its bundle. The git write-back needs this.
- **The ref is a template default.** A copy of this template can declare a different `ref`, or
  grant `allow: [merge]`. `job-verify` flags `allow: [merge]` as an opt-in.

---

### Cross-fixture coverage matrix

Serves intents 1, 8 and 9.

| Dimension | daily-journal | doc-updater | insight-observer |
|---|---|---|---|
| **Placement** | project job | project job | global job (`~/.claude` project) |
| **Job dir** | `<repo>/.claude/agents/daily-journal/` | `<repo>/.claude/agents/doc-updater/` | `~/.claude/agents/insight-observer/` |
| **Roster** | scribe, dream | scribe, dream | scribe, dream, reviewer |
| **Models** | lead Haiku 5.5, scribe Sonnet 5.5, dream Opus 5.5 | the same | the same, reviewer Sonnet 5.5 |
| **Observed sessions** | the sessions of the project | the sessions of the project | each session with a `dispatch` file of the job, in each project |
| **Act** | rewrite a journal entry from its kept notes | reviewable patch | reviewed proposals on a branch |
| **Write-back method** | `copy` | `copy` | `git` and `copy` |
| **Write-back target** | `<project-root>/daily-journal/` (gitignored) | `~/.cc-session-scribe/<project-id>/doc-updater/patches/` | ref `scribe/insight-observer` of `~/.claude`, and a proposals dir |
| **Declared skills** | `asd-ste100-skill`, `asd-ste100-patches` (dream) | none | none |
| **Opt-ins** | one write-back entry | one write-back entry | two write-back entries |
| **Idempotency** | date-keyed rewrite from kept notes | date-keyed convergent patch | convergent proposals, no forced ref |

## Acceptance criteria

- [ ] The coverage matrix shows a project job and a global job, a roster with no reviewer and a roster with a reviewer, three different acts, and the `copy` method and the `git` method (intent 1).
- [ ] For each step of each trace, a review names the job-agent, scribe, dream or overview spec section that expresses the step, or the step is in *Open questions* (intent 2).
- [ ] Each commit that changes a fixture has a dedicated fixture review before the commit (intent 3).
- [ ] The daily-journal job dir is in a project repository, and its lead declares one `write-back` entry with `method: copy` and `to: "<project-root>/daily-journal"` (intent 5).
- [ ] After a daily-journal dream, `ls <project-root>/daily-journal/<date>.md` succeeds, `git -C <project-root> check-ignore -q daily-journal/<date>.md` exits 0, and `git -C <project-root> status --porcelain` prints no tracked change (intent 5).
- [ ] Interrupt a daily-journal dream after its output write, and run the next dream with the same pending notes. `sort <store>/notes/<date>/*.md | uniq -d` prints nothing, and `grep '^## ' <project-root>/daily-journal/<date>.md | sort | uniq -d` prints nothing (intent 5).
- [ ] After a doc-updater dream on a clean working tree, `git -C <project-root> status --porcelain` prints nothing, and `git -C <project-root> apply --check ~/.cc-session-scribe/<project-id>/doc-updater/patches/<date>.patch` exits 0 (intent 6).
- [ ] insight-observer is the only fixture whose job dir is under `~/.claude/agents/`. `grep -nE '^(scope|dirs|allow-bash):'` on each fixture `agent.md` prints nothing (intent 7).
- [ ] Seed an insight-observer dream with two proposals, and make the reviewer drop one. `git -C ~/.claude rev-parse HEAD` prints the same value before and after. `git -C ~/.claude branch --list scribe/insight-observer` prints the ref, and its new commit holds only the kept proposal. The proposals dir holds only the kept proposal. The thread list holds one reviewer thread (intent 7).
- [ ] Each fixture `agent.md` has `permission_policy: {type: always_allow}` in the `default_config` of its agent toolset, and `enabled: false` for `web_search` and `web_fetch` in its `configs`. Each lead has `workflows: {type: disabled}` and `inline_agents: {type: disabled}`. Each `environment.yaml` has `networking: {type: limited}` and no `allowed_hosts`. `job-verify` on each fixture flags only its write-back entries (intent 8).
- [ ] Each fixture lead has `model: claude-haiku-5-5`. The thread list (`GET /v1/sessions/{sid}/threads`) of each fixture session shows the scribe helper on `claude-sonnet-5-5`, the dream helper on `claude-opus-5-5`, and the insight-observer reviewer on `claude-sonnet-5-5` (intent 9).
- [ ] With no pending note, a scheduled dream send of each fixture adds no `send_to_agent` call of the lead to the event list. `/cc-session-scribe:run <job> dream` with no pending note adds one `send_to_agent` call of the lead to the dream helper (intent 10).
- [ ] Each fixture lead prompt holds the rule to pass only the header, the task and the paths. In one scribe turn and one dream turn of each fixture, the text of each task that the lead sends holds no instruction that the lead prompt does not hold (intent 11).
- [ ] In one scribe turn and one dream turn of each fixture, each line of each task that the lead sends is a header line of the message, a task line of the lead prompt, an absolute path under `/workspace`, `/mnt/memory` or `/mnt/session/uploads`, or, for insight-observer only, a line of a helper reply (intent 11).
- [ ] After a daily-journal dream, `cat <project-root>/daily-journal/.gitignore` prints `*`, and the project holds no other changed `.gitignore` file (intent 5).

## Open questions

- **doc-updater: patch idempotency is harder than a date-keyed merge.** After a failed dream, the
  dream helper drafts the patch again from the same notes. The date-keyed `<date>.patch` replaces
  the old file, so the files do not grow. But the content of the patch must also converge against
  the current committed tree. That is harder to make sure of than a keyed merge. The `job-author`
  skill must give guidance for convergent jobs (a patch, staged proposals), not only for keyed
  merges.
- **insight-observer: a failed dream processes all pending notes again.** The pending notes of all
  projects stay in the store after a failed dream, so the next dream drafts each proposal again. The
  `job-author` skill must tell a global job to keep its act idempotent.
- **insight-observer: `~/.claude` must be a git repository.** The bundle input and the git
  write-back both need a repository. A user who does not version `~/.claude` needs a different act.
  The README must state this assumption.
- **Not exercised by any fixture:** a single-phase job, a lead with no `scribe-cadence` key, the
  time form and the union form of `scribe-cadence`, the `<n>d` and anchored forms of
  `dream-schedule`, `worktrees: separate`, a `sync` path, a `services` entry, a `deny` entry, a git
  write-back with `allow: [merge]`, the `compact-after-dream` and `compact-at` keys, and a
  non-default budget. Consider a fourth, smaller fixture, or explicit unit coverage in the test
  suite.
- **The deny step of the waiter is not exercised.** Each fixture uses `always_allow`, so no tool
  call waits for a confirmation, and the waiter never sends a deny. A test must exercise the deny
  with a synthetic helper whose policy asks.
- *How to use this doc* says that the templates implement the fixtures. Job-agent → *Reference
  jobs* names this spec as the source of the roster, the models and the traces of each template.
  Which doc is the single source of truth: this spec or the templates?
