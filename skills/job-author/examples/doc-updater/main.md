---
cc-session-scribe: doc-updater
scribe-cadence: 5msg
dream-schedule: "6h"
allow-bash: true
---

# doc-updater

Keeps a project's own documentation honest. As you work, the scribe role watches
the transcript for changes that make existing docs stale — new or renamed
commands, changed behavior, new flags, new files — and logs them. Every 6 hours
the dream role reads those notes, discovers the project's real docs, and produces
a single **reviewable git patch** proposing the updates. It never edits the
project's docs in place; it writes one date-keyed `.patch` file the user reviews,
then applies (or discards) out of band. Nothing is auto-applied.

This is per-project (no `scope`): each project gets its own scribe stream and its
own dream run, and the dream role reads that project's docs through the
project-root grant (the session cwd, granted by default).

## Store path (both roles build it themselves)

The framework imposes no layout. Both roles construct their own paths under the
store base — granted to the worker because this job declares it in `dirs:` (see
each role file). The path components come from the dispatch header the framework
pastes:

- `<store>` — the store base. The **scribe** header carries it as the `store:`
  token (the opaque base — no longer a resolved grain dir); compose your path
  from that token rather than hardcoding the install default.
- `<project>` — the human-readable project label (e.g. the repo basename). The
  token that carries it differs by role: the **scribe** header has `project:`,
  while the **dream** header instead carries it as `unit:` (the per-project store
  subdir, which equals the project label). Each role reads it from its own
  header's token.
- `<session>` — the `session:` token in the header (the observed session id).
- `<date>` — **today**, `YYYY-MM-DD`. The **scribe** reads it from the `date:`
  token in its header. (The dream role derives today's date from its own session
  context.)

## Workflow

Two roles share the same store base:

- **doc-updater--scribe** (`scribe.md`, sonnet, safe) — runs every 5 messages.
  Reads the transcript diff, decides whether anything in it would make
  documentation stale, and appends a dated bullet to its **scribe-out**

  ```
  <store>/<project>/<date>/<session>/doc-updater.md
  ```

  The leaf is always `doc-updater.md` (the `<job>.md` filename guard). Pure
  observation: it writes only under the store and ends with the scribe sentinel.

- **doc-updater--dream** (`dream.md`, sonnet, `allow-bash`) — runs every 6 hours.
  Globs this project's scribe-out, windows it by the watermark, **reads** the
  project's real docs (CLAUDE.md, README, `docs/`) from the project-root grant,
  drafts the concrete edits, and renders them into one **git patch** written as
  its **dream-out**

  ```
  ~/.cc-session-scribe/store/<project>/docs/<date>.patch
  ```

  The leaf is `<date>.patch` — **never** `doc-updater.md` — so the dream can't
  re-ingest its own output. It does **not** touch the project's working tree; the
  user reviews the patch and applies it.

`allow-bash: true` is set at the job level because the dream role needs `git diff`
to build the patch. An `allow-bash` job runs `bypassPermissions` (unconfined by
`--add-dir`), so the dream worker writes the patch under the store with no prompt.
