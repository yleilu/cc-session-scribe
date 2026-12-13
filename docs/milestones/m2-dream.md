---
title: M2 — Dream
created: 2026-05-30T22:15:06+08:00
tags:
  - milestone
  - cc-session-scribe
type: milestone
status: done
---

# M2 — Dream

## Goal

The dream pipeline: `scheduled wake → due-check → window since the watermark →
spawn a fresh dream-worker over that window within its allowlist → act`. The framework's
job is scheduling, windowing, spawning within scope, and persisting the worker's own writes
within its granted scope — **no** framework git/worktree/commit/branch/merge and **no**
framework review loop.

## Scope

1. The scheduler/dispatcher (`dream-trigger.sh`, the platform-agnostic cycle
   entry point — per-(unit, job) cadence + `committed_through` success watermark); windowing
   (entries since the watermark); spawning the **fresh** dream-worker (`claude --agent`) over
   the window with its `--add-dir` allowlist — the full allowlist (the `<store>/<project>`
   subtree grant + the unit's project dir, unioned with the unit's `dirs`) is resolvable at
   spawn and **granted at spawn**, in-scope writes auto-approve under `acceptEdits` and the
   driver's only runtime job is to deny an out-of-allowlist prompt — plus the
   `--disallowed-tools Bash` clamp; and "act" = persisting the worker's own writes within its
   granted scope. Any reviewer, review-rounds, or
   git is the **job's own** design (a reviewer is a job's own helper); the user reviews the
   worker's changes **post-hoc via their own git** — the framework neither reviews nor merges.

## Exit criteria

- [x] On the VM: a forced dream cycle — invoke `dream-trigger.sh` directly
  (the platform-agnostic "forced cycle"; launchd is the macOS production scheduler only) —
  runs end to end: due-check, window since the watermark, spawn within `--add-dir` scope, the
  job acts (e.g. writes a report) within its allowlist, and the watermark advances **only on
  success**; a crash leaves the window un-advanced (re-processed next cycle).

## Out of scope

- None.

## Supersedes

- None.

## Specs

- [[cc-session-scribe/docs/specs/dream|specs/dream]]
