---
title: cc-session-scribe Spec — Scribe
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - scribe
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/core-constraints]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
---

# Spec — Scribe

> Status: `draft`. The **scribe-phase mechanism**. The job-agent contract (identification,
> layouts, frontmatter, spawn clamps, write-scope, safety) lives in
> [[cc-session-scribe/docs/specs/job-agent|job-agent]]; the flow in
> [[cc-session-scribe/docs/core|core]]; constraints in
> [[cc-session-scribe/docs/core-constraints|the charter]]. This doc does **not** restate
> them — only what's unique to the scribe phase.

## Summary

`hook → gate → per-job warm interactive worker → store`. On each Stop hook of an observed
Claude Code session, a fast bash front-end computes the transcript **diff**, applies the
**gate**, and for each due job drives a **warm, interactive `claude --agent` worker**
(tmux + `send-keys`) that writes the job's output. Spawn flags + clamps are per the job-agent
spawn mechanism; this spec adds the front-end, diff/gate, warm-session lifecycle, and the
output (the framework imposes no file layout — see Output).

## Trigger & front-end

- Stop hook → `hook.sh` — fast (<100 ms), returns immediately, hands off to a backgrounded
  `hook-dispatcher.sh` (ported from the proven M1 scribe).
- **Self-exclusion (first line):** workers are spawned with `CC_SESSION_SCRIBE_WORKER=1`;
  `hook.sh` exits early if that marker is set, so the framework's own sessions aren't
  observed (no feedback loop). Confirmed safe because Task subagents fire `SubagentStop`,
  not `Stop` (see job-agent V-notes / the M6 spike).

## Diff & gate

- **Cursor:** the `cursors` file holds a per-`(session, job)` transcript cursor. Each dispatch
  reads the new content since the cursor (≤ ~2 KB cap), then advances it.
- **Gate:** per-job `scribe-cadence` (default `5msg`; grammar + cost stance in job-agent).
  Below threshold → skip (cheap, no worker touched). The diff is computed **once per
  dispatch** and routed to each due job — jobs never re-read the transcript.

## Per-(session × job) warm workers

- **Keying:** one warm worker per **(observed-session, job)** pair — scribe is **always
  per-session** (no cross-session bleed in observation); it is **scope-free** (`scope` only
  affects the dream phase). *Cost note:* the load is bounded by the user's working rate, not
  N·M — a human drives one session at a time; idle sessions fire no Stop (and the gate skips
  near-empty turns), so most pairs cost nothing per turn.
- **Output partition is fixed:** the worker's default write target is the **store** partition
  `<store>/<job>/<project>/<session>/` (bash knows both). This finest grain lets dream later
  read whatever subtree it needs — `<store>/<job>/<project>/` per-project, or `<store>/<job>/`
  (all projects) for a `scope: global` job — with no scope decision at scribe time. The worker
  names files within (no framework layout).
  A job may instead write its project tree or a declared `dirs` location — its contract's call
  (job-agent → Write-scope).
- **Spawn / resume:** first qualifying signal spawns the job's scribe worker as an
  **interactive `claude --agent`** in the `cc-session-scribe` tmux session (one window per
  pair, **named deterministically** `<job>-<session-hash>`), scoped with the default dirs (the
  store partition `<store>/<job>/<project>/<session>/` + the session's project dir),
  `--disallowed-tools "Bash"`, and the marker env (all per the job-agent spawn mechanism).
  Subsequent turns find that warm window **by its deterministic name** and `send-keys` the diff
  (cache-hot) — so each turn sends only the small diff, and **no worker→window map is stored**
  (the live tmux server is the map).
- **State** (`~/.cc-session-scribe/cursors`, TSV): one line per `(session, job)` → `cursor` +
  `last-run-ts` — the only persisted scribe state. `project` is re-derived from cwd each
  dispatch; the worker's window is found by deterministic name; job definitions are re-scanned.
  Atomic line rewrites under per-key `mkdir` locks (`~/.cc-session-scribe/locks/`) —
  BSD/bash-3.2 safe.
- **Driving (shared by dream):** the dispatcher `send-keys` the phase + diff into the
  session and watches the pane. On an **out-of-default write prompt** it consults the job's
  **allowlist** (default dirs ∪ the unioned `dirs`): if the target is allowed it `send-keys`
  `/add-dir <target>` then approves (granting on-demand); otherwise it **denies** — so the
  worker never stalls and write-scope still holds (job-agent → *Granting via the interactive
  relay*). It must distinguish the permission dialog from the ready prompt (cf. the
  trust-dialog gotcha in `.claude/CLAUDE.md`).
- **Lifecycle:** `recycle.sh` kills windows idle ≥ 12 h, prunes cursor lines idle ≥ 7 d,
  sweeps stale temp/locks. Reaping is safe — the next qualifying signal re-spawns cold and
  resumes from the cursor.

## Output (feeds the dream phase)

The worker writes/append its file(s) per its scribe workflow, by default under its grain
dir in the **store** `<store>/<job>/<project>/<session>/` (or the project / a declared `dirs`
location, per the contract) — **the framework imposes no layout**; daily, hourly, or one
append file is the job's choice. The framework never parses the output format, and is
**location-agnostic** (it tracks dirtiness via routing + the watermark, not the bytes). For
the dream phase to process **incrementally**, the *job* should make its output windowable by time
(e.g. timestamped entries, or time-named files); the framework only tracks a
`committed_through` watermark (last-success time) and hands it to the dream-worker, which
windows by the job's own layout (see [[cc-session-scribe/docs/specs/dream|dream]]).

## Porting notes (M1)

- **Pane-state disambiguation** — telling a permission dialog from the ready prompt (and the
  worker-ready cue) is **solved in the proven M1 scripts** (the `(-- INSERT --|❯ )` ready
  pattern + the trust-dialog false-match gotcha noted in `.claude/CLAUDE.md`). The mechanism
  is settled; only the literal match strings get transcribed when the driver is ported.
