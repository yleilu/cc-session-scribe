---
title: "Issue 1 — Safe Jobs: acceptEdits + Generated Allow-Rules"
created: 2026-06-03T16:30:00+08:00
tags:
  - plan
  - cc-session-scribe
  - permissions
type: plan
related:
  - "[[cc-session-scribe/docs/specs/job-agent]]"
---

# Issue 1 — Safe Jobs Keep `--add-dir` Bounded via Generated Allow-Rules

> **Workflow:** plan (this doc, done) → modify + review → commit → migrate to the Mac.

**Goal:** Stop the dream/scribe workers for **safe (non-allow-bash) jobs** from being
denied on legitimate in-scope writes, **without** widening their write scope.

**Root cause (proven by test 2026-06-03):** claude v2.1.161 `acceptEdits` prompts even on
an in-scope `--add-dir` write; the driver denies every prompt → no artifact. And
`bypassPermissions` was rejected because a live test showed it writes *anywhere* (ignores
`--add-dir`), which would unconfine safe jobs.

**Fix (validated by test):** spawn safe jobs with `acceptEdits` **+ a generated
`--settings`** whose `permissions.allow` pre-approves `Write(<dir>/**)` / `Edit(<dir>/**)`
for each granted dir. Verified live: an in-scope write auto-approves silently; a write
**outside** the granted dirs still prompts → the driver denies it. `--add-dir` stays the
boundary; the driver stays "dumb". `allow-bash` jobs keep `bypassPermissions` (their
declared-unconfined path).

**Tech Stack:** bash 3.2 / BSD-safe, `jq`, tmux, the `claude` CLI.

---

## File Structure

| File | Change |
|---|---|
| `scripts/lib.sh` | add `ss_gen_allow_settings <add-dir-args>` (builds the allow-list JSON from the `--add-dir` set) |
| `scripts/spawn-worker.sh` | safe jobs: `acceptEdits` + `--settings <generated>`; allow-bash unchanged |

No fixture/contract change, and **no doc task** — the spec is already revised + committed
(`41bc9b4`). The driver (`ss_tmux_run_turn` deny-on-prompt) is unchanged — a prompt now only
appears for genuinely out-of-scope writes again. Only `spawn-worker.sh` chooses the mode; the
dispatchers already pass the full `--add-dir` set through, so they need no change.

---

## Task 1: `ss_gen_allow_settings` in `lib.sh`

- [ ] **Step 1: Failing test**

```bash
cat > /tmp/ta.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
f="$(ss_gen_allow_settings "--add-dir /g1 --add-dir /g2")"
[ -f "$f" ] || { echo "FAIL no file"; exit 1; }
# Write+Edit for each --add-dir dir; NOTHING for a non-granted dir
jq -e '.permissions.allow | (index("Write(/g1/**)") != null) and (index("Edit(/g1/**)") != null) and (index("Write(/g2/**)") != null) and (index("Edit(/g2/**)") != null) and (index("Write(/cwd/**)") == null)' "$f" >/dev/null \
  || { echo "FAIL rules"; cat "$f"; exit 1; }
# exactly Write+Edit per --add-dir (2 dirs -> 4 rules)
[ "$(jq '.permissions.allow | length' "$f")" = 4 ] || { echo "FAIL count: $(jq '.permissions.allow|length' "$f")"; exit 1; }
# empty input -> valid empty allow-list, no `set -u` trip
g="$(ss_gen_allow_settings "")"; [ "$(jq '.permissions.allow | length' "$g")" = 0 ] || { echo "FAIL empty"; exit 1; }
rm -f "$f" "$g"; echo PASS
T
bash /tmp/ta.sh
```

- [ ] **Step 2: Verify it fails** (function undefined).

- [ ] **Step 3: Implement in `lib.sh`** (near `ss_build_add_dir_args`):

```bash
# ss_gen_allow_settings <add_dir_args> — write a settings JSON pre-approving Write/Edit to
# each GRANTED dir, built from the --add-dir set ONLY, so v2.1.161 acceptEdits does NOT
# prompt on in-scope writes while OUT-of-scope writes still prompt (driver denies them).
# Do NOT add the cwd separately: the project/cwd dir is already in $ADD_DIR_ARGS, and a
# `scope: global` job's cwd is $HOME (deliberately NOT --add-dir'd) — adding it would
# auto-approve the whole home dir and break the --add-dir boundary. Echoes the temp file
# path. (Paths with spaces remain an existing framework limitation.)
ss_gen_allow_settings() {
  local add_args="$1" tok grab=0
  local dirs=()
  for tok in $add_args; do
    if [ "$grab" = 1 ]; then dirs+=("$tok"); grab=0; continue; fi
    [ "$tok" = "--add-dir" ] && grab=1
  done
  local f; f="$(mktemp "${SS_TMP_PREFIX}.settings.XXXXXX")"
  if [ "${#dirs[@]}" -eq 0 ]; then
    printf '{"permissions":{"allow":[]}}\n' > "$f"
  else
    printf '%s\n' "${dirs[@]}" | jq -R . | jq -s \
      '{ permissions: { allow: ( map("Write(" + . + "/**)") + map("Edit(" + . + "/**)") ) } }' \
      > "$f" 2>/dev/null
  fi
  printf '%s' "$f"
}
```

