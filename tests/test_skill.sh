# Tests of skills/job-author/SKILL.md.
# Serves docs/specs/distribution.md -> job-author skill (intents 1 and 2) and the overview criterion C17.

SK="$REPO/skills/job-author/SKILL.md"

# sk_fm: the frontmatter of SKILL.md (the lines between the first two "---" lines).
sk_fm() { awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit } f' "$SK"; }

test_skill_covers_contract() {
  assert_file "$SK"
  local fm; fm=$(sk_fm)
  assert_contains "$fm" 'name: job-author'
  assert_contains "$fm" 'description:'
  local body t k
  body=$(cat "$SK")
  for t in 'job dir' 'multiagent' 'phase: scribe' 'phase: dream' 'phase: handoff' 'job-verify' \
           '/mnt/session/outputs/' '<from>--<name>' 'allowed_hosts' 'web_search' 'workflows' \
           'inline_agents' 'sync' 'write-back' 'allow: [merge]' 'services'; do
    assert_contains "$body" "$t"
  done
  . "$REPO/scripts/lib-fm.sh"
  for k in $SS_FW_KEYS; do assert_contains "$body" "\`$k\`"; done
}

test_skill_has_no_agent_or_command() {
  assert_no_file "$REPO/agents/job-author.md"
  assert_no_file "$REPO/commands/verify-job.md"
  assert_not_contains "$(cat "$REPO/.claude-plugin/plugin.json")" 'job-author'
}

test_skill_puts_no_secret_in_a_file() {
  local body; body=$(cat "$SK")
  assert_contains "$body" 'credential set'
  assert_contains "$body" '--from-env'
  assert_contains "$body" 'stdin'
}

test_skill_runs_apply_by_path_from_root() {
  local body; body=$(cat "$SK")
  assert_contains "$body" "cd '<project-root>' && '<plugin-root>/scripts/apply' <job>"
}

test_skill_defines_root_and_oauth_input() {
  local body; body=$(cat "$SK")
  assert_contains "$body" 'two levels above this skill directory'
  assert_contains "$body" 'mcp_oauth'
  assert_contains "$body" 'JSON object on stdin'
  assert_contains "$body" '`compact`: a map from a thread name'
}

# --- Rules for any job (final fix wave items 14, 15) ---

test_skill_task_form_and_no_question_rules() {
  local body
  body=$(cat "$SK")
  assert_contains "$body" '### The form of a task'
  assert_contains "$body" 'Write no other line: no label, no note about the copy step, no explanation and no instruction.'
  assert_contains "$body" '### No questions'
  assert_contains "$body" 'never ask a question, never offer a choice and never wait for an answer.'
  assert_contains "$body" 'end the turn with the line `helper asked: <the question>`.'
  assert_contains "$body" 'After a failed turn, the next message lists the uploads of that turn again.'
}

# --- The scribe task names transcripts, never .parts (owner fix wave item 6) ---

test_skill_scribe_task_excludes_parts_file() {
  assert_contains "$(cat "$SK")" 'names each `*.jsonl` file under `/workspace/transcripts/`, and never `.parts`.'
}

# --- Compaction: the job side of a job that sets compact (dream -> Compaction) ---

test_skill_handoff_rules() {
  local body
  body=$(cat "$SK")
  assert_contains "$body" '### The handoff message'
  assert_contains "$body" '`threads:`'
  assert_contains "$body" 'Haiku 5.5'
}
