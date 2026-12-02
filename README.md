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
       (first one scribe turn, when the upload holds transcript lines
       that no scribe message carried; the dream follows that turn)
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
- git and jq.
- Claude Code.
- The `ant` CLI, version 2.14.0 or later, with an Anthropic API key. The job sessions run on the
  API and cost money.

## Install at project scope

Install the plugin through the Claude Code plugin system:

```
claude plugin marketplace add <path-or-git-url>
claude plugin install cc-session-scribe@<marketplace>
```

A Homebrew cask install marks `ant` with quarantine, and a schedule entry (launchd) can then hang at
launch. Run `xattr -d com.apple.quarantine "$(readlink -f "$(command -v ant)")"` once after each
install or upgrade, or install with `HOMEBREW_CASK_OPTS=--no-quarantine`.

Then enable the plugin at project scope. The result is an entry in `<repo>/.claude/settings.json`.
The `Stop` hook then runs only in the sessions of that project.

We recommend the project scope. The user scope is allowed: you can enable the plugin in
`~/.claude/settings.json`. Then the `Stop` hook runs in each session of each project, also in a
project with no job. We do not recommend this path.

## Copy a job from a template

The plugin ships three templates under `skills/job-author/examples/`: `daily-journal`,
`doc-updater` and `insight-observer`. A template never runs as a job.

1. Copy a template dir into `<repo>/.claude/agents/<job>/`.
2. Keep the `template:` key in the lead frontmatter of the copy. The key records the source
   template and its version.
3. Edit the copy for your project. The `job-author` skill helps, and it runs `job-verify` on the
   job dir. When the shipped template is newer than your copy, `job-verify` reports the changes.
   It never edits your copy.
4. Commit the copy.

A job in `~/.claude/agents/<job>/` is a global job. It observes the sessions of all projects that
enable the plugin. Global jobs are allowed. We do not recommend them for work of one project.
Keep such a job in that project.

The template `insight-observer` is for a global job. Copy it into `~/.claude/agents/`. It needs `~/.claude` to be a git repository,
because its bundle input and its git write-back both use that repository.

## First apply

1. Set the API key (see *The API credential*).
2. Stop one turn of a Claude Code session in the project.
3. The apply gate finds the new job and asks. Claude shows the apply plan.
4. Answer yes. Claude runs the apply from the project root:

   ```
   cd '<project-root>' && '<plugin-root>/scripts/apply' <job>
   ```

   The apply creates the cloud pieces of the job and installs its schedule entries. The hook
   message names the full command.
5. When the job declares a service, set each credential (see *Service credentials*).

A job in a git repository applies a later committed change with no question. An uncommitted edit
of a job that git tracks never applies. A job that no git repository holds asks again after each change of a job file.

A write-back error of a job goes to the log. The next Claude Code turn of the project also shows
it, one time, as a notice.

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

Schedule entries run your login shell. So put the export in a file that a login shell reads:
`~/.zprofile` for zsh, and `~/.bash_profile` or `~/.profile` for bash. A zsh login shell with no
terminal does not read `~/.zshrc`, so an export there does not reach a schedule entry. A key that
only a running terminal holds does not reach a schedule entry either. For zsh, `~/.zshenv` works
too.

The `Stop` hook runs a send with the environment of Claude Code. A session that started before you
exported the key has no key. So a send with no key runs itself one time again in a login shell, and
the same profile files supply the key. When the login shell finds no key either, the send sends
nothing and writes a notice line. The next `Stop` hook reports it.

## Service credentials

When a job declares a service, set each credential from the project root:

```
cd '<project-root>' && '<plugin-root>/scripts/credential' set <job> <service>
```

The plugin puts no program on your `PATH`, so you run each command by its path, from the project
root.

The command reads the secret from stdin, or from an environment variable that you name with
`--from-env <VAR>`. It puts the secret into the vault of the job. It never reads the Keychain.
When you keep the secret in the Keychain, pipe it into the command:

```
security find-generic-password -s <service> -a <account> -w | '<plugin-root>/scripts/credential' set <job> <service>
```

A credential never goes into a file. Until each credential is set, the job does not run.

A job that installs packages in the cloud needs `allow_package_managers: true` in its
`environment.yaml`. `job-verify` flags this opt-in.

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
