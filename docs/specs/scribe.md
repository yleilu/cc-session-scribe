---
title: cc-session-scribe Spec — Scribe
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - scribe
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
---

# Spec — Scribe

> Status: `live`. The **scribe-phase mechanism**. The job-agent contract (identification,
> layouts, frontmatter, spawn clamps, write-scope, safety) lives in
> [[cc-session-scribe/docs/specs/job-agent|job-agent]]; the flow in
> [[cc-session-scribe/docs/core|core]]; the governing principles in
> [[cc-session-scribe/docs/principles|the principles]]. This doc does **not** restate
> them — only what's unique to the scribe phase.

## Summary

`hook → gate → per-job cold interactive worker → store`. On each Stop hook of an observed
Claude Code session, a fast bash front-end computes the transcript **diff**, applies the
**gate**, and for each due job spawns a **cold, fresh, interactive `claude --agent` worker**
(tmux + `send-keys`) that writes the job's output and is **killed after the turn**. Spawn flags +
clamps are per the job-agent spawn mechanism; this spec adds the front-end, diff/gate, the
cold-per-dispatch lifecycle, and the output (the framework imposes no file layout — see Output).

## Trigger & front-end

- Stop hook → `hook.sh` — fast (<100 ms), returns immediately, hands off to a backgrounded
  `hook-dispatcher.sh` (ported from the proven M1 scribe).
- **Self-exclusion (first line):** workers are spawned with `CC_SESSION_SCRIBE_WORKER=1`;
  `hook.sh` exits early if that marker is set, so the framework's own sessions aren't
  observed (no feedback loop). Confirmed safe because Task subagents fire `SubagentStop`,
  not `Stop` (see job-agent V-notes / the M6 spike).

## Diff & gate

- **Cursor:** the `cursors` file holds a per-`(session, job)` transcript cursor. The cursor unit
  is a **JSONL line offset** (`awk NR`); each dispatch reads the new content since the cursor
  (capped at `SS_DIFF_CAP` bytes, default 4000; an over-cap slice is truncated to the cap and a
  visible `[diff truncated …]` marker is appended so the contract knows it saw a prefix, not the
  whole window), then advances it. The `<n>msg` cadence counts **user turns only** (matches the
  proven counter `ss_count_new_user_msgs`).
- **Gate:** per-job `scribe-cadence` (default `5msg`; grammar + cost stance in job-agent).
  Below threshold → skip (cheap, no worker touched). The transcript is read and parsed
  **once per dispatch** (jobs never re-read the file); each **due** job is then handed the
  slice since **its own** `(session, job)` cursor, and only that job's cursor advances.

## Per-(session × job) cold workers

- **Keying:** one cold worker per **(observed-session, job)** dispatch — scribe is **always
  per-session** (no cross-session bleed in observation). `scope` **never changes scribe keying**
  (always exactly one worker per session×job); at scribe time it **does** select the
  store-subtree grant (`<store>/_global` for `scope: global` vs `<store>/<project>` otherwise).
  *Cost note:* the load is bounded by the user's working rate, not
  N·M — a human drives one session at a time; idle sessions fire no Stop (and the gate skips
  near-empty turns), so most pairs cost nothing per turn.
- **The worker writes its CONTRACT's scribe-out from the component set:** the framework imposes
  **no** output layout. At spawn it **grants** the scope — the `<store>/<project>` subtree (or
  `<store>/_global` for a `scope: global` job), the project cwd (read-context), and the
  contract's declared `dirs` — and **hands the worker the components** — `<store>`, `<project>`,
  `<project-root>`, `<date>`, `<now>` (the dispatch time `HH:MM`, since a worker has no wall clock
  of its own — **scribe-phase only**; the dream payload carries `since_epoch`, not `<now>`),
  `<session>`, `<job>` — but where, within that grant, the worker
  writes is the **contract's** call, opaque to the framework (job-agent → *Output & write-scope*).
  `scope` **does** make one decision at scribe time — it selects which store-subtree the spawn
  grants (`<store>/_global` for `scope: global`, else `<store>/<project>`) — but it never changes
  scribe keying and the framework still dictates no partition **within** that grant. The agreed
  contract layout lives with the job — see
  [[cc-session-scribe/docs/specs/job-agent|job-agent]] → *Output & write-scope* and the fixtures
  — not here.
