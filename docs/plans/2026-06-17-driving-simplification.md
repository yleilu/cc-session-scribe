---
title: Structural Driving Simplification — Sentinel-Primary, Cold-Uniform Workers
created: 2026-06-17T16:59:57+08:00
tags:
  - plan
  - cc-session-scribe
  - framework
  - driving
type: plan
related:
  - "[[docs/specs/scribe]]"
  - "[[docs/specs/dream]]"
  - "[[docs/principles]]"
---

# Structural Driving Simplification

> **Workflow:** This follows the repo's `spec-driven-change` discipline —
> spec/docs first → framework → job-agents → VM verify, each phase reviewed by a
> FRESH independent reviewer before commit. Commits need explicit human approval.
> The live dev-Mac cache is untouched until a separate, user-confirmed reinstall.

**Goal:** Replace the version-fragile pane-cksum *activity handshake* that drives
each worker turn with a single wait for the contract's own completion sentinel
(`SCRIBE_RESULT` / `DREAM_RESULT`), and unify scribe + dream onto one **cold,
fresh-per-dispatch** worker model. This deletes the two-phase start-gate/quiescence
driver, the busy-spinner archaeology, the warm-worker lifecycle, and the version
guard's reason to gate.

**Why:** Today the framework *guesses* turn completion by screen-scraping Claude's
TUI (the part that breaks on every Claude UI update — the system's #1 historical
failure mode), then audits the guess against the sentinel the contract already
prints. Flipping the sentinel to the *primary* signal collapses two detectors into
one and makes driving version-independent.

**Scope:** Levers **#1 (sentinel-primary driving)** + **#2 (cold-uniform workers)**,
combined because they are coupled (see *Why combined* below). **Out of scope:** #3
(deriving the `units` dirty-set) — a separate future plan.

---

## Why combined (the coupling)

A **warm** worker's pane still shows the *previous* turn's `SCRIBE_RESULT`, so a
naive sentinel grep would match the stale line immediately. The two clean ways out
are (a) a per-turn **nonce** the contract must echo, or (b) **cold** workers, whose
pane always starts empty. Option (b) needs **zero contract change** — so the
contract stays "just print `SCRIBE_RESULT:` last" — *and* it lets us delete the
entire warm subsystem (recycle's window GC, deterministic window reuse, the warm/cold
branch, cross-turn context bloat). Hence #1 and #2 ship together; the nonce path is
the documented fallback if Phase 0 says cold-start is too costly.

---

## Principle check (do this FIRST — `spec-driven-change` Step 1)

| Principle | Verdict |
|---|---|
| **Prime directive** (framework runs pipeline; contract owns output) | Unchanged. |
| **Interactive-only** (tmux relay, never `claude -p`/SDK) | Unchanged — still interactive, still subscription billing. |
| **Output-opacity** (framework blind to output location/format) | Unchanged. The sentinel is a **control-plane** line on the pane (already read today), NOT the job's output file — so promoting it to the primary completion signal does not make the framework read job *output*. |

→ **Principle-legal.** No `docs/principles.md` edit required. (Confirm this holds
during Phase 1; if a reviewer reads the sentinel dependency as an output-opacity
concern, surface it before proceeding — do not engineer around it.)

---

## Phase 0 — Cold-start spike (verify-FIRST gate)

Front-load the only real risk: does a cold worker spin up fast enough that a
backgrounded, ≥5-message-gated scribe dispatch is acceptable?

- [ ] **On the VM** (`testing-on-vm`): rsync the repo, pre-trust the worker cwd.
- [ ] Spawn a representative scribe worker **cold** and measure: (a) spawn→ready
      (`❯`) seconds, (b) full cold turn (spawn→`SCRIBE_RESULT`) seconds — single,
      then 3 concurrent (jobs/sessions) to see contention on the 4-core VM.
- [ ] **Decision rule:** if p95 cold-turn latency comfortably fits inside
      `SS_SCRIBE_TURN_TIMEOUT` and 3-way concurrency doesn't swamp the box →
      **proceed cold-uniform** (this plan as written). Otherwise → **fall back**:
      keep workers warm, implement sentinel-primary with a per-turn **nonce**
      (`SCRIBE_RESULT(<nonce>): wrote|noop`, nonce added to the dispatch header),
      and skip the warm-teardown edits in Phases 2–3.
