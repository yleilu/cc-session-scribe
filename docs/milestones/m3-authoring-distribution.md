---
title: M3 — Authoring, examples & distribution
created: 2026-05-30T22:15:06+08:00
tags:
  - milestone
  - cc-session-scribe
type: milestone
status: active
---

# M3 — Authoring, examples & distribution

## Goal

A user can author and validate a new job from the skill + examples, and install
the plugin cleanly. Includes migration from the live M1 system.

The scope has three stages:

- **M3a — Authoring.** A user can author and validate a new job from the skill + an example.
- **M3b — Distribution & install.** A clean install from a git URL, with the dream scheduler running.
- **M3c — Migration off the live M1 system (HUMAN-GATED).** Retire the maintainer's live
  `~/.claude/scripts/session-scribe/` M1 system and cut over to the plugin — **only on explicit
  user confirmation**, run from a non-observed session.

## Scope

1. `job-author` skill (+ `job-verify` polish); example jobs spanning the axes —
   **daily-journal** (single, auto per-project, dream creates-in-project), **doc-updater** (multi,
   auto per-project, dream writes a reviewable patch-in-store, never edits the tree), and
   **insight-observer** (multi + reviewer-helper,
   scope: global, modify-global); user docs; git-URL install + verify; migration steps off
   the live M1 `session-scribe`.
2. Carried forward from M2: **`dream-schedule` due-check (clock/interval) + bash-3.2 BSD `date -j` math.** M2's cycle
   runs **all dirty units** on direct/forced invocation. M3 adds schedule-gating so a
   *timer-driven* cycle only runs jobs whose `dream-schedule` fires (per `last_run` + the
   schedule grammar), in the machine-local TZ. (Salvage the formula + the seconds-jitter fix
   noted in the design discussion.)
3. Carried forward from M2: **Scheduler registration on enable (S9 cross-platform installer).** Register a recurring
   trigger for `dream-trigger.sh`: a launchd `LaunchAgent` (macOS) or a `systemd` timer / cron
   entry (Linux). A plugin can't auto-install a `LaunchAgent`, so this is an explicit setup
   step the `job-author`/install flow walks the user through.
4. Carried forward from M2: **(Optional) a force-run command.** A thin `commands/cc-session-scribe-dream.md` wrapping
   `dream-trigger.sh [job]` — deferred in M0; trivial to add here if wanted.
5. M3a: **`skills/job-author/SKILL.md`** — authoring guidance: the two layouts (single-file vs
   `<job>/` folder + `main.md`); the frontmatter API (`cc-session-scribe`, `scribe-cadence`,
   `dream-schedule`, `scope`, `dirs`, `allow-bash`, native `model`); the `<job>--scribe` /
   `<job>--dream` naming; **the dispatch contract** (see *Findings*) (what each worker receives + where to
   write); the structural no-`Bash` rule (and the `allow-bash` opt-in); and **idempotency for
   modify-acts** (the gap the fixtures surfaced — convergent edits, not just keyed appends).
6. M3a: **`agents/job-author.md`** — the one framework agent; reads the skill, scaffolds a job into
   `~/.claude/agents/`, and runs job-verify.
7. M3a: **`scripts/verify-job.sh` (job-verify)** — validate: the `cc-session-scribe` tag; the worker
   agent(s) registered (`<job>` / `<job>--scribe` / `<job>--dream`); cadence/schedule grammar
   (positive ints, valid clock times); `scope` ∈ {omitted, `global`}; `dirs` parses; flag
   broad/sensitive `dirs` (e.g. `~/.claude`); confirm at least one phase. The scribe-leaf naming
   (`<job>.md`) is a contract-owned **convention**, not framework-enforced — `verify-job`
   **advises** (warns) on it, it does **not** reject (see
   [[cc-session-scribe/docs/specs/job-agent|specs/job-agent]] for the convention). Reuse the lib
   parsers.
