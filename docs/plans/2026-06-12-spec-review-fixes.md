---
title: "Spec-Review Fixes — Principles Compliance + 20-Issue Remediation"
created: 2026-06-12T19:02:02+08:00
tags:
  - plan
  - cc-session-scribe
  - spec
  - framework
type: plan
related:
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/specs/scribe]]"
  - "[[cc-session-scribe/docs/specs/dream]]"
  - "[[cc-session-scribe/docs/plans/2026-06-09-framework-migration]]"
---

> **Execution shape** (per the `spec-driven-change` skill): principles → spec reconciliation →
> per-script framework edits (each diff reviewed) → example/contract cleanup → periphery docs →
> independent review per stage → approval-gated commits → VM re-run for the framework stage.
> The dev-Mac **live** plugin is a *cache copy* — editing the repo does NOT change it; reinstalling
> onto fixed code is a separate, user-confirmed gate at the end.

# Spec-Review Fixes Plan

## Source

A 5-dimension adversarially-verified spec review (2026-06-12; 49 findings verified → 46 confirmed
→ deduplicated to 20 issues: 1 blocker, ~12 major). Two issues reached the principles layer and
were ruled on by Lei (2026-06-12):

## The two governing rulings (Lei, 2026-06-12)

- **P1 — output-opacity stays as-is, absolute.** No carve-out. The lower layers come into
  compliance: the **filename-guard is demoted** from a framework-enforced requirement to a
  **contract-owned convention** (recommended; the rationale — anti-self-ingest, dream discovery
  of scribe output, date windowing — moves into authoring guidance). Verified: the runtime
  scripts already comply (they never form or check an output leaf name); the violation is
  spec-text + the planned M3 `verify-job.sh` behavior only.
- **P2 — interactive-only stays, absolute, and gains a scope note** so it can't be re-litigated:
  `claude -p` / Agent SDK bills as API usage under the new Anthropic pricing (consumes the capped
  API/Agent-SDK credit), which is why tmux is the relay layer driving Claude Code interactively.
  The principle binds **every** Claude invocation the system causes — the framework's spawns AND
  anything a job runs in its shell. A job must never invoke `claude -p`/SDK; `job-verify` flags
  contract text that calls for it.

  > **[SUPERSEDED 2026-06-22 by proposal 3ST-7: the interactive-only billing premise was
  > invalidated (Anthropic paused the 2026-06-15 split), so the P2 ruling no longer holds.]**

**Consequence of P1 worth stating plainly:** with the guard advisory, a contract that ignores the
convention can build a self-ingesting job — that is the author's own program and the author's own
risk (Prime directive). The authoring skill (M3) must carry the warning prominently.

## Stage 0 — Principles (one additive edit)

`docs/principles.md`, Interactive-only section, after the billing paragraph:

> **Scope:** this binds every Claude Code invocation the system causes — the framework's own
> spawns *and anything a job runs in its shell*. A job granted `allow-bash` technically *could*
> launch `claude -p`; it must not: that is a contract obligation, `job-verify` flags contract
> text that calls for it, and the starter jobs model the rule. The framework's own side is
> structural — it has no headless code path.

Nothing else in the principles changes.

## Stage 1 — Spec reconciliation (docs/specs/ + core)

Per file; issue numbers refer to the review's deduplicated list.

