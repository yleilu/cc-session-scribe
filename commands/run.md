---
description: Run one scribe or one dream of a job at once
argument-hint: <job> scribe|dream [note]
---

Run one command with the Bash tool and nothing else:

```
"${CLAUDE_PLUGIN_ROOT}/scripts/run" '<job>' '<phase>' '<note>'
```

Check the words of `$ARGUMENTS` before you run it:

- The first word is the job. It must match `^[A-Za-z0-9._-]+$`.
- The second word is the phase. It must be exactly `scribe` or `dream`.
- The rest is an optional note. Omit the third argument when there is no note.
- When a check fails, or `$ARGUMENTS` holds anything else, run nothing. Show the user the usage
  `/cc-session-scribe:run <job> scribe|dream [note]`.

Quote rule: put the job, the phase and the note each in single quotes in the command. Write each
single quote inside the note as `'\''`. The shell then reads each word as data.

Show the output to the user. Run no other command. Accept no free-form request.
