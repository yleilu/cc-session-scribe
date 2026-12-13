# Tests of the three templates under skills/job-author/examples/ and of skills/job-author/changes.md.
# Serves docs/specs/fixtures.md (intents 1, 5 to 11) and docs/specs/distribution.md (intent 3).

EX="$REPO/skills/job-author/examples"
TPL_JOBS='daily-journal doc-updater insight-observer'

# tpl_files <job>: the job files of one template, one path for each line.
tpl_files() {
  local d="$EX/$1"
  printf '%s\n' "$d/agent.md" "$d/scribe/agent.md" "$d/dream/agent.md" "$d/environment.yaml" "$d/memory_store.yaml"
  [ "$1" != insight-observer ] || printf '%s\n' "$d/reviewer/agent.md"
}

# tpl_agents <job>: each agent.md of one template.
tpl_agents() { tpl_files "$1" | grep '/agent\.md$'; }

# fm_of <file>: the frontmatter of an agent.md (the lines between the first two "---" lines).
fm_of() { awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit } f' "$1"; }

# has_line <file> <fixed text>: exit 0 when the file holds the text.
has_line() { grep -Fq -- "$2" "$1" || fail "$1: no [$2]"; }

test_template_dirs() {
  assert_eq "$TPL_JOBS" "$(cd "$EX" && ls | tr '\n' ' ' | sed 's/ $//')"
  local j f
  for j in $TPL_JOBS; do
    for f in $(tpl_files "$j"); do assert_file "$f"; done
  done
  assert_file "$EX/insight-observer/reviewer/agent.md"
}

test_old_flat_examples_gone() {
  assert_no_file "$EX/daily-journal.md"
  local f
  for f in "$EX"/*/main.md "$EX"/*/scribe.md "$EX"/*/dream.md "$EX"/*/reviewer.md; do
    assert_no_file "$f"
  done
}

test_template_models() {
  local j
  for j in $TPL_JOBS; do
    assert_eq 'model: claude-haiku-5-5' "$(fm_of "$EX/$j/agent.md" | grep '^model:')" "$j lead"
    assert_eq 'model: claude-sonnet-5-5' "$(fm_of "$EX/$j/scribe/agent.md" | grep '^model:')" "$j scribe"
    assert_eq 'model: claude-opus-5-5' "$(fm_of "$EX/$j/dream/agent.md" | grep '^model:')" "$j dream"
  done
  assert_eq 'model: claude-sonnet-5-5' "$(fm_of "$EX/insight-observer/reviewer/agent.md" | grep '^model:')" reviewer
}

test_template_envelope() {
  local j f
  for j in $TPL_JOBS; do
    for f in $(tpl_agents "$j"); do
      has_line "$f" 'permission_policy: {type: always_allow}'
      has_line "$f" '{name: web_search, enabled: false}'
      has_line "$f" '{name: web_fetch, enabled: false}'
      assert_eq '' "$(fm_of "$f" | grep -E '^description:' || true)" "$f description"
    done
    has_line "$EX/$j/environment.yaml" 'networking: {type: limited}'
    assert_eq '' "$(grep -n allowed_hosts "$EX/$j/environment.yaml" || true)" "$j allowed_hosts"
    has_line "$EX/$j/agent.md" 'workflows: {type: disabled}'
    has_line "$EX/$j/agent.md" 'inline_agents: {type: disabled}'
  done
}

# Positive twin of the envelope test: the checks read a real key. A copy with a description
# and a web tool on fails them.
test_template_envelope_check_is_active() {
  local f="$HOME/agent.md"
  sed -e 's/{name: web_search, enabled: false}/{name: web_search, enabled: true}/' \
    -e '2i\
description: x' "$EX/daily-journal/agent.md" > "$f"
  assert_ne '' "$(fm_of "$f" | grep -E '^description:' || true)"
  assert_exit 1 grep -Fq '{name: web_search, enabled: false}' "$f"
}

