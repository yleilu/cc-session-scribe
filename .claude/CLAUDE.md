# cc-session-scribe — Project Instructions

This repo packages a proven Claude Code observation pipeline into a distributable
plugin, then extends it into a daily improvement framework. Read this whole file
before touching anything.

## What this is

A Claude Code plugin. Two halves:

1. **Scribe** (proven, running in production today) — a `Stop` hook spawns one
   long-lived Sonnet worker per observed session inside a tmux session. On each
   turn it reads the transcript diff and writes structured logs to a vault.
2. **Dream** (designed, not yet built) — a daily Opus process reads those logs
   and turns them into results (reports, doc/config updates, workflow fixes),
   with a reviewer gating every change.

Users extend the framework by writing **job-agents** (regular agents at
`~/.claude/agents/<job>.md` tagged `cc-session-scribe: job`) describing what to
observe, where to write, how to analyze, and how to review.

## Source of truth

- **Design spec:** [`docs/design.md`](../docs/design.md) — read this first. It
  has the full architecture, lifecycle, safety rails, migration plan, and the
  resolved/open design questions.
- **Proven reference implementation:** `~/.claude/scripts/session-scribe/` (the
  user's live dot-claude repo). These are the working, soak-tested M1 scripts
  this plugin ports. Do NOT reinvent them — copy and transform.

## Current status

**Base scaffold only.** Repo structure, license, README, this brief, and the
spec are in place. No plugin code yet. The next work is **Milestone M1a**.

## Milestones (from the spec)

- **M1a — Plugin packaging, NO behavior change.** Port the proven scripts into
  plugin layout with plugin-root-relative paths and a renamed namespace. Scribe
  stays single-job (writes `insight.md`), byte-identical logic. Ship stubs for
  the dream-side agents/skills/commands. Goal: prove the plugin installs and the
  hook fires.
- **M1b — Multi-job scribe.** Make scribe-worker scan `~/.claude/agents/` for
  job-agents, dispatch per-job with `/clear` between jobs, named-section job
  format.
- **M2 — Dream pipeline.** Implement dream-worker + reviewer + reporter, the
  daily cron, per-cycle git branches, and the out-of-band merge gatekeeper.

## M1a porting rules (do this next)

Port each script from `~/.claude/scripts/session-scribe/<f>` by **copy + the two
transforms below**. Copying the proven file and transforming is more reliable
than re-typing; the originals passed a 22h zero-failure soak.

### Transform 1 — plugin-root discovery (lib.sh only)

The plugin's scripts must locate the plugin root from their own path (the
backgrounded dispatcher and the spawned `claude` worker do not reliably inherit
`$CLAUDE_PLUGIN_ROOT`). In `lib.sh`, derive it:

```bash
SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"
```

Then point the two derived defaults at the plugin, not `$HOME/.claude`:

```bash
SS_AGENT_MD="${SS_AGENT_MD:-$SS_PLUGIN_ROOT/agents/scribe-worker.md}"
SS_DISPATCHER="${SS_DISPATCHER:-$SS_PLUGIN_ROOT/scripts/hook-dispatcher.sh}"
```

### Transform 2 — namespace rename (all scripts + agent)

Rename every identifier from the `session-scribe` namespace to
`cc-session-scribe` so the plugin runs isolated from the user's still-live M1
system (no shared state, no cross-observation):

| Old | New |
|---|---|
| `~/.session-scribe.json` | `~/.cc-session-scribe.json` |
| `~/.session-scribe.log` | `~/.cc-session-scribe.log` |
| `~/.session-scribe-locks` | `~/.cc-session-scribe-locks` |
| tmux session `session-scribe` | `cc-session-scribe` |
| `~/.claude/vault/session-scribe` | `~/.claude/vault/cc-session-scribe` |
| `/tmp/session-scribe-dispatch` | `/tmp/cc-session-scribe-dispatch` |
| env `SESSION_SCRIBE_WORKER` | `CC_SESSION_SCRIBE_WORKER` |
| sentinel `SESSION_SCRIBE_BOOTSTRAP_` | `CC_SESSION_SCRIBE_BOOTSTRAP_` |
| agent `name: session-scribe` | `name: scribe-worker` |

Keep the internal `SS_*` variable prefix — it's private to the scripts and
renaming it is churn with no benefit. The env var and sentinel are the ones that
cross process boundaries, so those MUST change consistently.

### Target plugin layout (M1a)

```
.claude-plugin/plugin.json        # manifest
hooks/hooks.json                  # Stop hook → ${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh
scripts/{hook,hook-dispatcher,spawn-worker,update-subagent-id,recycle,lib}.sh
scripts/dream-trigger.sh          # stub
agents/scribe-worker.md           # ported, single-job (writes insight.md)
agents/{dream-worker,reviewer,reporter}.md   # stubs
skills/{job-author,reviewer,reporter}/SKILL.md   # placeholder docs
commands/cc-session-scribe-dream.md   # stub
```

## Critical: do not disturb the running M1 system

The user's live M1 `session-scribe` (under `~/.claude/`) is running and being
soaked. During M1a build + smoke test, **invoke this plugin's scripts manually**
with synthetic payloads against the renamed (isolated) state — do NOT install a
competing live `Stop` hook. The two systems must not run live simultaneously;
they would observe each other's workers. The teardown of the old system is an
explicit, user-confirmed gate in the spec's Migration section — only after that
should the plugin's hook go live.

## Conventions

- **Platform:** macOS, bash 3.2. No GNU-only flags (`find -printf`, `grep
  --max-count`, `flock` binary). The proven scripts already use BSD-safe forms
  and mkdir-based locks — preserve them.
- **Markdown in `docs/`:** include YAML frontmatter (title, created ISO-8601,
  tags, type). `README.md`, `LICENSE`, and this `CLAUDE.md` are conventional
  top-level files and intentionally carry no frontmatter (public GitHub repo).
- **Commits:** Conventional Commits. Never commit without explicit approval.
- **Public repo:** this is MIT-licensed and public. The spec's `Read(~/.claude/**)`
  permission concern (over-broad reads) matters here — it's an M2 issue, flagged
  in the spec, must be scoped before the dream pipeline ships.