- [ ] Record the numbers + the go/no-go decision in a short note appended here.

> Everything below assumes the **cold-uniform** outcome. Deltas for the warm+nonce
> fallback are flagged inline as **[fallback]**.

---

## Phase 1 — Spec / docs update (`spec-driven-change` Step 1)

Revise the design so the spec states the new driving model. **No code yet.** Get
user sign-off on the spec before Phase 2.

- [ ] **`docs/specs/scribe.md`** — rewrite the driving-model section:
  - Drive = paste the dispatch, then poll the pane for `SCRIBE_RESULT: wrote|noop`
    (denying any off-script permission dialog) up to `SS_SCRIBE_TURN_TIMEOUT`;
    timeout → retry once → `ABORTED` (units untouched). The sentinel **is**
    completion; there is no separate start-gate or quiescence phase.
  - Worker lifecycle: **cold, fresh per dispatch, killed after the turn** (now
    identical to dream). Remove "warm worker"/reuse language.
  - Keep the "this doc owns the **scribe** window name" note; state windows are
    killed post-turn.
  - `SCRIBE_RESULT` is now the **primary** completion signal (was a proof-of-run
    audit); reaffirm it is mandatory and must be the worker's last line.
- [ ] **`docs/specs/dream.md`** — the drive primitive is now **shared** with
      scribe (sentinel-wait on `DREAM_RESULT`); dream is already cold, so this is
      mostly a cross-reference + noting `DREAM_RESULT` drives completion (still
      non-gating for the watermark — watermark advances on success as today).
- [ ] **`docs/specs/overview.md`** — update *Runtime state & driving*: one drive
      primitive; warm lifecycle removed; version-guard no longer gates; `recycle`
      no longer GCs worker windows (lock/temp/TSV pruning only).
- [ ] **`docs/specs/job-agent.md`** — `SCRIBE_RESULT`/`DREAM_RESULT` is the
      completion signal the framework waits on; mandatory, last line. **[fallback]**
      if warm+nonce: document the `nonce:` header token + echoed-nonce sentinel form.
- [ ] **Confirm `docs/principles.md` needs no edit** (per the principle check above).
- [ ] **Self-review** the spec set for internal consistency, then **user sign-off**.

---

## Phase 2 — Framework implementation (`spec-driven-change` Step 2)

Change `scripts/` to match the signed-off spec. **Every edit traces to a Phase-1
spec line.** Review each script's diff individually; fresh independent reviewer
before commit.

- [ ] **`scripts/lib.sh`**
  - Rewrite `ss_tmux_run_turn` to signature `(<window> <file> <sentinel_re> [<max>])`:
    send file → loop until the sentinel regex matches in `ss_tmux_capture` (echo the
    match, return 0) or deadline (return 1); deny perm dialogs inside the loop.
  - **Delete** `ss_tmux_is_busy`, `SS_BUSY_PATTERN`, `SS_TURN_START_WINDOW`,
    `SS_TURN_IDLE_SECS`. Delete `ss_tmux_pane_sig` (cksum) once confirmed unused.
  - **Keep** `ss_tmux_capture`, `ss_tmux_is_perm_dialog`, `ss_tmux_send_file`,
    `ss_tmux_wait_for`, `SS_SPAWN_READY_PATTERN`, `SS_SPAWN_TIMEOUT` (spawn-time readiness is
    still needed). `ss_tmux_wait_ready` + `SS_READY_PATTERN` are unused by any current script
    and can be removed along with the other deprecated primitives.
  - Retire `SS_CLAUDE_VERSIONS_OK` **gating**; keep a plain version **log** line.