**job-agent.md**
- (#2/P1) Rewrite the filename-guard block (~:250-260): "authoritative; `job-verify` enforces" →
  **recommended layout convention** (`job-verify` *advises*). Keep the three rules as the named
  convention with their rationale; state the framework never requires them and a deviating
  contract owns the coherence consequences.
- (#10) Add `SCRIBE_RESULT: wrote|noop` to the contract section as a **hard obligation** (absent
  sentinel ⇒ SUSPECT → retry → ABORTED; units never touched; dream never fires). Cross-ref
  scribe.md for mechanism. Clarify: the sentinel is dispatch *protocol*, not output — no
  output-opacity tension.
- (#11) Add `<now>` to the component set + phase-signaling list, annotated **scribe-phase-only**;
  drop or qualify the word "closed" accordingly.
- (#12) Fix the reference-jobs table (~:347-357): daily-journal dream-out → the project's OWN
  repo; doc-updater → reviewable patch **in the store**, never in-place edits.
- (#3) `allow-bash` becomes per-phase capable: value `dream` lifts only the dream spawn; bare
  `true` keeps whole-job meaning (compat). **No `scribe` value** — YAGNI; no plausible job needs
  a shell in scribe but not dream, and a dangling half-wired value is worse than its absence (add
  it the day a job needs it). Record the justification against the principles' test (narrowest
  grant). Fix scope-prose (:160 "affects dream only" → scope selects the store-subtree grant at
  scribe time but never scribe keying).
- (#3-sibling/P2) Recast :309-311 from descriptive ("allow-bash … breaches the billing
  principle") to **normative**: the principle binds the job's shell; a job must never invoke
  `claude -p`/SDK; `job-verify` flags it.
- (#5) Mark `<n>m`/`<n>h` and the OR-interval branch of `scribe-cadence` **specified but not yet
  honored (M3)** — they parse as legal and fall back to the count default until M3 implements
  time-gating. The "no silent coercion" promise is kept at **verify time** (job-verify flags an
  interval-form cadence as "declared but not yet honored"), **not** at runtime: the runtime
  threshold function runs on every Stop, so a WARN there would fire on every event for a
  spec-legal form — wrong place, wrong noise. Runtime stays silent; the gate is honest in the doc
  + verify.
- (#6) Align the spawn-tool clamp wording with the real mechanism: workers WITH a `tools:` list
  are bounded by the native strict allowlist; the framework clamp (Stage 2) covers the
  no-`tools:`-list case.

**scribe.md**
- (#2/P1) Demote ":140-142 the one filename-guard the framework holds the contract to" →
  convention wording.
- (#4) Specify the busy-drop mechanism: a per-window **turn lock** held by the dispatcher for the
  whole drive; a contending dispatcher logs `DROPPED` and exits (safe: cursor advanced at
  dispatch, S5).
- (#9) Document `SS_SCRIBE_TURN_TIMEOUT` (default 240) and the TIMEOUT outcome (sentinel unread,
  units untouched; output written after the budget loses its dirtiness signal until a later
  wrote — permanent only for a unit's final write); the units lock-timeout consequence; the
  spawn-failure path.
- (#20) Window-name formula: `<worker>-<first8(session)>` with worker = `<job>` (single-mode) /
  `<job>--scribe` (multi-mode). Fix scope-prose (:58-59, :69-70).

**dream.md**
- (#2/P1) Demote the guard restatement at :66-69 — it currently reads as an absolute invariant
  ("a scribe leaf is **always** `<job>.md`, a dream-out leaf is **never** … so the glob can never
  re-consume") — to convention wording mirroring the scribe.md fix ("the worker Globs its scribe
  output by the conventional `<job>.md` leaf its contract uses"). This is a derivative restatement
  ("defined in [[job-agent]]"), but the absolute language must soften too or the demotion is
  incomplete. After this, confirm **no** spec asserts the framework requires the leaf shape.
- (#1) Specify the global-lock reclaim policy precisely: holder records its PID in the lockdir;
  reclaim **only if that PID is dead** (`kill -0` fails), with `SS_LOCK_REAP_SECS` (generous, e.g.
  3600) as reboot/PID-reuse fallback. Remove the false claim that `recycle.sh` sweeps this lock.
- (#8) Define **success** = driven turn reaches pane-quiescence within `SS_DREAM_TURN_TIMEOUT`
  (default 480, env-tunable); document the timeout path (watermark unchanged, unit stays dirty,
  re-dispatched next cycle — framework-imposed deadline, not just external crashes); state the
  accepted residual (a worker dying mid-turn reads as quiescence ⇒ false success); specify
  `DREAM_RESULT: wrote|noop` as a **logging-only** sentinel that never gates the watermark. Note
  it is only useful if the **dream worker emits it** — so it is a dream-phase contract convention
  (job-agent.md documents it; the examples emit it in Stage 3), symmetric to `SCRIBE_RESULT` but
  explicitly **non-gating** (absence is logged, not retried — unlike scribe, where absence is
  SUSPECT). Until a job emits it, the framework just logs "absent", which is honest.
- (#7) Honesty note: `dream-schedule` is parsed nowhere yet — every dirty unit runs on every
  tick; the gate is M3 work (m3.md owns it).
- (#14) ":54 (ISO watermark)" → "(epoch-seconds watermark)"; note `last_run` stays ISO.
- (#12) Fix the stale doc-updater aside (:93-95).

**overview.md**
- (#18) Close the install open-question (record `claude plugin marketplace add` +
  `claude plugin install cc-session-scribe@…`); add `marketplace.json` to the plugin tree;
  fix the glue table (hook.sh owns discovery/gate/diff/cursor-advance; hook-dispatcher owns
  spawn/drive/sentinel/units); log row → "always-on debug log (no rotation)".

**fixtures.md**
- (#2/P1, #11, #20) Recast the guard restatements as "the fixtures' shared convention"; add
  `<now>` to shared facts (scribe-phase-only); show the `allow-bash` key in both main.md
  snippets using the new per-phase value (`allow-bash: dream`).

**distribution.md**
- (#19) Draft the **Migration** section as a record of the executed 2026-06-10 cutover (steps,
  the reinstall gotchas: kill tmux for warm workers, directory-marketplace reads the working
  tree); keep git-URL install "(to draft)" honestly scoped (no remote yet).

**milestones.md + milestones/m3.md**
- (#16) Statuses: M0–M2 `done`, M3 `in progress`. Fix M2 "windowing / persisting what the worker
  writes" → the worker's own writes within its granted scope; M1 "(cadence/model)" → "(cadence)";
  "store partition" → `<store>/<project>` subtree grant.
- (#13) Replace m3.md's duplicated dispatch-contract block (:32-41) with a pointer to
  `docs/specs/` (SSOT) + one-line delta note; fix :77 (`.project` is retired; cwd lives in the
  units registry); M3a instruction points at the specs. Per P1, the actual demotion target is the
  "authoritative; `job-verify` enforces" claim in **job-agent.md :259-260** (already covered under
  #2/P1 above); m3.md has no concrete layout check today, so its verify-job description should
  simply state `verify-job` **advises** (warns) on the leaf convention rather than rejects — not
  "convert an existing check" (there is none yet).

## Stage 2 — Framework edits (each traced to a Stage-1 spec line)

> **Lock-primitive note (governs #1, #2, #6).** Introducing a `pid` file inside a lockdir has a
> three-site ripple, because every current lock teardown uses `rmdir`, which **fails on a
> non-empty directory** (`lib.sh:88` reclaim, `:98` release, `recycle.sh:47` sweep — all silently
> `|| true`). So the pid-file change is NOT local to acquire. The primitive becomes:
> - **acquire (PID-aware):** `mkdir` the lockdir; on success write `pid` (the holder's `$$`) into
>   it and return held. On `mkdir` failure, read the holder pid: if `kill -0` says **alive** →
>   not stale (caller decides: block-with-timeout, or try-once → drop); if **dead** (or pid file
>   absent past a small grace, or age > `SS_LOCK_REAP_SECS` ceiling for the reboot/PID-reuse case)
>   → **reclaim atomically**: `mv "$lockdir" "$lockdir.dead.$$"` (rename is atomic — only one
>   contender wins the move of a given dir; the loser's `mv` fails because the path is already
>   gone, so no double-hold), then `rm -rf` the moved-aside dir and retry `mkdir`.
> - **release / sweep:** `rm -rf` (or `rm -f "$lockdir/pid"; rmdir`) — never bare `rmdir`, which
>   now fails. recycle.sh's sweep and `ss_release_lock` both change.
> - **try-once variant** (timeout 0): used by the busy-drop turn lock — no stale-age reclaim at
>   all on a live holder; a live PID means DROP immediately, a dead PID means reclaim. This is why
>   the turn lock can't reuse the 60s-mtime path: a healthy 240s scribe turn must read as *held*,
>   never *stale*. PID-liveness is the only signal that distinguishes a long turn from a crash.

- **lib.sh** — rework `ss_acquire_lock`/`ss_release_lock` to the PID-aware primitive above; add a
  try-once / `timeout 0` mode for the turn lock. (#1, #2) Keep the `SS_LOCK_REAP_SECS` ceiling
  (generous, e.g. 3600) for reboot/PID-reuse. `ss_job_cadence_threshold`: **no runtime WARN** (it
  is command-substituted and hot-path) — leave silent-default; honesty moves to doc + verify
  (#5). Comment fixes: :461 (watermark vs units registry, drop store-mtime text), :50 ("lands in
  M1"), :534 (leaf naming = convention). (#20, #42)
- **hook-dispatcher.sh** — per-window turn lockdir (try-once PID-aware acquire) held across the
  **whole drive — from before the first paste through the sentinel read AND the SUSPECT retry**,
  released in a trap; a contending dispatcher whose try-once finds a live holder logs `DROPPED`
  and exits 0. (#4) `allow-bash`: scribe path lifts the clamp only on `true` (whole-job), never
  on `dream`. (#3)
- **dream-trigger.sh** — lift the clamp on `true` OR `dream`. (#3) Capture `DREAM_RESULT:` from
  the pane **before `ss_tmux_kill_window` at :115** (the window is destroyed immediately after the
  turn — the grep must precede the kill, same ordering the scribe side uses) and log present /
  absent + value; it **never** gates the watermark (advance-on-quiescence stays for crash-safety).
  (#8)
- **spawn-worker.sh** — read the worker's `tools:` frontmatter; if it has no explicit list, add
  **both spawn-tool names** to the clamp (`--disallowed-tools Bash Task Agent`) — the spec writes
  the tool as `Task`/`Agent` and the live name varies by claude version, so naming only one would
  no-op on the other (workers WITH a `tools:` list are already bounded by the native strict
  allowlist and need no clamp). Verify the multi-tool `--disallowed-tools` form on the VM against
  the running version. (#6) Fix the :26 comment (under bypassPermissions `--add-dir` does NOT
  bound writes; drop the "host sandbox" claim). (#33)
- **recycle.sh** — the lock sweep's `rmdir` (:47) must become `rm -rf` now that lockdirs hold a
  pid file (else the sweep silently no-ops); confirm the sweep comment doesn't claim GLOCK
  coverage. (#1, #6)

**Verify on the VM** (`testing-on-vm`): lock-steal scenario (long fake cycle + second trigger →
**skip, not steal**; killed holder → immediate reclaim; two contenders racing a dead lock → exactly
one wins, no double-hold), busy-drop (two rapid dispatches mid-turn → second logs DROPPED, no
mid-turn paste; a 240s turn is never stolen), clamp matrix (tools-list vs no-list × allow-bash
true/dream/absent; confirm the no-list worker can't spawn a sub-agent), DREAM_RESULT captured
before kill, release/sweep actually remove pid-bearing lockdirs. **Record the VM's
`claude --version`** and confirm BOTH `Task` and `Agent` are in-scope of `--disallowed-tools` on
that build; at the final reinstall gate, re-confirm the live dev-Mac build's spawn-tool name is
covered (the two-name clamp is the mitigation, but the verification must name the build it ran on).

## Stage 3 — Job-agents / examples

- Both allow-bash examples → `allow-bash: dream`; doc-updater's scribe "safe" label becomes true
  as written. (#3)
- Fix the two stale example scribe headers to include `now:`. (#11)
- Add the no-`claude -p` rule to the two examples' safety sections. (P2)
- The dream-phase examples **emit `DREAM_RESULT: wrote|noop`** as their final line (so the
  Stage-2 logging sentinel has something to read); never load-bearing. (#8) **This REPLACES the
  conflicting end-of-turn prose each example currently carries** — daily-journal/doc-updater/
  insight-observer dream sections today say either "emit no sentinel / completion is by pane-
  quiescence" or "reply with exactly: `done`"; that text must be rewritten to "emit
  `DREAM_RESULT: wrote|noop` as the final line (logging-only; the framework still detects
  completion by pane-quiescence — this never gates the watermark)", not left in place beside the
  new line.
- Soften the **filename-guard framing inside the examples** from the external-mandate tone ("the
  leaf is ALWAYS `<job>.md` … never name a scribe file anything else") to the convention tone
  ("this job follows the recommended scribe-leaf convention `<job>.md` so its dream phase can
  locate the output") — keeping the rationale, matching the Stage-1 demotion so the lowest layer
  doesn't re-assert a mandate. (#2/P1)

## Stage 4 — Periphery

- **README.md** — status (built, live), contract-owned layout description (grant =
  `<store>/<project>`; the path shown is the fixtures' convention, not framework behavior), real
  install flow. (#15)
- **.claude/CLAUDE.md** (separate dot-claude worktree commit, bundled with the pending
  charter→principles edits there) — current status, retire the "live M1 / do not disturb"
  framing, migration gate recorded as executed. (#17)

## Discipline

- Independent fresh reviewer per stage before commit (per project memory); commits are
  approval-gated; Conventional Commits.
- Framework stage lands only after the VM run is green.
- Live reinstall onto the fixed code = separate, user-confirmed gate at the very end.
- The 17 low-severity review candidates that were dropped pre-verification get one final sweep
  pass after Stage 4 (cheap; most are nits in files this plan already touches).

## Issue → stage map

| Issue | Stage | Issue | Stage |
|---|---|---|---|
| 1 lock steal | 1 (dream.md) + 2 | 11 `<now>` | 1 + 3 |
| 2 filename-guard (P1) | 1 (+ m3 verify scoping) | 12 fixture table | 1 |
| 3 allow-bash per-phase | 1 + 2 + 3 | 13 m3 contract block | 1 |
| 4 busy-drop | 1 + 2 | 14 ISO→epoch | 1 |
| 5 cadence forms | 1 (doc) + verify (M3) | 15 README | 4 |
| 6 spawn-tool clamp | 1 + 2 | 16 milestones | 1 |
| 7 schedule honesty | 1 | 17 .claude/CLAUDE.md | 4 |
| 8 dream success/sentinel | 1 + 2 + 3 | 18 overview.md | 1 |
| 9 scribe failure paths | 1 | 19 distribution.md | 1 |
| 10 SCRIBE_RESULT contract | 1 | 20 small bundle | 1 + 2 |
