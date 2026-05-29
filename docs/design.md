---
title: cc-session-scribe Plugin Design
created: 2026-05-28T21:26:14+08:00
tags:
  - spec
  - dot-claude
  - cc-session-scribe
  - plugin
type: spec
related:
  - "[[dot-claude/docs/superpowers/specs/2026-05-28-session-scribe-design]]"
---

# cc-session-scribe Plugin Design

## Overview

`cc-session-scribe` is a Claude Code plugin that packages a multi-agent observation-and-improvement framework. It evolves the current `session-scribe` (a Stop-hook-driven per-session observer) into a four-agent pipeline where user-authored job-agents drive both observation and follow-up actions.

The pipeline:

1. **scribe-worker** (Sonnet, per observed Claude Code session) — observes transcripts on every Stop hook, runs each user job-agent's analysis, writes per-job log files to a vault.
2. **dream-worker** (Opus, per job-type per cycle) — runs daily and on `/cc-session-scribe:dream`, reads the day's logs for one job, proposes and applies improvements with broad `~/.claude/` write access.
3. **reviewer** — validates dream-worker's proposals against per-job criteria and plugin-wide forbidden rules. Loops with dream-worker up to 5 rounds.
4. **reporter** — writes a structured report after each dream cycle.

Users plug into the framework by writing a job-agent at `~/.claude/agents/<job>.md`. The agent describes the full job recipe (what to observe, where to write, how to analyze, how to review). The plugin's four shipped agents orchestrate; users define jobs.

## Goals

- **Plugin-distributable.** Installs cleanly via Claude Code's plugin system. No manual `settings.json` editing required beyond a one-time `permissions.allow` block.
- **User-extensible.** Adding a new job = writing one agent file in `~/.claude/agents/`. No plugin re-installation, no schema decisions.
- **Manually invocable.** Every job-agent is a regular Claude Code agent that the user can spawn from their own session without going through the framework.
- **Personal-first.** Designed for one user (the author). No multi-version coexistence, no marketplace polish, no migration tools — clean breaks across versions are acceptable.
- **Safety-railed.** Every dream-worker action ends in a git commit. Reviewer enforces forbidden rules. 5-iteration cap prevents runaway loops.

## Non-Goals

- Public marketplace distribution (yet)
- Backwards compatibility with the M1 `session-scribe` install — clean replacement, not migration
- Multi-version plugin coexistence
- Cross-platform support (macOS only, bash 3.2 baseline, homebrew jq/tmux)
- A fully implemented dream pipeline in M1 — agents stubbed, real implementation deferred

## Assumptions (Accepted Risks)

- **Subscription billing** continues to cover interactive `claude --resume` invocations from tmux-spawned processes. This is the same assumption as the M1 session-scribe spec.
- **Task-tool subagents** do not reliably inherit parent permissions. Reviewer/reporter will see prompts unless `permissions.allow` is set in the user's settings. The installation guide must call this out.
- **`--permission-mode bypassPermissions`** continues to allow writes to `~/.claude/` for the dream-worker. Hard circuit-breakers (refusing `rm -rf ~`) remain.
- **Claude Code's plugin hook merging** picks up `hooks/hooks.json` automatically on plugin install/enable.

## Architecture

