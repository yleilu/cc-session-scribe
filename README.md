# cc-session-scribe

cc-session-scribe is a Claude Code plugin for one pattern: **record often, act on a schedule.**

- **Scribe** runs while you work, for example after each 5 prompts. A cloud agent reads what your Claude Code sessions did and writes short notes.
- **Dream** runs on a schedule, for example each night at 02:00. A cloud agent reads the notes and acts on them. The result comes back to you as files or git commits.

```mermaid
flowchart TB
    T1["Each 5 prompts"] --> S["Scribe"]
    T2["02:00 each night"] --> D["Dream"]
    S -- "notes" --> D
    D --> R["Files or git commits"]
```

Use it for each task that has two parts: something to notice while you work, and something to make on a schedule from all the notes of a period. For example, you can:

- Keep a daily journal of each change, decision and blocker. (template: `daily-journal`)
- Keep the docs current: record each code change that touches a documented behavior, and get patches for the docs. (template: `doc-updater`)
- Improve your Claude Code setup: record how you use Claude Code, and get proposals for your setup. (template: `insight-observer`)
- Make a timesheet each week: record the project and the time of each session, and get the hours for each project in the week.
- Make study notes each week: record the new tools, APIs and concepts that you used, and get notes and questions to review them.

The agents run on Claude Managed Agents, with your Anthropic API key, and they cost money. Read *Before you install* first.

## How it works

The work has two parts: the **framework**, which you install, and the **job**, which you define.

```mermaid
flowchart LR
    F["<b>Framework</b><br/><i>the plugin · you install it</i><br/>―――<br/>syncs your transcripts<br/>deploys the job<br/>gets the results back"]
    J["<b>Job</b><br/><i>you define it</i><br/>―――<br/>agents and prompts<br/>your house skills<br/>help: the job-author skill"]
    O["<b>Outputs</b><br/><i>whatever the job does</i><br/>―――<br/>files · git commits<br/>messages · issues · …"]
    F ~~~ J
    F ~~~ O
    J -- "apply" --> F
    F -- "results" --> O
    classDef mine stroke-width:3px
    class J mine
```

- **Framework.** The plugin. It syncs your transcripts with a `Stop` hook, deploys the job to the cloud and gets the results back. It never reads or judges the notes or the outputs.
- **Job.** One directory in your repository: a lead agent and its helper agents. The `skills` key names the house skills that the job uses, and they deploy with the job. The `job-author` skill helps you define a job. Three jobs ship as templates.
- **Outputs.** Whatever the job does. A job can write files and git commits, which the framework copies back to you. A job can also call your services directly, for example to post a message or to open an issue.

### One run

Each job runs in the cloud as one always-on Managed Agents session for each pair of project and job: the **job session**. No local `claude` process runs a turn.

```mermaid
flowchart TB
    subgraph SEND["1#46; Send · on your machine"]
        direction LR
        H["<b>Stop hook</b><br/><i>after n prompts</i>"]
        T["<b>Schedule entry</b><br/><i>at the dream time</i>"]
        SD["<b>Sender</b><br/>―――<br/>uploads what changed<br/>sends one message"]
        H --> SD
        T --> SD
    end
    subgraph RUN["2#46; Run · in the cloud"]
        direction LR
        L["<b>Lead agent</b><br/><i>gets each message</i>"]
        SC["<b>Scribe helper</b><br/>―――<br/>writes notes"]
        M[("<b>Memory store</b><br/>the notes")]
        DR["<b>Dream helper</b><br/>―――<br/>acts on the notes"]
        L -- "scribe" --> SC --> M --> DR
        L -- "dream" --> DR
    end
    subgraph BACK["3#46; Results"]
        direction LR
        W["<b>Waiter</b><br/>―――<br/>downloads the outputs<br/>copies them back"]
        P["<b>Your paths and git refs</b><br/>files · git commits"]
        X["<b>Your services</b><br/>messages · issues · …"]
        W -- "write-back" --> P
    end
    SEND -- "uploads and message" --> RUN
    RUN -- "outputs and service calls" --> BACK
```

1. **Send.** The `Stop` hook starts the sender after a number of prompts. A schedule entry starts it at the dream time. The sender uploads what changed: a git bundle of the committed repository and the new parts of the transcripts. Then it sends one message to the lead agent.
2. **Run.** For a scribe message, the lead agent gives the work to the scribe helper. The scribe helper writes notes into the memory store of the job. For a dream message, the lead agent gives the work to the dream helper. The dream helper reads the notes and acts on them.
3. **Results.** The waiter downloads each output file. It copies the file to the local path or git ref that the job declares. This copy is the **write-back**. A call to a service goes directly from the cloud and needs no write-back.

