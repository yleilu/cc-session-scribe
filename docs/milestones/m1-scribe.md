---
title: M1 — Scribe (multi-job)
created: 2026-05-30T22:15:06+08:00
tags:
  - milestone
  - cc-session-scribe
type: milestone
status: done
---

# M1 — Scribe (multi-job)

## Goal

The scribe pipeline end-to-end for **multiple** jobs: `hook → gate → bash
discovers job specs → routes the diff to N warm per-job sessions (each a claude --agent
warm session, resumed across turns) → each writes its file, isolated`. Ports the proven
session-scribe worker-driving (`send-keys` the diff into a resumable session) into the
plugin's multi-job model — going multi-job directly, no single-job intermediate.

## Scope

1. Diff computation (cursor); the message-count gate; job discovery
   (identification tag); single-file and folder job layouts; scribe-side frontmatter API
   (cadence — `model` is the agent's native field, not a framework key); spawning
   `claude --agent <worker>` (loads the registered agent) and
   resuming it across turns by send-keys'ing the phase + diff into the warm tmux window; the
   `cursors` TSV + deterministic tmux window naming ([[cc-session-scribe/docs/specs/scribe|the
   window name]] — `<worker>-<first 8 hex chars of the session UUID>` (worker = `<job>`
   single-mode / `<job>--scribe` multi-mode), matched whole; the live
   tmux server is the worker map — no stored registry) + lifecycle reap (idle kill / prune);
   `job-verify` gate (skip/refuse invalid jobs, incl. the no-`Bash`-worker rule); per-job
   isolation.

## Exit criteria

- [x] On the VM: 2+ jobs each write their own file from a single dispatch;
  each job's session **resumes warm** across turns (fast, not a cold boot); trivial turns
  are skipped by the gate; jobs don't observe or interfere with each other; a deliberately
  invalid job is skipped with a logged reason; an idle session is reaped. Plus the riskiest
  permission code: (a) an out-of-allowlist write is **denied by the driver** (the only
  runtime permission job is to deny an off-script prompt) and the worker does **not** stall;
  (b) the `--disallowed-tools Bash` clamp holds even when the agent file's `tools:` lists
  Bash, and only `allow-bash: true` lifts it; (c) an in-allowlist `dirs` location (granted
  at spawn via `--add-dir`) is writable under `acceptEdits` (no prompt). Exercising (a)
  requires a scribe-phase `dirs` (or a synthetic-payload test) so M1 actually drives the
  allowlist deny path.

## Out of scope

- None.

## Supersedes

- None.

## Specs

- [[cc-session-scribe/docs/specs/scribe|specs/scribe]]
