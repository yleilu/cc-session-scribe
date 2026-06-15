---
cc-session-scribe: doc-updater
scribe-cadence: 5msg
dream-schedule: "6h"
allow-bash: dream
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
store base — the framework grants this job's `<store>/<project>` subtree by
default at spawn (no `dirs` declared). The path components come from the dispatch
header the framework pastes:

- `<store>` — the store base. **Both** the scribe and dream headers carry it as
  the `store:` token (the opaque base — no longer a resolved grain dir); compose
  your path from that token rather than hardcoding the install default.
- `<project>` — the human-readable project label (e.g. the repo basename). **Both**
  the scribe and dream headers carry it as the `project:` token; each role reads
  it from its own header.
- `<cwd>` — the project root (the dream header's `cwd:` token; granted at spawn so
  the dream role can read the project's real docs).
- `<session>` — the scribe header's `session:` token (the observed session id).
- `<date>` — **today**, `YYYY-MM-DD`. **Both** roles read it from the `date:`
  token in their respective headers.

## Workflow

Two roles share the same store base:

- **doc-updater--scribe** (`scribe.md`, sonnet, safe) — runs every 5 messages.
  Reads the transcript diff, decides whether anything in it would make
  documentation stale, and appends a dated bullet to its **scribe-out**

  ```
  <store>/<project>/<date>/<session>/doc-updater.md
  ```

  By convention the scribe leaf is `doc-updater.md` (`<job>.md`) so the dream
  phase can locate it. Pure observation: it writes only under the store and ends
  with the scribe sentinel.

- **doc-updater--dream** (`dream.md`, sonnet, `allow-bash: dream`) — runs every 6 hours.
  Globs this project's scribe-out, windows it by the watermark, **reads** the
  project's real docs (CLAUDE.md, README, `docs/`) from the project-root grant,
  drafts the concrete edits, and renders them into one **git patch** written as
  its **dream-out** (composed from the dream header's `store:` + `project:` +
  `date:` tokens)

  ```
  <store>/<project>/docs/<date>.patch
  ```

  By convention the dream-out leaf is **not** `doc-updater.md` (it is
  `<date>.patch`) so the dream can't re-ingest its own output (anti-self-ingest).
  It does **not** touch the project's working tree; the user reviews the patch and
  applies it.

`allow-bash: dream` is set to `dream` so ONLY the dream spawn lifts the Bash
clamp — the dream role needs `git diff` to build the patch. The DREAM worker runs
`bypassPermissions` (unconfined by `--add-dir`), so it writes the patch under the
store with no prompt; the SCRIBE worker stays `acceptEdits` + Bash-clamped
(genuinely confined — it has no shell and writes only under the store).

This job has a shell (`allow-bash: dream`); it must NEVER invoke `claude -p` or
the Agent SDK — that bills as API usage and defeats the interactive-only billing
model. Drive nothing headlessly.
