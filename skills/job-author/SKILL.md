---
name: job-author
description: Use when the user wants to create, copy from a template, edit, check or apply a cc-session-scribe job, which is a job dir under .claude/agents/. It guides the framework keys, the cloud fields, the roster, the scribe and dream messages, the safety opt-ins, job-verify, apply and the service credentials.
---

# job-author

`<plugin-root>` is the directory two levels above this skill directory. This skill directory is `<plugin-root>/skills/job-author/`.

This skill helps the user write a cc-session-scribe job. A job is a program that the user owns. The framework only runs it. This skill copies no spec text. Read the specs for the exact rules and the grammars:

- `docs/specs/job-agent.md`: the contract (job dir, framework keys, cloud fields, `job-verify`).
- `docs/specs/distribution.md`: templates, the first run and the credential steps.
- `docs/specs/fixtures.md`: the three reference jobs and their traces.

Write no secret into a file, a prompt, a message or a command argument. Never. See *Credentials*.

## The steps

1. Pick a template under `<plugin-root>/skills/job-author/examples/`. The templates are `daily-journal`, `doc-updater` and `insight-observer`. Read `<plugin-root>/skills/job-author/changes.md` for the version of the template.
2. Copy the template dir to `<repo>/.claude/agents/<job>/`. A global job goes to `~/.claude/agents/<job>/`. A global job is allowed. Do not recommend it. `insight-observer` is the one template that is meant for `~/.claude`. Keep the `template: <name>@v<n>` key and the literal `<project-id>` placeholder. The export fills the placeholder.
3. Edit the copy for the needs of the project. Change `cc-session-scribe: <job>` and each `name` and `metadata` field to the new job name.
4. From the project root, run `"<skill dir>/job-verify" <job-dir>`. `<skill dir>` is `<plugin-root>/skills/job-author`.
5. Report each finding to the user, one by one. Fix each `ERROR`. Ask the user to confirm each `FLAG`. Explain each `WARN`.
6. Ask the user to commit the job dir. Do not commit for the user.
7. Run the apply by path, from the project root: `cd '<project-root>' && '<plugin-root>/scripts/apply' <job>`. This prints the plan and changes nothing. Report the plan to the user. After a yes from the user, run the same command with `--yes`.
8. For each service of the job, set the credential (see *Credentials*).

There is no `/verify-job` command and no `job-author` agent. This skill is the only guide.

## The job dir

A job dir is `.claude/agents/<job>/`. It holds these files:

- `agent.md`: the lead. It holds the framework keys, the cloud fields of the lead, the roster and the routing prompt.
- `environment.yaml`: the cloud container and its networking.
- `memory_store.yaml`: the memory store that keeps the agent state across sessions.
- `<helper>/agent.md`: one dir for each helper, for example `scribe/`, `dream/` and `reviewer/`.

Rules for the job dir:

- Only the lead holds the `cc-session-scribe` key. A helper never holds it.
- No cloud `agent.md` holds a `description` field. Claude Code registers the file as a local agent.
- The job dir holds no skill, no `vault.yaml` and no credential.
- A directory with cloud files and no lead with the key is not a job.

## The framework keys of the lead

Bash reads only the framework keys of the lead frontmatter. It ignores each other key. The export removes each framework key before `ant apply`. The key table and the grammars are in the job-agent spec, section *Framework keys*.

- `cc-session-scribe`: required. The value is the job name.
- `scribe-cadence`: the scribe trigger. The default is `5msg`. The value `off` removes the job from the scribe pipeline.
- `dream-schedule`: the dream schedule. A job takes part in the dream pipeline only with this key. A lead with `scribe-cadence: off` and no `dream-schedule` fails `job-verify`.
- `worktrees`: `merge` (default) or `separate`. It sets the project root.
- `history-days`: a positive integer, for example `7`. The sender leaves out each file of the Claude Code data of the project that is that many days old or older. See below.
- `sync`: extra local paths to upload. Each path is an opt-in.
- `write-back`: a list of `{from, to, method}` entries. Each entry is an opt-in.
- `skills`: the declared skills, by name.
- `services`: the third-party services. Each entry is an opt-in.
- `compact`: a map from a thread name (`lead` or a helper name of the roster) to a threshold in tokens, for example `{lead: 150000, scribe: 80000}`. A thread at or above its threshold writes its handoff note, then starts again with an empty context. With no key, the framework compacts no thread.
- `session-budget-usd`: the budget of each job session. The default is 20.
- `monthly-budget-usd`: the monthly budget of the job pair. No default.
- `template`: the source template and its version.
- `deny`: extra deny-list patterns. A job can add a pattern. It can never remove one.

The first sync of a new job session uploads the Claude Code data of the whole project. A project with a long history can hold thousands of transcript files and gigabytes of data. Set `history-days` on the lead of such a project, so that the first sync uploads only the recent files. The key never deletes a file. An old file that changes again goes up at the next sync. The key does not apply to the repository bundle or to a `sync` path.

The total monthly cap is not a job key. It is `monthly-cap-usd` in `~/.cc-session-scribe/config`. No key turns the redaction off.

