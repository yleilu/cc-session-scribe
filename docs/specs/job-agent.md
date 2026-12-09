---
title: cc-session-scribe Spec — Job-agent
created: 2026-05-31T18:32:23+08:00
tags:
  - spec
  - cc-session-scribe
  - job-agent
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
---

# cc-session-scribe Spec — Job-agent

## Requirements

### Purpose
This spec defines the job contract, which is the job-agent of the principles and the program of the user. It defines the files of a job dir, the framework keys and the cloud fields in them, and the checks of `job-verify`. The other specs tell how the framework runs a job. This spec tells what a job is.

### Intent
1. *(proposed)* A job must take part in the scribe pipeline, the dream pipeline or both. A job must take part in the scribe pipeline unless its lead sets `scribe-cadence: off`, and `scribe-cadence` must default to `5msg`. A job must take part in the dream pipeline only when its lead declares `dream-schedule`. A lead with `scribe-cadence: off` and no `dream-schedule` must fail `job-verify`. The framework must send to the lead only a scribe message, a dream message or a handoff message. It must send a handoff message only for a thread that the `compact` key names.
5. *(proposed)* A job must be one job dir `.claude/agents/<job>/`. The job dir must hold a lead `agent.md`, an `environment.yaml`, a `memory_store.yaml` and one dir with an `agent.md` for each helper.
6. *(proposed)* The job-agent contract must stay readable both by plain bash and by an LLM, from the same plain-text frontmatter.
7. *(proposed)* The framework must identify a job only by the `cc-session-scribe: <job>` key in the frontmatter of the lead `agent.md` of a job dir. A helper `agent.md` must never carry this key. The framework must ignore each other directory.
8. *(proposed)* Bash must act only on the keys in the key table, and it must ignore each extra key that a user adds.
9. *(proposed)* `job-verify` must reject a malformed `scribe-cadence` or `dream-schedule` value, and bash must never silently coerce a value.
19. *(proposed)* The framework must prescribe no helper, no helper name, no model and no call order. The lead prompt of the job must route each scribe message and each dream message to the helpers that the job chooses.
20. *(proposed)* A cloud `agent.md` of a job must never hold a `description` field, so that Claude Code never registers it as a local agent.
21. *(proposed)* The framework keys must live only in the frontmatter of the lead `agent.md`. The export must remove each framework key from its copy of the lead before `ant apply`, and it must leave each job file unchanged.
22. *(proposed)* A job must declare each skill by name in its `skills` key. The framework must resolve a name in `<project-root>/.claude/skills/` first, then in `~/.claude/skills/`. A name that resolves in no directory must stop the apply of that job.
23. *(proposed)* A credential of a declared service must never go into a job file, an exported file, a prompt or a message. Each job pair must have its own vault for the credentials of its services.
24. *(proposed)* `job-verify` must flag loudly each opt-in that widens the safety envelope: an `allowed_hosts` entry, a networking mode other than `limited`, an `environment.yaml` with no networking mode, `allow_package_managers` or `allow_mcp_servers` on, a web tool that the toolset does not turn off, `workflows` or `inline_agents` on, a `sync` path, a `write-back` entry, a git write-back entry with `allow: [merge]` and a `services` entry.
25. *(proposed)* A roster must hold at most 20 helpers, and a helper `agent.md` must never hold a `multiagent` block. `job-verify` must reject a job that breaks either rule.
26. *(proposed)* The framework must set no rule, no check and no warning about what a user writes in a job file, or about whether the user publishes it. The checks of this spec are the only exception.

## Design

### What a job is

Serves intents 5, 6 and 26.

A job is a program that the user writes. It is one job dir under `.claude/agents/` of a project.
The user owns each file in it. The framework only runs the job. The cloud pieces of a job are a
copy of its files in the own account of the user. The core design reads the principle "a
job-agent the user fully owns" in this way (core → *Principle readings*).

- A project job lives at `<repo>/.claude/agents/<job>/`.
- A global job lives at `~/.claude/agents/<job>/`, in the `~/.claude` project. In that project,
  the job dirs are directly under `~/.claude/agents/`, not under `~/.claude/.claude/agents/`. The job set of a
  session, `disabled-jobs` and the name-clash rule are in
  [[cc-session-scribe/docs/specs/overview|overview]] → *Project identity and job set*.