```
┌────────────────────────────────────────────────────────────────────────────┐
│  Observed Claude Code sessions                                             │
│    Stop hook ──► hook.sh (front-end, <100ms) ──► hook-dispatcher.sh        │
│                                                         │                  │
│                                                         ▼                  │
│                                              scribe-worker (Sonnet)        │
│                                              tmux pane per session         │
│                                              long-lived (12h kill / 7d     │
│                                              prune via recycle.sh)         │
│                                                  │                         │
│  scribe-worker on each dispatch (M1b multi-job): │                         │
│    for each user job-agent in ~/.claude/agents/: │                         │
│      /clear   # reset context per job            │                         │
│      read job-agent + transcript diff            │                         │
│      apply job's "what-to-look-for" + "format"   │                         │
│      write to vault/cc-session-scribe/           │                         │
│        <today>/<job>/<files>.md                  │                         │
│  (M1a behavior: hardcoded single-job, replicates │                         │
│   current session-scribe — see Milestones)       │                         │
│                                                                            │
│  Daily 08:00 Asia/Taipei  OR  /cc-session-scribe:dream                     │
│    dream-trigger.sh                                                        │
│      for each user job-agent:                                              │
│        spawn dream-worker (Opus, tmux pane, bypassPermissions)             │
│          dream-worker loads:                                               │
│            - job-agent's content                                           │
│            - yesterday's logs from vault/cc-session-scribe/                │
│            - cc-session-scribe:reviewer skill                              │
│            - cc-session-scribe:reporter skill                              │
│          dream-worker proposes changes                                     │
│          Task(reviewer) ──► verdict (approve / change / block)             │
│          loop ≤5 iterations                                                │
│          apply approved (git add + git commit per change)                  │
│          Task(reporter) ──► writes report.md                               │
│          exit; tmux window closes                                          │
└────────────────────────────────────────────────────────────────────────────┘
```

### Why tmux-relay for dream-worker

