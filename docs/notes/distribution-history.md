---
title: Distribution Spec History
created: 2026-11-27T16:44:38+08:00
tags:
  - note
  - cc-session-scribe
  - history
type: note
---

# Distribution Spec History

This note keeps the status text and the migration history that the spec migration of
2026-11-27 removed from [[cc-session-scribe/docs/specs/distribution|the distribution spec]]. A
spec holds design only. This note is a record, not a design. The text below is the old text, as
it was.

## Status header

> Status: the user-facing surface — authoring jobs, examples, install, migration. The plugin is
> **built and live** (the 2026-06-10 cutover is recorded below); the authoring/distribution
> sections (job-author skill, job-verify, git-URL install) are M3 work and marked `(to draft)`
> in place.

The old *Summary* section held only this line: "_How a user authors and validates a job, and how
the plugin is installed and migrated to._ — _(to draft)_". The sections *job-author skill*,
*job-verify*, *Example jobs*, *User docs* and *Open questions* each carried the mark
"— _(to draft)_".

## Install: status phrase

> The **git-URL** path (pinning a ref, private-repo auth) is **(to draft)**: no git remote is
> configured yet, so the only proven install is the **local directory-marketplace** dev path
> recorded under *Migration* below.

## Migration off the live session-scribe

> This is a **record of the executed cutover**, not a forward-looking plan. The teardown the older
> drafts gated on has happened: the plugin is built and went **live on the dev Mac** via this
> path; the contract-owns-layout code was migrated and re-installed **2026-06-10**. The
> "don't disturb the live M1" constraint that older docs carry is historical — see
> [[cc-session-scribe/docs/specs/overview|overview]] for the current status.

### What was retired

The user's pre-plugin `session-scribe` (under `~/.claude/`) was retired in full **before the
2026-06-10 cutover** — its `Stop` hook, scripts, agent, and state removed (archived reversibly
beforehand). The two systems never ran live simultaneously (they would have observed each other's
workers); the retirement was the explicit, user-confirmed gate that preceded going live.

### How the plugin was installed (the proven dev path)

The spec keeps this subsection, in *Dev install & reinstall*.

### Reinstall gotchas: the old text

> **3ST-7 design note.** Under the headless `claude -p --resume` redesign the `cc-session-scribe`
> **tmux session goes away** — workers become headless child processes the dispatcher owns, and
> scribe is **warm again** (resumed per `(session, job)`). The **kill-tmux** gotcha below applies to
> the **current code** (still interactive tmux until the 3ST-7 code follow-up); after the migration the
> equivalent care is to let an in-flight worker **process** finish — it holds the contract it loaded
> at spawn until it exits; there is no tmux session to kill.

The directory-marketplace install **copies** the tree into the plugin cache — it is not a symlink
— and the copy has two consequences that bit the cutover:

- **Kill tmux before reinstalling (current code, pre-3ST-7).** Reinstalling refreshes the *cache scripts*, but a worker
  **already mid-turn** in the `cc-session-scribe` tmux session keeps the **old contract it loaded
  at spawn** until that turn ends. Under the **cold-uniform** model (proposal 3ST-5) there is no
  *persistent* warm worker to go stale across turns — each dispatch spawns a fresh cold worker that
  loads the current contract and whose window is killed after the turn, so the next dispatch already
  picks up the new code. Still, to keep an in-flight turn from straddling the swap, run
  `tmux kill-session -t cc-session-scribe` after any reinstall or contract change. (Historical
  symptom, from the pre-cold-uniform cutover: the migrated framework dispatched correctly while a
  stale **warm** worker still wrote an old-layout leaf at the store root.)

The second bullet (*The directory-marketplace picks up the working tree*) stays in the spec.

### The 2026-06-10 migrated-code cutover

The contract-owns-layout migration went live by **uninstall + reinstall** through the same
directory marketplace (to refresh the cache from the migrated tree), **re-registering the three
migrated fixtures** into `~/.claude/agents/`, and **clearing the old-grain store**; the
pre-migration store, state, and agents were archived reversibly first. All three acceptance
criteria were **verified live**: the store was reviewable in the vault; the scribe `Stop` hook
fired **organically** on a real session and logged; and the scheduled (launchd) dream ran, logged
its cycle, and produced an artifact. The post-migration store layout and per-job dream-out
locations are owned by each contract — see
[[cc-session-scribe/docs/specs/fixtures|fixtures]] for the reference jobs' acts and locations.

### Running from a non-observed session

The spec keeps this subsection, in *Dev install & reinstall*.