- A user installs a job as a copy of a template (distribution → *Jobs from templates*).

The job contract stays plain text. Bash reads the framework keys from the lead frontmatter, the
block between the first two `---` lines. An LLM, for example the `job-author` skill, reads the same
files with no tool.

What a user writes in a job file, and whether the user publishes the file, is the business of the
user. The framework adds no rule, no check and no warning about it, outside the checks of
*job-verify*. The checks of *job-verify* cover only the framework keys, the cloud fields and the
structure of the job dir.

### The job dir

Serves intents 5, 7 and 20.

```
<repo>/.claude/
  agents/
    disabled-jobs                 # optional: one global job name per line
    <job>/
      agent.md                    # the lead: framework keys, cloud fields,
                                  # roster and routing prompt
      environment.yaml            # the cloud environment of the job pair
      memory_store.yaml           # the memory store of the job pair
      <helper>/agent.md           # one dir for each helper, for example
                                  # scribe/, dream/, reviewer/
```

| File | Holds |
|---|---|
| `agent.md` (lead) | The framework keys in the frontmatter, next to the cloud fields of the lead. The roster in `multiagent`. The routing prompt in the body |
| `<helper>/agent.md` | The cloud fields of one helper in the frontmatter. The prompt of that helper in the body |
| `environment.yaml` | The cloud container and its networking |
| `memory_store.yaml` | The definition of the memory store that holds the state of the agent across sessions |

Rules:

1. A job is a job dir whose lead `agent.md` holds the `cc-session-scribe` key in its frontmatter.
   The value is the job name. The framework ignores each other directory in `.claude/agents/`.
2. A job name holds only letters, digits, `.`, `_` and `-` (`^[A-Za-z0-9._-]+$`), and it is not
   `.` or `..`. The name becomes a part of local paths, lock names and cloud names. The framework
   skips a lead with another name and writes the skip to the log.
3. A helper `agent.md` never holds the `cc-session-scribe` key.
4. No cloud `agent.md` holds a `description` field. Claude Code registers a file in
   `.claude/agents/` only when it has `name` and `description`. So Claude Code skips each job
   file, also a lead with framework keys. Claude Code also ignores `disabled-jobs`, because it is
   not a `.md` file.
5. A job dir holds no skill. The `skills` key names each declared skill (see *Declared skills*).
6. A job dir holds no `vault.yaml` and no credential. The export writes `vault.yaml` (see
   *Services and the vault*).
7. Each `agent.md`, `environment.yaml` and `memory_store.yaml` holds a project-ID placeholder in
   its `name` and its `metadata`. The export writes the project ID of the job pair in place of the
   placeholder. So one set of job files gives a correct name in the main repository, in each
   worktree and in `~/.claude`. The name form and the export steps are in
   [[cc-session-scribe/docs/specs/overview|overview]] → *Cloud pieces* and *Apply gate*.
8. The framework never passes a directory to `ant apply`, because `.claude/agents/` also holds
   the own agents of the user. It names each exported job file.

### The two entry points and the lead

Serves intents 1, 19 and 25.

The framework knows only two entry points. Each is one message kind that the framework sends to
the lead of a job:

- **A scribe message**, when the `scribe-cadence` of the job is due
  ([[cc-session-scribe/docs/specs/scribe|scribe]]), and in its own turn before a dream message when
  the upload of the dream send holds content that no scribe message carried
  ([[cc-session-scribe/docs/specs/dream|dream]] → *The flush*).
- **A dream message**, on the `dream-schedule` of the job
  ([[cc-session-scribe/docs/specs/dream|dream]]).

The lead frontmatter declares which pipelines the job takes part in:

- A job takes part in the scribe pipeline unless its lead sets `scribe-cadence: off`. With no
  `scribe-cadence` key, the cadence is `5msg`.
- A job takes part in the dream pipeline only when its lead declares `dream-schedule`.
- A dream-only job sets `scribe-cadence: off` and declares `dream-schedule`.
- A lead with `scribe-cadence: off` and no `dream-schedule` fails `job-verify`.

*(proposed)* One more message kind is not an entry point:

