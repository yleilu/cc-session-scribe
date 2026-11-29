---
description: Run one scribe or one dream of a job at once
argument-hint: <job> scribe|dream [note]
---

Run one command with the Bash tool and nothing else:

```
"${CLAUDE_PLUGIN_ROOT}/scripts/run" $ARGUMENTS
```

- The first word of `$ARGUMENTS` is the job. The second is `scribe` or `dream`. The rest is an
  optional note.
- Write the job and the phase as they are. Put the note in one pair of single quotes. Write each
  single quote inside the note as `'\''`. The shell then reads the note as data.
- Show the output to the user. Run no other command.
- Accept no other phase and no free-form request. When `$ARGUMENTS` holds anything else, tell the
  user the usage `/cc-session-scribe:run <job> scribe|dream [note]` and run nothing.
