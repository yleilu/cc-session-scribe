---
title: cc-session-scribe Job Guide
created: 2026-12-14T02:35:38+08:00
tags:
  - guide
  - cc-session-scribe
  - job
type: guide
---

# cc-session-scribe Job Guide

This guide holds the detail that a job author needs. The README gives the short path. The specs in
[`specs/`](specs/) are the source of truth for each behavior. The contract of a job is in
[`specs/job-agent.md`](specs/job-agent.md).

The terms of this guide are the terms of the README:

- **Framework.** The plugin. It uploads your inputs, applies the job and copies the results back.
- **Job.** One job dir that you define: a lead agent, its helpers, and the house skills that they
  use.
- **Lead agent.** The agent that gets each message. It sends the work to its helpers.
- **Helper.** An agent of the roster of the lead, for example the scribe helper or the dream helper.
- **Job session.** The one always-on Managed Agents session of a pair of project and job.
- **Outputs.** The files that a job writes in `/mnt/session/outputs/`.
- **Write-back.** The copy of each output to the local path or git ref that the job declares.

## The API key

The sender and the waiter read the API key only from `ANTHROPIC_API_KEY`. They read the workspace
only from `ANTHROPIC_WORKSPACE_ID`. The framework never reads the Keychain and never writes the key
to a file.

A schedule entry runs a login shell. So put the export in a file that a login shell reads:

| Shell | File |
| --- | --- |
| zsh | `~/.zprofile` or `~/.zshenv` |
| bash | `~/.bash_profile` or `~/.profile` |

A zsh login shell with no terminal does not read `~/.zshrc`. An export in `~/.zshrc` does not reach
a schedule entry.

For a key in the macOS Keychain:

```bash
export ANTHROPIC_API_KEY="$(security find-generic-password -s <service> -a <account> -w)"
export ANTHROPIC_WORKSPACE_ID=<workspace-id>   # only when the key has no workspace scope
```

With no Keychain, set the two variables by any means. Put no key into a repository.

A `Stop` hook gives the sender the environment of Claude Code. A session that started before the
export has no key. So a sender with an empty `ANTHROPIC_API_KEY` runs itself one time again in a
login shell. When the key is still empty, the sender sends nothing and writes a notice. The next
turn of Claude Code shows the notice.

## Triggers

### Scribe cadence

The `scribe-cadence` key sets when a scribe message goes. With no key, the value is `5msg`.

- `<n>msg`: the count form. The job is due after `n` prompts that you typed in one session and that
  no send carried yet. A tool call, a tool result, a line of Claude, a task notification and a
  subagent line do not count. The `Stop` hook applies this form. For a busy project, use `20msg`.
- `<n>m` or `<n>h`: the time form. A schedule entry runs a scribe send at each interval, for
  example `30m` or `2h`. When no input changed, the send sends nothing.
- `<n>msg | <interval>`: the union form, for example `5msg | 30m`. Both triggers apply. The first
  trigger uploads the changes, so the second trigger finds no change and sends nothing.
- `off`: no scribe phase. A job with `off` must declare `dream-schedule`.

`<n>` is a positive integer. The grammar is in
[`specs/job-agent.md`](specs/job-agent.md) → *`scribe-cadence` grammar*.

### Dream schedule

The `dream-schedule` key sets when a dream message goes. With no key, the job has no dream phase.

| Form | Example | Runs |
| --- | --- | --- |
| `<n>m`, `<n>h` or `<n>d` | `6h`, `90m`, `1d` | At each interval |
| `HH:MM` | `02:00` | Each day at that time |
| `HH:MM, HH:MM, …` | `08:00, 20:00` | Each day at each time |
| `<interval> @ HH:MM` | `6h @ 08:00` | At 08:00, 14:00, 20:00 and 02:00 |

In the `@` form, the interval is `<n>m` or `<n>h`, and it must divide 24 hours. So `5h @ 08:00`
and `1d @ 08:00` are malformed.