## The cloud fields

The frontmatter of each `agent.md` holds the agent config. The body is the system prompt.

- `name`, `model`, `tools` and `metadata` are in each agent. The lead also holds `multiagent`.
- A helper holds no `multiagent`, no `skills` and no framework key.
- The `tools` field uses the toolset `agent_toolset_20260401`. The templates use `always_allow` and disable `web_search` and `web_fetch`.
- `environment.yaml` uses `networking: {type: limited}` and no `allowed_hosts` in the templates.
- `model` is a cloud field. Each role uses the model that the job sets for it.

## The roster and the routing prompt

The roster is the `multiagent` block of the lead. It lists the helpers in `predefined_agents` as relative paths. A roster holds at most 20 helpers. The templates set `inline_agents: {type: disabled}` and `workflows: {type: disabled}`.

The framework prescribes no helper, no helper name, no model and no call order. The routing prompt of the lead decides each of them. Write these items in the routing prompt:

- The helpers that each phase calls, and the order of the calls.
- What passes from one helper to the next.
- The task, the mount paths and the output paths of each task. A helper sees nothing of the lead conversation.
- The copy of each upload into `/workspace`, in the turn of its message.
- Any check before a helper call. For example, end the turn when no pending note exists. This is prompt text. It is not a framework mechanism.

Only one level of delegation exists. Each chain goes through the lead.

### The form of a task

Tell the lead to send each task as plain text in one exact form, and to add no other text. A lead with no exact form adds labels, notes and instructions. Give the lead these rules and one example task:

- The task starts with each header line of the message, copied character by character. The lead does not reword, sort or remove a line.
- Then one empty line, the task line that the phase step names, and one path on each line.
- A path line holds no bullet, no label and no comment. With no path, the task ends after the task line.
- Write no other line: no label, no note about the copy step, no explanation and no instruction.

A lead that passes the reply of a helper to a different helper writes the text of the reply after the task line, in place of the paths. It passes the reply with no change.

### No questions

No person reads a helper reply during the turn, and no person answers a question. Write these rules into the prompts of each job:

- Each helper: never ask a question, never offer a choice and never wait for an answer. Each task is complete. An earlier question or hold in the thread does not apply to a new task. When the rules do not settle a case, keep each pending file of that case, write no output for it, and name the case in one line of the reply.
- The lead: a helper reply never needs an answer. Never answer a question of a helper, never tell a helper to wait or to hold, and never ask the user. When a reply asks a question, end the turn with the line `helper asked: <the question>`.

A dream thread persists. One held thread with no such rules stops each later dream of the job until a rotation.

## The scribe message and the dream message

The framework sends two message kinds to the lead. A job that sets `compact` also gets the handoff message (see *The handoff message*). Each message starts with a header. The header lines are:

- `phase: scribe` or `phase: dream`.
- `trigger: on-demand`, on a dream that the user started early.
- `note: <text>`, when the user gave a note.
- `date:` and `time:`.
- `utc-offset:`, the UTC offset of the host. With it, an agent finds the local date of a UTC event timestamp.
- `history-since:`, only when the job sets `history-days`. It is the local date from which the history starts.
- `branch:`, the checked-out branch of the project root. It is empty when HEAD is detached.
- `uploads:`, the list of the mount paths of the uploads of the message, under `/mnt/session/uploads/`. After a failed turn, the next message lists the uploads of that turn again.

A scribe message ends with the text that new files are synced, or that no new file is synced. A dream message ends with the text to run the dream of the job. Before a dream message, the framework can send one scribe message in its own turn, when the uploads hold transcript lines that no scribe message carried. The dream message follows after that turn. The lead routes by `phase`. The framework never names a cursor. Keep each cursor in the memory store, and give the instruction in the prompt.

### The handoff message

A thread keeps each earlier turn in its context, so the cost of each turn grows. The `compact` key sets a threshold in tokens for each thread that the framework compacts: `lead` or a helper name of the roster. After a scribe turn or a dream turn, a thread at or above its threshold gets a handoff message. The thread writes its handoff note, and then the framework starts it again with an empty context. When the lead is at its threshold, the list names the lead and each helper that has a thread, and the framework starts each of them again.

The header of a handoff message holds `phase: handoff`, `date:`, `time:`, `utc-offset:` and `threads:`, the list of the thread names, for example `threads: [lead, scribe, dream]`. The message holds no upload.

The framework never reads, writes or names a handoff note. A job that sets `compact` must hold this prompt text:

- The lead routes a handoff message to each named helper, as a handoff task. When the list names `lead`, the lead also writes its own handoff note.
- Each named thread writes its handoff note, in the path and the format of the job. The note holds only the context that the next thread needs and that the other store files of the job do not hold, for example open work, the meaning of names and terms, the decisions of the user and the style rules of the helper.
- A new thread reads its handoff note before its first task, when the note exists.

The templates keep each note in `<store>/handoff/<thread>.md` and set a threshold of 80000 tokens. To select a threshold, find the prompt size at which the price of the model changes, for example Haiku 5.5 above 100,000 tokens. Set the threshold below that size, with room for the growth of one turn. A job with no `compact` key gets no handoff message.

