---
cc-session-scribe: insight-observer
scope: global
scribe-cadence: 5msg
dream-schedule: "08:00, 20:00"
allow-bash: true
---

# insight-observer

A multi-agent cc-session-scribe job that watches every project for cross-cutting
friction and recurring pain points, then twice a day synthesizes those
observations into concrete, reviewed proposals for improving the user's global
Claude Code configuration (`~/.claude`).

This is a `global`-scope job: a single cross-project run, so its store spans the
insights gathered from all projects rather than one project at a time. Because it
is project-less, the scribe-out lives under a fixed `_global` partition and the
project is tagged in the entry *content*, not in the path.

## Roles

- **`insight-observer--scribe`** (`scribe.md`, sonnet) — on each scribe diff,
  notes cross-cutting friction, recurring patterns, and pain points worth a
  global config improvement. Appends dated, project-tagged entries to its
  scribe-out `~/.cc-session-scribe/store/_global/<date>/<session>/insight-observer.md`.
- **`insight-observer--dream`** (`dream.md`, opus) — twice daily, reads the
  accumulated cross-project insights, synthesizes recurring patterns, and drafts
  improvements to `~/.claude`. SAFE-MODE: it never edits the live `~/.claude`;
  it stages edits in a throwaway git **worktree** on a review branch, has the
  reviewer vet each change, and writes a summary plus the worktree path to its
  dream-out `~/.cc-session-scribe/store/_global/proposals/<date>.md` for the user
  to review and merge.
- **`insight-observer--reviewer`** (`reviewer.md`, sonnet) — a read-only judge.
  Given a proposed `~/.claude` change (rationale + diff), returns a short
  keep/drop verdict with reasoning.

## Paths (the contract builds these from the dispatch header)

The framework grants whatever each role declares in `dirs:` (a leading `~`
expands to `$HOME`, a trailing `/**` is stripped), so on a default install
`dirs: ["~/.cc-session-scribe/store/**"]` grants `--add-dir ~/.cc-session-scribe/store`
— the whole store root. Each role then **constructs its own path** under that
root from the dispatch header (`session`, `project`) plus today's date:

- scribe-out: `~/.cc-session-scribe/store/_global/<date>/<session>/insight-observer.md`
  (leaf is `<job>.md`; `<session>` from the header; `_global` is fixed — project-less).
- dream-out: a `~/.claude` worktree (staged) **and** a proposal at
  `~/.cc-session-scribe/store/_global/proposals/<date>.md`
  (leaf is `<date>.md`, never `<job>.md` — anti-self-ingest).

`<date>` = today (`YYYY-MM-DD`, from the worker's own session context — no Bash
needed). The filename-guard holds: scribe writes `insight-observer.md`; dream
writes `<date>.md`.

## Workflow

1. **Observe (per session, every 5 messages).** The scribe worker receives a
   `[scribe diff session:<SID> job:insight-observer project:<PROJ> cursor:a->b store:<GRAIN>]`
   header. It extracts genuine friction signals from the transcript diff and
   appends them to `~/.cc-session-scribe/store/_global/<date>/<session>/insight-observer.md`,
   one dated, project-tagged entry per observation. Idempotent: keyed by date +
   project + title. It ends each turn with `__SCRIBE_RESULT__: wrote` (or
   `__SCRIBE_RESULT__: noop`).

2. **Synthesize + propose (08:00 and 20:00).** The dream worker receives a
   `[dream … store:<DIR> since_epoch:N]` block. Because the job is global, it
   reads the `_global` partition aggregating insights from all projects. The
   dream worker:
   - globs its scribe-out `~/.cc-session-scribe/store/_global/**/insight-observer.md`
     and windows to entries newer than `since_epoch:N`,
   - clusters them into recurring cross-project patterns,
   - drafts candidate improvements to `~/.claude` (CLAUDE.md, rules, skills),
   - creates a git worktree of the `~/.claude` repo on a review branch and
     applies each candidate edit *there* (never to the live tree),
   - spawns `insight-observer--reviewer` (via the Agent tool) to vet each
     proposed change, keeping only those the reviewer approves,
   - writes its dream-out `~/.cc-session-scribe/store/_global/proposals/<date>.md`
     summarizing the kept changes and the worktree path for the user to inspect
     and merge. For the same-day 08:00 + 20:00 runs, it appends **two
     timestamped sections** within the one `<date>.md` so the evening run never
     clobbers the morning's proposal.

3. **Review + merge (human, out of band).** The user reads
   `~/.cc-session-scribe/store/_global/proposals/<date>.md`, inspects the
   worktree, and decides what to merge. The job never mutates the live
   `~/.claude` itself.

## Safety

- SOAK / SAFE-MODE: dream acts are review-only. No edits ever land in the live
  `~/.claude` tree; all proposed changes live in a throwaway worktree and a
  summary doc under the store.
- Workers write only inside their granted allowlist: the store root
  (`~/.cc-session-scribe/store`, from each role's `dirs`) and — for the dream
  role — `~/.claude` (used to create/operate the worktree).
- `allow-bash: true` is required because the dream worker runs `git worktree`;
  it therefore runs `bypassPermissions` (unconfined by `--add-dir`), so the
  worker must keep itself strictly inside the two declared subtrees.
- Extra write dirs are declared in each role's `dirs:` (scribe: the store;
  dream: the store + `~/.claude`).
