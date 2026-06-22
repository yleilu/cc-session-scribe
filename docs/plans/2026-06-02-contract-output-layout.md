---
title: Per-Job-Contract Output Layout — Implementation Plan
created: 2026-06-02T20:10:00+08:00
tags:
  - plan
  - cc-session-scribe
  - layout
type: plan
related:
  - "[[cc-session-scribe/docs/specs/2026-06-02-contract-output-layout-redesign]]"
---

# Per-Job-Contract Output Layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make each job contract declare its own scribe/dream I/O paths (in a body
`cc-session-scribe` block) from framework primitives, with project-first scribe layout,
so output is browseable per-repo in the Obsidian vault.

**Architecture:** One resolver (`ss_resolve_template`) turns a contract template + the
primitives `<store-root>/<project-root>/<project>/<date>/<session>/<job>` into a concrete
path, and the same resolved value is what gets granted via `--add-dir`. Dream discovery
is `find -name "<job>.md"` (filename feedback-guard) with unit/date read off by token
position in the declared `dream-in`. The crash-safe TSV watermark ledger is unchanged.

**Tech Stack:** bash 3.2 (macOS), BSD-safe coreutils, `awk`, `find`, mkdir-locks, tmux,
the `claude` CLI. No test framework — pure helpers are unit-tested with inline
`bash -c` assertions; wiring is integration-verified on the OCI VM and the live Mac.

**Spec:** `docs/specs/2026-06-02-contract-output-layout-redesign.md` (read it first).

**Working location:** the dev repo `~/wip/cc-session-scribe`. The live plugin runs from
a cache *copy*, so edits here do not affect the running system until Task 12 reinstalls.

---

## File Structure

| File | Responsibility | Change |
|---|---|---|
| `scripts/lib.sh` | shared helpers | add resolver/parser/discovery helpers; change `ss_build_add_dir_args`; delete `ss_scribe_grain_dir` |
| `scripts/hook.sh` | scribe Stop front-end | add `DATE`/`PROJECT_ROOT`; resolve body `scribe-out`; relocate `.project`; new header |
| `scripts/hook-dispatcher.sh` | per-job scribe dispatch | recompute resolved `OUT`/`GRANT`; pass grant |
| `scripts/dream-trigger.sh` | dream cycle | unit/file discovery via token position; resolve+grant `dream-out`; one-snapshot advance; new header |
| `skills/job-author/examples/daily-journal.md` | fixture | body block; project-first; project-tree dream-out |
| `skills/job-author/examples/doc-updater/{main,scribe,dream}.md` | fixture | body block in `main.md`; project-first; store dated dream-out |
| `skills/job-author/examples/insight-observer/{main,scribe,dream,reviewer}.md` | fixture | body block in `main.md`; worktree-outside-vault + summary; drop stray `cc-session-scribe:` keys |
| `docs/specs/{scribe,dream,job-agent,overview}.md` | the spec set | spec-delta edits (§10 of the redesign spec) |

Helper inventory added to `lib.sh` (names are load-bearing — keep them identical across
tasks): `ss_today`, `ss_paths_value`, `ss_template_tokens_ok`, `ss_template_token_index`,
`ss_resolve_template`, `ss_grant_dir_for`, `ss_default_scribe_out`, `ss_default_dream_in`,
`ss_default_dream_out`, `ss_scribe_out_tpl`, `ss_dream_in_tpl`, `ss_dream_out_tpl`,
`ss_newest_mtime_of_list`, `ss_dream_units`, `ss_dream_files`.

---

## Phase 1 — Framework pure helpers (lib.sh)

### Task 1: Body-block parser + template primitives

**Files:**
- Modify: `scripts/lib.sh` (add helpers near the existing `ss_frontmatter_value`)

- [ ] **Step 1: Write the failing unit test**

