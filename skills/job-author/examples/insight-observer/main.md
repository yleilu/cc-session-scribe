---
cc-session-scribe: insight-observer
scope: global
scribe-cadence: 5msg
dream-schedule: "08:00, 20:00"
allow-bash: dream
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
  scribe-out `<store>/_global/<date>/<session>/insight-observer.md`.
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

This is a `scope: global` job, so the framework grants the **`<store>/_global`
subtree by default** at spawn — no `dirs` needed for the store. Each role then
**constructs its own path** under that subtree from the dispatch header:

- scribe-out: `<store>/_global/<date>/<session>/insight-observer.md`
  (`<store>` from the scribe header's `store:` token (the base) and `<date>` from
  its `date:` token; leaf is `<job>.md`; `<session>` from the header; `_global`
  is the fixed partition — project-less).
- dream-out: a `~/.claude` worktree (staged) **and** a proposal at
  `<store>/_global/proposals/<date>.md`
  (`<store>` from the dream header's `store:` token and `<date>` from its `date:`
  token; leaf is `<date>.md`, conventionally NOT `<job>.md` — anti-self-ingest).

Both headers carry `<date>` as the `date:` token (today, `YYYY-MM-DD`, supplied by
the framework); each role reads `<store>` and `<date>` from its own header. By the
leaf-naming convention this job follows, the scribe leaf is `<job>.md`
(`insight-observer.md`) so the dream phase can locate it, and a dream-out leaf is
conventionally NOT `<job>.md` (`<date>.md` — anti-self-ingest).

## Workflow

1. **Observe (per session, every 5 messages).** The scribe worker receives a
   `[scribe diff session:<SID> job:insight-observer project:<PROJ> date:<DATE> now:<HH:MM> cursor:a->b store:<STORE-BASE> nonce:<NONCE>]`
   header (`store:` is the opaque store base; `date:` is today, supplied by the
   framework; `nonce:` is a fresh per-turn token the worker echoes in its
   sentinel). It extracts genuine friction signals from the transcript diff and
   appends them to `<store>/_global/<date>/<session>/insight-observer.md`,
   one dated, project-tagged entry per observation. Idempotent: keyed by date +
   project + title. It ends each turn — as its last line — with
   `SCRIBE_RESULT(<nonce>): wrote` (or `SCRIBE_RESULT(<nonce>): noop`), echoing
   the header's nonce.

2. **Synthesize + propose (08:00 and 20:00).** The dream worker receives a
   `[dream job:insight-observer project:<PROJ> cwd:<CWD> date:<DATE> store:<STORE-BASE> scope:global since_epoch:N nonce:<NONCE>]`
   block — it composes its `_global` paths from the `store:` and `date:` tokens
   (the `project:`/`cwd:` tokens are unused for a global job). Because the job is
   global, it reads the `_global` partition aggregating insights from all
   projects. The dream worker:
   - globs its scribe-out `<store>/_global/**/insight-observer.md`
     and windows to entries newer than `since_epoch:N`,
   - clusters them into recurring cross-project patterns,
   - drafts candidate improvements to `~/.claude` (CLAUDE.md, rules, skills),
   - creates a git worktree of the `~/.claude` repo on a review branch and
     applies each candidate edit *there* (never to the live tree),
   - spawns `insight-observer--reviewer` (via the Agent tool) to vet each
     proposed change, keeping only those the reviewer approves,
   - writes its dream-out `<store>/_global/proposals/<date>.md` (composed from the
     dream header's `store:` + `date:` tokens)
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
- Workers write only inside their granted allowlist: the `<store>/_global`
  subtree (granted by default for this global job) and — for the dream role —
  `~/.claude` (declared in its `dirs`, used to create/operate the worktree).
- `allow-bash` is set to `dream` so ONLY the dream spawn lifts the Bash clamp:
  the dream worker needs a shell to run `git worktree`, so it runs
  `bypassPermissions` (unconfined by `--add-dir`) and must keep itself strictly
  inside the two declared subtrees. The scribe worker stays `acceptEdits` +
  Bash-clamped (genuinely confined) — it needs no shell.
- This job has a shell (`allow-bash: dream`); it must NEVER invoke `claude -p` or
  the Agent SDK — that bills as API usage and defeats the interactive-only billing
  model. Drive nothing headlessly.
- The `<store>/_global` subtree is granted by default; the only declared `dirs`
  is the dream role's `~/.claude/**` (for the worktree).
