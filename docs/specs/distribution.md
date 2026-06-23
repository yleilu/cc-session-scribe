---
title: cc-session-scribe Spec — Authoring & Distribution
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - distribution
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
---

# Spec — Authoring & Distribution

> Status: the user-facing surface — authoring jobs, examples, install, migration. The plugin is
> **built and live** (the 2026-06-10 cutover is recorded below); the authoring/distribution
> sections (job-author skill, job-verify, git-URL install) are M3 work and marked `(to draft)`
> in place.

## Summary

_How a user authors and validates a job, and how the plugin is installed and migrated to._
— _(to draft)_

## job-author skill

_Guides authoring a valid job: layouts, frontmatter API, the two-phase workflow, the
no-`Bash`-worker rule._ — _(to draft)_

## job-verify

_The validator and the `/verify-job` command._ — _(to draft)_

## Example jobs

_The three reference jobs (daily-journal, doc-updater, insight-observer) spanning the matrix —
grain × act × write-location × layout; defined in [[cc-session-scribe/docs/specs/job-agent|job-agent]]._ — _(to draft)_

## User docs

_README: install, first run, authoring a job, the permission setup._ — _(to draft)_

## Install

The mechanism is the Claude Code plugin system (register a marketplace, then install the plugin
from it) — see [[cc-session-scribe/docs/specs/overview|overview]] → *Install & enable* for the
canonical commands. The **git-URL** path (pinning a ref, private-repo auth) is **(to draft)**: no
git remote is configured yet, so the only proven install is the **local directory-marketplace**
dev path recorded under *Migration* below. Lock the exact git-URL syntax against a target Claude
Code version when this section is drafted.

**Maintainer dev/test reinstall (not a user path).** `tools/test-reinstall.sh (--vm | --local
--yes)` re-applies the working tree to an install deterministically — kill tmux → uninstall →
drop the **version-keyed** cache → reinstall → **verify cache == source** — for the migrate→test
loop. The `plugin-reinstall` skill documents the workflow. End users follow the marketplace
commands above, never this script.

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

A **local directory-marketplace** — an `extraKnownMarketplaces` entry whose `directory` source
points at the dev repo — registered the plugin, which was then installed with
`claude plugin install cc-session-scribe@<marketplace>`. The canonical
`marketplace add` / `plugin install` command shapes live in
[[cc-session-scribe/docs/specs/overview|overview]] → *Install & enable*; no install commands beyond
those are invented here.

### Reinstall gotchas (load-bearing)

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
- **The directory-marketplace picks up the working tree.** `claude plugin install` from a
  *directory* marketplace copies the **working tree** (uncommitted edits included), not git
  `HEAD` — so an uncommitted fix can be pushed live by reinstalling, but the cache then sits ahead
  of `HEAD` until the change is committed.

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

Each step above must be run from a session the plugin is **not** observing, so the cutover work
does not become its own observed input.

## Open questions

- _(to draft)_