```bash
cat > /tmp/t1.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
m=$(mktemp); cat > "$m" <<'MD'
---
name: x
---
## Output paths
```cc-session-scribe
scribe-out: <store-root>/<project>/<date>/<session>/<job>.md
dream-out:  <project-root>/daily-journal/<date>.md
```
MD
[ "$(ss_paths_value "$m" scribe-out)" = "<store-root>/<project>/<date>/<session>/<job>.md" ] || { echo FAIL paths_value; exit 1; }
[ "$(ss_paths_value "$m" dream-in)" = "" ] || { echo FAIL paths_value_missing; exit 1; }
ss_template_tokens_ok "<store-root>/<project>/<job>.md" || { echo FAIL tokens_ok_good; exit 1; }
ss_template_tokens_ok "<store-root>/<host>/<job>.md" && { echo FAIL tokens_ok_bad; exit 1; }
[ "$(ss_template_token_index "<store-root>/<project>/<date>/<session>/<job>.md" "<project>")" = 0 ] || { echo FAIL idx_project; exit 1; }
[ "$(ss_template_token_index "<store-root>/<date>/<session>/<job>.md" "<project>")" = "-1" ] || { echo FAIL idx_absent; exit 1; }
[ "$(ss_template_token_index "<store-root>/<project>/<date>/<session>/<job>.md" "<date>")" = 1 ] || { echo FAIL idx_date; exit 1; }
echo PASS
T
bash /tmp/t1.sh
```

Expected: FAIL (helpers not defined yet) → after Step 3, PASS.

- [ ] **Step 2: Run to verify it fails** — `bash /tmp/t1.sh` → error/`command not found`.

- [ ] **Step 3: Implement the helpers in `lib.sh`**

```bash
# --- Contract layout primitives (see docs/specs/...-contract-output-layout) ---
ss_today() { date +%Y-%m-%d; }

# ss_paths_value <manifest> <key> — value from the ```cc-session-scribe body block.
ss_paths_value() {
  awk -v k="$2" '
    /^```cc-session-scribe[[:space:]]*$/ { inb=1; next }
    inb && /^```/ { exit }
    inb && $0 ~ "^[[:space:]]*" k "[[:space:]]*:" {
      sub("^[[:space:]]*" k "[[:space:]]*:[[:space:]]*", ""); print; exit
    }' "$1" 2>/dev/null
}

# ss_template_tokens_ok <template> -> 0 ok / 1 unknown token (strip known, detect <).
ss_template_tokens_ok() {
  local r="$1"
  r="${r//<store-root>/}"; r="${r//<project-root>/}"; r="${r//<project>/}"
  r="${r//<date>/}"; r="${r//<session>/}"; r="${r//<job>/}"
  case "$r" in *'<'*) return 1 ;; *) return 0 ;; esac
}

# ss_template_token_index <template> <token> -> 0-based store-relative segment index, or -1.
ss_template_token_index() {
  local t="${1#<store-root>/}" tok="$2" i=0 seg
  local OLDIFS="$IFS"; IFS=/
  for seg in $t; do
    [ "$seg" = "$tok" ] && { IFS="$OLDIFS"; printf '%d' "$i"; return 0; }
    i=$((i+1))
  done
  IFS="$OLDIFS"; printf '%d' -1
}
```

- [ ] **Step 4: Run to verify it passes** — `bash /tmp/t1.sh` → `PASS`.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib.sh && git commit -m "feat(layout): body-block parser + template token helpers"
```

### Task 2: The resolver + grant-dir

**Files:** Modify `scripts/lib.sh`

- [ ] **Step 1: Failing test**

