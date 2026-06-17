---
title: Derive the dream dirty-set (drop the units ledger)
created: 2026-06-17T18:47:38+08:00
tags:
  - proposal
  - cc-session-scribe
type: proposal
category: refactor
proposal: "0002"
status: Proposed
branch: proposal/0002-derive-dirty-set
related: []
---

# PROP-0002 — Derive the dream dirty-set (drop the `units` ledger)

## Summary

Stop maintaining the `units` TSV ledger (the dream dirty-set). Instead **derive**
"which units are dirty" from existing state — store-output mtimes versus each
unit's watermark (or a cursor↔watermark comparison) — removing a ledger, its lock
domain, its recycle-prune, and the `units`-touch in the scribe hot path.

## Motivation

The framework keeps three TSV ledgers — `cursors`, `watermarks`, `units` — each
with its own lock and prune. `units` is written on every scribe `wrote` and read
by the dream trigger to find dirty units. Its dirtiness is arguably **derivable**,
so the ledger may be removable: fewer moving parts, one less lock domain, one less
hot-path write.

This is **lower confidence** than PROP-0001 and is recorded for governance, not yet
committed to. `units` does real *aggregation* — it maps many sessions onto one
project/global unit and records *which* project produced a global signal — and
deriving it trades a line-oriented file for a store **directory walk**, with a
BSD/GNU portability cost for the "newer than" comparison. Worth examining; not
worth committing sight-unseen.

## Affected layers

- **framework** — `scripts/recycle.sh` (drop the `units` prune),
  `dream-trigger.sh` (derive the dirty-set), `hook-dispatcher.sh` (drop the
  `units`-touch).
- **spec** — `docs/specs/overview.md` (runtime state), `dream.md`, `scribe.md`
  (`units` references).
- **NOT principles.**

## Before → After

**Before**

```
scribe `wrote` → ss_units_touch → ~/.cc-session-scribe/units (TSV)
dream-trigger reads `units` to find dirty units
recycle prunes `units`
```

**After**

```
no `units` ledger
dream-trigger derives dirty = store-output newer than the unit's watermark
  (or cursor↔watermark comparison)
recycle prunes only `cursors` + locks/temp
```

## Proposed change

**Investigate first — no plan yet.** Decide between (a) derive from store mtimes
(needs a portable newer-than test — `find … -newer <stampfile>`, **not** GNU
`-newermt`) or (b) derive from a `cursor`↔`watermark` comparison. Write a
`docs/plans/` plan only if the approach survives investigation. Explicitly out of
scope for PROP-0001.

## Verification

**VM-verify REQUIRED** if pursued (changes `scripts/` and dream-trigger dirtiness
semantics). The concrete decision is deferred to execution; recorded here as
**Proposed** pending investigation.

## Status log

- 2026-06-17 — **Proposed**. Recorded alongside PROP-0001; not started. Its branch
  `proposal/0002-derive-dirty-set` is created when execution is approved.
