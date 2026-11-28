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

> **Status: built and running.** Both halves — the "scribe" phase (per-turn
> observation) and the daily "dream" phase — are implemented and went live on the
> maintainer's machine; the pre-plugin system this replaces has been retired.
> Authoring and distribution polish (M3) is in progress. See
> [`docs/core.md`](docs/core.md) and the [`docs/specs/`](docs/specs/) set for the
> full design, and [`docs/milestones/README.md`](docs/milestones/README.md) for milestone state.

## How it works

```
Every Claude Code turn
  └─ Stop hook → your scribe job-agent (per session, long-lived)
       observes the transcript diff and writes whatever its job defines.
       The framework grants the <store>/<project> subtree and your contract
       composes its own path — the example jobs use
       ~/.cc-session-scribe/store/<project>/<date>/<session>/<job>.md

Once a day (or on demand)
  └─ your dream job-agent (per job)
       reads its own scribe output and acts per its workflow — a report, a
       doc update, a config fix, whatever the job describes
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

Workers run headless via `claude -p`. A scribe worker resumes warm: one
persistent session per `(observed session, job)`, resumed each turn with
`--resume` so it keeps its own context and processes only the new transcript
diff (with 1-hour prompt-cache reuse). A dream worker runs cold (no `--resume`,
since cycles are hours apart). Either way the framework spawns the worker, bounds
the turn, and reads completion from process exit plus a sentinel on the worker's
final message. They run under a scoped permission model (`acceptEdits` plus
`--disallowed-tools Bash`), with their write allowlist granted at spawn via
`--add-dir`. A job may opt one phase into a shell (`allow-bash: dream`) when it
genuinely needs one — e.g. a dream that runs `git` — running that phase
unconfined while the other stays clamped.

> The headless transport above is the current design; the shipped framework code
> still drives workers via tmux; migrating to headless is a separate follow-up proposal.

## Requirements

- macOS or Linux (bash 3.2 baseline; BSD- and GNU-coreutils safe)
- `jq`
- Claude Code

The headless transport needs no `tmux`; the shipped code still depends on it
until the headless migration lands (see the note under *Architecture*).

## Installation

The plugin installs through Claude Code's plugin system from a marketplace:

```
claude plugin marketplace add <path-or-git-url>
claude plugin install cc-session-scribe@<marketplace>
```

Today it installs from a local **directory** marketplace (pointed at a checkout
of this repo); a public git-URL marketplace lands with the distribution polish
(M3). See [`docs/specs/distribution.md`](docs/specs/distribution.md) (install &
migration) and [`docs/specs/job-agent.md`](docs/specs/job-agent.md) (write-scope).

## License

MIT — see [`LICENSE`](LICENSE).