```bash
cat > /tmp/t2.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
R=/store; got="$(ss_resolve_template '<store-root>/<project>/<date>/<session>/<job>.md' "$R" 2026-06-02 myapp /home/me/myapp SID daily-journal)"
[ "$got" = "/store/myapp/2026-06-02/SID/daily-journal.md" ] || { echo "FAIL resolve: $got"; exit 1; }
got2="$(ss_resolve_template '<project-root>/daily-journal/<date>.md' "$R" 2026-06-02 myapp /home/me/myapp SID daily-journal)"
[ "$got2" = "/home/me/myapp/daily-journal/2026-06-02.md" ] || { echo "FAIL resolve2: $got2"; exit 1; }
ss_resolve_template '../escape' "$R" d p pr s j && { echo FAIL traversal; exit 1; }
[ "$(ss_grant_dir_for /a/b/c.md)" = "/a/b" ] || { echo FAIL grant_file; exit 1; }
[ "$(ss_grant_dir_for /a/b/)" = "/a/b" ] || { echo FAIL grant_dir; exit 1; }
echo PASS
T
bash /tmp/t2.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement**

```bash
# ss_resolve_template <tpl> <root> <date> <project> <project-root> <sid> <job>
ss_resolve_template() {
  local t="$1" root="$2" date="$3" project="$4" proot="$5" sid="$6" job="$7"
  ss_template_tokens_ok "$t" || { ss_log "resolve: bad token in '$t'"; return 1; }
  case "$t" in ../*|*/..|*/../*|"..") ss_log "resolve: traversal '$t'"; return 1 ;; esac
  local o="$t"
  o="${o//<store-root>/$root}"; o="${o//<project-root>/$proot}"
  o="${o//<date>/$date}"; o="${o//<project>/$project}"
  o="${o//<session>/$sid}"; o="${o//<job>/$job}"
  case "$o" in /*) printf '%s' "$o" ;; *) printf '%s/%s' "$root" "$o" ;; esac
}

# ss_grant_dir_for <resolved> — dir to --add-dir (dirname of a file; the dir itself if trailing /).
ss_grant_dir_for() {
  case "$1" in */) printf '%s' "${1%/}" ;; *) printf '%s' "$(dirname "$1")" ;; esac
}
```

- [ ] **Step 4: Verify pass.**
- [ ] **Step 5: Commit** — `git commit -am "feat(layout): ss_resolve_template + ss_grant_dir_for"`

### Task 3: Named defaults + template readers

**Files:** Modify `scripts/lib.sh`

- [ ] **Step 1: Failing test**

```bash
cat > /tmp/t3.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
[ "$(ss_default_scribe_out '')"       = "<store-root>/<project>/<date>/<session>/<job>.md" ] || { echo FAIL d_pp; exit 1; }
[ "$(ss_default_scribe_out global)"   = "<store-root>/<date>/<session>/<job>.md" ]           || { echo FAIL d_g; exit 1; }
m=$(mktemp); printf '%s\n' '```cc-session-scribe' 'scribe-out: <store-root>/X/<job>.md' '```' > "$m"
[ "$(ss_scribe_out_tpl "$m" '')" = "<store-root>/X/<job>.md" ] || { echo FAIL read; exit 1; }
m2=$(mktemp); printf 'no block\n' > "$m2"
[ "$(ss_scribe_out_tpl "$m2" '')" = "<store-root>/<project>/<date>/<session>/<job>.md" ] || { echo FAIL fallback; exit 1; }
echo PASS
T
bash /tmp/t3.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement**

```bash
ss_default_scribe_out() { [ "$1" = global ] && printf '<store-root>/<date>/<session>/<job>.md' || printf '<store-root>/<project>/<date>/<session>/<job>.md'; }
ss_default_dream_in()  { ss_default_scribe_out "$1"; }
ss_default_dream_out() { [ "$1" = global ] && printf '<store-root>/<job>/<date>.md' || printf '<store-root>/<project>/<job>-<date>.md'; }

# <manifest> <scope> -> declared template or scope-default
ss_scribe_out_tpl() { local v; v="$(ss_paths_value "$1" scribe-out)"; [ -n "$v" ] && printf '%s' "$v" || ss_default_scribe_out "$2"; }
ss_dream_in_tpl()   { local v; v="$(ss_paths_value "$1" dream-in)";   [ -n "$v" ] && printf '%s' "$v" || ss_default_dream_in "$2"; }
ss_dream_out_tpl()  { local v; v="$(ss_paths_value "$1" dream-out)";  [ -n "$v" ] && printf '%s' "$v" || ss_default_dream_out "$2"; }
```

- [ ] **Step 4: Verify pass.**
- [ ] **Step 5: Commit** — `git commit -am "feat(layout): named defaults + scribe/dream template readers"`

### Task 4: Dream discovery helpers

**Files:** Modify `scripts/lib.sh`

- [ ] **Step 1: Failing test** (builds a fake store, checks unit extraction + file listing + newest-of-list)

```bash
cat > /tmp/t4.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
export SS_STORE=$(mktemp -d)
mkdir -p "$SS_STORE/myapp/2026-06-02/S1" "$SS_STORE/other/2026-06-02/S2"
: > "$SS_STORE/myapp/2026-06-02/S1/doc-updater.md"
: > "$SS_STORE/other/2026-06-02/S2/doc-updater.md"
: > "$SS_STORE/myapp/2026-06-02.md"   # a dream-out (must be ignored: not doc-updater.md)
TPL='<store-root>/<project>/<date>/<session>/<job>.md'
units="$(ss_dream_units doc-updater '' "$TPL" | sort | tr '\n' ' ')"
[ "$units" = "myapp other " ] || { echo "FAIL units: $units"; exit 1; }
[ "$(ss_dream_units insight-observer global "$TPL")" = "__all__" ] || { echo FAIL global; exit 1; }
n="$(ss_dream_files doc-updater myapp '' "$TPL" | wc -l | tr -d ' ')"
[ "$n" = 1 ] || { echo "FAIL files: $n"; exit 1; }
echo PASS
T
bash /tmp/t4.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement**

```bash
# ss_newest_mtime_of_list — read file paths on stdin, echo max mtime epoch (0 if none).
ss_newest_mtime_of_list() {
  local f m max=0
  while IFS= read -r f; do
    [ -e "$f" ] || continue
    m="$(stat -f %m "$f" 2>/dev/null || stat -c %Y "$f" 2>/dev/null || echo 0)"
    (( m > max )) && max=$m
  done
  printf '%d' "$max"
}

