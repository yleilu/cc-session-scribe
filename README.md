# cc-session-scribe

A Claude Code plugin that turns transcript activity into compounding improvement.

**The framework, in one line:** observe what happens across your Claude Code
sessions, log structured findings as they occur, then run a daily process that
turns those logs into results — reports, doc updates, workflow improvements,
whatever you define.

You plug in by writing a *job-agent*: a regular Claude Code agent that describes
what to look for in a transcript, where to write its findings, how to turn those
findings into action, and how to review the result. The framework's shipped
agents orchestrate; you define the jobs.

> **Status: early development.** The observation half (the "scribe" phase) is
> proven and running. The plugin packaging and the daily "dream" phase are under
> construction. See [`docs/design.md`](docs/design.md) for the full design and
> current milestone state.

## How it works

```
Every Claude Code turn
  └─ Stop hook → scribe-worker (per session, long-lived)
       observes the transcript diff, runs each of your job-agents,
       writes structured logs to vault/cc-session-scribe/<date>/<job>/

Once a day (or on demand)
  └─ dream-worker (per job, broad permissions)
       reads the day's logs, proposes + applies improvements,
       a reviewer gates every change, a reporter writes it up
```

## Architecture

Four shipped agents:

| Agent | Role |
|---|---|
| `scribe-worker` | Observes one session's transcript, writes per-job logs |
| `dream-worker` | Reads logs daily, proposes & applies improvements |
| `reviewer` | Gates every proposed change against forbidden rules |
| `reporter` | Writes a structured report after each dream cycle |

Plus the skills (`job-author`, `reviewer`, `reporter`) and the scripts/hooks
that wire it together. Workers run as interactive Claude Code sessions inside a
dedicated tmux session — this keeps everything on your subscription rather than
metered API billing.

## Requirements

- macOS (bash 3.2 baseline, BSD coreutils)
- `tmux`, `jq` (homebrew)
- Claude Code

## Installation

> Install instructions land once plugin packaging (M1a) is complete. See
> [`docs/design.md`](docs/design.md) → *Permissions setup* and *Migration*.

## License

MIT — see [`LICENSE`](LICENSE).