test_template_keys() {
  load_lib
  local fm
  fm=$(ss_fm_json "$EX/daily-journal/agent.md")
  assert_eq '02:00' "$(printf '%s' "$fm" | jq -r '."dream-schedule"')"
  assert_eq copy "$(printf '%s' "$fm" | jq -r '."write-back"[0].method')"
  assert_eq '<project-root>/daily-journal' "$(printf '%s' "$fm" | jq -r '."write-back"[0].to')"
  assert_eq asd-ste100-patches "$(printf '%s' "$fm" | jq -r '.skills[1].name')"
  assert_eq 5msg "$(printf '%s' "$fm" | jq -r '."scribe-cadence"')"
  assert_eq daily-journal@v4 "$(printf '%s' "$fm" | jq -r '.template')"
  assert_eq '{"lead":"80000","scribe":"80000","dream":"80000"}' "$(printf '%s' "$fm" | jq -c '.compact')"
  fm=$(ss_fm_json "$EX/doc-updater/agent.md")
  assert_eq 6h "$(printf '%s' "$fm" | jq -r '."dream-schedule"')"
  assert_eq copy "$(printf '%s' "$fm" | jq -r '."write-back"[0].method')"
  assert_eq doc-updater@v2 "$(printf '%s' "$fm" | jq -r '.template')"
  assert_eq '{"lead":"80000","scribe":"80000","dream":"80000"}' "$(printf '%s' "$fm" | jq -c '.compact')"
  fm=$(ss_fm_json "$EX/insight-observer/agent.md")
  assert_eq git "$(printf '%s' "$fm" | jq -r '."write-back"[0].method')"
  assert_eq scribe/insight-observer "$(printf '%s' "$fm" | jq -r '."write-back"[0].ref')"
  assert_eq null "$(printf '%s' "$fm" | jq -c '."write-back"[0].allow')"
  assert_eq copy "$(printf '%s' "$fm" | jq -r '."write-back"[1].method')"
  assert_eq insight-observer@v2 "$(printf '%s' "$fm" | jq -r '.template')"
  assert_eq '{"lead":"80000","scribe":"80000","dream":"80000","reviewer":"80000"}' "$(printf '%s' "$fm" | jq -c '.compact')"
  local j
  for j in $TPL_JOBS; do
    assert_eq "$j" "$(ss_fm_value "$EX/$j/agent.md" cc-session-scribe)"
    assert_eq 5msg "$(ss_fm_value "$EX/$j/agent.md" scribe-cadence)"
  done
}

test_template_placeholders() {
  local j f
  for j in $TPL_JOBS; do
    for f in $(tpl_files "$j"); do
      case "$f" in *.md) assert_contains "$(fm_of "$f" | grep '^name:')" '<project-id>' ;;
        *) assert_contains "$(grep '^name:' "$f")" '<project-id>' ;; esac
      assert_contains "$(grep '^metadata:' "$f")" '<project-id>'
    done
  done
}

test_template_lead_rules() {
  local j
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'Each task that you send is plain text in this exact form. It holds no other text:'
    has_line "$EX/$j/agent.md" '/mnt/memory/*/pending/'
    has_line "$EX/$j/agent.md" 'on-demand'
    has_line "$EX/$j/agent.md" '/workspace/transcripts/'
    has_line "$EX/$j/agent.md" '/workspace/repo'
    has_line "$EX/$j/agent.md" "'+refs/heads/*:refs/remotes/origin/*'"
    has_line "$EX/$j/agent.md" '.r<epoch>'
    has_line "$EX/$j/agent.md" 'When the `branch:` line of the header is not empty, write its value to `/workspace/repo-head`.'
    has_line "$EX/$j/agent.md" 'When the `branch:` line of the header is empty, record the branch of HEAD from the bundle.'
    has_line "$EX/$j/agent.md" 'git bundle list-heads <mount path>'
    has_line "$EX/$j/agent.md" '/workspace/repo-head'
  done
}