# ss_dream_units <job> <scope> <dream_in_tpl> — distinct project units owning a <job>.md.
ss_dream_units() {
  local job="$1" scope="$2" tpl="$3"
  [ "$scope" = global ] && { printf '__all__\n'; return 0; }
  local pidx; pidx="$(ss_template_token_index "$tpl" "<project>")"
  [ "$pidx" -lt 0 ] && { printf '__all__\n'; return 0; }
  local f rel proj OLDIFS
  while IFS= read -r f; do
    rel="${f#"$SS_STORE"/}"
    OLDIFS="$IFS"; IFS=/; set -- $rel; IFS="$OLDIFS"
    shift "$pidx" 2>/dev/null || continue
    proj="$1"; [ -n "$proj" ] && printf '%s\n' "$proj"
  done < <(find "$SS_STORE" -type f -name "$job.md" 2>/dev/null) | sort -u
}

# ss_dream_files <job> <unit> <scope> <dream_in_tpl> — this job's files for the unit.
ss_dream_files() {
  local job="$1" unit="$2" scope="$3" tpl="$4" f rel proj OLDIFS
  local pidx; pidx="$(ss_template_token_index "$tpl" "<project>")"
  while IFS= read -r f; do
    if [ "$scope" != global ] && [ "$pidx" -ge 0 ]; then
      rel="${f#"$SS_STORE"/}"; OLDIFS="$IFS"; IFS=/; set -- $rel; IFS="$OLDIFS"
      shift "$pidx" 2>/dev/null || continue
      [ "$1" = "$unit" ] || continue
    fi
    printf '%s\n' "$f"
  done < <(find "$SS_STORE" -type f -name "$job.md" 2>/dev/null)
}
```

- [ ] **Step 4: Verify pass.**
- [ ] **Step 5: Commit** — `git commit -am "feat(layout): dream discovery by token position + filename guard"`

### Task 5: Grant-driven add-dir + remove the old grain function

**Files:** Modify `scripts/lib.sh`

- [ ] **Step 1: Failing test**

```bash
cat > /tmp/t5.sh <<'T'
set -e
source scripts/lib.sh >/dev/null 2>&1
out="$(ss_build_add_dir_args /store/myapp/2026-06-02/S1 /tmp /dev/null)"
case "$out" in "--add-dir /store/myapp/2026-06-02/S1 --add-dir /tmp "*) echo PASS ;; *) echo "FAIL: $out"; exit 1 ;; esac
type ss_scribe_grain_dir >/dev/null 2>&1 && { echo "FAIL: grain fn still present"; exit 1; }
T
bash /tmp/t5.sh
```

- [ ] **Step 2: Verify fail.**

- [ ] **Step 3: Implement** — delete `ss_scribe_grain_dir`; change `ss_build_add_dir_args` to take a pre-resolved grant dir:

```bash
# ss_build_add_dir_args <grant_dir> <project_cwd> <manifest>
ss_build_add_dir_args() {
  local grant="$1" project_cwd="$2" manifest="$3"
  mkdir -p "$grant" 2>/dev/null || true
  printf -- '--add-dir %s ' "$grant"
  [ -n "$project_cwd" ] && [ -d "$project_cwd" ] && printf -- '--add-dir %s ' "$project_cwd"
  ss_dirs_add_args "$manifest" "$project_cwd"
}
```

- [ ] **Step 4: Verify pass.** Also `bash -n scripts/lib.sh` → no error.
- [ ] **Step 5: Commit** — `git commit -am "refactor(layout): grant-driven add-dir; drop ss_scribe_grain_dir"`

---

## Phase 2 — Wire the scribe path

### Task 6: hook.sh — resolve body scribe-out, relocate marker, new header

**Files:** Modify `scripts/hook.sh`

- [ ] **Step 1:** Add after `NOW_TS` is set:

```bash
DATE="$(ss_today)"
```

- [ ] **Step 2:** Replace the grain/marker block (the old `GRAIN=...`, `mkdir -p "$GRAIN"`,
and `PROJ_DIR_MARK="$SS_STORE/$JOB/$PROJECT/.project"` lines) with:

```bash
  SCRIBE_TPL="$(ss_scribe_out_tpl "$MANIFEST" "$(ss_frontmatter_value "$MANIFEST" scope)")"
  OUT="$(ss_resolve_template "$SCRIBE_TPL" "$SS_STORE" "$DATE" "$PROJECT" "$CWD" "$SESSION_ID" "$JOB")" || continue
  GRANT="$(ss_grant_dir_for "$OUT")"; mkdir -p "$GRANT" 2>/dev/null || true
  # job-independent project marker (skip for global jobs that carry no <project>)
  if printf '%s' "$SCRIBE_TPL" | grep -q '<project>'; then
    mkdir -p "$SS_STORE/_projects" 2>/dev/null || true
    PROJ_DIR_MARK="$SS_STORE/_projects/$PROJECT"
    [ -n "$CWD" ] && [ ! -f "$PROJ_DIR_MARK" ] && printf '%s\n' "$CWD" > "$PROJ_DIR_MARK" 2>/dev/null || true
  fi