Task-tool subagents do not inherit parent permissions (verified, May 2026: GH issues [#22665, #27661, #28584](https://github.com/anthropics/claude-code/issues/22665)). The only reliable way to grant a session broad write access to `~/.claude/` is to launch it as a top-level `claude` process. tmux gives us a stable place to host that process with visible output and predictable lifecycle.

### Why Task tool for reviewer/reporter (inside dream-worker)

Reviewer reads dream-worker's proposed changes (commit shas on a per-cycle branch) plus the current state of affected files to validate them. Reporter writes only to vault. Both are short-lived, single-purpose, and well-suited to Task tool semantics. The known permission-non-inheritance issue is solved by the user's `permissions.allow` covering `Read(~/.claude/**)` (so reviewer can read source files it's validating proposed edits against) and vault read/write (so reporter can produce its output) — a one-time setup documented in install.

## Components

### `cc-session-scribe` plugin repo structure

```
cc-session-scribe/
├── .claude-plugin/
│   ├── plugin.json
│   └── marketplace.json                    # optional, for later publication
├── hooks/
│   └── hooks.json                          # registers Stop hook → scripts/hook.sh
├── agents/
│   ├── scribe-worker.md                    # Sonnet; job-aware
│   ├── dream-worker.md                     # Opus; M1 stub, M2 implementation
│   ├── reviewer.md                         # M1 stub
│   └── reporter.md                         # M1 stub
├── skills/
│   ├── job-author/
│   │   └── SKILL.md                        # how to write a job-agent + examples
│   ├── reviewer/
│   │   └── SKILL.md                        # forbidden rules inline + review process
│   └── reporter/
│       └── SKILL.md                        # report format spec
├── scripts/
│   ├── hook.sh                             # Stop-hook front-end
│   ├── hook-dispatcher.sh                  # backgrounded dispatcher
│   ├── spawn-worker.sh                     # tmux new-window + claude
│   ├── update-subagent-id.sh               # atomic registry helper
│   ├── lib.sh                              # shared helpers
│   ├── recycle.sh                          # manual cleanup
│   └── dream-trigger.sh                    # M1 stub; called by cron and /cc-session-scribe:dream
├── commands/
│   └── cc-session-scribe-dream.md          # /cc-session-scribe:dream slash command
├── examples/
│   └── jobs/
│       ├── insight.md                      # reference job-agent
│       └── doc-update.md                   # second reference job-agent
├── README.md                               # install + first-run + permissions.allow
└── docs/
    ├── architecture.md                     # mirrors this spec
    └── job-spec-conventions.md             # how the four-section job-agent works
```

All scripts reference `${CLAUDE_PLUGIN_ROOT}` for self-relative paths.

### User-side runtime state (M1)

```
~/.claude/agents/<job-name>.md              # user's job-agents
~/.claude/skills/<skill>/SKILL.md           # optional skills referenced by job-agents

~/.cc-session-scribe.json                   # registry (per session: subagent_session_id,
                                            #   cursor, last_event_ts, project, window_name)
~/.cc-session-scribe.log                    # append-only event log
~/.cc-session-scribe-locks/<session-id>     # per-session mkdir locks
/tmp/cc-session-scribe-dispatch.*.txt       # ephemeral per-dispatch payloads

~/.claude/vault/cc-session-scribe/
  <YYYY-MM-DD>/<job-name>/
    *.md                                    # job-agent-defined log files
    report.md                               # dream-cycle report (one per cycle)
```

### Plugin manifest (`.claude-plugin/plugin.json`)

```json
{
  "name": "cc-session-scribe",
  "description": "Multi-agent observation-and-improvement framework. Stop-hook scribe + daily dream pipeline driven by user-authored job-agents.",
  "version": "0.1.0",
  "author": { "name": "Lei", "email": "l@tristone.io" },
  "license": "UNLICENSED",
  "homepage": "https://github.com/<TBD>/cc-session-scribe",
  "repository": "https://github.com/<TBD>/cc-session-scribe",
  "keywords": ["observability", "workflow", "automation", "claude-code-plugin"]
}
```

### Hook config (`hooks/hooks.json`)

```json
{
  "hooks": {
    "Stop": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "\"${CLAUDE_PLUGIN_ROOT}/scripts/hook.sh\"",
            "async": false
          }
        ]
      }
    ]
  }
}
```

### Job-agent contract

A user writes a regular Claude Code agent file at `~/.claude/agents/<job-name>.md`. The framework recognizes job-agents by frontmatter tag (Open Question 1 resolution):

```yaml
---
name: insight
description: ...
model: claude-sonnet-4-6
cc-session-scribe: job       # ← framework recognition tag
tools: [Read, Edit, Write, Bash, Glob, Grep]
---
```

The body uses four required named sections (Open Question 2 resolution):

- `## What to look for` — scribe-phase signal definition
- `## Output format` — paths under `vault/cc-session-scribe/<date>/<job>/` and per-file structure
- `## Analyze` — dream-phase processing rules
- `## Review criteria` — reviewer's pass/fail conditions

`cc-session-scribe:job-author` skill enforces this template, ships an example, and is auto-loaded when a job-agent runs (the agent's body references the skill).

M1b ships two reference job-agents in `examples/jobs/` (insight.md, doc-update.md) that establish the pattern; users copy-and-modify.

### Permissions setup (one-time on plugin install)

The README directs the user to add this to `~/.claude/settings.json`:

```json
{
  "permissions": {
    "allow": [
      "Read(//Users/<user>/.claude/**)",
      "Read(//Users/<user>/.claude/vault/cc-session-scribe/**)",
      "Write(//Users/<user>/.claude/vault/cc-session-scribe/**)",
      "Edit(//Users/<user>/.claude/vault/cc-session-scribe/**)",
      "Bash(git add *)",
      "Bash(git commit *)",
      "Bash(git branch *)",
      "Bash(git checkout *)",
      "Bash(git merge --ff-only *)"
    ]
  }
}
```

Without this, Task-tool subagents (reviewer, reporter) will prompt on every tool call and the dream cycle stalls.

**`Read(//Users/<user>/.claude/**)`** is required so reviewer can read files that dream-worker proposes to edit (it inspects current content vs. proposed edits). The reviewer skill's forbidden rules prevent dream-worker from WRITING to many of these paths.

**Caveat on `Read(~/.claude/**)` scope**: this grants ambient read access to all subagents (reviewer, reporter, and any future Task subagent dream-worker dispatches) over the entire `.claude` directory. That includes `.credentials`, `mcp.json` (with API tokens), other plugins' state, etc. For a personal-use plugin with one user, accepted. For wider distribution, the allowlist must scope narrower or include explicit deny rules for sensitive paths (`Deny(//Users/<user>/.claude/.credentials/**)` etc.). M2 design must address this if the plugin moves toward marketplace publication.

Dream-worker itself runs with `--permission-mode bypassPermissions` so it can edit `~/.claude/` freely.

## Lifecycle

### Scribe phase (every Stop hook fires)

Identical front-end to the M1 `session-scribe` design — see `2026-05-28-session-scribe-design.md` for full data flow.

**M1a behavior** (single-job, hardcoded):

```pseudocode
on dispatch:
  ensure vault/cc-session-scribe/<today>/insight/ exists
  apply hardcoded analysis (replicates current session-scribe behavior)
  write/append insight.md
```

**M1b behavior** (multi-job, job-agent driven):

```pseudocode
on dispatch:
  for each user job-agent in ~/.claude/agents/ tagged "cc-session-scribe: job":
    /clear   # reset scribe-worker context per Open Question 3 resolution
    load job-agent (named-sections format per Open Question 2 resolution)
    ensure vault/cc-session-scribe/<today>/<job>/ exists
    apply job-agent's "What to look for" section against the diff
    write/append per job-agent's "Output format" section
```

Below-threshold turns still skip with no per-job processing (cheap path). The threshold gate sits in front of both behaviors.

### Dream phase (08:00 + `/cc-session-scribe:dream`)

```pseudocode
dream-trigger.sh:
  yesterday = (date - 1d)  # configurable for /cc-session-scribe:dream invocations
  for each job-agent at ~/.claude/agents/*.md:
    if no logs at vault/cc-session-scribe/<yesterday>/<job>/:
      log "skipped <job>: no logs"
      continue
    tmux new-window -t cc-session-scribe -n "dream/<job>" \
      'claude --permission-mode bypassPermissions \
              --model claude-opus-4-7 \
              --append-system-prompt "you are dream-worker for job <job>;
                                       load ${CLAUDE_PLUGIN_ROOT}/agents/dream-worker.md;
                                       load skill cc-session-scribe:reviewer;
                                       load skill cc-session-scribe:reporter;
                                       load ~/.claude/agents/<job>.md;
                                       process yesterday's logs"'
    # dream-worker takes over from here, runs its review loop, exits.
```

Dream-worker behavior (M2 implementation; M1 stub):

```pseudocode
read job-agent
read all logs in vault/cc-session-scribe/<yesterday>/<job>/
create branch: cc-session-scribe/dream/<YYYY-MM-DD>/<job>
checkout the new branch
loop iteration 1..5:
  propose changes per job-agent's "analyze + propose" instructions
  for each change:
    apply edit to working tree
    git add + git commit -m "<descriptive message> [iter=<n>]"
  Task(reviewer, {proposals: list of commit shas, job-agent's review criteria,
                  cc-session-scribe:reviewer skill rules})
  if reviewer approves:
    checkout main
    fast-forward main to dream branch HEAD
    delete dream branch
    break
  if reviewer requests changes:
    apply requested fixes as additional commits on dream branch
    next iteration
  if reviewer blocks or iteration 5 reached:
    leave dream branch in place (un-merged) for human inspection
    checkout main (no changes applied)
    note branch name in report
    break
Task(reporter, {cycle summary, branch name if un-merged, commit shas if merged,
                token usage, status})
exit
```

**Rationale (vs. the prior staged-in-working-tree model)**: per-cycle branches give clean transactionality. Mid-cycle crash leaves an orphan branch the user can inspect or `git branch -D`. Reviewer-blocked cycles preserve the work for human review without polluting main. Approved cycles fast-forward atomically.

### Recycle (manual, M1)

Same as current `session-scribe`: `recycle.sh` walks the registry, kills tmux windows for sessions idle ≥12h, prunes registry entries idle ≥7d, sweeps `/tmp/cc-session-scribe-dispatch.*`. Launchd plist deferred to M2.

## Reporter Output Format

Each dream cycle ends with `vault/cc-session-scribe/<date>/<job>/report.md`:

```yaml
---
title: Dream Report — <job> <date>
created: <ISO 8601>
tags:
  - report
  - cc-session-scribe
  - <job>
type: note
status: applied | skipped | blocked | escalated
job: <job-name>
date: <YYYY-MM-DD>
iterations: <1..5>
duration_seconds: <int>
input_tokens: <int>
output_tokens: <int>
rules_version: <reviewer skill's version stamp>
merge_commit: <sha or null>
dream_branch: <branch name if not merged, else null>
proposed_paths:                              # for cross-cycle drift detection
  - path: <file>
    status: applied | blocked | deferred
    reason: <if blocked or deferred>
recurring_blocked:                           # populated by reporter from prior reports
  - path: <file>
    days_blocked: <int>
    first_seen: <YYYY-MM-DD>
---

## Summary

<one-paragraph what-happened>

## Changes Applied

- `path/to/file:line` — <one-line description> (commit `<sha>`)

## Changes Proposed but Blocked

- `path/to/file` — <reason reviewer blocked it>

## Open Questions for Human

- ...

## Reviewer Notes

<inline review feedback that didn't fit elsewhere>
```

The reporter skill specifies this format; reporter agent fills it in.

The `proposed_paths` and `recurring_blocked` fields are machine-readable so a future dream cycle can detect "this same proposal has been blocked for 5+ days running, escalate to human via Open Questions" without re-parsing prose. Reporter scans last 7 days of reports to populate `recurring_blocked`.

## Migration

Per user decision: **clean break from M1 `session-scribe`.**

### Migration timing — gated on 24h soak

The current M1 `session-scribe` is running in production for the user. **Migration MUST NOT start** until:

1. The 24h soak completes
2. Soak results are reviewed (sample of insight.md outputs deemed acceptable)
3. The user explicitly confirms migration go-ahead

This avoids replacing a working system with an unproven one mid-soak.

### Migration steps

> ⚠️ **Run from a non-observed session.** The migration must be executed from a Claude Code session that is itself NOT being observed by the running M1 watcher. Two options: (a) start a fresh session in a cwd outside `~/.claude/.claude` so the M1 watcher doesn't fire for it, or (b) temporarily disable the Stop hook on this session via `claude --no-hooks` (if supported) or by manually editing settings.json. Skipping this step strands the migrating session's last turns in neither system.

```bash
# Stop the current M1 system
tmux kill-session -t session-scribe

# Remove old runtime state
rm -rf ~/.session-scribe.json ~/.session-scribe.log ~/.session-scribe-locks/
rm -rf ~/.claude/vault/session-scribe/   # M1 vault path; distinct from plugin's

# Clean up orphan dispatch files from old pipeline before they confuse anyone
find /tmp -maxdepth 1 -name 'session-scribe-dispatch.*' -delete 2>/dev/null

# Disable old Stop hook in settings.json — CAVEAT below
jq 'del(.hooks.Stop)' ~/.claude/settings.json | sponge ~/.claude/settings.json
```

**CAVEAT on `del(.hooks.Stop)`**: this strips ALL Stop hooks, not just the session-scribe one. The user currently has only the session-scribe Stop hook, so this works for this migration. For the general case (any user with other Stop hooks), a finer-grained edit is required: filter the array to keep entries whose `command` doesn't reference `session-scribe`. The migration script should detect this and warn.

### Install the plugin

```bash
# Exact mechanism depends on Open Question 4
claude plugins install <git-url-or-path-to-cc-session-scribe>
```

`hooks/hooks.json` registers the new Stop hook automatically.

### Permissions setup

See "Permissions setup" component section. One-time addition to `~/.claude/settings.json`.

### Verify

```bash
# Stop hook now resolves to the plugin's hook.sh
jq '.hooks.Stop' ~/.claude/settings.json

# Plugin tmux session can be created (will be on first dispatch)
ls ~/.claude/plugins/cache/**/cc-session-scribe 2>/dev/null

# Make some Claude Code turns; check log
tail -f ~/.cc-session-scribe.log
```

The plugin's `vault/cc-session-scribe/` path is intentionally distinct from M1's `vault/session-scribe/` so historical M1 outputs (if archived elsewhere) don't collide.

## Milestones

The original M1 bundled "plugin packaging" with "make scribe job-aware". Code review correctly flagged that the second piece is the biggest single item and hides multiple open questions. Splitting:

### M1a — Plugin packaging (no behavior change)

Proves the plugin install + Stop hook merging + permissions model works. Scribe-worker is unchanged from current `session-scribe` behavior: hardcoded to write a single `insight.md` file.

- Plugin manifest + repo scaffold
- `hooks/hooks.json` registers Stop hook
- `scripts/{hook,hook-dispatcher,spawn-worker,update-subagent-id,recycle,lib}.sh` — same shape as M1 `session-scribe`, rewritten to use `${CLAUDE_PLUGIN_ROOT}` and the new state-file names
- `agents/scribe-worker.md` — **hardcoded single-job behavior** (writes one insight.md, identical to current session-scribe agent output)
- `agents/dream-worker.md`, `reviewer.md`, `reporter.md` — stubs (correct frontmatter, prompt explains role, no implementation)
- `skills/job-author/SKILL.md`, `reviewer/SKILL.md`, `reporter/SKILL.md` — placeholder docs
- `commands/cc-session-scribe-dream.md` — stub
- `scripts/dream-trigger.sh` — stub
- `README.md` with install + permissions.allow + first-run

**M1a outcome**: plugin installable, scribe writes insight.md exactly like current session-scribe but lives inside a plugin. Validates the install/uninstall/hook-merging mechanics. Does NOT yet support user-defined jobs.

### M1b — Multi-job scribe awareness

Rewrites scribe-worker to scan `~/.claude/agents/` for job-agents and dispatch per-job analysis. Settles Open Questions 1, 2, 3 (or their final answers) with concrete decisions:

- Job-agent identification via frontmatter tag (`cc-session-scribe: job` — see Open Question 1)
- Job-agent body uses **named sections** (see Open Question 2 — reviewer flagged free-form as a footgun)
- Scribe-worker invokes `/clear` between jobs within a dispatch (see Open Question 3 — implementing option (b) now per reviewer feedback)
- `examples/jobs/insight.md` + `examples/jobs/doc-update.md` ship as reference job-agents

**M1b outcome**: plugin supports arbitrary user job-agents end-to-end through the scribe phase.

### M2 — Dream pipeline implementation

- dream-worker real propose+review+apply+report loop
- reviewer's real review logic with forbidden rules
- reporter's real writing logic
- launchd plist for daily 08:00 cron
- Per-cycle git branch + fast-forward apply (see Edge Cases — replaces the M1 sketch)
- Reviewer rule-version-hash mechanism (see Safety section)
- Concurrent-job file coordination (see Safety section)
- 2-mode design (vault-only vs framework-edit per job)
- `/cc-session-scribe:dream-rollback` command

### Out of M2 (later)

- Long-running worker context invalidation on plugin update
- Cross-session reasoning
- Public marketplace release

## Safety Rails (dream pipeline)

These mechanisms specifically constrain dream-worker's `bypassPermissions` blast radius. M1 stubs do not need them; M2 implementation MUST.

### Self-modification deny rule

Reviewer's forbidden rules hard-deny edits to:

- `${CLAUDE_PLUGIN_ROOT}/**` — the plugin's own files
- `~/.claude/plugins/**` — all plugin directories, not just this one
- `~/.cc-session-scribe.*` — runtime state and locks
- `~/.claude/settings.json` — the user's hook config

dream-worker has the capability (via `bypassPermissions`) to write these. The constraint is enforced at the review step: reviewer scans proposed file paths against this deny list and blocks the entire iteration if any proposal touches a forbidden path. This keeps the rule in one machine-readable place (the reviewer skill) rather than relying on dream-worker's prompt to remember not to.

### Reviewer rule-version hash

The reviewer skill carries a version stamp (e.g., `rules_version: "2026-05-28-v1"` in its frontmatter). Reviewer's verdict MUST include this hash. dream-worker refuses to commit if the verdict's `rules_version` is missing or older than the skill's current version. Prevents stale-rule bypass when the skill is updated mid-cycle, and makes it explicit when a rule update should invalidate in-flight cycles.

**Enforcement gap (acknowledged)**: this check runs *inside* dream-worker itself (prompt-level self-policing). A misbehaving or prompt-injected dream-worker could skip the verdict check entirely and merge anyway, since `bypassPermissions` grants it the capability. For personal-use M2, accepted. **For robust enforcement, M2 design must move the merge step out of dream-worker into an out-of-band gatekeeper** (e.g., `dream-trigger.sh` reads the reviewer's verdict file, validates the `rules_version` hash, and performs the `git merge --ff-only` itself — leaving dream-worker without merge capability). This requires shifting permissions: dream-worker no longer has `Bash(git merge *)`; the gatekeeper does.

### Concurrent dream-worker file coordination

See Edge Cases — recommend sequenced dispatch (option α) for M2 initial. If that's painful, switch to a claim-file mechanism (option β).

### Cost budget (advisory, not enforced in M2)

A single dream cycle is Opus + multi-iteration + two Task subagents per iteration. Over a day of logs for one job, plausible budget is 20K-100K input tokens per cycle. With ~5 jobs per day on subscription, this is sustainable but not free; on API billing it would be ~$2-10/day. Reporter records actual usage per cycle (see Reporter Output Format) so accumulated cost is visible. No hard cap in M2 — add later if drift observed.

### Rollback contract

`/cc-session-scribe:dream-rollback <YYYY-MM-DD> <job>` (M2 command):

- Identifies the merge commit on main matching that dream cycle
- `git revert` the merge as a new commit
- Notes the rollback in the next dream cycle's input ("the user reverted yesterday's <job> cycle, factor this into today's proposals")

User will need this within the first week of M2 use. Required, not optional.

## Edge Cases & Open Questions

### Open Question 1: Job-agent identification convention — RESOLVED: frontmatter tag (option a)

Three candidates were considered:

- **(a) Frontmatter tag.** `cc-session-scribe: job` in the agent's frontmatter. Explicit, machine-readable.
- **(b) Naming convention.** All agents in `~/.claude/agents/scribe/` (a subdirectory) are job-agents.
- **(c) Skill reference.** Any agent body that mentions `cc-session-scribe:job-author` skill is a job-agent.

**Resolution**: (a). Cheapest to parse, no namespace clash, no implicit magic. The job-agent's body also references the `cc-session-scribe:job-author` skill for runtime conventions, but the identification gate is the frontmatter tag.

### Open Question 2: Job-agent body section structure — RESOLVED: named sections (option a)

Reviewer flagged the original "free-form prose" recommendation as a footgun: scribe-worker has no parsing logic, so it would interpret prose non-deterministically and risk cross-contaminating roles (e.g., filtering scribe-phase output on review criteria, silently dropping signal that reviewer needed). Two reference jobs work; three break.

**Resolution**: job-agent body uses named markdown sections, parsed by heading:

```markdown
## What to look for
<scribe-phase signal definition — informs transcript analysis>

## Output format
<paths under vault/cc-session-scribe/<date>/<job>/ and per-file structure>

## Analyze
<dream-phase processing rules — how to turn logs into proposals>

## Review criteria
<reviewer's pass/fail conditions, acceptable-change boundaries>
```

The `cc-session-scribe:job-author` skill enforces this template and ships an example. Missing sections cause an explicit error rather than silent misbehavior.

### Open Question 3: scribe-worker context growth across many jobs — RESOLVED: `/clear` between jobs (option b)

Reviewer flagged the original "single conversation, defer-and-revisit" recommendation as a known footgun. Cross-job contamination (job-2's analysis influenced by job-1's signal definitions) plus context growth are both real even at 3 jobs, not 5+.

**Resolution**: scribe-worker invokes `/clear` (or the equivalent context-reset) between job-agents within a single dispatch.

```
on dispatch:
  for each job-agent:
    /clear
    load job-agent (named sections)
    analyze diff under "what to look for"
    write output per "output format"
```

Each job gets a fresh context window. The transcript diff is small enough (~2KB cap) that re-loading per job is cheap. Implementation in M1b.

### Open Question 4: Plugin install / publish path

The plugin repo location and how it gets installed is currently TBD:

- Local plugin install from a path?
- Git URL?
- Personal marketplace?

For M1, recommend **git URL install** from a private/personal repo (e.g., `https://github.com/<user>/cc-session-scribe.git`). Marketplace can come later.

### Open Question 5: Partial scribe data on dream cycle

If a scribe-worker crashed mid-day and was revived, the day's logs for that session may be partial. Dream-worker reads "all logs for yesterday" without distinguishing complete from partial.

Options:

- **(a)** Dream-worker ignores the issue. Partial data is just less data.
- **(b)** Scribe-worker tags each log file with a `complete: bool` marker at end-of-day. Dream-worker skips incomplete files with a note in the report.
- **(c)** Scribe-worker only finalizes log files at end-of-day (`23:59 cron task`), keeping them in a `.partial.md` state until then.

Recommend **(a)** for M2. Cost of (b)/(c) is high relative to the value of "perfect" data. Real test: see if dream-worker's outputs degrade on partial days during M2.

### Open Question 6: Job-agent deletion

If user removes `~/.claude/agents/foo.md`, what happens to historical `vault/cc-session-scribe/<date>/foo/`?

Options:

- **(a)** Vault outputs persist forever. Dream-worker stops processing because there's no live job-agent.
- **(b)** scribe-worker detects missing job-agent on next dispatch and archives the vault subdirectory to `vault/cc-session-scribe/.archived/<date>/foo/`.
- **(c)** User cleans up manually.

Recommend **(c)** for M1/M2. Simplest. The vault grows; user can `rm -rf` directories no longer relevant. M2 may add an archive helper if it becomes annoying.

### Edge Case: dream-worker crashes mid-cycle

Window dies on the dream branch. Main is untouched. The orphan branch (`cc-session-scribe/dream/<date>/<job>`) is visible via `git branch`. User can `git branch -D` to discard or check out to inspect. No partial-apply pollution of main is possible.

### Edge Case: dream-worker tries to modify the plugin itself

Reviewer's forbidden rules MUST hard-deny edits to `${CLAUDE_PLUGIN_ROOT}/**` and any path that resolves to a `cc-session-scribe/` plugin directory (e.g., `~/.claude/plugins/cache/**/cc-session-scribe/**`). Without this, dream-worker has `bypassPermissions` + write access and could silently modify its own scripts or agents. The deny rule is encoded in the reviewer skill, not in the dream-worker prompt — keeping the enforcement at the review step.

### Edge Case: Two dream-workers for different jobs editing the same file

Both run in parallel tmux windows on the daily cycle. If `~/.claude/skills/foo/SKILL.md` is touched by both job A's dream-worker and job B's dream-worker, the second write wins. With `bypassPermissions` and no coordination, this is silent data loss.

**M2 coordination mechanism (TBD between two candidates):**

- **(α) Sequenced dispatch**: `dream-trigger.sh` runs jobs serially, not in parallel. Simplest. Total wall time = sum of all jobs.
- **(β) Per-cycle file claim**: each dream-worker, before its first edit, scans proposals and writes intended-edit paths to `~/.cc-session-scribe-dream-claims.json` (mkdir-locked). If another worker has claimed the same path, the second worker defers that file to next cycle.

Recommend **(α)** for M2 initial — simpler, deterministic, no claim-file infrastructure. Revisit if cycle wall time becomes painful.

### Edge Case: User edits a job-agent while scribe-worker is running

scribe-worker reads the job-agent at each dispatch, so edits propagate naturally on the next dispatch. No invalidation needed.

For dream-worker (which loads job-agent at cycle start), a mid-cycle edit is unseen. Acceptable — dream cycles are short relative to user edit cadence.

### Edge Case: Two job-agents writing to the same file

Job-agent A writes `vault/cc-session-scribe/<date>/A/notes.md`. Job-agent B writes `vault/cc-session-scribe/<date>/B/notes.md`. Different paths, no conflict by design — each job has its own subdirectory.

Within one job, multiple files are the job-agent's responsibility to namespace correctly.

## Future Work

- **M2 dream pipeline implementation** — dream-worker propose+review+apply+report loop, reviewer with full rule set, reporter producing real reports
- **launchd recycler + dream cron** — automate 12h kill, 7d prune, 08:00 dream
- **2-mode design** — per-job `dream_mode` selects vault-only Task subagent vs framework-edit tmux pane
- **Public marketplace** — polish, license, distribute
- **Multi-user / team patterns** — shared vault paths, role-based permissions
- **Cross-session reasoning** — `session-scribe` is bounded to one observed session today; dream-worker is per-job not per-session, but could in principle cross-correlate sessions