A clock time uses the local time zone of the host. The framework adds no catch-up run. A slot that
the host misses, for example while it sleeps, follows the native behavior of the scheduler:

- On macOS, launchd runs the missed dream when the Mac wakes.
- On Linux, cron skips the missed dream.

The next dream processes all notes that no dream processed.

## Change a job

The `Stop` hook checks each job at each turn. The source of the job files sets what happens after a
change:

- **A job in git.** A repository holds each job file in `HEAD`. The hook applies a committed
  change in the background. An uncommitted edit never applies.
- **A job outside git.** No repository holds all job files in `HEAD`. The hook asks again after
  each change of a job file, because it cannot tell a finished edit from a half edit.

A change of a declared skill applies in the background for both sources. A new version of an agent
starts a new job session. The memory store stays, so the notes stay.

## Write your own job

The `job-author` skill of the plugin guides each step below, and it runs `job-verify` on the job.

### The job dir

```
<project>/.claude/agents/<job>/
  agent.md             the lead: framework keys and cloud fields in the frontmatter,
                       the routing prompt in the body
  <helper>/agent.md    one dir for each helper, for example scribe/, dream/, reviewer/
  environment.yaml     the cloud environment: network access, packages
  memory_store.yaml    the memory store of the job
```

- The roster holds at most 20 helpers.
- A job dir holds no skill. The `skills` key names each skill (see *Declared skills*).
- A job dir holds no credential.
- No `agent.md` of a job holds `description`. So Claude Code does not register a job file as a
  local agent.

A job in `~/.claude/agents/<job>/` is a global job. It observes the sessions of each project that
enables the plugin. A project can leave a global job out: put its name on one line of
`<project>/.claude/agents/disabled-jobs`. When a project job and a global job have the same name,
the project job wins.

### Framework keys

The plugin reads these keys from the frontmatter of the lead. The export removes them before the
upload, so the API never sees them.

| Key | Default | Meaning |
| --- | --- | --- |
| `cc-session-scribe` | (required) | The job name. Only letters, digits, `.`, `_` and `-` |
| `scribe-cadence` | `5msg` | When a scribe message goes (see *Scribe cadence*) |
| `dream-schedule` | none | When a dream message goes (see *Dream schedule*). With no value, the job has no dream phase |
| `worktrees` | `merge` | `merge` puts the sessions of each git worktree into one project. `separate` gives each worktree its own job session |
| `history-days` | none | A positive integer. The sender does not upload a file of the Claude Code data that is that many days old or older. With no key, the sender uploads each file |
| `sync` | none | Extra local paths to upload, for example `["~/.claude"]` |
| `write-back` | none | The outputs to copy back (see *Outputs and write-back*) |
| `skills` | none | The skills to deploy with the job, and the helpers that get each one (see *Declared skills*) |
| `services` | none | The third-party services, with their MCP server and credential (see *Services and credentials*) |
| `compact` | none | A map from a thread name (`lead` or a helper name) to a threshold in tokens, for example `{lead: 150000, scribe: 80000}`. A thread at or above its threshold writes its handoff note. Then the framework starts that thread again with an empty context. With no key, the framework compacts no thread |
| `session-budget-usd` | `20` | The budget of one job session |
| `monthly-budget-usd` | none | The monthly budget of the job in this project |
| `template` | none | The source template and its version, for example `daily-journal@v3` |
| `deny` | none | Extra path patterns that never upload. A job cannot remove a base pattern |

No key turns the redaction off. `job-verify` rejects a key that tries to.

### Other frontmatter fields

