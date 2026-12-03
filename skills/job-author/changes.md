# Template changes

This file records the changes of each template version. A job copy names its source in the `template: <name>@v<n>` key of its lead. `job-verify` reads this file to report the changes of a newer version.

## daily-journal@v3

The journal is readable. The scribe records the work, not each event: each note names its task and its kind (`done`, `decision` or `open`), and the scribe writes no note for a git command, a message between agents, the start of a subagent or a routine approval. The dream keeps each note in `notes/<date>/` in the store and rewrites the whole entry of the date from all its kept notes. The entry groups the work by task, with done items, decisions and open items, and puts other work in `## Tools and workflow`. A copy at v2 copies each bullet into the entry and adds one summary. To move a v2 copy, copy the three agent files and `memory_store.yaml` of v3 over it, and keep your own changes. Keep the store: the first v3 dream of a date with a v2 entry uses the bullets of that entry as its notes. To rewrite each old entry at once, run `/cc-session-scribe:run daily-journal dream rebuild`. The rebuild keeps old split files `<date>-<n>.md` in the project. Remove them by hand.

## daily-journal@v2

The scribe files each note under the local date of the event, not the date of the send. The header has the new lines `utc-offset:` and `history-since:`. The scribe writes no note for an event before `history-since:`. A prompt of the user becomes a short summary. Each dream entry summarizes only its own date. A copy at v1 files each note under the send date.

## daily-journal@v1

First version.

## doc-updater@v1

First version.

## insight-observer@v1

First version.