```

- [ ] **Step 3:** Replace the dispatch header `printf` with the additive form, and the
`ss_extract_diff` line is unchanged:

```bash
    printf '[scribe diff session:%s job:%s project:%s project_root:%s date:%s cursor:%d->%d root:%s out:%s store:%s]\n' \
      "$SESSION_ID" "$JOB" "$PROJECT" "$CWD" "$DATE" "$CURSOR" "$CURRENT" "$SS_STORE" "$OUT" "$OUT"
```

- [ ] **Step 4:** Pass the new values to the dispatcher (extend the `nohup "$SS_DISPATCHER" ...`
arg list with `"$DATE" "$OUT" "$GRANT"` appended after `"$DISPATCH_FILE"`).

- [ ] **Step 5: Verify** — `bash -n scripts/hook.sh` passes; offline resolution check:

```bash
bash -c 'source scripts/lib.sh; SS_STORE=/s; echo "$(ss_resolve_template "$(ss_scribe_out_tpl /dev/null "")" /s 2026-06-02 myapp /p/myapp SID daily-journal)"'
# Expected: /s/myapp/2026-06-02/SID/daily-journal.md
```

- [ ] **Step 6: Commit** — `git commit -am "feat(scribe): resolve contract scribe-out; relocate project marker"`

### Task 7: hook-dispatcher.sh — consume resolved grant

**Files:** Modify `scripts/hook-dispatcher.sh`

- [ ] **Step 1:** Extend the positional arg parse to accept the appended `DATE OUT GRANT`
(after `DISPATCH_FILE`). If absent (older caller), recompute:

```bash
DATE="${8:-$(ss_today)}"
OUT="${9:-$(ss_resolve_template "$(ss_scribe_out_tpl "$MANIFEST" "$(ss_frontmatter_value "$MANIFEST" scope)")" "$SS_STORE" "$DATE" "$PROJECT" "$CWD" "$SID" "$JOB")}"
GRANT="${10:-$(ss_grant_dir_for "$OUT")}"
```

- [ ] **Step 2:** In the cold-spawn branch, replace the old grain-based
`ADD_DIR="$(ss_build_add_dir_args "$GRAIN" "$CWD" "$MANIFEST")"` with:

```bash
  ADD_DIR="$(ss_build_add_dir_args "$GRANT" "$CWD" "$MANIFEST")"
```

- [ ] **Step 3: Verify** — `bash -n scripts/hook-dispatcher.sh` passes.
- [ ] **Step 4: Commit** — `git commit -am "feat(scribe): dispatcher consumes resolved grant dir"`

---

## Phase 3 — Wire the dream cycle

### Task 8: dream-trigger.sh — token-position discovery, resolve+grant dream-out, one-snapshot advance

**Files:** Modify `scripts/dream-trigger.sh`

- [ ] **Step 1:** Replace unit discovery. Where it currently computes `UNITS` from
`ls "$JOBSTORE"`, use:

```bash
  SCOPE="$(ss_frontmatter_value "$MANIFEST" scope)"
  DREAM_IN_TPL="$(ss_dream_in_tpl "$MANIFEST" "$SCOPE")"
  DREAM_OUT_TPL="$(ss_dream_out_tpl "$MANIFEST" "$SCOPE")"
  UNITS="$(ss_dream_units "$JOB" "$SCOPE" "$DREAM_IN_TPL")"
