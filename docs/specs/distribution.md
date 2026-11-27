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

# cc-session-scribe Spec — Authoring & Distribution

## Requirements

### Purpose

This document describes the surface of the plugin that a user sees: how a user authors and checks
a job, and how a user installs and reinstalls the plugin.

### Intent

1. *(proposed)* The `job-author` skill must guide a user to author a valid job: the layouts, the frontmatter API, the two-phase workflow and the no-`Bash`-worker rule.
2. *(proposed)* `job-verify` must check a job, and the `/verify-job` command must run that check.
3. *(proposed)* The three example jobs must together cover the matrix of grain, act, write location and layout.
4. *(proposed)* The README must cover the install, the first run, the authoring of a job and the permission setup.
5. *(proposed)* A user must install the plugin through the Claude Code plugin system: register a marketplace, then install the plugin from it.
6. *(proposed)* The maintainer reinstall script must apply the working tree to an install the same way each time, and must check that the cache equals the source.
7. *(proposed)* An end user must never need the maintainer reinstall script.
8. *(proposed)* A reinstall or a contract change must never let one in-flight turn use both the old contract and the new code.
9. *(proposed)* Install, reinstall and cutover work must run from a session that the plugin does not observe, so that the work never becomes its own observed input.

## Design

### job-author skill

Serves intent 1.

_Guides authoring a valid job: layouts, frontmatter API, the two-phase workflow, the
no-`Bash`-worker rule._

### job-verify

Serves intent 2.

_The validator and the `/verify-job` command._

### Example jobs

Serves intent 3.

_The three reference jobs (daily-journal, doc-updater, insight-observer) spanning the matrix —
grain × act × write-location × layout; defined in [[cc-session-scribe/docs/specs/job-agent|job-agent]]._

### User docs

Serves intent 4.

_README: install, first run, authoring a job, the permission setup._

### Install

Serves intent 5, 6 and 7.

The mechanism is the Claude Code plugin system (register a marketplace, then install the plugin
from it) — see [[cc-session-scribe/docs/specs/overview|overview]] → *Install & enable* for the
canonical commands. The **git-URL** path (pinning a ref, private-repo auth) is an open question
below. The **local directory-marketplace** dev path is in *Dev install & reinstall* below. Lock the
exact git-URL syntax against a target Claude Code version when this path is designed.

**Maintainer dev/test reinstall (not a user path).** `tools/test-reinstall.sh (--vm | --local
--yes)` re-applies the working tree to an install deterministically — kill tmux → uninstall →
drop the **version-keyed** cache → reinstall → **verify cache == source** — for the migrate→test
loop. The `plugin-reinstall` skill documents the workflow. End users follow the marketplace
commands above, never this script.

### Dev install & reinstall

Serves intent 5, 8 and 9.

#### How the plugin was installed (the proven dev path)

A **local directory-marketplace** — an `extraKnownMarketplaces` entry whose `directory` source
points at the dev repo — registered the plugin, which was then installed with
`claude plugin install cc-session-scribe@<marketplace>`. The canonical
`marketplace add` / `plugin install` command shapes live in
[[cc-session-scribe/docs/specs/overview|overview]] → *Install & enable*; no install commands beyond
those are invented here.

#### Reinstall gotchas (load-bearing)

The directory-marketplace install **copies** the tree into the plugin cache — it is not a symlink
— and the copy has two consequences:

- **Let an in-flight worker finish.** Reinstalling refreshes the *cache scripts*, but a worker
  **process** already mid-turn holds the contract it loaded at spawn until it exits. Workers are
  headless child processes the dispatcher owns, so there is no tmux session to kill: let the
  in-flight process finish, so a turn does not straddle the swap.
- **The directory-marketplace picks up the working tree.** `claude plugin install` from a
  *directory* marketplace copies the **working tree** (uncommitted edits included), not git
  `HEAD` — so an uncommitted fix can be pushed live by reinstalling, but the cache then sits ahead
  of `HEAD` until the change is committed.

#### Running from a non-observed session

Each step above must be run from a session the plugin is **not** observing, so the cutover work
does not become its own observed input.

## Acceptance criteria

- [ ] The `job-author` skill names the single-file and folder layouts, each frontmatter key, both phases and the no-`Bash`-worker rule. (Intent 1)
- [ ] `/verify-job` on a job with an invalid frontmatter key reports a failure. `/verify-job` on a valid example job reports a pass. (Intent 2)
- [ ] Each value of grain, act, write location and layout in the matrix of [[cc-session-scribe/docs/specs/job-agent|job-agent]] occurs in at least one example job. (Intent 3)
- [ ] The README has a section for the install, the first run, the authoring of a job and the permission setup. (Intent 4)
- [ ] The two commands of overview → *Install & enable* install the plugin, and its `Stop` hook fires on the next turn. (Intent 5)
- [ ] After `tools/test-reinstall.sh --local --yes`, the script reports that the cache equals the source, and a change in the working tree shows in the cache. (Intent 6)
- [ ] The README install steps do not name `tools/test-reinstall.sh`. (Intent 7)
- [ ] A reinstall while a worker turn is in progress does not change the contract that the turn uses, and the next turn uses the new contract. (Intent 8)
- [ ] The reinstall steps tell the maintainer to run them from a session that the plugin does not observe. (Intent 9)

## Open questions

- **git-URL install** — how does a user install from a git URL: the pinning of a ref and the
  auth for a private repo? Lock the syntax against a target Claude Code version.
- **Sections with no design** — *job-author skill*, *job-verify*, *Example jobs* and *User docs*
  hold only a scope line. What is the design of each?
- **Warm scribe and a contract change** — a warm scribe worker resumes one Claude session per
  `(observed-session, job)` across turns. Does a resumed session load a changed job-agent
  contract on its next turn, or does it keep the old contract? *Reinstall gotchas* does not say.
- **The kill-tmux step** — `tools/test-reinstall.sh` still kills the `cc-session-scribe` tmux
  session, but the headless transport has no tmux session. Does the script keep this step?