## The copy of the uploads into /workspace

Each upload mounts read-only. The framework releases the uploads of a turn after the collect of a turn with no error. An upload that no prompt copies is gone after that turn. So the lead prompt must copy each upload of the header into `/workspace` first, in each turn. Tell the user this rule when they write a lead prompt.

After a failed turn, the next message lists the uploads of that turn again. The lead can have copied some of them before the failure. So the copy must skip a transcript part that it appended before. The templates keep the mount path of each copied part in `/workspace/transcripts/.parts`. So the scribe task of the templates names each `*.jsonl` file under `/workspace/transcripts/`, and never `.parts`. A scribe step that ends the turn must not depend on new uploads only: the templates end the scribe turn only when the header lists uploads and none is a transcript.

A dream header can hold the line `note: <text>`. Tell each dream helper how a note applies. The templates treat it as an extra request of the user for this dream only, inside the rules of the helper.

## The outputs

A helper writes each output file directly into `/mnt/session/outputs/`. The file name is `<from>--<name>`. `<from>` is the `from` prefix of a `write-back` entry. The output list shows no sub-directory. A path with a slash does not work.

- `method: copy` writes the file to the `to` path on the local host.
- `method: git` carries a bundle. It needs a `ref`. Without `allow`, the framework only creates or fast-forwards the ref. It never forces a ref.
- A git entry can hold `allow: [merge]`. This lets the framework merge in the local repository. It is an opt-in.

## The safety envelope and the opt-ins

A job runs in a private sandbox, with limited networking and no web tools. Each change that widens this is an opt-in. `job-verify` prints a `FLAG` line for each one. Report each flag to the user and ask for a yes. The opt-ins are:

- An `allowed_hosts` entry in `environment.yaml`. The host is open to the sandbox and to the web tools.
- A networking mode other than `limited`.
- `web_search` or `web_fetch` on in the `tools` field.
- `allow_package_managers: true` or `allow_mcp_servers: true` in `environment.yaml`.
- `workflows` or `inline_agents` on in the roster. A workflow run starts many agents and costs more.
- A `sync` path. Warn about `~/.claude` and other broad or sensitive paths.
- A `write-back` entry.
- A git write-back entry with `allow: [merge]`.
- A `services` entry. The host of the service opens in `allowed_hosts`. Each MCP toolset uses `always_allow`, so a wrong decision of the agent acts on the external service.

The `ERROR` checks of `job-verify` are the pipelines, the grammars, the identification, the registration, the roster, the skills, the deny list, the redaction, the services and the write-back. Read the job-agent spec, section *job-verify*, for each rule. `job-verify` gives no finding about the text that the user writes in a job file.

## Declared skills

A job declares each skill by name in `skills`. The lookup order is `<project-root>/.claude/skills/`, then `~/.claude/skills/`. A name that resolves nowhere stops the apply of the job. Use `helpers: [..]` to give a skill to some helpers. The lead gets no declared skill.

## Idempotent dreams

A failed dream leaves the notes in the store, so the next dream processes them again. Each dream must reach the same result when it runs twice. Tell the user this rule for each job.

- A keyed output is the simple case. A file named by the date replaces the earlier file, so the files do not grow. Merge a bullet list by a stable key, and add no line that exists.
- A convergent job, for example a patch or a staged proposal, needs more. The new draft must also converge against the current committed tree. The prompt must tell the dream helper to read the current tree first, and to drop a hunk that is already applied.
- A global job, for example insight-observer, processes the pending notes of all projects. A failed dream drafts each proposal again. Keep the act of a global job idempotent. Write each proposal under a stable name.
- insight-observer needs `~/.claude` to be a git repository. Its bundle input and its git write-back both need a repository. A user who does not version `~/.claude` needs a different act.

## Credentials

A credential never goes into a file. This holds for the job dir, the exported files, a prompt and a message. The command `credential set <job> <service>` sets it in the vault of the job pair. Run it from the project root, once for each service, by path:

`cd '<project-root>' && '<plugin-root>/scripts/credential' set <job> <service>`

The command reads the secret from stdin. To read it from a local environment variable instead, add `--from-env <VAR>`. `<VAR>` is a local name. The secret never goes into an argument.

A user with a Keychain sends the secret on stdin:

`cd '<project-root>' && security find-generic-password -s <service> -a <account> -w | '<plugin-root>/scripts/credential' set <job> <service>`

A `static_bearer` service takes the raw token on stdin. An `mcp_oauth` service takes a JSON object on stdin. The object holds the OAuth credential fields of the vault API. The script adds `type` and `mcp_server_url` itself. It rejects a value that is not a JSON object.

Until each declared credential is set, the job state is `needs-credential`, and the sender skips the job. The user sets the same key one time for each job that uses it, because each job pair has its own vault.

The API key is in `ANTHROPIC_API_KEY`. When the key has no workspace scope, the user also sets `ANTHROPIC_WORKSPACE_ID`. Write neither into a file.