```

- [ ] **Step 2:** Replace the per-unit body. For each `UNIT`:

```bash
    FILES="$(ss_dream_files "$JOB" "$UNIT" "$SCOPE" "$DREAM_IN_TPL")"
    [ -z "$FILES" ] && continue
    NEWEST="$(printf '%s\n' "$FILES" | ss_newest_mtime_of_list)"
    WM="$(ss_flock watermarks ss_wm_get "$UNIT" "$JOB")"
    (( NEWEST <= WM )) && { ss_log "dream: skip job=$JOB unit=$UNIT (no new output)"; continue; }
    # project cwd for the grant (per-project units): recover from the _projects marker
    PROJ_CWD="$HOME"
    if [ "$SCOPE" != global ] && [ -f "$SS_STORE/_projects/$UNIT" ]; then
      P="$(cat "$SS_STORE/_projects/$UNIT" 2>/dev/null)"; [ -n "$P" ] && [ -d "$P" ] && PROJ_CWD="$P"
    fi
    DATE="$(ss_today)"
    DOUT="$(ss_resolve_template "$DREAM_OUT_TPL" "$SS_STORE" "$DATE" "$UNIT" "$PROJ_CWD" "" "$JOB")" || continue
    DGRANT="$(ss_grant_dir_for "$DOUT")"; mkdir -p "$DGRANT" 2>/dev/null || true
    ADD_DIR="--add-dir $SS_STORE --add-dir $DGRANT "
    [ "$PROJ_CWD" != "$HOME" ] && ADD_DIR+="--add-dir $PROJ_CWD "
    ADD_DIR+="$(ss_dirs_add_args "$MANIFEST" "$PROJ_CWD")"
    SINCE_DATE="$(date -r "$WM" +%Y-%m-%d 2>/dev/null || date -d "@$WM" +%Y-%m-%d 2>/dev/null || echo 1970-01-01)"
    IN_GLOB="$(ss_resolve_template "$DREAM_IN_TPL" "$SS_STORE" '*' "$UNIT" "$PROJ_CWD" '*' "$JOB")"
```

- [ ] **Step 3:** Keep the existing watermark `running`→success/`idle` protocol, but feed
`NEWEST` from the snapshot (already captured) and the new header:

```bash
    printf '[dream job:%s unit:%s scope:%s root:%s out:%s store:%s in:%s since_epoch:%s since_date:%s]\n' \
      "$JOB" "$UNIT" "${SCOPE:-per-project}" "$SS_STORE" "$DOUT" "$DOUT" "$IN_GLOB" "$WM" "$SINCE_DATE" > "$SIG"
