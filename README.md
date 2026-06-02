# cc-session-scribe

A Claude Code plugin that turns transcript activity into compounding improvement.

**The framework, in one line:** observe what happens across your Claude Code
sessions, log structured findings as they occur, then run a daily process that
turns those logs into results — reports, doc updates, workflow improvements,
whatever you define.

You plug in by writing a *job-agent*: a regular Claude Code agent that describes
what to look for in a transcript, where to write its findings, how to turn those
findings into action, and (if the job needs it) how to review the result. The
scribe and dream workers *are* your job-agents; the framework only supplies the
bash glue that triggers, gates, dispatches, and persists. You define the jobs.

> **Status: early development.** The observation half (the "scribe" phase) is
> proven and running today as the maintainer's pre-plugin system; this repo
> re-packages it as a distributable plugin — M0 is the next step, no plugin code
> yet. The plugin packaging and the daily "dream" phase are under construction.
> See [`docs/core.md`](docs/core.md) and the [`docs/specs/`](docs/specs/)
> set for the full design, and [`docs/milestones.md`](docs/milestones.md) for milestone state.

## How it works

```
Every Claude Code turn
  └─ Stop hook → your scribe job-agent (per session, long-lived)
       observes the transcript diff and writes whatever its job defines
       to the store at ~/.cc-session-scribe/store/<job>/<project>/<session>/

Once a day (or on demand)
  └─ your dream job-agent (per job)
       reads the store and acts per its own workflow — a report, a doc
       update, a config fix, whatever the job describes
```

The framework never proposes or applies changes of its own and never touches
git: it triggers, gates, dispatches, and persists only what the worker writes.
A job that wants a review or a report step builds those into its own agent
files; you review the results through your own git, as you would any change.

## Architecture

The plugin ships only glue and authoring aids — the workers are *your*
job-agents, never framework-owned. The shipped inventory is:

| Component | Role |
|---|---|
| `job-author` agent | The one framework agent — authors and verifies a job, reading the `job-author` skill |
| `job-author` skill | Authoring + verification guidance, with example jobs bundled under `examples/` |
| `scripts/` bash glue | The four arrows: trigger → gate → dispatch → persist |
| `Stop` hook | Fires the scribe phase each turn |
| dream trigger | Scheduled (launchd on macOS / agnostic elsewhere) daily dream cycle |

There are no framework `scribe-worker`, `dream-worker`, `reviewer`, or
`reporter` agents: the scribe and dream workers *are* the user's job-agents in
`~/.claude/agents/`, and reviewers/reporters are a job's own helpers. See
[`docs/specs/overview.md`](docs/specs/overview.md) for the full inventory and
file tree.

Workers run as interactive Claude Code sessions inside a dedicated tmux session
— this keeps everything on your subscription rather than metered API billing.
They run under a scoped permission model (`acceptEdits` plus
`--disallowed-tools Bash`), with their write allowlist granted at spawn via
`--add-dir`.

## Requirements

- macOS (bash 3.2 baseline, BSD coreutils)
- `tmux`, `jq` (homebrew)
- Claude Code

## Installation

> Install instructions land once plugin packaging (M0) is complete. See
> [`docs/specs/distribution.md`](docs/specs/distribution.md) (install & migration) and
> [`docs/specs/job-agent.md`](docs/specs/job-agent.md) (write-scope).

## License

MIT — see [`LICENSE`](LICENSE).