- **A handoff message**, only for a job that sets the `compact` key, when a thread that the key
  names reaches its threshold ([[cc-session-scribe/docs/specs/dream|dream]] → *Compaction*). Each
  named thread writes its handoff note. Then the framework starts each named thread again with an
  empty context.

The framework sends no other message kind. The plugin command starts one of the two entry points
early ([[cc-session-scribe/docs/specs/overview|overview]] → *Plugin command*).

**The lead** routes each message to the helpers that its prompt names. The job sets the roster: which
helpers exist, their names, their models and their prompts. The framework knows no helper name.
For each phase, the lead prompt holds:

- The helpers that the phase calls, and the order of the calls.
- What passes from one helper to the next.
- The task, the mount paths and the output paths of each task. A helper sees none of the
  conversation of the lead, so each task gives them.
- The copy of each new upload of the header into `/workspace`, in the turn of its message. The
  framework releases each upload after the collect of that turn, so an upload that no prompt
  copies is gone from the next turn ([[cc-session-scribe/docs/specs/scribe|scribe]] → *Resource
  lifecycle*).
- *(proposed)* For a job that sets `compact`: the route of a handoff message to each named helper,
  the handoff note of the lead when the list names the lead, and the read of the handoff note at the
  start of a new thread. The content, the path and the format of each note are job text
  ([[cc-session-scribe/docs/specs/dream|dream]] → *Compaction*).

The lead sends each follow-up task to the helper thread of the earlier turns. Only one level of
delegation exists, so each chain goes through the lead. A job can check a condition before it
calls a helper, for example empty pending notes before a dream. Such a check is prompt text of the
lead. It is not a framework mechanism.

**The roster** is the `multiagent` block of the lead. This example is the roster of
insight-observer:

```yaml
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents:              # relative paths, ant 1.40.0 or later
      - ./scribe/agent.md
      - ./dream/agent.md
      - ./reviewer/agent.md
    inline_agents: {type: disabled} # only the listed helpers
  workflows: {type: disabled}       # cost: a workflow run starts many agents
```