```

(The `ss_wm_set ... running`, spawn-worker call with `$ADD_DIR`, `ss_tmux_run_turn`,
and the success/failure `ss_wm_set` to `NEWEST`/`WM` are structurally unchanged.)

- [ ] **Step 4: Verify** — `bash -n scripts/dream-trigger.sh` passes; offline:

```bash
bash -c 'source scripts/lib.sh; SS_STORE=$(mktemp -d); mkdir -p "$SS_STORE/myapp/2026-06-02/S"; : > "$SS_STORE/myapp/2026-06-02/S/doc-updater.md"; ss_dream_units doc-updater "" "<store-root>/<project>/<date>/<session>/<job>.md"'
# Expected: myapp
```

- [ ] **Step 5: Commit** — `git commit -am "feat(dream): contract-declared discovery + dream-out grant"`

---

## Phase 4 — Fixtures

### Task 9: Rewrite the three fixtures to body blocks + new layouts

**Files:** Modify `skills/job-author/examples/daily-journal.md`,
`.../doc-updater/{main,scribe,dream}.md`, `.../insight-observer/{main,scribe,dream,reviewer}.md`

- [ ] **Step 1: daily-journal.md** — keep frontmatter (`cc-session-scribe`, `model`,
`scribe-cadence`, `dream-schedule`); add the body block; update the prose so the dream
phase reads-then-appends `<project-root>/daily-journal/<date>.md` and **never runs
`git add`/`commit`**:

````markdown
## Output paths

```cc-session-scribe
scribe-out: <store-root>/<project>/<date>/<session>/daily-journal.md
dream-in:   <store-root>/<project>/<date>/<session>/daily-journal.md
dream-out:  <project-root>/daily-journal/<date>.md
```
````

- [ ] **Step 2: doc-updater/main.md** — add the body block (project-first scribe; store
dated dream-out); ensure no `scribe-out`/`dream-*` remain in frontmatter:

````markdown
## Output paths

```cc-session-scribe
scribe-out: <store-root>/<project>/<date>/<session>/doc-updater.md
dream-in:   <store-root>/<project>/<date>/<session>/doc-updater.md
dream-out:  <store-root>/<project>/<date>.md
```
````

- [ ] **Step 3: insight-observer/main.md** — add the body block (global; date-first
scribe; store summary dream-out):

````markdown
## Output paths

```cc-session-scribe
scribe-out: <store-root>/<date>/<session>/insight-observer.md
dream-in:   <store-root>/<date>/<session>/insight-observer.md
dream-out:  <store-root>/insight-observer/<date>.md
```
````

- [ ] **Step 4: insight-observer/dream.md** — set `dirs: ["~/.claude/**", "~/.cc-session-scribe/.worktree"]`;
rewrite the worktree procedure to create the worktree at
`~/.cc-session-scribe/.worktree/insight-observer-$STAMP` (outside the vault) and write a
**summary** (branch, per-change verdict, diff-stat, the `git merge` command) to the
resolved `out:` path from the dream header. Remove the old `~/.claude/.worktrees/` path.

- [ ] **Step 5:** Remove the stray `cc-session-scribe:` key from
`insight-observer/{scribe,dream,reviewer}.md` (helper files must not carry it).

- [ ] **Step 6: Verify** — discovery + parse round-trip against each fixture:

```bash
for m in skills/job-author/examples/daily-journal.md \
         skills/job-author/examples/doc-updater/main.md \
         skills/job-author/examples/insight-observer/main.md; do
  bash -c "source scripts/lib.sh; echo \"\$(ss_paths_value $m scribe-out) | \$(ss_paths_value $m dream-out)\""
