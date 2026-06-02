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
the dream role reads those notes, finds the project's docs, and prepares a
**review patch** proposing the updates. It never edits the project's docs in
place; it leaves a `git diff` and a human-readable summary for a person to apply.

This is per-project (no `scope`): each project gets its own scribe stream and its
own dream run, and the dream role acts against that project's docs via the
`.project` marker in its allowlist.

## Workflow

Two roles share one store directory (the `store:<DIR>` the framework passes at
runtime):

- **doc-updater--scribe** (`scribe.md`, sonnet) — runs every 5 messages. Reads
  the transcript diff, decides whether anything in it would make documentation
  stale, and appends a dated bullet to `<DIR>/doc-notes.md`. Pure observation:
  it writes only under the store and reports `done`.

- **doc-updater--dream** (`dream.md`, sonnet) — runs every
  6 hours. Reads the accumulated `<DIR>/doc-notes.md`, discovers the project's
  real docs (CLAUDE.md, README, `docs/`) through the `.project` marker in its
  allowlist, and decides the concrete edits. It does **not** touch the project's
  working tree. Instead it renders each proposed doc to a temp file, runs
  `git diff --no-index <current> <proposed>`, and appends the result to
  `<DIR>/proposed-docs.patch`, alongside a `<DIR>/proposed-docs.md` summary of
  what would change and why. A human reviews and applies the patch out of band.

`allow-bash: true` is set at the job level because the dream role needs
`git diff --no-index` to build the review patch.