- [ ] **`scripts/hook-dispatcher.sh`**
  - Remove the warm/cold branch (`ss_tmux_has_window` → `KIND=warm`); **always
    spawn cold**. **[fallback]** keep the branch.
  - Call the new `ss_tmux_run_turn` with `SCRIBE_RESULT[: =]+(wrote|noop)`; collapse
    the SUSPECT/retry/grep block into: run → `||` retry once → `case` on wrote/noop/
    else-ABORTED. (Result comes back from `ss_tmux_run_turn` directly.)
  - **Kill the window after the turn** (like dream). **[fallback]** do not kill.
  - Fold in the cheap hardening: add `DISPATCH_FILE` to the EXIT trap.
- [ ] **`scripts/dream-trigger.sh`** — switch its drive call to the new
      `ss_tmux_run_turn` signature with `DREAM_RESULT[: =]+(wrote|noop)`; it already
      kills its window; remove any logic made redundant by the shared primitive.
- [ ] **`scripts/spawn-worker.sh`** — drop the version-guard WARN gating (keep the
      version log); confirm cold-spawn path is unchanged otherwise.
- [ ] **`scripts/recycle.sh`** — remove warm-worker window GC; keep lock/temp/TSV
      pruning. **[fallback]** leave window GC in place.
- [ ] Platform check every diff: bash 3.2 + BSD/GNU-safe; preserve `set -uo
      pipefail` (and the `set -e` scripts' `|| true` guards).

---

## Phase 3 — Job-agents / examples (`spec-driven-change` Step 3)

Contracts should **shed** workarounds, never add them.

- [ ] **`skills/job-author/examples/{daily-journal.md, doc-updater/*,
      insight-observer/*}`** — confirm each already emits `SCRIBE_RESULT` /
      `DREAM_RESULT` as the **final line** (cold path = no other change). Tighten any
      prose so it reads as "the completion signal the framework waits on," and remove
      any wording tied to the old quiescence/driving behavior.
- [ ] **[fallback]** if warm+nonce: update all three to echo the header `nonce:` in
      their sentinel line.

---

## Phase 4 — Verify on the VM (the "verify" deliverable)

Per `testing-on-vm` (NEVER the dev Mac). Independent reviewer vets diffs vs spec +
regressions BEFORE any commit.

- [ ] rsync the branch to the VM; pre-trust the worker cwd; seed a **real**
      transcript (`~/seed/transcripts/<sid>.jsonl`).
- [ ] **Matrix:**
  - (a) Normal scribe turn → sentinel `wrote` appears → units touched.
  - (b) noop turn → `noop` → units **untouched**.
  - (c) **Broken contract** (job that never prints a sentinel) → timeout → retry →
        `ABORTED`, units untouched. (Proves the failure path.)
  - (d) Dream cycle → `DREAM_RESULT`; watermark advances on success.
  - (e) Concurrency: ≥3 jobs/sessions at once → no lock/window collisions.
  - (f) **Version-independence:** run on a Claude version NOT in the old
        `SS_CLAUDE_VERSIONS_OK` list → driving still works (the whole point of #1).
- [ ] `grep` the tree for every deleted symbol (`ss_tmux_is_busy`, `SS_BUSY_PATTERN`,
      `ss_tmux_pane_sig`, `SS_TURN_START_WINDOW`, `SS_TURN_IDLE_SECS`) → zero refs.
- [ ] Independent review (fresh agent) → fix findings → **then** request commit
      approval (`/commit`, per-script messages).

---

## Risks & rollback

- This is the **soak-tested core**. Mitigation: do it on a branch; the VM matrix —
  especially (c) broken-contract and (f) cross-version — is the gate.
- **Latency regression** from cold-start: bounded by Phase 0's go/no-go; warm+nonce
  fallback preserves the simplification while keeping warm spin-up amortization.
- **Rollback** = revert the branch. The live dev-Mac cache is unaffected until a
  separate, user-confirmed reinstall (kill the `cc-session-scribe` tmux session so
  warm workers respawn cold — though under this change there are no warm workers).

## Out of scope (follow-on plans)

- **#3** — derive the `units` dirty-set from store mtimes / cursor↔watermark, to
  drop a ledger + its lock + prune. Lower confidence; needs its own plan.
- **Live reinstall** — the user-confirmed go-live gate, after this lands + verifies.