Each entry of `predefined_agents` has the form `./<helper>/agent.md`, with a helper name that
follows the job name rule. So each roster agent is a helper dir of the job dir, and each check of a
helper covers it. A roster holds at most 20 helpers. A helper `agent.md` never holds `multiagent`, because the create
of a roster agent with its own `multiagent` block fails. A lead that enables `workflows` or
`inline_agents` makes an opt-in that `job-verify` flags. The Managed Agents docs define the
block: [Multi-agent](https://platform.claude.com/docs/en/managed-agents/multiagent-orchestration.md).

### Cloud fields

Serves intents 20, 21 and 25.

The lead `agent.md` and each helper `agent.md` are Managed Agents agent files. The frontmatter
holds the agent config, and the Markdown body is the system prompt. The format is in the
[`ant apply` docs](https://platform.claude.com/docs/en/cli-sdks-libraries/cli/apply.md) and the
[agent setup docs](https://platform.claude.com/docs/en/managed-agents/agent-setup.md).

| File | Frontmatter in the job dir | Frontmatter after the export |
|---|---|---|
| Lead `agent.md` | The framework keys, plus `name`, `model`, `tools`, `metadata` and `multiagent` | `name`, `model`, `tools`, `metadata` and `multiagent` |
| Helper `agent.md` | `name`, `model`, `tools` and `metadata` | The same fields, plus the `skills` field and the MCP servers that the export writes |

- No cloud `agent.md` holds `description`.
- No helper `agent.md` holds `multiagent`, `skills` or a framework key.
- `model` is a cloud field of each agent. It is not a framework key. Each role uses the model that
  the job sets for it.

**Tools.** The `tools` field holds the agent toolset `agent_toolset_20260401`. A job sets its
permission policy in `default_config`, and turns the web tools `web_search` and `web_fetch` on or
off in `configs`. A web tool that `configs` does not turn off with `enabled: false` is on, because
the platform turns it on by default. The templates use `always_allow` with both web tools off:

```yaml
tools:
  - type: agent_toolset_20260401
    default_config: {permission_policy: {type: always_allow}}
    configs:
      - {name: web_search, enabled: false}
      - {name: web_fetch, enabled: false}
```

A job that turns a web tool on makes an opt-in that `job-verify` flags. The policy types are in the
[permission policy docs](https://platform.claude.com/docs/en/managed-agents/permission-policies.md).

**`environment.yaml`** sets the cloud container of the job pair. The templates use
`config: {type: cloud, networking: {type: limited}}` with no `allowed_hosts`. `limited` networking
also blocks the package managers and the MCP servers of the container, unless the `limited` block
sets `allow_package_managers: true` or `allow_mcp_servers: true`. A job that installs packages in
the cloud needs `allow_package_managers: true`. These opt-ins widen the envelope, and `job-verify`
flags each one:

- An `allowed_hosts` entry in the job file.
- A networking mode other than `limited`.
- An `environment.yaml` with no networking mode, because the cloud default then applies.
- `allow_package_managers: true` or `allow_mcp_servers: true`.

The export adds the hosts of each service (see *Services and the vault*). The fields are in
the [environment docs](https://platform.claude.com/docs/en/managed-agents/environments.md).

**`memory_store.yaml`** defines the memory store of the job pair (see *The memory store*).

### The memory store

Serves intent 5.

The memory store holds the state that the agent keeps across sessions. Each new session of the job
pair attaches the same store, so the state survives a rotation. The agent reads and writes the
mount `/mnt/memory/<store>/` with its ordinary file tools. `<store>` is the name of the store with
each `/` changed to `-`. The store `cc-session-scribe/<project-id>/<job>` mounts at
`/mnt/memory/cc-session-scribe-<project-id>-<job>/`. So a job prompt names the mount in this form,
or uses a pattern such as `/mnt/memory/*/`.

The state in the store is the own state of the job:

- The job prompts set the path and the format of each file in the store, for example the cursor of
  the scribe helper, the pending notes, a dream summary or the time of the last dream.
- The framework never reads, writes or names a file in the store. The rule and its principle
  reading are in [[cc-session-scribe/docs/core|core]] → *Principle readings*.
- A user who wants to read the notes downloads them with `ant beta:memory-stores:memories`.

A memory file holds at most 100 KB, so a job keeps many small notes. The limits and the API are in
the [memory docs](https://platform.claude.com/docs/en/managed-agents/memory.md).

### Framework keys

Serves intents 6, 7, 8, 9 and 21.

The framework keys live in the frontmatter of the lead `agent.md`, next to its cloud fields. Bash
reads only these keys. A user can add extra keys for the own use of the user. Bash ignores them.

| Key | Required | Meaning |
|---|---|---|
| `cc-session-scribe` | yes | Identification. The value is the job name |
| `scribe-cadence` | no | The scribe trigger (grammar below). The default is `5msg`. `off` takes the job out of the scribe pipeline |
| `dream-schedule` | for the dream pipeline | The dream schedule (grammar below) |
| `worktrees` | no | `merge` (default) or `separate`. It sets the project root of the job ([[cc-session-scribe/docs/specs/overview\|overview]] → *Project identity and job set*) |
| `history-days` | no | A positive integer. The sender leaves out of the sync list each file of the Claude Code data of the project that is that many days old or older ([[cc-session-scribe/docs/specs/scribe\|scribe]] → *Sync in*). No default: with no key, the sender lists each file |
| `sync` | no | Extra local paths to upload, for example `["~/.claude"]`. Each path is an opt-in that `job-verify` flags ([[cc-session-scribe/docs/specs/scribe\|scribe]] → *Sync in*) |
| `write-back` | no | A list of `{from, to, method}` entries. `from` is a name prefix: the agent writes each output of the entry as `/mnt/session/outputs/<from>--<name>`. `method` is `copy` or `git`. A `git` entry also holds `ref`, and can hold `allow: [merge]`, the permission for a merge in the local repository ([[cc-session-scribe/docs/specs/dream\|dream]] → *Write-back*) |
| `skills` | no | The declared skills, by name, and the helpers that get each one (see *Declared skills*) |
| `services` | no | The third-party services: name, optional MCP server, credential kind and name, hosts (see *Services and the vault*) |
| `compact` | no | *(proposed)* A map from a thread name (`lead` or a helper name of the roster) to a threshold in tokens, a positive integer, for example `{lead: 150000, scribe: 80000}`. A thread at or above its threshold writes its handoff note, then starts again with an empty context. No default: with no key, the framework compacts no thread (dream → *Compaction*) |
| `session-budget-usd` | no | The budget of each job session. Default 20 |
| `monthly-budget-usd` | no | The monthly budget of the job pair. No default |
| `template` | no | The source template and its version, for example `daily-journal@v3`. The install writes it (distribution → *Jobs from templates*) |
| `deny` | no | Extra deny-list patterns. A job can add a pattern. It can never remove one (scribe → *Upload safety: the deny list and the redaction*) |

The total monthly cap `monthly-cap-usd` is not a job key. It is in `~/.cc-session-scribe/config`.
The three budget layers are in overview → *Budgets and the ledger*.

No key turns the redaction off. `job-verify` rejects a key that tries to.

**The removal at export.** The apply exports each job file to the export dir of the job pair before
`ant apply` (overview → *Apply gate*). The export reads the framework keys from its copy of the
lead. Then it removes each framework key from that copy. The cloud fields and the prompt body of
the copy stay the same as in the job file. The job file stays unchanged. So the API never sees a
framework key.

#### `scribe-cadence` grammar

How often the scribe pipeline sends a scribe message. How much to spend is the choice of the user.
A lower threshold gives more coverage, and a higher threshold spends less. With no `scribe-cadence`
key, the value is `5msg`. One of these forms:

- `<n>msg`: the count form. `n` counts the unread messages of the Claude Code session: the prompts
  that the person typed after the last send that a hook started. A tool call, a tool result and a
  line of Claude is not a message. The job is due when the session has `n` unread messages. The
  `Stop` hook applies it. For example `5msg`. Scribe → *The `dispatch` files* tells which transcript
  line is a message.
- `<n>m` or `<n>h`: the time form. A schedule entry of the job pair runs a scribe send at each
  interval of minutes or hours. For example `30m` or `2h`.
- `<n>msg | <interval>`: the union form. Both triggers apply. The first trigger uploads the
  changes, so the second trigger finds no change and sends nothing. For example `5msg | 30m`.
- `off`: no scribe trigger. The job takes no part in the scribe pipeline.

`|` (OR) is the only combinator. No other unit or form exists. `<n>` is a positive integer. The
whitespace around `|` is optional. `job-verify` rejects a malformed value. Bash never silently
coerces a value. The runtime threshold function stays silent, because it runs on each `Stop` event.
The trigger mechanism is in scribe → *Triggers and the hook*. The schedule entries are in overview
→ *Schedule entries*.

#### `dream-schedule` grammar

When the dream pipeline sends a dream message. A schedule entry of the job pair runs each dream
send. A clock time uses the local time zone of the host (dream → *Time zone*). One of these forms:

- `<n>m`, `<n>h` or `<n>d`: every interval of minutes, hours or days. For example `6h`, `90m` or
  `1d`.
- `HH:MM`: daily at a clock time. For example `08:00`.
- `HH:MM, HH:MM, …`: more than one daily time. For example `08:00, 20:00`.
- `<interval> @ HH:MM`: every interval, anchored to a start time and wrapped across the day. For
  example `6h @ 08:00` runs at 08:00, 14:00, 20:00 and 02:00. The interval is `<n>m` or `<n>h`, and
  it must divide 24 hours. A different interval would change the gap at the wrap of the day, so
  `5h @ 08:00` and `1d @ 08:00` are malformed.

No other form exists. `<n>` is a positive integer. The whitespace around `,` and `@` is optional.
`job-verify` rejects a malformed value. Bash never silently coerces a value. The two grammars
differ by design. The scribe trigger counts transcript lines or uses a short interval, with no day
unit and no clock time. The dream trigger is a schedule, with clock times and intervals, and no message
count.

### Declared skills

Serves intent 22.

A job declares each skill by name in the `skills` key of the lead frontmatter:

```yaml
skills:
  - {name: asd-ste100-skill, helpers: [dream]}
  - {name: asd-ste100-patches, helpers: [dream]}
  - linear-workflow                # a bare name: an entry with no helpers
```

- `helpers` names the helpers that get the skill. An entry with no `helpers` goes to each helper.
  The lead gets no declared skill.
- The lookup order is `<project-root>/.claude/skills/<name>/`, then `~/.claude/skills/<name>/`.
  The first match wins.
- A plugin skill is `<plugin>:<skill>`. Its source is the installed copy of the plugin in the
  plugin cache.
- A declared skill that resolves in no directory stops the apply of the job. The log holds the
  missing name, and the job keeps its applied version.

The export of the skills:

1. Copy each declared skill directory to `<src>/skills/<name>/` of the export dir, minus the deny
   list. A plugin skill gets a directory name with no `:`. The copy follows no symbolic link below
   the top directory of the skill. A symbolic link at the top directory itself is allowed.
2. In each exported helper `agent.md` that gets the skill, write `skills: [../skills/<name>]`. The
   job file stays unchanged.
3. `ant apply` applies each skill directory that an exported agent file references.

The apply gate hashes each declared skill from its current directory. So a skill update applies
the job again with no edit of the job (overview → *Apply gate*). The skill format is in the
[skills docs](https://platform.claude.com/docs/en/managed-agents/skills.md).

### Services and the vault

Serves intents 23 and 24.

A job declares each third-party service in the `services` key of the lead frontmatter:

```yaml
services:
  - name: linear
    mcp: https://mcp.linear.app/mcp      # optional: an MCP server
    credential: env:LINEAR_API_KEY       # the credential kind and its name
    hosts: [api.linear.app]              # the credential goes only to these hosts
skills: [linear-workflow]                # extra skills for the service
```

The `credential` value has one of three forms:

| Form | Vault credential |
|---|---|
| `env:<NAME>` | An `environment_variable` credential with `secret_name: <NAME>`. The sandbox sees an opaque placeholder. The real secret replaces it at egress, only on requests to `hosts` |
| `mcp_oauth` | An MCP OAuth credential for the `mcp` URL. Anthropic refreshes the token |
| `static_bearer` | An MCP bearer credential for the `mcp` URL |

A hosted MCP server usually needs an OAuth token, not the REST API key of the service. The
credential types are in the [vault docs](https://platform.claude.com/docs/en/managed-agents/vaults.md)
and the [MCP connector docs](https://platform.claude.com/docs/en/managed-agents/mcp-connector.md).

The MCP server of each service entry goes to each helper. A service entry has no `helpers` field,
because each helper already runs in the private sandbox of its job pair.

The export adds the services to its copies of the job files:

1. Write `vault.yaml` with `type: vault`, a `display_name` and a `metadata` block that name the job
   pair. The file holds no secret. One vault serves one job pair.
2. Add each `hosts` entry, and the host of each `mcp` URL, to the `allowed_hosts` of the exported
   `environment.yaml`, under `limited` networking. Without the host, the session create fails. The
   export merges the hosts into an existing `allowed_hosts` list only in one form: a flow list on
   one line, for example `allowed_hosts: [a, b]`. Each other form of the list stops the apply. The
   user then moves those hosts into a `services` entry.
3. For each service with `mcp`, add the server to `mcp_servers` of each exported helper, with one
   `mcp_toolset` whose `default_config` holds `permission_policy: {type: always_allow}`.

A host in `allowed_hosts` is also open to the sandbox and to the web tools. With `always_allow` on
each `mcp_toolset`, a wrong decision of the agent acts on the external service, and nothing blocks
it. Each `services` entry is an opt-in that `job-verify` flags.

**Credentials.** A credential never goes into a file. The `credential` command sets it:

1. The user runs the command by its path, from the project root. The plugin puts no program on the
   `PATH`. The command takes the project from the current directory:
   `cd '<project-root>' && '<plugin-root>/scripts/credential' set <job> <service> [--from-env <VAR>]`.
2. The command reads the secret from stdin, or from the environment variable `<VAR>`. For the
   `mcp_oauth` form, stdin holds one JSON object with the OAuth fields. The command never reads the
   Keychain. A Keychain user pipes the secret into the command, for example
   `security find-generic-password -s <service> -a <account> -w | '<plugin-root>/scripts/credential' set <job> <service>`.
   The secret goes only through pipes, never into an argument, a file, the log or the output.
3. It runs `ant beta:vaults:credentials create` on the vault of the job pair, or
   `ant beta:vaults:credentials update` when the vault already holds a credential of the service.
   For an `env:` form, the credential gets `hosts` as its own `allowed_hosts`.
4. When each declared credential of the job is set, it writes the state `applied` to the `jobs`
   row of the job, under the file lock.
5. When `session-id` of the row is not empty, it runs the rotation step of the job pair. A new or
   changed credential may not reach a running session, so the next send creates a new
   session that attaches the vault (dream → *Session lifecycle and rotation*). When the rotation
   step does not complete, the command writes `rotate-pending` to the row, and the next send runs
   the rotation step first.

The state check counts only the credentials of the vault that are not archived.

`ant apply` manages the vault as a container only. It never reads or diffs a credential. A
declared credential that is not set gives the state `needs-credential`, and the sender skips the
job. The reminder of the apply gate is in overview → *Apply gate*. The session create attaches the
vault (dream → *Session lifecycle and rotation*).

Each job pair has its own vault. So a leak of one vault reaches only one job pair. The cost: the user
sets the same key one time for each job that uses it.

### job-verify

Serves intents 1, 7, 9, 20, 22, 23, 24 and 25.

`job-verify` reads a job dir and reports each finding
([[cc-session-scribe/docs/specs/distribution|distribution]] → *job-author skill*). A finding is
one of three kinds:

- **An error.** `job-verify` rejects the job.
- **A flag.** A loud notice of an opt-in. The job can keep the opt-in.
- **A warning.** A notice of a fact that the user must know.

Errors:

| Check | Rule |
|---|---|
| Pipelines | A lead with `scribe-cadence: off` also declares `dream-schedule` |
| Grammar | `scribe-cadence` and `dream-schedule` follow their grammars. `history-days` is a positive integer |
| Identification | The lead holds `cc-session-scribe`, and its value follows the job name rule of *The job dir*. No helper `agent.md` holds the key |
| Registration | No cloud `agent.md` holds `description` |
| Roster | The roster holds at most 20 helpers. Each `predefined_agents` entry has the form `./<helper>/agent.md`. No helper `agent.md` holds `multiagent` |
| Skills | Each declared skill resolves in the lookup order of *Declared skills* |
| Deny list | No `deny` entry removes a base pattern |
| Redaction | No key tries to turn the redaction off |
| Services | Each `credential` has one of the three forms. A `mcp_oauth` or `static_bearer` form has an `mcp` URL. An `env:` form has at least one host. No two entries have the same `name` |
| Compact | *(proposed)* Each `compact` name is `lead` or a helper name of the roster. Each threshold is a positive integer |
| Write-back | Each entry has `from`, `to` and a `method` of `copy` or `git`. A `git` entry has `ref`. Only a `git` entry holds `allow`, and its only value is `merge`. No `to` is in the framework state, and no `to` has a `..` part (dream → *Write-back*) |

Flags, one for each opt-in that widens the safety envelope:

- An `allowed_hosts` entry in `environment.yaml`.
- A networking mode other than `limited`.
- An `environment.yaml` with no networking mode.
- `allow_package_managers: true` or `allow_mcp_servers: true` in `environment.yaml`.
- `web_search` or `web_fetch` on: set to `enabled: true`, or not turned off in `configs`.
- `workflows` or `inline_agents` on in the roster.
- A `sync` path.
- A `write-back` entry.
- A git write-back entry with `allow: [merge]`.
- A `services` entry.

Warnings:

- A directory in `.claude/agents/` that holds cloud job files, for example `environment.yaml`, but
  no lead `agent.md` with the `cc-session-scribe` key.
- A project job and a global job with the same name (overview → *Project identity and job set*).
- A newer version of the source template, with its changes (distribution → *Jobs from templates*).

`job-verify` gives no warning about a skill that the job does not declare. It gives no finding
about the text that a user writes in a job file (see *What a job is*).

### Reference jobs

Serves intents 5 and 19.

The plugin ships three reference jobs as templates: daily-journal, doc-updater and
insight-observer. They live under `skills/job-author/examples/`, in the job dir form of this spec.
Each template is a job copy that a user can install and edit. The roster of each template, its
default models, its write-back and its trace through the two pipelines are in
[[cc-session-scribe/docs/specs/fixtures|fixtures]].

## Acceptance criteria

- [ ] `job-verify` rejects a lead with `scribe-cadence: off` and no `dream-schedule`. A lead with no `scribe-cadence` key gets one scribe `user.message` from one `Stop` hook after five typed prompts, and none after four typed prompts with many tool lines (intent 1).
- [ ] A job with `scribe-cadence: off` and a `dream-schedule` gets no scribe message. Run 10 `Stop` hooks in one Claude Code session. The event list of its job session holds no scribe `user.message` (intent 1).
- [ ] `/cc-session-scribe:run <job> review` fails, and the event list of the job session holds no new `user.message` (intent 1).
- [ ] A dir `.claude/agents/<name>/` with an `environment.yaml` and no `agent.md` is not a job. One `Stop` hook returns no message, and `jobs` holds no row for `<name>`. `job-verify` warns about the dir (intents 5 and 7).
- [ ] `job-verify` rejects a job whose helper `agent.md` holds the `cc-session-scribe` key (intent 7).
- [ ] An extra frontmatter key that a user adds to the lead changes no send, no schedule entry and no write-back (intent 8).
- [ ] `job-verify` rejects `scribe-cadence: 0msg`, `dream-schedule: "25:00"`, `dream-schedule: "5h @ 08:00"` and `dream-schedule: "1d @ 08:00"`, and accepts `dream-schedule: "6h @ 08:00"` (intent 9).
- [ ] `job-verify` rejects a lead whose `cc-session-scribe` value is `a/b` or `..`. One `Stop` hook with that lead adds no `jobs` row, and the log holds the skip (intent 7).
- [ ] A job whose helpers are named `observer` and `actor` runs both pipelines with no change of a framework file. The thread list of its job session shows one thread for each of the two helpers (intent 19).
- [ ] `grep -rnE '(scribe|dream|reviewer)/agent\.md' scripts/` prints no line (intent 19).
- [ ] `job-verify` rejects a cloud `agent.md` with a `description` field. With a job dir in place, `/agents` in Claude Code lists no agent from that job dir (intent 20).
- [ ] The dry run of `apply <job>` gives an exported lead that holds no framework key of the key table. Its other frontmatter fields and its body are the same as in the committed lead. The committed lead still holds the framework keys (intent 21).
- [ ] With a skill of the same name and different content in `<project-root>/.claude/skills/` and `~/.claude/skills/`, the exported `<src>/skills/<name>/SKILL.md` has the content of the project copy (intent 22).
- [ ] A job that declares a skill name that resolves in no directory gets a `job-verify` error that names the skill. The next apply of the job stops with that name in the log. A job that declares `asd-ste100-skill` with no `asd-ste100-patches` gets no warning (intent 22).
- [ ] Run `credential set` with a test secret. `grep -r` for the test secret prints nothing in the job dir, in the temporary export directory and in `~/.cc-session-scribe/`. The exported `vault.yaml` holds only `type`, `display_name` and `metadata` (intent 23).
- [ ] Two jobs of one project that declare the same service get two different vault IDs in the lock file. `ant beta:sessions retrieve` of each job session shows only the vault ID of its own job pair in `vault_ids` (intent 23).
- [ ] The exported `environment.yaml` holds each `hosts` entry and the host of the `mcp` URL in `allowed_hosts`. Each exported helper holds the MCP server and an `mcp_toolset` whose `default_config` holds `permission_policy: {type: always_allow}` (intent 23).
- [ ] For each opt-in of intent 24, a job that holds only that opt-in gets one flag in the `job-verify` output. An unchanged copy of each template gets a flag only for its write-back entries (intent 24).
- [ ] `job-verify` rejects a lead whose roster holds 21 helpers, a roster entry `../other/agent.md`, and a helper `agent.md` with a `multiagent` block (intent 25).
- [ ] A lead with an extra key that tries to turn the redaction off fails `job-verify`. A `deny` entry that removes a base pattern fails `job-verify`. These checks serve the deny-list and redaction intents of [[cc-session-scribe/docs/specs/scribe|scribe]].
- [ ] The `job-verify` output for a job whose prompt holds a private path and a personal name holds no finding about that text (intent 26).

## Open questions

- Intent 8 says that bash ignores each extra key that a user adds to the lead. The export removes only the framework keys, so an extra key stays in the exported lead and goes to `ant apply`. Nobody checked whether the API accepts an unknown frontmatter key. Must the export also remove each extra key, or must `job-verify` reject an extra key?