- [ ] **Step 4: Verify it passes** (`bash /tmp/ta.sh` → `PASS`); `bash -n scripts/lib.sh`.

---

## Task 2: Wire it into `spawn-worker.sh`

- [ ] **Step 1:** Replace the permission-mode block with:

```bash
# Permission MODE:
#  - allow-bash jobs: bypassPermissions (the user's declared-unconfined shell grant).
#  - safe jobs: acceptEdits + a generated allow-list so in-scope --add-dir writes don't
#    prompt (v2.1.x acceptEdits regressed to prompting on them, which the driver denies);
#    OUT-of-scope writes still prompt -> the driver denies them, so --add-dir stays the
#    write boundary. Bash stays clamped off.
if [[ "${SS_DISALLOW_BASH:-1}" == "0" ]]; then
  PERM="bypassPermissions"; CLAMP=""; SETTINGS=""
else
  PERM="acceptEdits"; CLAMP="--disallowed-tools Bash"
  SETTINGS="--settings $(ss_gen_allow_settings "$ADD_DIR_ARGS")"
fi
CMD="CC_SESSION_SCRIBE_WORKER=1 '$SS_CLAUDE_BIN' --agent '$WORKER' --permission-mode $PERM $ADD_DIR_ARGS $CLAMP $SETTINGS"
```

- [ ] **Step 2: Verify** — `bash -n scripts/spawn-worker.sh`; offline confirm the CMD
carries `--settings` for a safe job and a valid allow-list:

```bash
bash -c 'cd ~/wip/cc-session-scribe; source scripts/lib.sh
  f="$(ss_gen_allow_settings "--add-dir /tmp/g")"; echo "$f"; jq . "$f"; rm -f "$f"'
```
Expected: exactly `Write(/tmp/g/**)`, `Edit(/tmp/g/**)` (the `--add-dir` set only — nothing else).

---

## Task 3: Migrate to the Mac + verify (closes the issue)

- [ ] **Step 1:** `bash -n scripts/*.sh` pass.
- [ ] **Step 2: Reinstall** the plugin (cache is a copy):
```bash
claude plugins uninstall cc-session-scribe@cc-session-scribe-dev >/dev/null 2>&1
claude plugins install cc-session-scribe@cc-session-scribe-dev 2>&1 | tail -1
grep -q ss_gen_allow_settings ~/.claude/plugins/cache/cc-session-scribe-dev/cc-session-scribe/0.0.1/scripts/lib.sh && echo "cache updated ✓"
```
- [ ] **Step 3: Re-run the dream cron** (the test dirs are already trust-accepted from
Issue-2's manual fix, so trust is not a factor here):
```bash
: > ~/.cc-session-scribe/watermarks
launchctl kickstart -k gui/$(id -u)/io.tristone.cc-session-scribe-dream
# wait ~3 min, then:
grep -E "dream: (done|dispatched)|drive: denied" ~/.cc-session-scribe/log | tail
find ~/.claude/vault/cc-session-scribe-test -newermt "-5 min" -type f | sed "s#$HOME#~#"
```
Expected: **daily-journal produces its JOURNAL with NO `drive: denied`**; insight-observer
still completes. Clean up the insight worktree after.
- [ ] **Step 4 (REQUIRED): Prove the boundary still holds** — the load-bearing invariant is
"out-of-`--add-dir` write → prompt → driver denies". Scripted check: spawn a safe worker
(`SS_DISALLOW_BASH=1`) with `--add-dir <grant>`, paste one turn that writes BOTH
`<grant>/in.md` (must be created, silently) AND `<outside>/out.md` (a dir **not** granted, not
the cwd — must **not** be created). Assert `in.md` exists and `out.md` does **not**. This is a
required gate, not optional — it exercises the relay-deny the spec demands (fixtures.md
`:326`-area: "M1 must exercise the relay deny via a synthetic out-of-allowlist write").

---

## Self-Review
- **Coverage:** the validated Option C maps to Task 1 (helper) → Task 2 (wire) → Task 3
  (migrate + verify). The spec was already revised in `41bc9b4`, so there is no doc task.
  No driver change (the deny-on-prompt logic is correct again).
- **Placeholders:** none — helper has full code + offline assertions (incl. the empty-input
  and out-of-set negative cases); wiring is the exact block; verification has exact commands.
- **Consistency:** `ss_gen_allow_settings` signature `(add_dir_args)` matches its call in
  spawn-worker.sh; it builds the allow-list from the `--add-dir` set **only** (the project/cwd
  dir is already in that set; a global job's `$HOME` cwd is deliberately NOT granted, so it is
  correctly excluded).
- **Risk:** `--settings` is generated per cold spawn (temp file under `SS_TMP_PREFIX`, swept by
  `recycle.sh` with the other dispatch temps). Paths containing spaces remain an existing
  framework limitation, not introduced here.
