# Template changes

This file records the changes of each template version. A job copy names its source in the `template: <name>@v<n>` key of its lead. `job-verify` reads this file to report the changes of a newer version.

## daily-journal@v2

The scribe files each note under the local date of the event, not the date of the send. The header has the new lines `utc-offset:` and `history-since:`. The scribe writes no note for an event before `history-since:`. A prompt of the user becomes a short summary. Each dream entry summarizes only its own date. A copy at v1 files each note under the send date.

## daily-journal@v1

First version.

## doc-updater@v1

First version.

## insight-observer@v1

First version.
