---
title: Sentinel-primary, cold-uniform driving
created: 2026-06-17T18:47:38+08:00
tags:
  - proposal
  - cc-session-scribe
type: proposal
category: refactor
proposal: "0001"
status: Proposed
branch: proposal/0001-driving-simplification
related: []
---

# PROP-0001 — Sentinel-primary, cold-uniform driving

## Summary

Replace the two-phase pane-cksum **activity handshake** that drives each worker
turn with a single wait on the contract's own completion sentinel
(`SCRIBE_RESULT` / `DREAM_RESULT`), and run **all** workers **cold** (spawned
fresh per dispatch, killed after the turn) — unifying scribe and dream onto one
shared drive primitive. This deletes the version-fragile start-gate/quiescence
driver, the busy-spinner heuristics, the warm-worker lifecycle, and the
claude-version guard's gating role.

## Motivation

Today the framework *guesses* turn completion by screen-scraping Claude's TUI:
Phase 1 (start-gate) polls a pane checksum until the pane begins changing (≤90s),
Phase 2 (quiescence) polls until it stops changing for ~8s. This is the system's
**#1 historical failure mode** — every Claude UI change (e.g. the v2.1.161 spinner
reformat) risks breaking driving, which is exactly why `SS_CLAUDE_VERSIONS_OK`,
`SS_BUSY_PATTERN`, and the spinner/ready archaeology exist. The sentinel the
contract already prints (`SCRIBE_RESULT`) is then used only as a *post-hoc audit*
of that guess.

Flipping the sentinel to the **primary** signal collapses two detectors into one
and makes driving **version-independent** — it matches a string the *job* prints,
not Claude's chrome. **Cold-uniform** workers remove the warm subsystem (recycle
window-GC, deterministic window reuse, the warm/cold branch, cross-turn context
bloat) and give every turn a **clean pane**, which is what makes the sentinel
unambiguous with **no nonce and no contract change**.

## Affected layers

- **spec** — `docs/specs/scribe.md`, `dream.md`, `overview.md`, `job-agent.md`
  (Phase-1 edits already staged on this branch).
- **framework** — `scripts/lib.sh` (rewrite `ss_tmux_run_turn` to a sentinel-wait;
  delete `ss_tmux_is_busy`/`SS_BUSY_PATTERN`/`ss_tmux_pane_sig`/`SS_TURN_START_WINDOW`/
  `SS_TURN_IDLE_SECS`; retire version *gating*), `hook-dispatcher.sh` (drop the
  warm/cold branch; sentinel-wait; kill the window post-turn; add `DISPATCH_FILE`
  to the EXIT trap), `dream-trigger.sh` (shared primitive on `DREAM_RESULT`),
  `spawn-worker.sh` (drop the version-WARN gating; keep a plain version log),
  `recycle.sh` (drop worker-window GC; keep lock/temp/TSV pruning).
- **job-agents** — `skills/job-author/examples/*`: confirm each emits
  `SCRIBE_RESULT`/`DREAM_RESULT` as its last line (no contract change on the cold path).
- **docs** — `docs/specs/fixtures.md`, `docs/milestones.md`,
  `docs/specs/distribution.md` (de-warm stale language — done in Phase 1).
- **NOT principles** — confirmed **principle-legal**: the sentinel is a
  **control-plane** pane line (already read today), not the job's output file, so
  output-opacity holds; interactive-only is unchanged (tmux relay, subscription
  billing, never `claude -p`). An adversarial principle review returned **clean**.

## Before → After

**Before**

```
paste diff
 → Phase 1: poll pane cksum / busy-spinner until "started"  (≤ SS_TURN_START_WINDOW = 90s)
 → Phase 2: poll pane cksum until quiescent for SS_TURN_IDLE_SECS = 8s → "done"
 → grep pane for SCRIBE_RESULT (post-hoc audit) → absent ⇒ SUSPECT ⇒ retry
workers: WARM (reused per session; recycle GCs idle windows)   version-SENSITIVE
```

**After**

```
paste diff
 → poll pane for the control-plane sentinel SCRIBE_RESULT|DREAM_RESULT to appear
   (deny any off-script perm dialog meanwhile), up to the turn timeout
 → sentinel IS completion        (no start-gate, no quiescence phase)
 → absent within timeout ⇒ retry once ⇒ ABORTED (units/watermark untouched)
workers: COLD (fresh per dispatch, window killed after the turn)   version-INDEPENDENT
```

## Proposed change

Full breakdown in the plan:
[`docs/plans/2026-06-17-driving-simplification.md`](../plans/2026-06-17-driving-simplification.md).
In brief: one shared sentinel-wait drive primitive; cold-uniform worker lifecycle;
`SCRIBE_RESULT`/`DREAM_RESULT` promoted to **mandatory primary completion signals**.

**The one contract tightening (Sponsor-acknowledged):** `DREAM_RESULT` was a
*logging-only, non-gating* convention (the watermark advanced on pane-quiescence);
it now **gates the watermark via completion detection** — a dream job that omits it
will timeout → ABORT → re-dispatch every cycle instead of silently completing. All
three example jobs already emit it. `SCRIBE_RESULT` was already effectively
mandatory, so scribe is unaffected. The watermark's *advance-only-on-success* and
crash-safety actually improve (a crashed worker no longer false-advances on an
empty-pane "quiescence").

Deriving the `units` dirty-set (lever #3) is **out of scope** — see PROP-0002.

## Verification

**VM-verify REQUIRED** — this changes `scripts/` and pipeline driving behavior.
Matrix on the OCI VM (invoke `testing-on-vm`):

- normal scribe turn → `wrote` → `units` touched; noop → untouched;
- **broken contract** (never prints a sentinel) → timeout → retry → ABORTED, untouched;
- dream cycle → `DREAM_RESULT` → watermark advances on success;
- ≥3-way concurrency (jobs/sessions) → no lock/window collisions;
- **cross-version run** (a Claude version outside the old known-good list) → driving
  still works — the core proof of version-independence;
- dead-symbol grep (`ss_tmux_is_busy`, `SS_BUSY_PATTERN`, `ss_tmux_pane_sig`,
  `SS_TURN_START_WINDOW`, `SS_TURN_IDLE_SECS`) → zero refs;
- cold-start latency confirmed/tuned here (folded into verify, not a separate gate).

Independent review of diffs vs spec before any commit; per-script commit approval
(`/commit`). Live reinstall is a separate, Sponsor-confirmed gate after Applied.

## Status log

- 2026-06-17 — **Proposed**. Plan + Phase-1 spec edits are already staged on this
  branch ahead of the formal flow (Sponsor-directed); awaiting the *approve-execution*
  gate before Phase 2 (framework) begins.
