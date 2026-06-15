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

`hook → gate → per-job warm interactive worker → store`. On each Stop hook of an observed
Claude Code session, a fast bash front-end computes the transcript **diff**, applies the
**gate**, and for each due job drives a **warm, interactive `claude --agent` worker**
(tmux + `send-keys`) that writes the job's output. Spawn flags + clamps are per the job-agent
spawn mechanism; this spec adds the front-end, diff/gate, warm-session lifecycle, and the
output (the framework imposes no file layout — see Output).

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

## Per-(session × job) warm workers

- **Keying:** one warm worker per **(observed-session, job)** pair — scribe is **always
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
- **Spawn / resume:** first qualifying signal spawns the job's scribe worker as an
  **interactive `claude --agent`** in the `cc-session-scribe` tmux session (one window per
  pair, **named deterministically**), granted the **full allowlist via `--add-dir` at spawn** and
  **nothing broader** — (1) the `<store>/<project>` subtree (or `<store>/_global` for a
  `scope: global` job), formed from the `<store>` base + the `<project>` component, so the worker
  can reach the scribe-out it writes there; (2) the session's **project cwd** (read-context;
  omitted for `scope: global`); (3) the contract's declared `dirs` — plus
  `--disallowed-tools "Bash"` and the marker env (all per the job-agent spawn mechanism). The
  framework forms **only** this subtree prefix; it never forms or knows the
  `<date>/<session>/<job>.md` leaf (that stays the contract's). Subsequent turns find that warm
  window **by its deterministic name** and `send-keys` the diff (cache-hot) — so each turn sends
  only the small diff, and **no worker→window map is stored** (the live tmux server is the map).
- **Window name (this doc owns it):** the tmux window is named
  `<worker>-<first 8 hex chars of the session UUID>`, where `worker` = `<job>` for a single-mode
  job and `<job>--scribe` for the scribe worker of a multi-mode job. The job is **in** the key
  (multi-job collision-safety); the project is **excluded** (the
  UUID is globally unique). The name is matched **whole** (`grep -qFx`), never parsed back. Spawn
  and resume compute it **identically**; a mismatch simply degrades to a correct cold re-spawn.
- **State:** the framework persists the `cursors` line (`~/.cc-session-scribe/cursors`, TSV: one
  line per `(session, job)` → `cursor` + `last-run-ts`) and, on a **`wrote`** signal, **touches the
  `units` ledger** (`~/.cc-session-scribe/units`) — recording the writing session's resolved cwd,
  its `project_label`, and `last_wrote_ts` against the `(unit, job)`. These are the only persisted
  scribe state; **no `.project` marker is written** (the cwd lives in `units`). The `cursor` is
  advanced to the transcript's line count **at dispatch** and is **not coupled** to worker success
  (a dropped/failed turn still moves it forward — the lossy-by-design contract above). `project` is
  re-derived from cwd each dispatch; the worker's window is found by deterministic name; job
  definitions are re-scanned. Atomic line rewrites under per-key `mkdir` locks
  (`~/.cc-session-scribe/locks/`) — BSD/bash-3.2 safe.
- **Driving (shared by dream):** the dispatcher `send-keys` the phase + diff into the
  session and watches the pane to drive the turn to completion — the worker is **busy** while the
  pane keeps changing (thinking / streaming / a tool or sub-agent running) and **done** once it
  stays quiescent; this activity signal is version-robust and not tied to any spinner text. The
  full allowlist was granted via `--add-dir` **at spawn**, so
  in-scope writes auto-approve under `acceptEdits` (no prompt); the driver's **only** runtime
  job is to **deny** any permission prompt that appears (= a truly out-of-allowlist, off-script
  write) so the worker doesn't stall. **No** path parsing, **no** runtime `/add-dir`, **no**
  runtime allowlist-membership logic (job-agent → *Granting*). It must distinguish the
  permission dialog from the ready prompt (cf. the trust-dialog gotcha in `.claude/CLAUDE.md`).
  A **busy worker** (mid-turn) causes the dispatch to be **dropped** — the worker is never
  interrupted; scribe is therefore **lossy by design** (a sampling per-turn observer, not a
  ledger). The drop is enforced by a **per-window turn lock**: the dispatcher acquires the
  `(session, job)` window's turn lock before the first paste and **holds it across the whole
  drive** — from before the first `send-keys` through the sentinel read **and** the SUSPECT
  retry — releasing it in a trap on exit. A second dispatcher for the same window (a Stop firing
  while a turn is still running) attempts the lock with a **try-once** acquire; finding a **live**
  holder (its recorded PID answers `kill -0`) it logs `DROPPED` and **exits 0** without pasting —
  the running worker is never interrupted mid-turn. This is safe because the cursor is advanced
  **at dispatch**, not on worker success (the lossy contract above), so a dropped dispatch leaves
  no gap to close. (A **dead** holder PID means a crashed prior dispatcher, and the lock is
  reclaimed; see lib.sh's PID-aware lock primitive.) Contrast the dream `committed_through`
  watermark, which is the crash-safe ledger (advance-only-on-success); the scribe cursor is not.
- **Wrote/noop signal:** the scribe worker ends its turn with a sentinel line
  `SCRIBE_RESULT: wrote|noop` — its self-report of whether it actually produced output this turn.
  (The token is deliberately wrapper-free: a markdown `__…__` wrap renders as **bold** and is
  stripped from the captured worker pane, so the dispatcher would never see it; `SCRIBE_RESULT` is
  markdown-inert, and the dispatcher matches it leniently — `SCRIBE_RESULT[: =]+(wrote|noop)`.)
  The dispatcher touches the `units` ledger **only on `wrote`** (a turn that wrote nothing leaves
  the `(unit, job)` clean — no dream wake-up). The sentinel is the worker's **proof it ran**: the
  pane-driver can false-report `done` on a *lost paste* (the diff never landed), and such a worker
  emits **no** sentinel — so an **absent** sentinel is treated as **suspect**, not `wrote`. The
  dispatcher **retries the turn once** (re-pasting the still-present dispatch file recovers an
  intermittent lost paste), and if the sentinel is *still* absent it does **NOT** touch `units`
  (touching would manufacture phantom dirtiness for output that never existed) — it logs the
  dropped observation instead. This is the framework's sole dirtiness input; it reads the sentinel,
  never the output the worker wrote.
- **Turn timeout & failure paths:** the drive runs under a deadline, `SS_SCRIBE_TURN_TIMEOUT`
  (default **240s**, env-tunable). On **timeout** the dispatcher gives up on the turn **without
  reading the sentinel and without touching `units`** (and kills/abandons the window per
  recycle). The honest cost: any output the worker writes **after** the budget elapses loses its
  dirtiness signal until a **later** `wrote` on the same `(unit, job)` re-touches `units` — a
  permanent loss only if that timed-out turn held the unit's **final** write (no later turn ever
  re-dirties it). Other failure paths: if the dispatcher cannot take the `units` lock within its
  own short timeout it **drops** the `units` touch (the same final-write residual applies); and a
  **spawn failure** (the worker never reaches the ready prompt) is logged and the dispatch is
  abandoned — the cursor, advanced at dispatch, still moves forward, so that window is observed
  cold on the next qualifying signal. None of these touch `units`, so none manufacture phantom
  dirtiness.
- **Lifecycle:** `recycle.sh` distinguishes two reclaim actions. A **window-kill** (idle ≥ 12 h)
  **preserves the cursor** — always safe: the next qualifying signal re-spawns cold and resumes
  from that cursor. A **cursor-line-prune** is only for **dead sessions** (transcript gone /
  long-idle ≥ 7 d — nothing left to replay). It also sweeps stale temp/locks. Dream idempotency
  (keyed entries overwrite) is the backstop against any replay duplicate.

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
- **Warm/cold spawn binding** also ports from M1 (the deterministic-window lookup + cold
  re-spawn path).
- **Permission handling is NOT ported** — the driver's deny-on-out-of-allowlist-prompt is small
  **new** code. With decision A (full allowlist granted via `--add-dir` at spawn) there is **no
  `/add-dir` relay to build**: the driver only denies the rare off-script prompt.
