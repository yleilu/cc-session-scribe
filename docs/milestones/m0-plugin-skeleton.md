---
title: M0 — Plugin skeleton & hook wiring
created: 2026-05-30T22:15:06+08:00
tags:
  - milestone
  - cc-session-scribe
type: milestone
status: done
---

# M0 — Plugin skeleton & hook wiring

## Goal

The plugin installs, the Stop hook fires, and the bash glue skeleton runs (no
real work yet). Proves install + trigger + enable/disable.

## Scope

1. Plugin manifest; `hooks/hooks.json`; the bash front-end skeleton (trigger →
   no-op gate → heartbeat log); install/verify steps.

## Exit criteria

- [x] On the VM: enabling the plugin makes the Stop hook fire on a session
  and write a heartbeat to the log; disabling stops it.

## Out of scope

- None.

## Supersedes

- None.

## Specs

- [[cc-session-scribe/docs/specs/overview|specs/overview]]