8. M3a: **`skills/job-author/examples/`** — the three reference jobs as **real, copy-ready** agents
   implementing the dispatch contract:
   - **daily-journal** (single; auto per-project; dream creates one journal per project in the
     project's own repo at `<project-root>/daily-journal/<date>.md`).
   - **doc-updater** (multi: `main.md` + `--scribe` + `--dream`; auto per-project; the dream
     writes a reviewable git patch at `<store>/<project>/docs/<date>.patch` and never edits the
     project's working tree — exercises the project-dir grant resolved from the units registry).
   - **insight-observer** (multi + `--reviewer` helper; `scope: global`; dream edits `~/.claude`
     via declared `dirs`, gated by the job's own reviewer).
9. M3b: **Publish-ready repo:** confirm `plugin.json` + `marketplace.json` install from a **git URL**
   (`claude plugin marketplace add <git-url>`), not just a local path.
10. M3b: **Scheduler install** (scope item 3): a small `scripts/install-scheduler.sh` that detects the
    OS and registers launchd / systemd-timer / cron to run `dream-trigger.sh` on an interval;
    documented + idempotent; uninstall counterpart.
11. M3b: **`dream-schedule` evaluation** (scope item 2) wired into the timer-driven cycle.
12. M3b: **User docs (README):** install, first-run, authoring-a-job, the permission model, enabling
    the scheduler. Capture the **install-verify gotchas** (salvaged from the legacy review):
    plugin hooks do **not** appear in `~/.claude/settings.json` (verify via `claude plugin list`
    + tailing the log); and registering a hook via `--settings <path>` *suppressed* firing.
13. M3c: **Pre-cutover (safe, no gate):** document the steps; dry-run on the VM.
14. M3c: **Cutover steps (gated):** stop the live M1 (`tmux kill-session -t session-scribe`); remove
    its `Stop` hook from `~/.claude/settings.json` — **caveat:** `jq 'del(.hooks.Stop)'` strips
    **all** Stop hooks, so filter to the one whose command references `session-scribe`, and warn
    if others exist; archive the old state (`~/.session-scribe.*`) and vault path; then enable the
    plugin's hook + scheduler. The two systems must **never run live simultaneously** (they'd
    observe each other's workers).
15. M3c: **This milestone's cutover is the explicit user-confirmed gate** (principles + project
    brief). It is **not** executed autonomously.
16. Open decision: **Scheduler default cadence** (e.g. dream every 6h vs nightly) and the OS targets to support
    in v1 (macOS launchd only, or Linux too).
17. Open decision: **`dream-schedule` grammar scope for v1** — how much of the clock/interval grammar to
    implement now vs. keep "forced cycle runs all dirty" as the floor.
18. Open decision: **job-verify strictness** — warn vs refuse on sensitive `dirs` / malformed frontmatter.
19. Open decision: **Repo go-public / remote** — M3 implies a git URL; the `.claude/CLAUDE.md` VM-host note must
    move to a gitignored local file before adding a public remote (flagged in the brief).
20. Build/test rules (unchanged): Build on the Mac; **all testing on the OCI VM** (the dev Mac runs the live M1). Reuse the
    M0–M2 VM harness (synthetic payloads + `dream-trigger.sh` direct invocation + a local
    marketplace install). Each sub-milestone committed on completion.

## Exit criteria

- [ ] A new user authors a working job from the skill + an example; install
  and verify are documented and validated on the VM; migration is rehearsed.
- [ ] M3a: on the VM, `job-author` scaffolds a job from an example; job-verify accepts it and
  rejects a deliberately-malformed one; a scribe turn + a forced dream cycle for the new job both
  run end-to-end (reusing the M1/M2 test harness).
- [ ] M3b: on a clean VM user, git-URL install → plugin enabled → a scribe turn writes to the
  store → the scheduler fires a dream cycle that acts → all verified.

## Out of scope

- None.

## Supersedes

- None.

## Specs

- [[cc-session-scribe/docs/specs/distribution|specs/distribution]]
- [[cc-session-scribe/docs/specs/job-agent|specs/job-agent]]
- [[cc-session-scribe/docs/specs/overview|specs/overview]]

## Findings

- **Install mechanism is resolved** (was the "exact install CLI" open question): a local
  marketplace — `claude plugin marketplace add <path|git-url>` then
  `claude plugin install cc-session-scribe@<marketplace>` — installs and enables the plugin;
  the Stop hook fires; `claude plugin validate` passes. The repo ships
  `.claude-plugin/{plugin.json,marketplace.json}`.
- **The dispatch contract the example jobs must implement** is now concrete — the SSOT is
  [[cc-session-scribe/docs/specs/job-agent|specs/job-agent]] (the contract; component set incl.
  the scribe-phase-only `<now>` and the `SCRIBE_RESULT`/`DREAM_RESULT` sentinels), with the
  per-phase dispatch payloads in [[cc-session-scribe/docs/specs/scribe|specs/scribe]] and
  [[cc-session-scribe/docs/specs/dream|specs/dream]]. Delta since this plan was drafted: the
  dream worker resolves the unit's project cwd from the **units registry** (the retired
  `.project` sidecar is gone), and the store grant is the tight `<store>/<project>` subtree.
- **Workers are `claude --agent <name>` (single = `<job>`; multi = `<job>--scribe` /
  `<job>--dream`)**, spawned with `--permission-mode acceptEdits --add-dir <allowlist>
  --disallowed-tools Bash` + `CC_SESSION_SCRIBE_WORKER=1`. job-verify already skips a job whose
  worker isn't registered.