The other fields are the fields of a Managed Agents agent. The format is in the
[`ant apply` docs](https://platform.claude.com/docs/en/cli-sdks-libraries/cli/apply.md) and the
[agent setup docs](https://platform.claude.com/docs/en/managed-agents/agent-setup.md).

- The lead holds `name`, `model`, `tools`, `metadata` and `multiagent`.
- A helper holds `name`, `model`, `tools` and `metadata`. A helper never holds `multiagent`,
  `skills` or a framework key.
- The roster in `multiagent.subagents.predefined_agents` lists each helper as
  `./<helper>/agent.md`.
- `name` and `metadata` hold the placeholder `<project-id>`. The export writes the project ID in
  its place.

The rules for `tools` and `environment.yaml` are in
[`specs/job-agent.md`](specs/job-agent.md) → *Cloud fields*.

### Declared skills

A job dir holds no skill. The `skills` key of the lead names each skill:

```yaml
skills:
  - {name: asd-ste100-skill, helpers: [dream]}
  - linear-workflow                # no helpers: each helper gets it
```

- `helpers` names the helpers that get the skill. An entry with no `helpers` goes to each helper.
  The lead gets no declared skill.
- The framework looks for each skill in `<project-root>/.claude/skills/<name>/` first, then in
  `~/.claude/skills/<name>/`. The first match wins.
- A plugin skill has the name `<plugin>:<skill>`. Its source is the installed copy of the plugin.
- A skill that the framework cannot find stops the apply of the job. The log names the skill, and
  the job keeps its applied version.

The framework hashes each declared skill at each turn. So a change of a house skill applies the job
again with no edit of the job.

### The messages

Each message to the lead starts with a header:

```
phase: scribe
date: 2026-12-01
time: 17:40
utc-offset: +0800
history-since: 2026-11-24
branch: dev
uploads:
  - /mnt/session/uploads/s3/transcript/.claude/projects/p/s1.jsonl.part-1404
```

| Line | Meaning |
| --- | --- |
| `phase` | `scribe`, `dream` or `handoff` |
| `trigger`, `note` | Only in a dream from `/cc-session-scribe:run`: `trigger: on-demand` and the optional `note:` |
| `date`, `time`, `utc-offset` | The local time of the send. Add `utc-offset` to a UTC event time to find the local date |
| `history-since` | Only with `history-days`. Write no note for an event before this date |
| `branch` | The checked-out branch of the project. Empty when `HEAD` is detached or the project has no repository |
| `uploads` | The mount path of each upload of this message. With no upload, the line is `uploads: []` |

A handoff message goes only to a job that sets `compact`. Its header holds `phase: handoff`,
`date:`, `time:`, `utc-offset:` and `threads:`, for example `threads: [lead, scribe]`. It holds no
upload. The lead sends a handoff task to each named helper. Each named thread writes its handoff
note. A new thread reads its handoff note first. The job prompts set the path and the format of
each note. The detail is in [`specs/dream.md`](specs/dream.md) → *Compaction*.

The prompts in your `agent.md` files must follow four rules:

1. **Copy each upload into `/workspace` first, in each turn.** An upload mounts read-only. The
   framework releases the uploads of a turn after that turn ends with no error. An upload that no
   prompt copies is gone.
2. **Join the transcript parts.** A transcript arrives as parts at line boundaries. Join the parts
   in offset order from the newest base. A new base has the offset 0, for example
   `<name>.jsonl.part-0` or `<name>.r<epoch>.part-0`. The templates keep the mount path of each
   copied part in `/workspace/transcripts/.parts`, so that a part never goes in two times.
3. **Expect a resend.** After a failed turn, the next message lists the uploads of that turn again.
4. **Never ask a question.** No person reads the session. A helper or a lead that asks a question
   waits for ever. When the rules do not settle a case, the agent skips the case and names it in one
   line.

### The memory store

The memory store holds the notes and each other state of the job. It mounts at
`/mnt/memory/<store>/`, where `<store>` is the store name with each `/` changed to `-`. A prompt can
use the pattern `/mnt/memory/*/`. The job prompts set the path and the format of each file. The
framework never reads or writes a file in the store. One memory file holds at most 100 KB, so keep
many small notes.

To read the notes, download them with `ant beta:memory-stores:memories`.

### Outputs and write-back

A dream helper writes each output directly in `/mnt/session/outputs/`, with the name
`<from>--<name>`. The waiter does not read a subdirectory. The `write-back` key maps each `from`
prefix to a target:

```yaml
write-back:
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
  - {from: insight, to: "~/.claude", method: git, ref: scribe/insight-observer}
```

- **`copy`** writes the file `<name>` into the directory `to`. It replaces an older file with the
  same name. A failed copy leaves no partial file. The target can be gitignored.
- **`git`** expects the output `<from>--<name>.bundle`, a git bundle. `to` must be the root of a
  repository. The waiter fetches the branch of the bundle into the branch `ref` of `to`:
  - When `ref` does not exist, the fetch creates it.
  - When the fetch is a fast-forward, `ref` gets the new commits.
  - When the fetch is not a fast-forward and the entry has `allow: [merge]`, the waiter merges in a
    temporary worktree.
  - When the fetch is not a fast-forward and the entry has no `allow`, the write-back fails.

The waiter never changes your working tree and never forces a ref. To merge in the cloud in place
of `allow: [merge]`, tell the agent to merge in its clone. Then the bundle fast-forwards `ref`.

The guards:

- A `to` with a `..` part is an error.
- A write-back never writes into the state of the framework under `~/.cc-session-scribe/`. A sub dir
  of a job dir, for example `~/.cc-session-scribe/<project-id>/<job>/patches/`, is allowed.
- On an error, the waiter undoes its partial action, writes the error to the log and writes a
  notice. The next collect tries the write-back again.

The framework moves the bytes only. It does not read or check them. Review a result with your own
tools, for example `git diff`. The detail is in [`specs/dream.md`](specs/dream.md) → *Write-back*.

### Services and credentials

A job that calls a third-party service declares it in `services`:

```yaml
services:
  - name: linear
    mcp: https://mcp.linear.app/mcp      # optional: an MCP server
    credential: env:LINEAR_API_KEY       # the credential kind and its name
    hosts: [api.linear.app]              # the credential goes only to these hosts
```

The `credential` value is `env:<NAME>`, `mcp_oauth` or `static_bearer`. The forms are in
[`specs/job-agent.md`](specs/job-agent.md) → *Services and the vault*. The MCP server of each
service goes to each helper. The export adds each host to the allowed hosts of the environment.

Set each credential one time, from the project root:

```bash
security find-generic-password -s <service> -a <account> -w \
  | '<plugin-root>/scripts/credential' set <job> <service>
```

The command puts the secret into the vault of the job. The secret never goes into a file or into
the agent. Each job has its own vault, so set the same key one time for each job that uses it. The
sender skips the job until each credential is set.

### job-verify

`job-verify` checks a job before you commit it. It gives three kinds of finding:

- **ERROR.** A fault that stops the job, for example a malformed schedule, a missing skill or a
  write-back into the state of the framework.
- **FLAG.** An opt-in that widens what the job can do. The job can keep it.
- **WARNING.** A fact that you must know, for example a newer version of the source template.

`job-verify` flags each of these opt-ins:

- An `allowed_hosts` entry in `environment.yaml`.
- A networking mode other than `limited`, or no networking mode.
- `allow_package_managers: true` or `allow_mcp_servers: true`.
- `web_search` or `web_fetch` on.
- `workflows` or `inline_agents` on in the roster.
- A `sync` path.
- A `write-back` entry, and a git entry with `allow: [merge]`.
- A `services` entry.

The full list of checks is in [`specs/job-agent.md`](specs/job-agent.md) → *job-verify*.

## What leaves your machine

### What uploads

Only the inputs of a job leave your machine, and only to the job session of that job:

- A git bundle of the repository: the local branches, the tags and `HEAD`. A bundle holds committed
  content only. No uncommitted change, stash or remote ref goes up.
- The Claude Code data of the project: the files under `~/.claude/projects/<project>/`. They hold
  the transcripts and the tool results that Claude Code saved.
- For a global job: the transcript of each session that the job observes, from each project.
- Each path that the job lists in `sync`. `job-verify` flags each one.

### What never uploads

- A path that matches the deny list. The base list is `.env*`, `*.pem`, `*.key`, `credentials*`,
  `.credentials*`, `id_rsa*`, `id_ed25519*`, `id_ecdsa*`, `id_dsa*`, `.netrc`, `.pgpass`, `*.p12`
  and `*.pfx`. A job can add patterns with `deny`. No job can remove a base pattern.
- A file of the Claude Code data that is `history-days` old or older, when the job sets the key.
- A file larger than 499 MiB. The log names its path and its size.

The deny list and `history-days` do not apply to the repository bundle. The bundle holds each file
that a commit ever held, also a file that a later commit removed.

### Redaction

Before each upload of the Claude Code data, and of each `*.jsonl` file of a `sync` path, the sender
replaces secret-like strings with `[REDACTED]`. Examples are strings that start with `sk-ant-`,
`ghp_`, `github_pat_` or `AKIA`, and each private key block. The redaction does not scan the bundle
or the other files of a `sync` path. It does not find each kind of secret. A secret that you typed
into a session in a different form goes up.

### Where it runs

The job runs in a Managed Agents cloud container. Its notes stay in its memory store. Under
`limited` networking, the container reaches only the hosts that `environment.yaml` allows and the
hosts of each service.

## Cost and budgets

A job session costs its tokens plus a fee for each hour that it runs. Three budget layers apply to
each send:

| Layer | Where | Default |
| --- | --- | --- |
| Session budget | `session-budget-usd` in the lead | $20 |
| Monthly budget of the job | `monthly-budget-usd` in the lead | none |
| Total monthly cap | `monthly-cap-usd` in `~/.cc-session-scribe/config` | $150 |

A job at a reached budget pauses. The sender uploads nothing and sends nothing. When the budget
allows again, the next send carries all content that the job did not process. `/cc-session-scribe:run`
obeys the same checks. The two monthly budgets reset at the start of each month, in the local time
zone.

The monthly totals are in `~/.cc-session-scribe/ledger`, in cents. The cost is the list cost of the
API, an estimate, not the exact bill.

To spend less:

- Set a higher `scribe-cadence`, for example `20msg`.
- Set `history-days`, so that the first sync does not upload months of old transcripts.
- Add `deny` patterns for the transcripts that the job does not need, for example `"*/subagents/*"`.
- Set `compact`, so that a thread does not carry a large context into each turn.

## Log lines

The log is `~/.cc-session-scribe/log`. Each line names the time, the project, the job and the event.

| Log line or symptom | Meaning and action |
| --- | --- |
| `ERROR ANTHROPIC_API_KEY is empty ...` or `ERROR A login shell found no ANTHROPIC_API_KEY ...` | No login shell gives the key. Put the export in a file of *The API key* |
| `skip reason=sender-lock` | Normal. A different send of the same job runs. The next trigger sends the changes |
| `ant-error ... rc=127` | A schedule entry did not find `ant`. Apply again from a terminal in which `command -v ant` works |
| `ant-timeout` | An `ant` call did not end in time. On macOS, check the quarantine mark of `ant` (see the README, *Requirements*) |
| `wait-bound` | Normal. A turn ran longer than 30 minutes. The next trigger collects its result. Nothing is lost |
| `sync-history-skip days=<n> count=<k>` | Normal. `history-days` left `k` old files out |
| `compact-skip reason=sender-lock` | Normal. A different process held the sender lock at the compaction step. The waiter of the next turn tries again |
| Claude says that the job is new or changed | Read the apply plan and answer yes, or commit the change of the job |
| No output after the dream time | Run `/cc-session-scribe:run <job> dream` and read the log |