The framework decides when to send and what to upload. The job decides what to record, what to produce and how to review it.

## Templates

The plugin ships three jobs under `skills/job-author/examples/`. A template never runs. You copy it into your project.

| Template | It produces | Output goes to | Dream schedule |
| --- | --- | --- | --- |
| `daily-journal` | One journal entry for each day, grouped by task: the work done, the decisions and the open items | `<project>/daily-journal/` | `02:00` |
| `doc-updater` | Patches that bring the docs of the project up to date with the code | `~/.cc-session-scribe/<project-id>/doc-updater/patches/` | each 6 hours |
| `insight-observer` | Proposals to improve your Claude Code setup, with a review step | a git branch in `~/.claude`, and a proposals directory | `08:00` and `20:00` |

`insight-observer` observes all your projects, so you install it in `~/.claude/agents/`. It needs `~/.claude` to be a git repository.

## Before you install

**What leaves your machine.** A job uploads its inputs to its own job session:

- A git bundle of the committed repository. No uncommitted change, stash or remote ref goes up.
- The Claude Code data of the project in `~/.claude/projects/<project>/`: the transcripts and the tool results.
- Each extra path that the job lists in `sync`.

A deny list keeps files such as `.env*`, `*.pem` and `id_rsa*` out of the Claude Code data and the `sync` paths. It does not apply to the git bundle: a secret that you committed goes up, also when a later commit removed it. Before each upload of a transcript, the sender replaces known token forms, such as `sk-ant-` and `ghp_`, with `[REDACTED]`. The redaction does not find each kind of secret.

In the cloud, the job can reach only the hosts that its `environment.yaml` allows. A job can send what it learned to the services that it declares.

**Cost.** A job session costs its tokens plus a fee for each hour that it runs. Costs from one project with `daily-journal`:

| Step | Cost |
| --- | --- |
| One scribe turn at `5msg` | about $0.15 |
| One scribe turn at `20msg` | about $0.55 |
| First upload of 7 days of history | about $1.20 |
| One dream over 8 days of notes | about $1.20 |

Set `monthly-budget-usd` in the lead to limit a job. A job at its budget pauses. When the budget allows again, it processes the work of the pause. The full budget rules are in [`docs/job-guide.md`](docs/job-guide.md).

## Requirements

- macOS or Linux, with bash 3.2 or later.
- git and jq.
- Claude Code.
- The `ant` CLI, version 2.14.0 or later.
- An Anthropic API key with access to Managed Agents.

On macOS, a Homebrew cask install marks `ant` as a file from the internet. A schedule entry can then stop at launch with no message. Remove the mark one time after each install or upgrade of `ant`:

```bash
xattr -d com.apple.quarantine "$(readlink -f "$(command -v ant)")"
```

Or install `ant` with `HOMEBREW_CASK_OPTS=--no-quarantine`, and skip the command above.

## Quick start

These steps install the plugin in one project and start the `daily-journal` job. Run each command from the project root.

1. **Export the API key.** Put the export in `~/.zshenv` for zsh, or in `~/.profile` for bash. A schedule entry reads only the files of a login shell. For a key in the macOS Keychain:

   ```bash
   export ANTHROPIC_API_KEY="$(security find-generic-password -s <service> -a <account> -w)"
   ```

   A key with no workspace scope also needs `ANTHROPIC_WORKSPACE_ID` (see [`docs/job-guide.md`](docs/job-guide.md)).
2. **Open a new terminal.** When Claude Code starts there, it asks whether to use the API key from the environment. Answer **No** to keep your Claude subscription. The plugin reads the key itself.
3. **Install the plugin at project scope.** The `Stop` hook then runs only in the sessions of this project.

   ```bash
   claude plugin marketplace add <path-or-git-url> --scope project
   claude plugin install cc-session-scribe@<marketplace> --scope project
   ```
4. **Copy the template.** Copy `skills/job-author/examples/daily-journal/` of the plugin to `<project>/.claude/agents/daily-journal/`.
5. **Limit the first upload.** In the frontmatter of `agent.md` of the copy, add:

   ```yaml
   history-days: 7
   monthly-budget-usd: 20
   ```

   `history-days: 7` uploads only the last 7 days of history. Without it, the first upload holds each transcript of the project. `monthly-budget-usd: 20` limits the job to $20 each month.
