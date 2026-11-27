---
title: Overview Spec History
created: 2026-11-27T16:44:38+08:00
tags:
  - note
  - cc-session-scribe
  - history
type: note
---

# Overview Spec History

This note keeps the status text and the migration history that the spec migration of
2026-11-27 removed from [[cc-session-scribe/docs/specs/overview|the overview spec]]. A spec holds
design only. This note is a record, not a design. The text below is the old text, as it was.

## Status header

> Status: `live`. The plugin is **built and went live on the dev Mac** (the contract-owns-layout
> migration was executed 2026-06-10); M0–M2 are done, M3 is in progress.

## Build status (3ST-7)

> **Build status (3ST-7).** The headless transport described here is the **design** (truth
> priority: spec > code). The shipped framework **code still uses the interactive-tmux
> transport**; the code migration is the **3ST-7 follow-up proposal**. Where this doc describes
> spawning/driving, read it as the normative design with **code migration pending**.

This note became stale when the 3ST-8 code migration made the framework headless.

## Phrases of migration history

The migration removed or changed these phrases in the spec body. The spec keeps the rule that
each phrase implies.

| Section | Old phrase | Rule in the spec now |
|---|---|---|
| *Install & enable* | "deferred to distribution (no remote yet)" | git-URL specifics are deferred to distribution |
| *Runtime state & paths* | "Progress now lives in" | Progress lives in three TSV files |
| *Runtime state & paths* | "isolated from the user's still-live M1 system" | the namespace is isolated from the M1 paths (transform 2) |
| *Runtime state & paths* | "(the old store mtime-scan is gone)" | the dream never scans the store |
| *Runtime state & paths* | "This **replaces** the old deterministic tmux window naming" | no worker→window map, no tmux session |
| *Runtime state & paths* | "the warm-scribe `worker-session-id` (above) replaces the old deterministic window naming" | the `worker-session-id` is the only worker identity kept |
| *Driving a turn* | "`SS_*_TURN_TIMEOUT`, demoted to the absolute ceiling" | the hard cap is the absolute ceiling |
| *Driving a turn* | "the existing header **minus the `nonce:` field**" | the header, with no `nonce:` field |
| *Driving a turn* | "The enforcement-envelope re-pass (3ST-8 Gate-2) is **UNCHANGED** and `--include-partial-messages` joins the **CONSTANT** flag set" | the envelope is re-passed on every turn, and the flag is part of the constant set |
| *Driving a turn* | "The existing **resume-fallback-to-cold-mint**" | the resume fallback is preserved |
| *Driving a turn* | "Earlier the sentinel echoed a per-turn nonce … the nonce is **removed entirely**" | the sentinel carries no nonce |
| *Driving a turn* | "a crashed worker can no longer false-advance the watermark" | a crashed worker cannot false-advance the watermark |
| *Driving a turn* | "The lock is **re-keyed off the `(session, job)` identity**" | the lock is keyed off the `(session, job)` identity |
| *The `run:` log line* | "Besides the existing diagnostic fields … it now carries" | the line carries the diagnostic fields and the outcome class |
| *The `run:` log line* | `SS_SCRIBE_IDLE_TIMEOUT` "provisional ~90 s (starting point; tuned on the VM in a later phase — not final)" | default `90`, provisional (open question) |
| *The `run:` log line* | `SS_DREAM_IDLE_TIMEOUT` "provisional ~300 s (starting point; tuned on the VM in a later phase — not final)" | default `300`, provisional (open question) |
| *The `run:` log line* | `SS_SCRIBE_TURN_TIMEOUT` "**demoted** from 'the turn budget' to the absolute ceiling", "`240` (existing default, retained)" | hard cap, default `240` |
| *The `run:` log line* | `SS_DREAM_TURN_TIMEOUT` "**demoted** to the absolute ceiling", "`900` (existing default, retained)" | hard cap, default `900` |