done
# Expect each to print the project-first/global scribe-out + the dream-out from the block.
```

- [ ] **Step 7: Commit** — `git commit -am "feat(examples): contract body-block layouts (project-first)"`

---

## Phase 5 — Migration + docs

### Task 10: Migrate the live store (archive + fresh)

**Files:** none in-repo (operates on `~/.cc-session-scribe/store` → vault symlink). Run on the Mac.

- [ ] **Step 1: Archive + fresh**

```bash
SS_DIR="$HOME/.cc-session-scribe"; STORE="$(readlink "$SS_DIR/store")"; STAMP="$(date +%Y%m%d-%H%M%S)"
mv "$STORE" "${STORE%/}.archive-$STAMP" && mkdir -p "$STORE"
find "$STORE" -name .project -print   # expect: no output (markers now live in _projects/)
```

- [ ] **Step 2: Verify** — `ls -la "$SS_DIR/store"` is the symlink to the fresh vault dir;
`cat ~/.cc-session-scribe/watermarks 2>/dev/null` absent/empty (clean ledger).

- [ ] **Step 3:** No commit (runtime state). Note the archive path in the run log.

### Task 11: Spec-delta — update the spec set

**Files:** Modify `docs/specs/scribe.md`, `docs/specs/job-agent.md`, `docs/specs/dream.md`, `docs/specs/overview.md`

- [ ] **Step 1: `scribe.md`** — Output section: replace the `<store>/<job>/<project>/<session>/`
grain with the contract `scribe-out` body block + the project-first default; keep the
"scribe is scope-free" claim (still true).
- [ ] **Step 2: `job-agent.md`** — "store + default dirs": document the body block, the 6
tokens, `<project-root>`, named defaults, rules §2.3.4–8, the layout↔`dirs` coupling, and
the `_projects/` marker relocation.
- [ ] **Step 3: `dream.md`** — Due-check + grain + windowing: filename-guard + token-position
discovery, `dream-in`/`dream-out`, one-snapshot advance.
- [ ] **Step 4: `overview.md`** — Runtime-state store row; add the invariant "dream-out per
unit is written by exactly one serialized worker — do not parallelize within a unit";
correct the store-GC claim (date-first makes per-job GC harder; GC deferred).
- [ ] **Step 5: Verify** — `grep -rn "<store>/<job>/<project>" docs/specs/` returns nothing stale.
- [ ] **Step 6: Commit** — `git commit -am "docs(specs): align spec set with contract-output-layout"`

---

## Phase 6 — Deploy + verify (the loop's exit criteria)

### Task 12: Reinstall, then verify both services on the live Mac

**Files:** none (deploy + verification). Uses the testing-on-vm skill for the VM leg.

- [ ] **Step 1: Syntax gate** — `bash -n scripts/*.sh` all pass.

- [ ] **Step 2: VM full-cycle** (sync → reinstall is N/A on VM; run scripts directly).
Sync the repo to the VM and run a full dream cycle against seeded store output; confirm
all three fixtures spawn, drive to completion, and write the **new** layout
(`<project>/<date>/<session>/<job>.md` and the per-fixture dream-outs). Use the
testing-on-vm skill recipes.

- [ ] **Step 3: Reinstall the plugin on the Mac** (cache is a copy):

```bash
claude plugins uninstall cc-session-scribe@cc-session-scribe-dev >/dev/null 2>&1
claude plugins install cc-session-scribe@cc-session-scribe-dev 2>&1 | tail -1
CACHE=~/.claude/plugins/cache/cc-session-scribe-dev/cc-session-scribe/0.0.1
grep -q ss_resolve_template "$CACHE/scripts/lib.sh" && echo "cache updated ✓"
```

- [ ] **Step 4: Organic scribe verification** — fresh headless session writes the new
layout:

```bash
cd ~/wip/cc-session-scribe
SS_THRESHOLD=1 claude -p "Reply with exactly: ok" >/dev/null 2>&1
sleep 75
# expect a real-uuid path under the project-first layout in the vault:
find ~/.claude/vault/cc-session-scribe-test -type f -name '*.md' -path '*cc-session-scribe*' | sed "s#$HOME#~#"
grep -E "hook: dispatch|dispatch: done" ~/.cc-session-scribe/log | tail
```

Expected: `…/cc-session-scribe-test/cc-session-scribe/<DATE>/<uuid>/daily-journal.md`
(project-first) and a `dispatch: done` per job in the log.

- [ ] **Step 5: Dream verification** — kick the launchd job and confirm artifacts:

```bash
launchctl kickstart -k gui/$(id -u)/io.tristone.cc-session-scribe-dream
sleep 180
ls -la ~/<repo>/daily-journal/ 2>/dev/null              # daily-journal wrote into the project tree
find ~/.claude/vault/cc-session-scribe-test -name '<DATE>.md'   # doc-updater + insight summaries
git -C ~/.cc-session-scribe/.worktree/* rev-parse --abbrev-ref HEAD 2>/dev/null  # insight worktree branch
grep -E "dream: (dispatched|done)" ~/.cc-session-scribe/log | tail
```

- [ ] **Step 6: Exit criteria** — confirm: (a) scribe Stop hook fires organically + logs +
writes the project-first layout; (b) the dream launchd cron runs + logs + produces each
fixture's dream-out; (c) outputs are browseable in the Obsidian vault. Report results.

- [ ] **Step 7: Commit any fixups** discovered during verification, then surface the final
state to the user (the design's open items in §8/§11 of the spec remain follow-ups).

---

## Self-Review

- **Spec coverage:** §2 schema → Tasks 1–3, 9; §3 framework → Tasks 1–7; §4 dream →
  Tasks 4, 8; §5 fixtures → Task 9; §6 marker → Task 6; §7 migration → Task 10; §10
  spec-delta → Task 11; deploy/verify → Task 12. No uncovered section.
- **Placeholders:** none — every helper has concrete code + an assertion; wiring tasks
  give exact edits + offline checks; verification gives exact commands + expected output.
- **Type/name consistency:** helper names match the §"File Structure" inventory and are
  used identically in Tasks 6–9 (`ss_resolve_template`, `ss_grant_dir_for`,
  `ss_scribe_out_tpl`, `ss_dream_in_tpl`, `ss_dream_out_tpl`, `ss_dream_units`,
  `ss_dream_files`, `ss_newest_mtime_of_list`). `ss_build_add_dir_args` signature
  `(grant_dir, project_cwd, manifest)` is consistent between Task 5 and Tasks 7–8.

## Notes for the implementer

- `<repo>` / `<DATE>` / `<uuid>` in Task 12 are runtime values — substitute the actual
  observed project, date, and session id from the log.
- `job-verify` (the validator that enforces rules §2.3) is an M3 component not yet built;
  these tasks implement the *runtime* resolve-time guards (token check, traversal,
  filename guard). Authoring-time enforcement lands with job-verify later.
- Do not commit the daily-journal output that lands in a project tree (Task 9 prose must
  instruct the worker accordingly); the user gitignores it at their discretion.