6. **Commit the job.** Commit `.claude/agents/daily-journal/` to git.
7. **Apply the job.** Open a new Claude Code session, send one prompt, and wait until Claude finishes its answer. The `Stop` hook finds the new job, and Claude shows the apply plan. Read the plan and answer yes. The apply creates the job session in the cloud and the 02:00 schedule entry.
8. **Work as usual.** After 5 prompts, the first scribe message uploads the last 7 days.
9. **Read the journal.** After 02:00, `<project>/daily-journal/` holds one file for each day. To get a result now, run `/cc-session-scribe:run daily-journal dream`.

## Day to day

**When it runs.** `scribe-cadence` sets when scribe runs: `5msg` (the default) after 5 of your prompts, `30m` each 30 minutes, or `off`. `dream-schedule` sets when dream runs, for example `02:00`, `08:00, 20:00` or `6h`. All forms are in [`docs/job-guide.md`](docs/job-guide.md).

**Notices.** A problem goes to the log. The next turn of Claude Code shows it one time, as a notice. A notice does not stop the turn.

**Run scribe or dream now.** `/cc-session-scribe:run <job> scribe|dream [note]` runs it at once. A `note` is an extra request for this dream only. The budgets still apply.

**Change a job.** Edit the job files and commit them. The next turn applies the committed change. When the change needs your yes, Claude shows the apply plan. An uncommitted edit never applies. A change of the lead or of a helper starts a new job session. The memory store stays.

**Update from a template.** A new version of a template does not change your copy. `job-verify` reports the difference. Copy the changed helper files into your job, keep your own keys, and commit.

## Troubleshooting

The log is `~/.cc-session-scribe/log`. Each line names the project, the job and the event.

| Log line or symptom | Action |
| --- | --- |
| `ERROR ANTHROPIC_API_KEY is empty` | No login shell gives the key. See *Quick start*, step 1 |
| `ant-error ... rc=127` | A schedule entry did not find `ant`. Start Claude Code from a terminal in which `command -v ant` works, and apply the job again |
| `ant-timeout` | An `ant` call did not end in 5 minutes. That send stops, and the next send tries again. On macOS, check the quarantine mark (see *Requirements*) |
| Claude says that the job is new or changed | See *Change a job* |
| No journal after the dream time | Run `/cc-session-scribe:run <job> dream` and read the log |

Normal log lines, such as `skip reason=sender-lock`, are in [`docs/job-guide.md`](docs/job-guide.md).

**Remove a job.** Delete its directory and commit. The next turn removes its schedule entries and its local state. The cloud agents, environment and memory store stay. Delete them in the Claude Console when you no longer need the notes.

**Uninstall.** First remove each job. Then run `claude plugin uninstall cc-session-scribe@<marketplace> --scope project`. Then delete `~/.cc-session-scribe/`.

## Write your own job

The `job-author` skill guides each step, and it runs `job-verify` on the job. The full guide is [`docs/job-guide.md`](docs/job-guide.md). The contract is [`docs/specs/job-agent.md`](docs/specs/job-agent.md).

```
<project>/.claude/agents/<job>/
  agent.md             the lead: the framework keys and the prompt
  scribe/agent.md      the scribe helper
  dream/agent.md       the dream helper
  <other>/agent.md     more helpers, at most 20
  environment.yaml     the cloud environment: network access, packages
  memory_store.yaml    the memory store of the job
```

A job in `~/.claude/agents/<job>/` is a global job. It observes the sessions of each project that enables the plugin.

The job directory holds no skill. The `skills` key names your house skills. The framework finds each one in `<project>/.claude/skills/` first, then in `~/.claude/skills/`, and deploys it with the job.

**Write-back.** A dream helper writes each output as `/mnt/session/outputs/<from>--<name>`. The `write-back` key maps each `from` prefix to a local target:

```yaml
write-back:
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
```

`copy` writes the file `<name>` into the directory `to`. The `git` method fetches a git bundle into a branch and never changes your working tree. Review each result with your own tools, for example `git diff`.

## Design

`docs/core.md` describes the flow. The specs in `docs/specs/` are the source of truth for each behavior: `overview.md`, `job-agent.md`, `scribe.md`, `dream.md`, `distribution.md` and `fixtures.md`.

## License

MIT. See `LICENSE`.
