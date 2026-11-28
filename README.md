# cc-session-scribe

A Claude Code plugin that turns the activity of your Claude Code sessions into improvements that
add up over time.

The framework observes your Claude Code sessions, keeps notes on what it finds, and then runs a
scheduled process that acts on those notes: a report, a doc update, a proposed change, or any other
act that you define.

You plug in by writing a *job*: a job dir with a lead agent and helper agents. The job tells what
to look for in a transcript, where to keep the notes, how to act on them and, when the job needs
it, how to review the result. The framework supplies only the glue that triggers, gates, dispatches
and persists. You define the jobs.

> **Status: design ahead of the code.** The specs in [`docs/specs/`](docs/specs/) state the
> Managed Agents design below. The code in this repository still implements the earlier local
> design (local `claude` workers) until the rebuild lands.

## How it works

Each job runs in the cloud as one always-on Managed Agents session for each pair of project and
job. No local `claude` process runs a turn.

```
Each Claude Code turn, or a schedule entry
  └─ Stop hook or schedule entry → sender
       uploads the changed inputs (repository bundle, transcripts) and
       sends one scribe message to the job session.
       The lead agent routes it to its helpers, and they write notes
       into the memory store of the job.

On the dream schedule (or on demand)
  └─ schedule entry → sender → one dream message to the same job session
       The job reads its own notes and acts, as its prompts say.
       A waiter downloads the outputs and copies each one to the local
       path or git ref that the job declares.
```

The framework never reads or judges the notes or the outputs. It moves output bytes only to the
places that the job declares. A job that wants a review step or a report builds it into its own
agents. You review the results with your own tools, for example your own git.

See [`docs/core.md`](docs/core.md) for the flow and [`docs/specs/`](docs/specs/) for the design.

## Requirements

- macOS or Linux, with bash 3.2 or later.
- git.
- Claude Code.
- The `ant` CLI, with an Anthropic API key. The job sessions run on the API and cost money.

## Install at project scope

Install the plugin through the Claude Code plugin system:

```
claude plugin marketplace add <path-or-git-url>
claude plugin install cc-session-scribe@<marketplace>
```

Then enable the plugin at project scope, in `<repo>/.claude/settings.json`. The `Stop` hook then
runs only in the sessions of that project. You can also enable the plugin at user scope, but the
project scope is the recommended path.

## Copy a job from a template

The plugin ships three templates under `skills/job-author/examples/`: `daily-journal`,
`doc-updater` and `insight-observer`. A template never runs as a job.

1. Copy a template dir into `<repo>/.claude/agents/<job>/`.
2. Edit the copy for your project. The `job-author` skill helps, and it runs `job-verify` on the
   job dir.
3. Commit the copy.

A job in `~/.claude/agents/<job>/` is a global job. It observes the sessions of all projects that
enable the plugin.

## First apply

1. Stop one turn of a Claude Code session in the project.
2. The apply gate finds the new job and asks. Claude shows the apply plan.
3. Answer yes. The apply creates the cloud pieces of the job and installs its schedule entries.

Later, a committed change of an applied job applies with no question. An uncommitted edit of a job that git tracks
never applies.

## The API credential

Set the API key in the environment variable `ANTHROPIC_API_KEY`. `ant` reads the key from that
variable. When the key has no workspace scope, also set `ANTHROPIC_WORKSPACE_ID`. The plugin never
reads the Keychain and never writes the key to a file.

When you keep the key in the macOS Keychain, export it into the variable, for example in your shell
profile:

```bash
export ANTHROPIC_API_KEY="$(security find-generic-password -s <service> -a <account> -w)"
```

With no Keychain, set the variable by any means. Never put a key into a repository.

## Service credentials

When a job declares a service, set each credential with:

```
cc-session-scribe credential set <job> <service>
```

The command reads the secret from stdin, or from an environment variable that you name. It puts
the secret into the vault of the job. It never reads the Keychain. When you keep the secret in the
Keychain, pipe it into the command:

```
security find-generic-password -s <service> -a <account> -w | cc-session-scribe credential set <job> <service>
```

A credential never goes into a file. Until each credential is set, the job does not run.

## Budgets

Three budget layers apply to each send:

| Layer | Where | Default |
|---|---|---|
| Session budget | `session-budget-usd` in the lead frontmatter | $20 |
| Monthly budget of the job | `monthly-budget-usd` in the lead frontmatter | none |
| Total monthly cap | `monthly-cap-usd` in `~/.cc-session-scribe/config` | $150 |

A job at a reached budget pauses. When the budget allows again, it processes the content that it
did not process during the pause.

## Run a phase early

`/cc-session-scribe:run <job> scribe|dream [note]` runs one of the two phases at once, for one job.
It skips only the time gate. Each budget check still applies.

## License

MIT — see [`LICENSE`](LICENSE).
