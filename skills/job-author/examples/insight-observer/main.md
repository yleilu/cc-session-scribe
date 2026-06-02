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
insights gathered from all projects rather than one project at a time.

## Roles

- **`insight-observer--scribe`** (`scribe.md`, sonnet) — on each scribe diff,
  notes cross-cutting friction, recurring patterns, and pain points worth a
  global config improvement. Appends dated, project-tagged entries to
  `<store>/insights.md`.
- **`insight-observer--dream`** (`dream.md`, opus) — twice daily, reads the
  accumulated cross-project insights, synthesizes recurring patterns, and drafts
  improvements to `~/.claude`. SAFE-MODE: it never edits the live `~/.claude`;
  it stages edits in a throwaway git **worktree** on a review branch, has the
  reviewer vet each change, and writes a summary plus the worktree path to
  `<store>/proposed-claude-changes.md` for the user to review and merge.
- **`insight-observer--reviewer`** (`reviewer.md`, sonnet) — a read-only judge.
  Given a proposed `~/.claude` change (rationale + diff), returns a short
  keep/drop verdict with reasoning.

## Workflow

1. **Observe (per session, every 5 messages).** The scribe worker receives a
   `[scribe diff … store:<DIR>]` block. It extracts genuine friction signals
   from the transcript diff and appends them to `<DIR>/insights.md`, one dated
   and project-tagged entry per observation. Idempotent: keyed by date + source.

2. **Synthesize + propose (08:00 and 20:00).** The dream worker receives a
   `[dream … store:<DIR> since_epoch:N]` block. Because the job is global,
   `<DIR>` aggregates insights from all projects. The dream worker:
   - reads the new insights under `<DIR>`,
   - clusters them into recurring cross-project patterns,
   - drafts candidate improvements to `~/.claude` (CLAUDE.md, rules, skills),
   - creates a git worktree of the `~/.claude` repo on a review branch and
     applies each candidate edit *there* (never to the live tree),
   - spawns `insight-observer--reviewer` (via the Agent tool) to vet each
     proposed change, keeping only those the reviewer approves,
   - writes `<DIR>/proposed-claude-changes.md` summarizing the kept changes and
     the worktree path for the user to inspect and merge.

3. **Review + merge (human, out of band).** The user reads
   `proposed-claude-changes.md`, inspects the worktree, and decides what to
   merge. The job never mutates the live `~/.claude` itself.

## Safety

- SOAK / SAFE-MODE: dream acts are review-only. No edits ever land in the live
  `~/.claude` tree; all proposed changes live in a throwaway worktree and a
  summary doc under the store.
- Workers write only inside their allowlist: the store subtree (`<DIR>`) and the
  declared `dirs` (`~/.claude/**`, used to create/operate the worktree). Writes
  outside the allowlist are denied by the driver.
- `allow-bash: true` is required because the dream worker runs `git worktree`.
- Extra write dirs are declared in `dream.md` (the role that needs them).