# The base of each dream helper that uses the clone is the branch of HEAD of the project.
test_template_base_from_repo_head() {
  local f
  for f in "$EX/doc-updater/dream/agent.md" "$EX/insight-observer/dream/agent.md"; do
    has_line "$f" '/workspace/repo-head'
    has_line "$f" 'origin/<branch>'
    has_line "$f" 'checkout -f --detach <base>'
    has_line "$f" 'clean -fdx'
  done
}

# A new doc file reaches the patch: the helper stages each change, then writes the staged diff.
test_template_doc_patch_holds_new_files() {
  local f="$EX/doc-updater/dream/agent.md"
  has_line "$f" 'git -C /workspace/repo add -A'
  has_line "$f" 'git -C /workspace/repo diff --cached --binary'
}

# The draft task starts from a clean tree of the base. A proposal that did not apply keeps
# its pending files.
test_template_insight_draft_and_keep() {
  local f="$EX/insight-observer/dream/agent.md"
  assert_contains "$(awk '/^## Task: draft the proposals/ { p = 1; next } /^## / { p = 0 } p' "$f")" \
    'checkout -f --detach <base>'
  assert_contains "$(awk '/^## Task: commit the kept proposals/ { p = 1; next } /^## / { p = 0 } p' "$f")" \
    'Keep the pending files of each proposal whose diff did not apply.'
}

# The journal dir ignores itself, and a kept note keeps its text, so its key stays the same.
test_template_journal_rules() {
  local f="$EX/daily-journal/dream/agent.md"
  has_line "$f" '/mnt/session/outputs/journal--.gitignore'
  has_line "$f" 'The key of a note is the whole line: its timestamp, its session ID and its text.'
  has_line "$f" '<store>/notes/<date>/'
  # The collect maps the output name to the journal entry and the name .gitignore.
  load_lib
  assert_eq "0${SS_TAB}.gitignore" \
    "$(ss_wb_entry journal--.gitignore "$(ss_fm_value "$EX/daily-journal/agent.md" write-back)")"
}

# Each helper names the files that it writes in the store, and says that it writes no other.
test_template_helper_store_files() {
  local j f
  for j in $TPL_JOBS; do
    for f in $(tpl_agents "$j" | grep -v "^$EX/$j/agent.md\$"); do
      grep -Eq 'no (other )?file in the store' "$f" || fail "$f: no store-file rule"
    done
  done
}

test_template_outputs() {
  has_line "$EX/daily-journal/dream/agent.md" '/mnt/session/outputs/journal--<date>.md'
  has_line "$EX/doc-updater/dream/agent.md" '/mnt/session/outputs/docs--<date>.patch'
  has_line "$EX/insight-observer/dream/agent.md" '/mnt/session/outputs/insight--branch.bundle'
  has_line "$EX/insight-observer/dream/agent.md" '/mnt/session/outputs/proposals--<date>.md'
  has_line "$EX/insight-observer/dream/agent.md" 'scribe/insight-observer'
}

test_template_no_old_keys() {
  assert_eq '' "$(grep -rnE '^(scope|dirs|allow-bash):' "$EX" || true)"
}

# Positive twin: the same grep finds an old key.
test_template_no_old_keys_check_is_active() {
  mkdir -p "$HOME/ex"
  printf -- '---\nallow-bash: true\n---\n' > "$HOME/ex/agent.md"
  assert_ne '' "$(grep -rnE '^(scope|dirs|allow-bash):' "$HOME/ex" || true)"
}

