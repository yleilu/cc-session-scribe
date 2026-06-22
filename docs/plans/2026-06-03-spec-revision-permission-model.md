---
title: "Spec Revision — Worker Permission Model (Issue 1)"
created: 2026-06-03T16:50:00+08:00
tags:
  - plan
  - cc-session-scribe
  - spec
  - permissions
type: plan
related:
  - "[[cc-session-scribe/docs/specs/job-agent]]"
  - "[[cc-session-scribe/docs/plans/2026-06-03-issue1-acceptedits-allowrules]]"
---

# Spec Revision — Worker Permission Model (Issue 1, spec-first)

> **Workflow:** revise the spec (this doc) → review → commit the spec → *then* implement
> the plugin to match (the separate `issue1-acceptedits-allowrules` plan).

**Goal:** Bring the documented permission/safety model in line with what was **proven by
live test on 2026-06-03**, so the implementation has a correct spec to build to. No code
in this plan — spec edits only.

**Facts the spec must now reflect (test-verified):**
1. claude **v2.1.x `acceptEdits` prompts even on in-scope `--add-dir` writes** (regression).
2. A `--settings` `permissions.allow` list (`Write(<dir>/**)`/`Edit(<dir>/**)`) **silences
   in-scope writes while out-of-scope writes still prompt** — so it's the fix, and it does
   **not** suppress the tool clamp.
3. **`bypassPermissions` does NOT honour `--add-dir`** — a bypass-mode worker wrote a file
   outside every granted dir. So `--add-dir` is a write boundary **only under `acceptEdits`**.
4. Therefore: **safe jobs → `acceptEdits` + allow-list**; **`allow-bash` jobs →
   `bypassPermissions`** (unconfined, by design).

**Scope:** `docs/specs/job-agent.md` (primary) + a consistency sweep of the spec set. The
charter `core-constraints.md` is checked but expected to stand (it speaks of `allow-bash`
as an opt-in, not the mechanism).

---

## Task 1: Revise the auto-approve + mode statements (`job-agent.md` ~:247, ~:259)

- [ ] **Step 1: Replace `:247`** — old: *"In-scope writes **auto-approve under `acceptEdits`
  (no prompt)**."* — new:

> In-scope writes **auto-approve with no prompt**. (claude **v2.1.x** regressed to prompt
> even on in-scope `--add-dir` writes, so safe-write workers are spawned with a generated
> `--settings` **allow-list** — `Write(<dir>/**)`/`Edit(<dir>/**)` per granted dir — which
> restores the silent in-scope write. An **out-of-scope** write still raises a prompt.)

- [ ] **Step 2: Replace `:259–260`** — old: *"Workers run **`acceptEdits`, never
  `bypassPermissions`** (a parent's bypass/accept mode is inherited by sub-agents and
  cannot be overridden)."* — new:

> **Safe-write workers run `acceptEdits`** (plus the generated allow-list above);
> **`allow-bash` workers run `bypassPermissions`** (their declared whole-envelope grant —
> see *No `Bash`*). A worker's mode is inherited by any sub-agent it spawns and cannot be
> overridden, so the framework selects the mode **per job at the top-level spawn**.

- [ ] **Step 3:** Verify the surrounding "driver's only job is to DENY any prompt … no path
  parsing" (`:247–249`) still reads true — it does: with the allow-list, a prompt now only
  appears for genuinely out-of-scope writes, so the dumb-driver design is *restored*, not
  changed. Add half a sentence making that explicit if helpful.

## Task 2: Correct the `--settings` verified-fact (`job-agent.md` V4, ~:339)

- [ ] **Step 1: Replace** old: *"CLI flag preferred over `--settings` (which a prior spike
  found suppressive)."* — new:

> The **Bash clamp** uses the CLI flag `--disallowed-tools` — a prior spike found
> `--settings` suppressed the *tool set*. `--settings` is used **only** for the permission
> **allow-list** (verified 2026-06-03: it pre-approves `Write`/`Edit` to granted dirs and
> does **not** affect the `--disallowed-tools` clamp). The two are independent.

## Task 3: Correct the `--add-dir` boundary claim (`job-agent.md` V5, ~:340–346)

- [ ] **Step 1: Replace** the *":341 `acceptEdits` auto-approves in-dir writes (no prompt)
  and never executes out-of-dir writes"* + *":342–344 the no-out-of-dir-write block holds in
  both modes"* with a mode-explicit statement:

> **Under `acceptEdits` (+ allow-list):** in-dir writes auto-approve; an out-of-dir write
> raises a prompt that the send-keys driver **denies** — so `--add-dir` **is** the write
> boundary (the no-stall property still holds only *headless*; *interactive* relies on the
> driver). **Under `bypassPermissions`:** `--add-dir` is **NOT** a write boundary —
> verified 2026-06-03, a bypass-mode worker wrote a file outside every granted dir. So
> `allow-bash` (bypass) workers are **unconfined by `--add-dir`**, consistent with
> `allow-bash` being the whole-envelope grant. **The `--add-dir` write block is an
> `acceptEdits` property, not a universal one.**

- [ ] **Step 2:** Reconcile `:269–274` (the `allow-bash` "write anywhere regardless of
  `--add-dir`" paragraph) — it already says this; add a parenthetical that this is now
  **structural** (bypass mode), not only because a shell can evade `--add-dir`.

## Task 4: Charter + consistency sweep

- [ ] **Step 1:** Read `docs/core-constraints.md` around the `allow-bash` mention (~:75) and
  any permission-mode assertion; confirm it stands (opt-in framing, no `acceptEdits`-universal
  claim). Edit only if it contradicts the above.
- [ ] **Step 2:** Sweep the spec set for now-stale phrasings and reconcile each:
```bash
grep -rn -iE "never bypassPermissions|auto-approves? .*no prompt|holds in (both|either) mode|settings.*suppress" docs/specs docs/core-constraints.md docs/core.md
```
- [ ] **Step 3:** Confirm `fixtures.md` / `scribe.md` / `dream.md` don't restate the old
  "acceptEdits, no prompt" model; patch any that do.

## Task 5: Review gate

- [ ] **Step 1:** Re-read the revised `job-agent.md` permission/safety section end-to-end for
  internal consistency: the **allow-list** (Task 1), the **`--settings` use** (Task 2), the
  **mode-specific `--add-dir` boundary** (Task 3), and the **`allow-bash` unconfined**
  paragraph all agree.
- [ ] **Step 2:** Present the diff for human review; on approval, **commit the spec**
  (`docs(spec): worker permission model — acceptEdits+allow-list for safe jobs, bypass for allow-bash`).

---

## Self-Review
- **Coverage of the 4 facts:** v2.1.x prompt regression → Task 1; `--settings` for allow-list
  (not clamp) → Task 2; bypass ignores `--add-dir` → Task 3; safe vs allow-bash mode split →
  Tasks 1 & 3.
- **No code** — this plan only revises documentation; the matching plugin edits live in
  `2026-06-03-issue1-acceptedits-allowrules.md` and run *after* this spec is approved.
- **Risk:** the V4/V5 "verified facts" are being *corrected* by newer tests; the plan keeps the
  original observations' intent (the Bash clamp still uses the CLI flag; the no-stall property
  is still headless-only) while fixing the now-falsified claims.
