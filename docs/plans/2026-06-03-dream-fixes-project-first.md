---
title: Dream-Worker Fixes + Uniform Project-First Layout — Implementation Plan
created: 2026-06-03T15:40:00+08:00
tags:
  - plan
  - cc-session-scribe
  - dream
  - layout
type: plan
related:
  - "[[cc-session-scribe/docs/specs/core]]"
---

# Dream-Worker Fixes + Uniform Project-First Layout — Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development or superpowers:executing-plans. Steps use `- [ ]` checkboxes.

**Goal:** Make the dream pipeline actually produce artifacts under the live (claude
v2.1.x) permission model, and give the store a browseable **uniform project-first**
layout — without the per-contract-template machinery (deliberately dropped).

**Architecture:** Two functional fixes to worker spawning (all workers run
`bypassPermissions`; each worker's `cwd` is auto trust-accepted before launch), then a
hardcoded two-shape layout selected by `scope` (per-project → project-first,
`global` → date-first). No body-block parser, no resolver, no token-position discovery.

**Tech Stack:** bash 3.2 / BSD-safe, `jq`, `find`, mkdir-locks, tmux, the `claude` CLI.
Pure helpers get inline `bash -c` assertions; spawn/permission/trust changes are
integration-verified on the live Mac (the env where the defects reproduce).

**Why (evidence from testing 2026-06-02/03):**
- daily-journal dream `denied off-script prompt` — v2.1.161 `acceptEdits` prompts even on
  an in-scope `--add-dir` file create; the driver denies it. Only `bypassPermissions`
  jobs (allow-bash) currently survive.
- insight-observer dream `WARN not-ready` — its `cwd` (`$HOME`) was never trust-accepted,
  so the worker hung at the "trust this folder?" gate (whose `❯ 1.` the driver also denies).
- Both were proven by live pane capture; a manual pre-trust + a manual bypassPermissions
  spawn each cleared their respective failure.

---

## File Structure

| File | Change |
|---|---|
| `scripts/spawn-worker.sh` | all workers → `bypassPermissions`; auto-trust the `cwd` before `new-window` |
| `scripts/lib.sh` | add `ss_trust_dir`; rewrite `ss_scribe_grain_dir` to take `<date>` + branch shape by scope; add `ss_dream_units_pf`/`ss_dream_files_pf` for project-first discovery |
| `scripts/hook.sh` | compute `DATE`; pass scope to the grain fn; dictate the `<job>.md` filename in `out:`/`store:`; relocate marker to `<store>/_projects/<project>` |
| `scripts/hook-dispatcher.sh` | pass-through of the resolved `out:` path |
| `scripts/dream-trigger.sh` | discover units/files via the project-first helpers; pass the project-first input dir + a uniform `_dream` output path |
| `skills/job-author/examples/{daily-journal.md,doc-updater/*,insight-observer/*}` | write to the framework-given `out:` path (the worker no longer chooses the filename) |

**Deferred (NOT in this plan):** "don't advance the watermark when the act produced no
artifact" — the framework is artifact-agnostic, so this needs a worker success/failure
signal; tracked as a follow-up, not solved here.

---

## Phase A — Functional fixes (unblock the dream workers)

### Task 1: All workers spawn in `bypassPermissions`

**Files:** Modify `scripts/spawn-worker.sh`

**Context:** v2.1.x `acceptEdits` prompts on in-scope writes; the driver denies → no
artifact. Switch every worker to `bypassPermissions`. Safe-write (non-allow-bash) jobs
still get `--disallowed-tools Bash`, so they have no shell but all edits auto-approve.

- [ ] **Step 1:** Replace the permission-mode block:

```bash
# Permission MODE: all workers run bypassPermissions (v2.1.x acceptEdits prompts even
# on in-scope --add-dir writes, which the driver would deny). Non-allow-bash jobs keep
# the structural Bash clamp so they have no shell; allow-bash jobs get the full shell.
PERM="bypassPermissions"
if [[ "${SS_DISALLOW_BASH:-1}" == "0" ]]; then CLAMP=""; else CLAMP="--disallowed-tools Bash"; fi
CMD="CC_SESSION_SCRIBE_WORKER=1 '$SS_CLAUDE_BIN' --agent '$WORKER' --permission-mode $PERM $ADD_DIR_ARGS $CLAMP"
```

- [ ] **Step 2: Verify syntax** — `bash -n scripts/spawn-worker.sh`.
- [ ] **Step 3: Integration test (live Mac)** — spawn a non-allow-bash worker that writes
to its `--add-dir`, paste a write task, confirm **no** `Do you want to create` prompt and
the file appears:

```bash
S=cc-session-scribe; W=t1; SUB=~/.cc-session-scribe/store/daily-journal/cc-session-scribe
tmux kill-session -t $S 2>/dev/null; tmux new-session -d -s $S -n main -x120 -y40
SS_DISALLOW_BASH=1 bash scripts/spawn-worker.sh $W daily-journal /Users/lei/wip/cc-session-scribe --add-dir "$SUB"
# (then paste a "write JOURNAL.md to <SUB>" turn via tmux and confirm no perm dialog)
```
Expected: footer shows `bypass permissions on`; the write completes with no dialog.

### Task 2: Auto trust-accept each worker `cwd` at spawn

**Files:** Modify `scripts/lib.sh` (add `ss_trust_dir`); `scripts/spawn-worker.sh` (call it)

**Context:** Workers `cd` into the observed project (any dir) and into `$HOME` (global
jobs). An untrusted dir hangs the worker at the "trust this folder?" gate. Pre-accept it
in `~/.claude.json` before launch (idempotent, locked against concurrent spawns).

- [ ] **Step 1: Failing test** for `ss_trust_dir`:

```bash
cat > /tmp/tt.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
export HOME=$(mktemp -d); printf '{"projects":{}}' > "$HOME/.claude.json"
ss_trust_dir /some/dir
[ "$(jq -r '.projects["/some/dir"].hasTrustDialogAccepted' "$HOME/.claude.json")" = "true" ] || { echo FAIL; exit 1; }
ss_trust_dir /some/dir   # idempotent, no error
echo PASS
T
bash /tmp/tt.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement `ss_trust_dir` in `lib.sh`:**

```bash
# ss_trust_dir <dir> — mark <dir> trust-accepted in ~/.claude.json so a spawned worker
# does not hang at the "trust this folder?" gate. Idempotent; locked; jq-based; no-op if
# jq or the config is missing.
ss_trust_dir() {
  local d="$1" cfg="$HOME/.claude.json" tmp
  [ -n "$d" ] && [ -f "$cfg" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  jq -e --arg d "$d" '.projects[$d].hasTrustDialogAccepted == true' "$cfg" >/dev/null 2>&1 && return 0
  ss_flock claude-json sh -c '
    tmp="$(mktemp)" && jq --arg d "'"$d"'" \
      "(.projects[\$d] // {}) as \$p | .projects[\$d] = (\$p + {hasTrustDialogAccepted:true})" \
      "'"$cfg"'" > "$tmp" 2>/dev/null && mv "$tmp" "'"$cfg"'"' 2>/dev/null || true
}
```
*(Note for implementer: verify the `ss_flock`+`sh -c` quoting on bash 3.2; if fragile,
inline the jq round-trip directly under `ss_acquire_lock`/`ss_release_lock` instead.)*

- [ ] **Step 4: Verify pass.**

- [ ] **Step 5:** In `scripts/spawn-worker.sh`, immediately before the `new-window` lock
block, add: `ss_trust_dir "$CWD"`.

- [ ] **Step 6: Integration test (live Mac)** — un-trust a scratch dir, spawn a worker
there, confirm it reaches `ready` (no trust gate):

```bash
D=$(mktemp -d); tmp=$(mktemp); jq --arg d "$D" 'del(.projects[$d])' ~/.claude.json > "$tmp" && mv "$tmp" ~/.claude.json
S=cc-session-scribe; tmux kill-session -t $S 2>/dev/null; tmux new-session -d -s $S -n main -x120 -y40
SS_DISALLOW_BASH=1 bash scripts/spawn-worker.sh t2 daily-journal "$D"
sleep 8; tmux capture-pane -t "$S:t2" -p -J | tail -3   # expect "bypass permissions on", NOT a trust prompt
```

---

## Phase B — Uniform project-first layout (by scope)

### Task 3: Project-first scribe grain + dictated `<job>.md` + marker relocation

**Files:** Modify `scripts/lib.sh` (`ss_scribe_grain_dir`), `scripts/hook.sh`

- [ ] **Step 1: Failing test** for the new grain:

```bash
cat > /tmp/tg.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
export SS_STORE=/s
[ "$(ss_scribe_grain_dir myapp 2026-06-03 SID '')"       = "/s/myapp/2026-06-03/SID" ] || { echo FAIL pp; exit 1; }
[ "$(ss_scribe_grain_dir myapp 2026-06-03 SID global)"   = "/s/2026-06-03/SID" ]       || { echo FAIL g; exit 1; }
echo PASS
T
bash /tmp/tg.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Rewrite `ss_scribe_grain_dir` in `lib.sh`** (signature now `<project> <date> <session> <scope>`):

```bash
# ss_scribe_grain_dir <project> <date> <session> <scope> — the per-(session,job) dir.
#   per-project: <store>/<project>/<date>/<session>   (project-first, browseable per repo)
#   global:      <store>/<date>/<session>             (no project level)
ss_scribe_grain_dir() {
  local project="$1" date="$2" sid="$3" scope="$4"
  if [ "$scope" = global ]; then printf '%s/%s/%s' "$SS_STORE" "$date" "$sid"
  else printf '%s/%s/%s/%s' "$SS_STORE" "$project" "$date" "$sid"; fi
}
```

- [ ] **Step 4: Verify pass.**

- [ ] **Step 5: `hook.sh`** — compute `DATE="$(date +%Y-%m-%d)"`; read scope; build the
grain + dictated filename; relocate the marker:

```bash
SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
GRAIN="$(ss_scribe_grain_dir "$PROJECT" "$DATE" "$SESSION_ID" "$SCOPE")"
OUT="$GRAIN/$JOB.md"
mkdir -p "$GRAIN" 2>/dev/null || true
if [ "$SCOPE" != global ]; then
  mkdir -p "$SS_STORE/_projects" 2>/dev/null || true
  [ -n "$CWD" ] && [ ! -f "$SS_STORE/_projects/$PROJECT" ] && printf '%s\n' "$CWD" > "$SS_STORE/_projects/$PROJECT" 2>/dev/null || true
fi
```
Then change the dispatch header to carry `out:<OUT> store:<OUT>` (a FILE path now) and
pass `DATE`/`OUT` to the dispatcher (append after `DISPATCH_FILE`).

- [ ] **Step 6: Verify** — `bash -n scripts/hook.sh`.
- [ ] **Step 7:** No commit.

### Task 4: Dream discovery + dream-out for project-first

**Files:** Modify `scripts/lib.sh` (add discovery helpers), `scripts/dream-trigger.sh`

- [ ] **Step 1: Failing test** for unit/file discovery:

```bash
cat > /tmp/td.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
export SS_STORE=$(mktemp -d)
mkdir -p "$SS_STORE/myapp/2026-06-03/S1" "$SS_STORE/other/2026-06-03/S2"
: > "$SS_STORE/myapp/2026-06-03/S1/doc-updater.md"; : > "$SS_STORE/other/2026-06-03/S2/doc-updater.md"
u="$(ss_dream_units_pf doc-updater '' | sort | tr '\n' ' ')"
[ "$u" = "myapp other " ] || { echo "FAIL units: $u"; exit 1; }
[ "$(ss_dream_files_pf doc-updater myapp '' | wc -l | tr -d ' ')" = 1 ] || { echo FAIL files; exit 1; }
echo PASS
T
bash /tmp/td.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement in `lib.sh`** (project = the first path segment after the store;
global = `__all__`; filename guard = `-name "<job>.md"`):

```bash
ss_dream_units_pf() {  # <job> <scope> -> distinct project units (or __all__)
  local job="$1" scope="$2" f rel
  [ "$scope" = global ] && { printf '__all__\n'; return 0; }
  while IFS= read -r f; do rel="${f#"$SS_STORE"/}"; printf '%s\n' "${rel%%/*}"; done \
    < <(find "$SS_STORE" -type f -name "$job.md" 2>/dev/null) | sort -u
}
ss_dream_files_pf() {  # <job> <unit> <scope> -> this job's files for the unit
  local job="$1" unit="$2" scope="$3" f rel
  while IFS= read -r f; do
    if [ "$scope" != global ]; then rel="${f#"$SS_STORE"/}"; [ "${rel%%/*}" = "$unit" ] || continue; fi
    printf '%s\n' "$f"
  done < <(find "$SS_STORE" -type f -name "$job.md" 2>/dev/null)
}
```

- [ ] **Step 4: Verify pass.**

- [ ] **Step 5: `dream-trigger.sh`** — replace the `ls "$JOBSTORE"` unit discovery with
`ss_dream_units_pf "$JOB" "$SCOPE"`; compute `NEWEST` from a one-shot
`ss_dream_files_pf | ss_newest_mtime_of_list`-style snapshot (reuse the existing
`ss_newest_mtime` by feeding it the file list — add the 6-line `_of_list` variant if not
present); set the worker `cwd` from `<store>/_projects/<unit>` (per-project) or `$HOME`
(global); pass the dream **input** dir (`<store>/<unit>` per-project, `<store>` global)
and a uniform **output** path `out:<store>/<unit>/_dream/<job>.md` (per-project) /
`out:<store>/_dream/<job>.md` (global) in the header; `mkdir -p` + `--add-dir` the output
dir; keep the crash-safe `running`→`idle`/advance-only-on-success ledger byte-identical.

- [ ] **Step 6: Verify** — `bash -n scripts/dream-trigger.sh`; offline:
`bash -c 'source scripts/lib.sh; SS_STORE=$(mktemp -d); mkdir -p "$SS_STORE/x/2026-06-03/s"; : > "$SS_STORE/x/2026-06-03/s/daily-journal.md"; ss_dream_units_pf daily-journal ""'`
→ `x`.

### Task 5: Update the three fixtures to write the framework-given file

**Files:** Modify the 3 fixtures under `skills/job-author/examples/`

- [ ] **Step 1: daily-journal.md** — scribe prose: "write your per-session note to the
single file path given in the dispatch header's `out:` / `store:` token (the framework
dictates it as `<job>.md`)." dream prose: read the project's per-session `daily-journal.md`
files and write the consolidated journal to the dream header's `out:` path. Remove any
hardcoded `session-log.md` / chosen-filename language.
- [ ] **Step 2: doc-updater/{scribe,dream}.md** — same: write to the given `out:` path; the
review patch/summary goes to the dream `out:`.
- [ ] **Step 3: insight-observer/{scribe,dream}.md** — scribe writes to `out:`; dream keeps
the worktree-of-`~/.claude` behavior but writes its review summary to the dream `out:`.
Remove the stray `cc-session-scribe:` key from `{scribe,dream,reviewer}.md`.
- [ ] **Step 4: Verify** — `grep -rn 'session-log.md\|insights.md' skills/job-author/examples/`
returns nothing stale (filenames are now framework-dictated).

---

## Phase C — Deploy + verify

### Task 6: Reinstall and re-run the dream cron end-to-end

**Files:** none (deploy + verification). Uses testing-on-vm for the VM leg if desired.

- [ ] **Step 1:** `bash -n scripts/*.sh` all pass.
- [ ] **Step 2: Reinstall** the plugin (cache is a copy) + redeploy the fixtures to
`~/.claude/agents/`:
```bash
claude plugins uninstall cc-session-scribe@cc-session-scribe-dev >/dev/null 2>&1
claude plugins install cc-session-scribe@cc-session-scribe-dev 2>&1 | tail -1
cp skills/job-author/examples/daily-journal.md ~/.claude/agents/daily-journal.md
cp -R skills/job-author/examples/doc-updater ~/.claude/agents/doc-updater
cp -R skills/job-author/examples/insight-observer ~/.claude/agents/insight-observer
```
- [ ] **Step 3: Scribe** — fire a real headless session against a project with ≥5 messages
(or temporarily lower `scribe-cadence`), confirm `<store>/<project>/<date>/<session>/<job>.md`
appears in the vault and the log shows `dispatch: done`.
- [ ] **Step 4: Dream** — `launchctl kickstart -k gui/$(id -u)/io.tristone.cc-session-scribe-dream`;
wait; confirm **all** due jobs now produce artifacts (no `denied`, no `not-ready`): the
per-project `_dream/<job>.md`, the insight worktree, and log `dream: done` for each.
- [ ] **Step 5: Exit criteria** — both services run, log, and write the project-first layout
into the vault; daily-journal no longer denied; insight-observer no longer not-ready.
- [ ] **Step 6:** Clean up the insight test worktree; report results.

---

## Self-Review

- **Coverage:** #3 bypassPermissions → Task 1; #2 auto-trust → Task 2; #1 project-first →
  Tasks 3–5; verify → Task 6. #4 (watermark-on-no-artifact) explicitly deferred.
- **Placeholders:** functional fixes (Tasks 1–3) carry complete code + tests; Tasks 4–5
  give the helper code + exact edit intent (the dream-trigger wiring and fixture prose are
  edit-in-place, integration-verified in Task 6).
- **Consistency:** `ss_scribe_grain_dir` new signature `(project,date,session,scope)` is
  used identically in hook.sh; `ss_dream_units_pf`/`ss_dream_files_pf` names match between
  lib.sh and dream-trigger.sh; `ss_trust_dir` is defined in lib.sh and called in
  spawn-worker.sh.

## Risks / notes
- This makes hook.sh read `scope` for the scribe path (unlike the reverted redesign's
  scope-free scribe). Acceptable for the uniform two-shape model.
- All-workers-bypassPermissions widens the trust posture for safe-write jobs (no per-edit
  gate). Bounded by `--add-dir` + `--disallowed-tools Bash` + the host. Consistent with the
  Mac's existing `defaultMode: bypassPermissions`.
- Auto-trusting every observed project's `cwd` writes to `~/.claude.json` on each cold
  spawn — locked, idempotent, but worth knowing it mutates that file.
