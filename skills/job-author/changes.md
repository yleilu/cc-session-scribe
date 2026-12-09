# Template changes

This file records the changes of each template version. A job copy names its source in the `template: <name>@v<n>` key of its lead. `job-verify` reads this file to report the changes of a newer version.

## daily-journal@v4

The job compacts its threads. The lead sets the `compact` key with a threshold of 80000 tokens for the lead, the scribe and the dream. At its threshold, a thread writes its handoff note to `<store>/handoff/<thread>.md`, and the framework starts it again with an empty context. The lead routes a handoff message to each named helper and writes its own note `lead.md` when the list names `lead`. Each new thread reads its note before its first task. Do not add the `compact` key with no handoff text: with no note, a new thread loses the context of the earlier thread. To move a copy, add the `compact` key to its lead. Then copy the handoff text of each agent file: the header line `threads:`, the section *Your handoff note* and the phase *Phase handoff* of the lead, and the section *The handoff note*, the store-file line and the reply line of each helper. Keep your own changes.

## daily-journal@v3

The journal is readable. The scribe records the work, not each event: each note names its task and its kind (`done`, `decision` or `open`), and the scribe writes no note for a git command, a message between agents, the start of a subagent or a routine approval. The dream keeps each note in `notes/<date>/` in the store and rewrites the whole entry of the date from all its kept notes. The entry groups the work by task, with done items, decisions and open items, and puts other work in `## Tools and workflow`. A copy at v2 copies each bullet into the entry and adds one summary. To move a v2 copy, copy the three agent files and `memory_store.yaml` of v3 over it, and keep your own changes. Keep the store: the first v3 dream of a date with a v2 entry uses the bullets of that entry as its notes. To rewrite each old entry at once, run `/cc-session-scribe:run daily-journal dream rebuild`. The rebuild keeps old split files `<date>-<n>.md` in the project. Remove them by hand.

## daily-journal@v2

The scribe files each note under the local date of the event, not the date of the send. The header has the new lines `utc-offset:` and `history-since:`. The scribe writes no note for an event before `history-since:`. A prompt of the user becomes a short summary. Each dream entry summarizes only its own date. A copy at v1 files each note under the send date.

## daily-journal@v1

First version.

## doc-updater@v2

The job compacts its threads. The lead sets the `compact` key with a threshold of 80000 tokens for the lead, the scribe and the dream. At its threshold, a thread writes its handoff note to `<store>/handoff/<thread>.md`, and the framework starts it again with an empty context. The lead routes a handoff message to each named helper and writes its own note `lead.md` when the list names `lead`. Each new thread reads its note before its first task. Do not add the `compact` key with no handoff text: with no note, a new thread loses the context of the earlier thread. To move a copy, add the `compact` key to its lead. Then copy the handoff text of each agent file: the header line `threads:`, the section *Your handoff note* and the phase *Phase handoff* of the lead, and the section *The handoff note*, the store-file line and the reply line of each helper. Keep your own changes.

## doc-updater@v1

First version.

## insight-observer@v2

The job compacts its threads. The lead sets the `compact` key with a threshold of 80000 tokens for the lead, the scribe, the dream and the reviewer. At its threshold, a thread writes its handoff note to `<store>/handoff/<thread>.md`, and the framework starts it again with an empty context. The lead routes a handoff message to each named helper and writes its own note `lead.md` when the list names `lead`. Each new thread reads its note before its first task. Do not add the `compact` key with no handoff text: with no note, a new thread loses the context of the earlier thread. To move a copy, add the `compact` key to its lead. Then copy the handoff text of each agent file: the header line `threads:`, the section *Your handoff note* and the phase *Phase handoff* of the lead, and the section *The handoff note*, the store-file line and the reply line of each helper. Keep your own changes.

## insight-observer@v1

First version.
