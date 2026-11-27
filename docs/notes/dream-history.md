---
title: Dream Spec History
created: 2026-11-27T16:45:26+08:00
tags:
  - note
  - cc-session-scribe
  - dream
type: note
---

# Dream Spec History

This note holds the status text and the migration history that were in
[[cc-session-scribe/docs/specs/dream|the dream spec]] before its migration to the spec template
on 2026-11-27. The spec keeps only the design. This text is a record. It is not design, and it
can be out of date.

## Status line at the top of the spec

> Status: design = headless `claude -p` (3ST-7, LOCKED + VM-gate-verified 2026-06-23); framework
> **code** migration is the 3ST-7 code follow-up (the code still uses tmux until then).

## From *Scheduler / dispatcher*

> **Schedule honesty:** the `dream-schedule` key is parsed **nowhere yet** — **every** dirty unit
> runs on **every** dream tick; the schedule gate is deferred M3 work (`m3.md` owns it).

## From *The act*

- On the bare `DREAM_RESULT` sentinel: "This **gates** the watermark — it is no longer
  logging-only."
- "crash-safety and advance-only-on-success are strictly better than the old quiescence rule."

## From *Deferred & porting notes*

The spec renamed this section to *Time zone & concurrency* and kept its rules there.

- "The exact bash-3.2 BSD `date -j` due-check formula is a plan-phase porting detail."