test_template_project_root_only_in_writeback() {
  local hits bad
  hits=$(grep -rn '<project-root>' "$EX" || true)
  assert_ne '' "$hits"
  bad=$(printf '%s\n' "$hits" | awk -F: -v ex="$EX" '
    { ok = 0; n = split($1, p, "/")
      if (p[n] == "agent.md" && $1 ~ ("^" ex "/[^/]+/agent\\.md$") && $0 ~ /\{from: [^,]+, to: "<project-root>/) ok = 1
      if (!ok) print }')
  assert_eq '' "$bad"
}

test_change_records() {
  local f="$REPO/skills/job-author/changes.md" j
  assert_file "$f"
  for j in $TPL_JOBS; do
    assert_contains "$(cat "$f")" "## $j@v1"
    assert_eq 'First version.' "$(awk -v h="## $j@v1" '$0 == h { f = 1; next } f && /^## / { exit } f && NF { print; exit }' "$f")"
  done
}

# daily-journal at v2 records the event-date change. Positive twin: the v1 record stays.
test_change_record_daily_journal_v2() {
  local f="$REPO/skills/job-author/changes.md"
  assert_contains "$(cat "$f")" '## daily-journal@v2'
  assert_contains "$(awk '$0 == "## daily-journal@v2" { f = 1; next } f && /^## / { exit } f' "$f")" 'local date of the event'
}

# Each lead lists the two header lines that the sender adds. Positive twin: the same lead lists date.
test_template_leads_list_date_lines() {
  local j
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'The lines `date:` and `time:` give'
    has_line "$EX/$j/agent.md" 'The line `utc-offset:` gives the UTC offset of the host.'
    has_line "$EX/$j/agent.md" 'The line `history-since:` is present only when the job sets `history-days`.'
  done
}

# The daily-journal scribe files a note under the local date of the event, never under the date line.
test_template_journal_scribe_event_date() {
  local f="$EX/daily-journal/scribe/agent.md"
  has_line "$f" '`<offset>` is the value of the `utc-offset:` line of the header.'
  has_line "$f" 'Never use the `date:` line of the header for `<date>`.'
  has_line "$f" 'When the header has a `<since>` and the `<date>` is before `<since>`, write no note for that event.'
  has_line "$f" 'step 7 moves the cursor over it.'
  has_line "$f" 'a summary of the instruction in about 20 words or fewer'
  assert_not_contains "$(cat "$f")" '`<date>` is the value of the `date:` line'
}

# Each date is its own entry, and its summary covers only that date.
test_template_journal_dream_entry_per_date() {
  local f="$EX/daily-journal/dream/agent.md"
  has_line "$f" 'Each date is its own entry.'
  has_line "$f" 'The summary covers only the notes of the date of the entry.'
}

# --- daily-journal@v3: a readable journal ---

# The v3 change record names the rewrite, the move of a v2 copy and the rebuild note.
# Positive twin: the v2 record stays.
test_change_record_daily_journal_v3() {
  local f="$REPO/skills/job-author/changes.md" sec
  sec=$(awk '$0 == "## daily-journal@v3" { f = 1; next } f && /^## / { exit } f' "$f")
  assert_ne '' "$sec"
  assert_contains "$sec" 'rewrites the whole entry'
  assert_contains "$sec" 'A copy at v2'
  assert_contains "$sec" 'rebuild'
  assert_contains "$(cat "$f")" '## daily-journal@v2'
}

# The scribe records work, not events: each note names a task and a kind, and skips the
# routine events. It keeps the v2 date, cursor and history rules (test above).
test_template_journal_scribe_work_notes() {
  local f="$EX/daily-journal/scribe/agent.md"
  has_line "$f" '`- <timestamp> [<session-id>] <task>: <kind>: <text>`'
  has_line "$f" '`done`'
  has_line "$f" '`decision`'
  has_line "$f" '`open`'
  has_line "$f" '`workflow`'
  has_line "$f" 'Write no note for a routine event.'
  has_line "$f" 'merge and push (Recommended)'
  has_line "$f" '<store>/pending/<date>/<session-id>.md'
  has_line "$f" '<store>/cursor/<session-id>'
}

# Negative twin of the work notes: the v2 rule of one bullet for each change of a file is gone.
test_template_journal_scribe_no_event_bullets() {
  local f="$EX/daily-journal/scribe/agent.md"
  assert_not_contains "$(cat "$f")" 'Write one bullet for each change of a file'
  assert_exit 0 grep -Fq 'Write no note for a routine event.' "$f"
}

# Negative twin of the v3 note rule: no v2-only text of the event-level rule is left in the
# v3 scribe prompt, and the prompt-summary rule shows one time only.
test_template_journal_scribe_no_v2_leftover() {
  local f="$EX/daily-journal/scribe/agent.md"
  assert_not_contains "$(cat "$f")" 'When the event is a prompt of the user'
  assert_not_contains "$(cat "$f")" '## The bullet form'
  assert_not_contains "$(cat "$f")" 'is one short line'
  assert_eq 1 "$(grep -c 'summary of the instruction' "$f")" "$f summary rule count"
  assert_eq '' "$(awk 'n >= 2 && /^[a-z]/ { print NR ": " $0 } /^---$/ { n++ }' "$f")" "$f body line that starts in lower case"
  has_line "$f" 'When a prompt of the user gives a new instruction, record it as a `decision` or an `open` note only.'
}

# A v2 date with split entries moves to the kept notes in parts of near 100 KB. The move counts as
# done only after the marker, and the v2 split files go only after the marker.
test_template_journal_dream_v2_move_is_safe() {
  local f="$EX/daily-journal/dream/agent.md"
  has_line "$f" '<store>/notes/<date>/from-v2-<n>.md'
  has_line "$f" '<store>/notes/<date>/from-v2.done'
  has_line "$f" 'When `<store>/journal/<date>.md` exists, `<store>/notes/<date>/from-v2.done` does not exist, and the date has no kept file other than `from-v2.md` and `from-v2-<n>.md`'
  has_line "$f" 'Write the from-v2 files again from the start.'
  has_line "$f" 'Only after the marker exists, remove each `<store>/journal/<date>-<n>.md`.'
  assert_not_contains "$(cat "$f")" 'When a date has no kept notes and `<store>/journal/<date>.md` exists'
}

# The dream rewrites the whole entry from all notes of the date, keeps the notes, moves a v2
# entry one time and rebuilds on the note rebuild.
test_template_journal_dream_rewrite() {
  local f="$EX/daily-journal/dream/agent.md"
  has_line "$f" 'Write the whole entry again from all kept notes of the date.'
  has_line "$f" '<store>/notes/<date>/<session-id>.md'
  has_line "$f" '<store>/notes/<date>/from-v2.md'
  has_line "$f" 'note: rebuild'
  has_line "$f" '## Tools and workflow'
  has_line "$f" '- Decisions:'
  has_line "$f" '- Open:'
  has_line "$f" 'Write no session ID, no timestamp and no tool name in the entry.'
  has_line "$f" '# P6 — <name>'
}

# Negative twin of the rewrite: the v2 copy rule is gone.
test_template_journal_dream_no_bullet_copy() {
  local f="$EX/daily-journal/dream/agent.md"
  assert_not_contains "$(cat "$f")" 'Copy each bullet with no change'
  assert_exit 0 grep -Fq 'Write the whole entry again from all kept notes of the date.' "$f"
}

# The lead routes a rebuild dream to the dream helper also with no pending file.
test_template_journal_lead_rebuild() {
  local f="$EX/daily-journal/agent.md"
  has_line "$f" 'The dream helper reads the line `note: rebuild` from the header.'
  has_line "$EX/daily-journal/memory_store.yaml" 'the kept notes'
}

# tpl_install <root>: copy each template into <root>/.claude/agents/, with the two skills of
# daily-journal under ~/.claude/skills/, and commit.
tpl_install() {
  local s
  mk_repo "$1"
  mkdir -p "$1/.claude/agents"
  cp -R "$EX"/* "$1/.claude/agents/"
  for s in asd-ste100-skill asd-ste100-patches; do
    mkdir -p "$HOME/.claude/skills/$s"
    printf -- '---\nname: %s\ndescription: x\n---\nx\n' "$s" > "$HOME/.claude/skills/$s/SKILL.md"
  done
  git -C "$1" add .claude
  git -C "$1" commit -q -m 'add jobs'
}

test_templates_make_no_jobs_row() {
  load_lib
  local names j
  names=$(ss_job_set "$REPO" | cut -f1)
  for j in $TPL_JOBS; do
    assert_not_contains " $(printf '%s ' $names)" " $j "
  done
  SS_SEND_CMD="$REPO/tests/stub/record-send" SS_APPLY_CMD="$REPO/tests/stub/record-apply"
  export SS_SEND_CMD SS_APPLY_CMD
  mk_transcript "$HOME/t.jsonl" 6
  stop_event "$REPO" s1 "$HOME/t.jsonl" | "$REPO/scripts/hook.sh" > "$HOME/out"
  assert_eq '' "$(find "$SS_STATE_DIR" -name jobs 2>/dev/null)"
}

# Positive twin: a copy of the templates in .claude/agents/ of a project makes a job set and
# a jobs row for each template. So the bash reader reads each lead.
test_templates_installed_make_jobs_rows() {
  load_lib
  tpl_install "$HOME/r"
  assert_eq "$TPL_JOBS" "$(ss_job_set "$HOME/r" | cut -f1 | sort | tr '\n' ' ' | sed 's/ $//')"
  SS_SEND_CMD="$REPO/tests/stub/record-send" SS_APPLY_CMD="$REPO/tests/stub/record-apply"
  export SS_SEND_CMD SS_APPLY_CMD
  mk_transcript "$HOME/t.jsonl" 6
  stop_event "$HOME/r" s1 "$HOME/t.jsonl" | "$REPO/scripts/hook.sh" > "$HOME/out"
  local pid
  local j
  pid=$(ss_encode "$(cd "$HOME/r" && pwd -P)")
  assert_file "$SS_STATE_DIR/$pid/jobs"
  for j in $TPL_JOBS; do ss_jobs_get "$pid" "$j" >/dev/null || fail "no jobs row of $j"; done
}

# --- Prompt rules of the final fix wave (items 6, 14, 15, 16) ---

test_template_task_form_rule() {
  local j
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'Copy each header line character by character, from `phase:` to the last header line. A scribe or dream header ends with `uploads:`. A handoff header ends with `threads:`.'
    has_line "$EX/$j/agent.md" 'Write each path on its own line. Write no bullet, no label and no comment.'
    has_line "$EX/$j/agent.md" 'Write no other line. Write no label, no note about step 1, no explanation and no instruction.'
    has_line "$EX/$j/agent.md" 'Example of a scribe task:'
  done
  has_line "$EX/insight-observer/agent.md" 'write the text of that reply after the task line, in place of the paths.'
  has_line "$EX/insight-observer/agent.md" 'Pass it with no change.'
}

test_template_no_question_rules() {
  local j f
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'Never answer a question of a helper. Never tell a helper to wait or to hold, and never ask the user.'
    has_line "$EX/$j/agent.md" 'end the turn with the line `helper asked: <the question>`.'
    for f in $(tpl_agents "$j" | grep -v "^$EX/$j/agent.md$"); do
      has_line "$f" 'Never ask a question, never offer a choice and never wait for an answer.'
      has_line "$f" 'An earlier question or hold in this thread does not apply to a new task.'
    done
  done
}

test_template_dream_note_rule() {
  local j
  for j in $TPL_JOBS; do
    has_line "$EX/$j/dream/agent.md" 'Treat the text as an extra request of the user for this dream only.'
  done
}

test_template_resend_rules() {
  local j
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'When the header lists at least one upload and no upload is a transcript, end the turn with the line `no new transcript`.'
    has_line "$EX/$j/agent.md" 'the path of each `*.jsonl` file under `/workspace/transcripts/`. Never name `/workspace/transcripts/.parts`.'
    has_line "$EX/$j/agent.md" 'After a failed turn, the next message lists them again.'
    has_line "$EX/$j/agent.md" 'When the file holds the mount path of the part, skip the part.'
    assert_eq '' "$(grep -F 'When step 1 changed no transcript' "$EX/$j/agent.md" || true)" "$j old scribe rule"
    assert_eq '' "$(grep -F 'the path of each transcript under' "$EX/$j/agent.md" || true)" "$j old transcript path rule"
  done
}

test_template_doc_patch_dir_is_sub_dir() {
  load_lib
  assert_eq '~/.cc-session-scribe/<project-id>/doc-updater/patches' \
    "$(ss_fm_json "$EX/doc-updater/agent.md" | jq -r '."write-back"[0].to')"
}

# --- Compaction: the compact key and the handoff prompt text (dream -> Compaction) ---

# tpl_compact_names <lead>: each thread name of the compact key of a lead, one on each line.
tpl_compact_names() { ss_fm_json "$1" | jq -r '.compact // {} | keys_unsorted[]'; }

# tpl_compact_bad <job dir>: each compact name that is not lead or a helper dir of the job.
tpl_compact_bad() {
  local n
  for n in $(tpl_compact_names "$1/agent.md"); do
    [ "$n" = lead ] || [ -f "$1/$n/agent.md" ] || printf '%s\n' "$n"
  done
}

# Each compact name of a template is lead or a helper of its roster.
test_template_compact_names_roster() {
  load_lib
  local j
  for j in $TPL_JOBS; do
    assert_ne '' "$(tpl_compact_names "$EX/$j/agent.md")" "$j compact"
    assert_eq '' "$(tpl_compact_bad "$EX/$j")" "$j compact names"
  done
}

# Positive twin: a copy with a name that is not a helper fails the same check.
test_template_compact_names_check_is_active() {
  load_lib
  cp -R "$EX/daily-journal" "$HOME/dj"
  sed 's/^compact: {lead: 80000,/compact: {lead: 80000, writer: 80000,/' "$EX/daily-journal/agent.md" > "$HOME/dj/agent.md"
  assert_eq writer "$(tpl_compact_bad "$HOME/dj")"
}

# Each template that sets compact routes a handoff message, and each named thread has its note path.
test_template_handoff_prompts() {
  load_lib
  local j n
  for j in $TPL_JOBS; do
    has_line "$EX/$j/agent.md" 'phase: handoff'
    has_line "$EX/$j/agent.md" '`threads:`'
    has_line "$EX/$j/agent.md" 'Task: write your handoff note.'
    for n in $(tpl_compact_names "$EX/$j/agent.md"); do
      if [ "$n" = lead ]; then
        has_line "$EX/$j/agent.md" '/mnt/memory/*/handoff/lead.md'
      else
        has_line "$EX/$j/$n/agent.md" "<store>/handoff/$n.md"
        has_line "$EX/$j/$n/agent.md" 'Task: write your handoff note.'
      fi
    done
  done
}

# Positive twin: a helper prompt with no note path fails the same check.
test_template_handoff_prompts_check_is_active() {
  sed 's#<store>/handoff/scribe\.md#<store>/notes/scribe.md#g' "$EX/daily-journal/scribe/agent.md" > "$HOME/s.md"
  assert_exit 1 grep -Fq '<store>/handoff/scribe.md' "$HOME/s.md"
  assert_exit 0 grep -Fq '<store>/handoff/scribe.md' "$EX/daily-journal/scribe/agent.md"
}

# The shipped version of each template has a change record that names the compact key.
test_change_record_shipped_versions() {
  load_lib
  local f="$REPO/skills/job-author/changes.md" j v sec
  for j in $TPL_JOBS; do
    v=$(ss_fm_value "$EX/$j/agent.md" template)
    sec=$(awk -v h="## $v" '$0 == h { f = 1; next } f && /^## / { exit } f' "$f")
    assert_ne '' "$sec" "$v record"
    assert_contains "$sec" '`compact`'
    assert_contains "$sec" 'handoff'
  done
}
