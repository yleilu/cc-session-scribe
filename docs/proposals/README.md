---
title: Proposals — Index
created: 2026-06-17T16:45:00+08:00
tags:
  - proposals
  - cc-session-scribe
  - process
type: index
---

# Proposals

EIP-style change governance for this repo. A **proposal** is the human-approved
unit of change: it carries motivation, a category, a status, and a branch, and
moves through a fixed lifecycle gated entirely by the human (the *Sponsor*). The
proposal records *what we agreed to change and why*; the
[`spec-driven-change`](../../.claude/skills/spec-driven-change/SKILL.md) skill is
the engine that *executes* it.

How to write, execute, and apply proposals lives in the
[`proposal`](../../.claude/skills/proposal/SKILL.md) skill. The canonical
skeleton is [`_template.md`](./_template.md).

## Index

| #    | Title | Category | Status | Branch | Updated |
| ---- | ----- | -------- | ------ | ------ | ------- |
| 0001 | Sentinel-primary, cold-uniform driving | refactor | Proposed | `proposal/0001-driving-simplification` | 2026-06-17 |
| 0002 | Derive the dream dirty-set (drop the units ledger) | refactor | Proposed | `proposal/0002-derive-dirty-set` | 2026-06-17 |

> The next number is `max(existing) + 1`, zero-padded to four digits.

## Categories

| Category   | What it is                               |
| ---------- | ---------------------------------------- |
| `feature`  | New framework/product capability         |
| `refactor` | Restructure with core behavior preserved |
| `doc`      | Documentation-only change                |

## Status lifecycle

```
Draft ─▶ Proposed ─▶ Accepted ─▶ Executing ─▶ Done ─▶ Applied
                 │
                 └─▶ Rejected | Withdrawn | Superseded   (terminal)
```

| Status         | Meaning |
| -------------- | ------- |
| **Draft**      | Agent investigating/drafting; no file committed yet |
| **Proposed**   | File written, branch created; awaiting execution approval |
| **Accepted**   | Sponsor approved execution; cleared to change spec/code |
| **Executing**  | Spec/code being changed on the branch |
| **Done**       | Work complete, verified + reviewed on the branch, not yet merged |
| **Applied**    | Squash-merged to main, branch deleted |
| **Rejected**   | Sponsor declined the proposal |
| **Withdrawn**  | Sponsor abandoned it |
| **Superseded** | Replaced by a later proposal (linked in its `related`) |