- **Spawn (cold, fresh per dispatch):** every qualifying signal spawns a **fresh** scribe worker
  as an **interactive `claude --agent`** in the `cc-session-scribe` tmux session (a new window per
  dispatch, **named deterministically**), granted the **full allowlist via `--add-dir` at spawn**
  and **nothing broader** — (1) the `<store>/<project>` subtree (or `<store>/_global` for a
  `scope: global` job), formed from the `<store>` base + the `<project>` component, so the worker
  can reach the scribe-out it writes there; (2) the session's **project cwd** (read-context;
  omitted for `scope: global`); (3) the contract's declared `dirs` — plus
  `--disallowed-tools "Bash"` and the marker env (all per the job-agent spawn mechanism). The
  framework forms **only** this subtree prefix; it never forms or knows the
  `<date>/<session>/<job>.md` leaf (that stays the contract's). The window carries the worker for
  exactly **one turn** and is **killed after the turn completes** (sentinel-detected or timed out);
  there is **no warm window to reuse** and **no worker→window map is stored** (the deterministic
  name is recomputed each dispatch — same model the dream phase uses).
- **Window name (this doc owns it):** the tmux window is named
  `<worker>-<first 8 hex chars of the session UUID>`, where `worker` = `<job>` for a single-mode
  job and `<job>--scribe` for the scribe worker of a multi-mode job. The job is **in** the key
  (multi-job collision-safety); the project is **excluded** (the
  UUID is globally unique). The name is matched **whole** (`grep -qFx`), never parsed back. The
  name is the per-`(session, job)` handle the dispatcher kills after the turn; each dispatch
  computes it **identically** to the cold spawn that created it.
- **State:** the framework persists the `cursors` line (`~/.cc-session-scribe/cursors`, TSV: one
  line per `(session, job)` → `cursor` + `last-run-ts`) and, on a **`wrote`** signal, **touches the
  `units` ledger** (`~/.cc-session-scribe/units`) — recording the writing session's resolved cwd,
  its `project_label`, and `last_wrote_ts` against the `(unit, job)`. These are the only persisted
  scribe state; **no `.project` marker is written** (the cwd lives in `units`). The `cursor` is
  advanced to the transcript's line count **at dispatch** and is **not coupled** to worker success
  (a dropped/failed turn still moves it forward — the lossy-by-design contract above). `project` is
  re-derived from cwd each dispatch; the worker is spawned cold under its deterministic window name;
  job definitions are re-scanned. Atomic line rewrites under per-key `mkdir` locks
  (`~/.cc-session-scribe/locks/`) — BSD/bash-3.2 safe.
- **Driving (sentinel-primary; shared by dream):** the dispatcher builds the **dispatch header**
  carrying a fresh per-turn **`nonce:<value>`** (a fresh random token, hook.sh's to mint), `send-keys`
  the header + phase + diff into the worker, then **polls the pane for the contract's completion
  sentinel bearing that nonce** — `SCRIBE_RESULT(<nonce>)` (dream polls for `DREAM_RESULT(<nonce>)`) —
  up to the turn timeout. **The sentinel IS completion:** there is **no start-gate**, and **no
  quiescence / pane-checksum phase** — the driver matches a string the **job** prints, not Claude's
  TUI chrome. The driver polls for the **nonce-bearing** sentinel, never a bare `SCRIBE_RESULT`: the
  pasted dispatch is `header + the observed transcript diff`, so a diff that itself contains a bare
  `SCRIBE_RESULT` (e.g. observing a cc-session-scribe session) **cannot false-complete the turn**
  because it lacks **this turn's** nonce — only the worker's real this-turn sentinel matches. Seeing
  the nonce-bearing sentinel ends the turn (success); never seeing it within the timeout means the
  turn failed (see *Turn timeout & failure paths*). The
  full allowlist was granted via `--add-dir` **at spawn**, so in-scope writes auto-approve under
  `acceptEdits` (no prompt); the driver's **only** runtime job while polling is to **deny** any
  off-script permission prompt that appears (= a truly out-of-allowlist write) so the worker
  doesn't stall. **No** path parsing, **no** runtime `/add-dir`, **no** runtime
  allowlist-membership logic (job-agent → *Granting*). It must distinguish the permission dialog
  from the ready prompt (cf. the trust-dialog gotcha in `.claude/CLAUDE.md`). Because each worker
  is **cold and single-turn**, scribe is **lossy by design** (a sampling per-turn observer, not a
  ledger): a per-`(session, job)` turn lock guards against two dispatchers driving the same window
  at once. The dispatcher acquires the `(session, job)` turn lock before the spawn/paste and
  **holds it across the whole drive** — from before the first `send-keys` through the sentinel poll
  **and** the absent-sentinel retry — releasing it in a trap on exit. A second dispatcher for the
  same key (a Stop firing while a turn is still running) attempts the lock with a **try-once**
  acquire; finding a **live** holder (its recorded PID answers `kill -0`) it logs `DROPPED` and
  **exits 0** without spawning — the running worker is never interrupted mid-turn. This is safe
  because the cursor is advanced **at dispatch**, not on worker success (the lossy contract above),
  so a dropped dispatch leaves no gap to close. (A **dead** holder PID means a crashed prior
  dispatcher, and the lock is reclaimed; see lib.sh's PID-aware lock primitive.) Contrast the dream
  `committed_through` watermark, which is the crash-safe ledger (advance-only-on-success); the
  scribe cursor is not.
- **Completion signal (`SCRIBE_RESULT(<nonce>)`, primary & mandatory):** the scribe worker ends its
  turn with a sentinel line `SCRIBE_RESULT(<nonce>): wrote|noop` as its **last line** — echoing the
  per-turn nonce from the dispatch header — both the **primary completion signal** the dispatcher
  polls for *and* its self-report of whether it actually produced output this turn. Emitting it is
  **mandatory**: it is what tells the dispatcher the turn is done (there is no other completion
  signal). (The token is deliberately wrapper-free: a markdown `__…__` wrap renders as **bold** and
  is stripped from the captured worker pane, so the dispatcher would never see it;
  `SCRIBE_RESULT(<nonce>)` is markdown-inert, and the dispatcher matches it leniently —
  `SCRIBE_RESULT\(<nonce>\)[: =]+(wrote|noop)`.) The nonce is what makes the match **safe**: the
  pasted dispatch is `header + the observed transcript diff`, so a diff that itself contains a bare
  `SCRIBE_RESULT` — e.g. observing a cc-session-scribe dev session — cannot false-complete the turn,
  because it does not carry **this turn's** randomly-minted nonce. The dispatcher touches the `units`
  ledger **only
  on `wrote`** (a turn that wrote nothing leaves the `(unit, job)` clean — no dream wake-up). An
  **absent** sentinel within the timeout means the turn never completed on script (e.g. a *lost
  paste* — the diff never landed) — it is treated as **suspect**, not `wrote`. The dispatcher
  **retries the turn once** (a fresh cold spawn re-pasting the still-present dispatch file recovers
  an intermittent lost paste), and if the sentinel is *still* absent it **ABORTS** the dispatch: it
  does **NOT** touch `units` (touching would manufacture phantom dirtiness for output that never
  existed) — it logs the aborted observation instead. This is the framework's sole dirtiness input;
  it reads the sentinel, never the output the worker wrote.
- **Turn timeout & failure paths:** the sentinel poll runs under a deadline,
  `SS_SCRIBE_TURN_TIMEOUT` (default **240s**, env-tunable). On **timeout** (sentinel never seen,
  including after the one retry) the dispatcher **ABORTS** the turn **without touching `units`** and
  **kills the worker's window**. The honest cost: any output the worker writes **after** the budget
  elapses loses its dirtiness signal until a **later** `wrote` on the same `(unit, job)` re-touches
  `units` — a permanent loss only if that timed-out turn held the unit's **final** write (no later
  turn ever re-dirties it). Other failure paths: if the dispatcher cannot take the `units` lock
  within its own short timeout it **drops** the `units` touch (the same final-write residual
  applies); and a **spawn failure** (the worker never reaches the ready prompt) is logged and the
  dispatch is abandoned (its window killed) — the cursor, advanced at dispatch, still moves
  forward, so that `(session, job)` is observed cold on the next qualifying signal. None of these
  touch `units`, so none manufacture phantom dirtiness.
- **Lifecycle:** workers are **cold and single-turn** — each dispatch spawns a fresh window and
  the dispatcher **kills it after the turn** (sentinel-detected or timed out), so there are **no
  warm windows to garbage-collect**. `recycle.sh` therefore does **not** reclaim worker windows; it
  keeps only **state pruning** — a **cursor-line-prune** for **dead sessions** (transcript gone /
  long-idle ≥ 7 d — nothing left to replay), which **preserves nothing to replay**, plus sweeping
  stale **temp / locks / TSV** lines (and any orphaned window a crashed dispatcher left without
  killing). Dream idempotency (keyed entries overwrite) is the backstop against any replay
  duplicate.

## Output (feeds the dream phase)

The worker writes/append its file(s) per its scribe workflow, into its granted scope (the
`<store>/<project>` subtree — or `<store>/_global` — ∪ the project cwd ∪ the contract's declared
`dirs`) — **the framework imposes no layout**; daily, hourly, or one append file is the job's
choice. By **recommended convention** (the contract's to follow, not the framework's to enforce),
a scribe leaf is named `<job>.md` so the job's own dream phase can glob and locate its output;
`job-verify` *advises* on this, it does not reject, and a contract that deviates owns the
coherence consequence. The convention is described in
[[cc-session-scribe/docs/specs/job-agent|job-agent]] (its SSOT) — this doc only references it.
The framework never parses the output format, and **never scans the store** to find dirtiness. Instead, dirtiness
flows through the **`units` registry**: on a scribe **`wrote`** signal the dispatcher touches
`~/.cc-session-scribe/units` for the `(unit, job)` — advancing its `last_wrote_ts`. That ledger
is the **sole** dirtiness source; the (cold) dream trigger reads it, never the store bytes and
never the store's directory listing. For the dream phase to process **incrementally**, the *job*
should make its output windowable by time (e.g. timestamped entries, or time-named files); the
framework only tracks the `committed_through` watermark (advanced to the consumed `last_wrote_ts`
frontier on success) and hands it to the dream-worker, which windows by the job's own layout
(see [[cc-session-scribe/docs/specs/dream|dream]]).

## Porting notes (M1)

- **Ready-detection** — telling the worker-ready cue from other pane states is **solved in the
  proven M1 scripts** (the `(-- INSERT --|❯ )` ready pattern + the trust-dialog false-match
  gotcha noted in `.claude/CLAUDE.md`); only the literal match strings get transcribed.
- **Cold spawn binding** ports the M1 spawn path (deterministic window name + spawn-to-ready), but
  the **drive** is **new**: the proven M1 cksum / quiescence pane-watch is **dropped** in favour of
  polling for the **nonce-bearing** `SCRIBE_RESULT(<nonce>)` sentinel, so the driver does **not**
  port any pane-activity completion logic.
- **Version handling** — driving is **version-INDEPENDENT**: it matches a string the **job** prints
  (`SCRIBE_RESULT(<nonce>)`), not Claude's TUI chrome, so there is **no known-good version gate**. The
  framework keeps only a plain **version LOG line** per spawn for diagnostics — it never gates a
  dispatch on the claude version.
- **Permission handling is NOT ported** — the driver's deny-on-out-of-allowlist-prompt is small
  **new** code. With decision A (full allowlist granted via `--add-dir` at spawn) there is **no
  `/add-dir` relay to build**: the driver only denies the rare off-script prompt.
