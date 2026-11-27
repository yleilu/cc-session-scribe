---
title: Job-agent Spec History
created: 2026-11-27T16:47:35+08:00
tags:
  - note
  - cc-session-scribe
  - job-agent
type: note
related:
  - "[[cc-session-scribe/docs/specs/job-agent]]"
---

# Job-agent Spec History

This note holds status and history text that the spec migration on 2026-11-27 removed from
[[cc-session-scribe/docs/specs/job-agent|job-agent]]. A spec holds design only. The text below is
quoted from the spec as it was at commit `981df3b`, the baseline of the migration. It is a record, not design.

## Status line (old intro)

> Status: `live`.

## Nonce history (old *The required core* → *No nonce*)

> Earlier the sentinel echoed a per-turn nonce from the dispatch header, to defeat shared-pane
> false-matches (the pasted diff echoing a literal `SCRIBE_RESULT` token, a stale prior-turn pane
> line, mid-turn narration). [...] so that entire false-match class disappears and the nonce is
> **removed entirely**.

The spec keeps the rule: the sentinel is the bare token, with no nonce.

## Verification stamps

- *Layouts* → *Manifest detection*: "VM-confirmed (CC v2.1.145)".
- *Output & write-scope* → *Gotcha*: "(verified 2026-06-03)".
- *Resolved decisions & VM-verified facts*: the lead-in "**Verified on the VM (CC v2.1.145–.149):**".
  The spec now says "Claude Code facts the design relies on".
- V5: "(verified 2026-06-03 — a bypass-mode worker wrote a file outside every granted dir)".
- V5: "**VM-verified (3ST-8, force-tested):**" before "the out-of-scope write is denied on a cold
  mint *and* on a `--resume` turn".
- *Spawn mechanism*: "VM-gate-verified 2026-06-23" in the heading line.

## Old open-question labels (*Spawn mechanism*)

The four resolved points had these labels: model "(was B3)", single-mode identity "(was M1)",
phase signaling "(was M2)", helper spawning "(was M3)". The M labels are old open-question IDs,
not milestones.

## Implementation status of the headless transport (*Spawn mechanism*)

> **Status:** this is the **design** (truth priority: spec > code); the framework **code still uses
> interactive tmux** until the 3ST-7 code follow-up migrates it to the headless `ss_run_worker`
> primitive.

## Implementation status of `scribe-cadence` (*Identification & frontmatter* → *`scribe-cadence` grammar*)

> - `<n>msg` — [...] **This is the only form honored today.**
> - `<n>m` / `<n>h` — [...] **Specified but not yet honored (M3):** it parses as legal and falls
>   back to the count default until M3 implements time-gating.
> - `<n>msg | <interval>` — [...] The OR-interval branch is likewise **specified but not yet
>   honored (M3)** — the count side runs, the interval side falls back to the count default until
>   M3.
>
> The "no silent coercion" promise is kept at **verify time** — `job-verify` flags an
> interval-form cadence as "declared but not yet honored".

The spec keeps all three forms as design. Until the interval forms work, the code differs from
the spec. That interim behavior needs a WIP marker pair in the code.
