---
title: "3ST-7 — Headless claude -p --resume worker transport: redesign plan"
created: 2026-06-23T00:35:58+08:00
tags:
  - cc-session-scribe
  - proposal
  - 3ST-7
  - plan
  - redesign
type: plan
---

# 3ST-7 — Headless `claude -p --resume` worker transport: redesign plan

> **Design source of truth:** the Linear document *"Worker transport redesign — headless
> claude -p --resume (spec draft)"* (linked on 3ST-7). This plan is the **execution map**;
> the spec holds the full design + decisions.

**Goal:** Land the headless-resume-warm worker transport into the design docs (this proposal,
**docs-only**), and stage the framework-code migration as a follow-up.

**Decision (LOCKED, VM-verified 2026-06-23):** scribe = headless `claude -p --resume` (warm,
1-hour cache); dream = cold `claude -p`. The tmux session, `send-keys`, pane-polling,
ready/trust-dialog handling, and the per-turn **nonce** are all deleted; completion = process
exit + a bare stdout sentinel.

**Scope:** 3ST-7 is **docs only** — principles (done) → specs → README. **No framework code.**
The code migration is a **separate follow-up proposal**.

## Evidence (OCI VM, claude v2.1.176)

- **VM gate:** caching fires on resume (new `input_tokens` → ~2–4, `cache_read` 14K–41K, **1-hour**
  TTL); resume-turn startup ~3.8–4.0s; auth healthy (`rc=0`, `is_error=false`, no 401).
- **End-to-end feasibility (real custom `--agent`, cold→resume→resume):**
  - ✅ `--session-id`/`--resume` preserve the session **and the agent behavior** (resume needs no
    re-passed `--agent`);
  - ✅ continuity (turn 2 recalled the turn-1 token);
  - ✅ cache fires **with the agent in the prefix** (turn 2 `input=4`, `cache_read=14,044`);
  - ✅ bare `SCRIBE_RESULT: wrote` parsed cleanly from json `.result`;
  - ✅ in-scope write succeeded (`denials=0`);
  - ✅ **sub-agents work under `-p`** (Task tool returned `PONG`) — insight-observer's dependency;
  - real turns ran **~18–29s, dominated by inference/tool-use**, not startup (resume ≈ cold).
- **Residuals → code-phase gates (not design-breakers):**
  1. **Structural** out-of-scope write denial — the agent *self-declined* in the test (file
     absent), so the `--add-dir` boundary must be proven with a **forced** attempt (safety
     principle = structural, not prose). D7 keeps the envelope identical to the soak-tested live
     model, so this is confirmation, not new risk.
  2. Whether `-p` fires the **Stop hook** (`-p` *does* create transcripts; the
     `CC_SESSION_SCRIBE_WORKER` marker guard handles self-observation either way).
  3. **Billing-pool** dashboard check (`-p` draws subscription, not API).

## Phase A — Docs (this proposal, 3ST-7) — order: principles → spec → docs

Principles done (interactive-only billing section removed). Remaining edits, on the 3ST-7 branch:

### A1 — `docs/specs/job-agent.md` (the contract)
- Completion sentinel: nonce-bearing `SCRIBE_RESULT(<nonce>)` → **bare** `SCRIBE_RESULT: wrote|noop`
  (worker's final line, read from `.result`); same for `DREAM_RESULT`. Remove the "Why the nonce"
  section.
- "Spawn mechanism — DECIDED": interactive tmux → headless `claude -p [--resume <uuid>] --agent <job>`,
  completion via process exit + `.result` sentinel.
- Permission/scope: keep the envelope; add `ENABLE_PROMPT_CACHING_1H=1` to the spawn.

### A2 — `docs/specs/scribe.md`
- Spawn: headless `claude -p --resume <worker-session-id> --agent <job>` (warm); `--session-id <uuid>`
  on the first turn.
- Driving: replace `send-keys` / pane-poll / nonce with run-`claude -p` + capture json + parse
  sentinel + a portable bash-watchdog timeout.
- Lifecycle: per-(session,job) resumable session — mint/reuse/fallback-to-cold; the new
  **worker-session-id** state replaces deterministic window naming.
- Caching: 1h, cheap delta turns, **byte-identical-prefix discipline** (volatile content in the
  user-turn tail).
- Remove ready-detection / tmux porting notes.

### A3 — `docs/specs/dream.md`
- Spawn: **cold** headless `claude -p --agent <job>` (no `--resume`; cycles are past the TTL).
- Driving: same headless primitive; bare `DREAM_RESULT: wrote|noop`. Watermark gating unchanged.

### A4 — `docs/specs/overview.md`
- Summary: thin bash + headless `claude -p` (resume scribe / cold dream).
- "Driving a turn": rewrite to headless (drop nonce/pane/tmux).
- "Runtime state & paths": drop the tmux-session row; add the worker-session-id state.
- Bash-glue table: `spawn-worker.sh` removed; dispatcher + dream-trigger drive headless via a new
  `ss_run_worker`. Keep plugin-root discovery (the backgrounded dispatcher still does not inherit env).

### A5 — `docs/specs/fixtures.md`
- "Shared facts": interactive spawn → headless; permission flags unchanged + the cache env.

### A6 — `README.md`
- Architecture: interactive tmux → headless `claude -p --resume`.

### A7 — Coherence pass
- Cross-reference check across the five specs + README (sentinel, nonce-gone, transport, state):
  no doc contradicts another or the principles (doc-management cascade).

## Phase B — Framework code (separate follow-up proposal — NOT 3ST-7)

Outline only (full bite-sized plan when that proposal starts):
- `lib.sh`: new `ss_run_worker` (run `claude -p`, watchdog timeout, capture json, parse sentinel,
  mint/reuse the worker-session-id); delete `ss_tmux_*`, `ss_window_name`, `ss_nonce`, and the tmux
  constants.
- `hook.sh`: drop nonce mint + the `nonce:` header field.
- `hook-dispatcher.sh` + `dream-trigger.sh`: swap `ss_tmux_run_turn` → `ss_run_worker`; re-key the
  lock off (session,job); set `ENABLE_PROMPT_CACHING_1H=1` at spawn.
- Delete `spawn-worker.sh`.
- New state: worker-session-id (TSV column / sibling file).
- Registered `~/.claude/agents/<job>.md`: bare sentinel (drop nonce) — **examples AND the registered
  live agents**, verified on a **live dev-Mac reinstall** (registered agents are load-bearing; an
  examples-only change aborts every dispatch).
- Close the three code-phase gates (structural scope denial, `-p` Stop-hook, dashboard billing-pool).

## Execution shape
- **Phase A** on the 3ST-7 branch: per-file edits, reviewed; coherence pass; commit (per `/commit`
  approval); apply (squash-merge → **Done**).
- **Phase B**: a new proposal (category `refactor`) — `spec-driven-change` + VM verify + independent
  review before commit.
