# Tests of skills/job-author/job-verify.
# Serves docs/specs/job-agent.md -> job-verify (intents 1, 7, 9, 20 to 25), docs/specs/fixtures.md
# intent 8 and docs/specs/distribution.md intent 10.

JV="$REPO/skills/job-author/job-verify"

# jv_repo: the repo $HOME/r and the cwd (the project root of job-verify).
jv_repo() {
  mk_repo "$HOME/r"
  mkdir -p "$HOME/r/.claude/agents"
  cd "$HOME/r" || return 1
}

# jv <args>...: runs job-verify. Sets JV_OUT and JV_RC.
jv() {
  JV_RC=0
  JV_OUT=$("$JV" "$@" 2>&1) || JV_RC=$?
}

# jv_n <fixed text>: the number of output lines that start with the text.
jv_n() { printf '%s\n' "$JV_OUT" | grep -c -F -- "$1" || true; }

# jv_job [<lead line>...]: job dir j with the extra lead lines. Prints the dir.
jv_job() {
  local d="$HOME/r/.claude/agents/j"
  mk_job_files "$d" "$@"
  printf '%s\n' "$d"
}

# jv_clean <dir>: job-verify gives exit 0 and no line.
jv_clean() {
  jv "$1"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq '' "$JV_OUT"
}

test_templates_only_writeback_flags() {
  jv_repo
  mk_skill_dirs
  local t d line
  for t in daily-journal doc-updater insight-observer; do
    d=$(copy_tpl "$t")
    jv "$d"
    assert_eq 0 "$JV_RC" "$t: $JV_OUT"
    assert_ne '' "$JV_OUT" "$t has a write-back entry"
    while IFS= read -r line; do
      case "$line" in 'FLAG write-back: '*) ;; *) fail "$t: [$line]" ;; esac
    done <<< "$JV_OUT"
  done
}

test_off_without_schedule_error() {
  jv_repo
  jv "$(jv_job 'scribe-cadence: off')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR pipelines')" "$JV_OUT"
  jv_clean "$(jv_job 'scribe-cadence: off' 'dream-schedule: "02:00"')"
}

test_default_cadence_no_error() {
  jv_repo
  jv_clean "$(jv_job)"
}

test_grammar_errors() {
  jv_repo
  jv "$(jv_job 'scribe-cadence: 0msg' 'dream-schedule: "25:00"')"
  assert_eq 1 "$JV_RC"
  assert_eq 2 "$(jv_n 'ERROR grammar')" "$JV_OUT"
  jv_clean "$(jv_job 'scribe-cadence: 5msg | 30m' 'dream-schedule: "08:00, 20:00"')"
}

test_dream_schedule_anchor_errors() {
  jv_repo
  jv "$(jv_job 'dream-schedule: 7h @ 08:00')"
  assert_eq 1 "$(jv_n 'ERROR grammar')" "$JV_OUT"
  jv "$(jv_job 'dream-schedule: 1d @ 08:00')"
  assert_eq 1 "$(jv_n 'ERROR grammar')" "$JV_OUT"
  jv_clean "$(jv_job 'dream-schedule: 6h @ 08:00')"
}

test_helper_with_key_error() {
  jv_repo
  local d
  d=$(jv_job)
  jv_clean "$d"
  awk 'NR == 2 { print "cc-session-scribe: x" } { print }' "$d/scribe/agent.md" > "$d/t" && mv "$d/t" "$d/scribe/agent.md"
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR identification')" "$JV_OUT"
}

test_lead_without_key_error() {
  jv_repo
  local d
  d=$(jv_job)
  grep -v '^cc-session-scribe:' "$d/agent.md" > "$d/t" && mv "$d/t" "$d/agent.md"
  jv "$d"
  assert_eq 1 "$(jv_n 'ERROR identification')" "$JV_OUT"
}

test_description_error() {
  jv_repo
  local d
  d=$(jv_job)
  awk 'NR == 2 { print "description: a helper" } { print }' "$d/scribe/agent.md" > "$d/t" && mv "$d/t" "$d/scribe/agent.md"
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR registration')" "$JV_OUT"
  awk 'NR == 2 { print "description: the lead" } { print }' "$d/agent.md" > "$d/t" && mv "$d/t" "$d/agent.md"
  jv "$d"
  assert_eq 2 "$(jv_n 'ERROR registration')" "$JV_OUT"
}

# set_roster <job-dir> <n>: the lead roster holds n helper paths.
set_roster() {
  awk -v n="$2" '
    /^      - \.\/scribe\/agent\.md$/ { for (i = 1; i <= n; i++) print "      - ./h" i "/agent.md"; next }
    { print }' "$1/agent.md" > "$1/t" && mv "$1/t" "$1/agent.md"
}

test_roster_21_error() {
  jv_repo
  local d
  d=$(jv_job)
  set_roster "$d" 20
  jv_clean "$d"
  d=$(jv_job)
  set_roster "$d" 21
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR roster')" "$JV_OUT"
}

test_roster_flow_list_counted() {
  jv_repo
  local d
  d=$(jv_job)
  _jo_sub "$d/agent.md" 'predefined_agents:' 'predefined_agents: [./a/agent.md, ./b/agent.md]'
  # the old block items follow the flow list; the flow form of two entries is the roster
  awk '/^      - \.\/scribe\/agent\.md$/ { next } { print }' "$d/agent.md" > "$d/t" && mv "$d/t" "$d/agent.md"
  jv_clean "$d"
  local l="" i=0
  while [ "$i" -lt 21 ]; do l="$l${l:+, }./h$i/agent.md"; i=$((i + 1)); done
  _jo_sub "$d/agent.md" 'predefined_agents: .*' "predefined_agents: [$l]"
  jv "$d"
  assert_eq 1 "$(jv_n 'ERROR roster')" "$JV_OUT"
}

test_helper_multiagent_error() {
  jv_repo
  local d
  d=$(jv_job)
  printf 'multiagent:\n  type: multiagent_20261001\n' > "$d/ma"
  awk -v f="$d/ma" 'NR == 2 { while ((getline l < f) > 0) print l } { print }' "$d/scribe/agent.md" > "$d/t" && mv "$d/t" "$d/scribe/agent.md"
  rm "$d/ma"
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR roster')" "$JV_OUT"
}

test_skill_missing_error_names_skill() {
  jv_repo
  jv "$(jv_job 'skills: [nope]')"
  assert_eq 1 "$JV_RC"
  assert_contains "$JV_OUT" 'ERROR skills: nope'
  mkdir -p "$HOME/r/.claude/skills/nope"
  printf 'x\n' > "$HOME/r/.claude/skills/nope/SKILL.md"
  jv_clean "$(jv_job 'skills: [nope]')"
}

test_no_companion_skill_warning() {
  jv_repo
  mk_skill_dirs
  jv_clean "$(jv_job 'skills: [asd-ste100-skill]')"
}

test_frontmatter_unreadable_error() {
  jv_repo
  jv "$(jv_job 'write-back: |' '  from: x')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR frontmatter')" "$JV_OUT"
}

# crlf <file>: the file with CRLF line endings, built with printf.
crlf() {
  local l
  while IFS= read -r l || [ -n "$l" ]; do printf '%s\r\n' "$l"; done < "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

test_frontmatter_crlf_error() {
  jv_repo
  local d
  d=$(jv_job)
  crlf "$d/agent.md"
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_contains "$JV_OUT" 'ERROR frontmatter'
  crlf "$d/scribe/agent.md"
  jv "$d"
  assert_eq 2 "$(jv_n 'ERROR frontmatter')" "$JV_OUT"
}

test_unreadable_cloud_field_error() {
  jv_repo
  local d
  d=$(jv_job)
  _jo_sub "$d/environment.yaml" 'networking: {type: limited}' 'networking: *x'
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR frontmatter')" "$JV_OUT"
}

test_deny_errors() {
  jv_repo
  jv "$(jv_job 'deny: ["!*.pem"]')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR deny')" "$JV_OUT"
  jv "$(jv_job 'deny: "*.pem"')"
  assert_eq 1 "$(jv_n 'ERROR deny')" "$JV_OUT"
  jv_clean "$(jv_job 'deny: ["*.secret"]')"
}

test_redaction_key_error() {
  jv_repo
  jv "$(jv_job 'redaction: off')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR redaction')" "$JV_OUT"
  jv_clean "$(jv_job 'notes: kept')"
}

test_services_errors() {
  jv_repo
  jv "$(jv_job 'services:' '  - name: a' '    credential: foo' '  - name: b' '    credential: mcp_oauth' \
    '  - name: c' '    credential: "env:C_KEY"')"
  assert_eq 1 "$JV_RC"
  assert_eq 3 "$(jv_n 'ERROR services')" "$JV_OUT"
  assert_eq 3 "$(jv_n 'FLAG services')" "$JV_OUT"
}

test_services_duplicate_and_valid() {
  jv_repo
  jv "$(jv_job 'services:' '  - name: a' '    credential: mcp_oauth' '    mcp: https://m.example.com/mcp' \
    '  - name: a' '    credential: static_bearer' '    mcp: https://m.example.com/mcp')"
  assert_eq 1 "$(jv_n 'ERROR services')" "$JV_OUT"
  assert_contains "$JV_OUT" "twice"
  jv "$(jv_job 'services:' '  - name: a' '    credential: mcp_oauth' '    mcp: https://m.example.com/mcp')"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 1 "$(jv_n 'FLAG services')"
}

test_writeback_errors() {
  jv_repo
  jv "$(jv_job 'write-back:' '  - {from: a, to: "~/x"}' '  - {from: b, to: "~/y", method: git}' \
    '  - {from: c, to: "~/z", method: copy, allow: [merge]}')"
  assert_eq 1 "$JV_RC"
  assert_eq 3 "$(jv_n 'ERROR write-back')" "$JV_OUT"
  jv "$(jv_job 'write-back:' '  - {from: a, to: "~/x", method: copy}' \
    '  - {from: b, to: "~/y", method: git, ref: r/b}')"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 2 "$(jv_n 'FLAG write-back')"
  jv "$(jv_job 'write-back:' '  - {from: b, to: "~/y", method: git, ref: r/b, allow: [rebase]}')"
  assert_eq 1 "$(jv_n 'ERROR write-back')" "$JV_OUT"
}

test_sync_not_a_list_error() {
  jv_repo
  jv "$(jv_job 'sync: "~/data"')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR frontmatter')" "$JV_OUT"
}

test_each_opt_in_one_flag() {
  jv_repo
  local opt d want
  for opt in allowed_hosts networking web-tools workflows inline_agents sync merge services; do
    rm -rf "$HOME/r/.claude/agents/j"
    d=$(job_with_only_opt_in "$opt")
    jv "$d"
    assert_eq 0 "$JV_RC" "$opt: $JV_OUT"
    assert_eq 1 "$(jv_n "FLAG $opt:")" "$opt: $JV_OUT"
    want=1
    [ "$opt" != merge ] || want=2
    assert_eq "$want" "$(jv_n 'FLAG ')" "$opt: $JV_OUT"
  done
}

test_package_manager_and_mcp_flags() {
  jv_repo
  local d
  d=$(jv_job)
  _jo_sub "$d/environment.yaml" 'type: limited' 'type: limited, allow_package_managers: true, allow_mcp_servers: true'
  jv "$d"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 1 "$(jv_n 'FLAG allow_package_managers')" "$JV_OUT"
  assert_eq 1 "$(jv_n 'FLAG allow_mcp_servers')" "$JV_OUT"
  _jo_sub "$d/environment.yaml" 'allow_package_managers: true, allow_mcp_servers: true' 'allow_package_managers: false'
  jv_clean "$d"
}

test_block_forms_read() {
  jv_repo
  local d
  d=$(jv_job)
  printf 'config:\n  type: cloud\n  networking:\n    type: limited\n    allowed_hosts:\n      - a.example.com\n      - "b.example.com"\n' \
    > "$d/environment.yaml"
  jv "$d"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 2 "$(jv_n 'FLAG allowed_hosts')" "$JV_OUT"
  assert_eq 0 "$(jv_n 'FLAG networking')"
}

test_not_a_job_warning() {
  jv_repo
  local d
  d=$(jv_job)
  jv_clean "$d"
  mkdir -p "$HOME/r/.claude/agents/x"
  printf 'name: x\n' > "$HOME/r/.claude/agents/x/environment.yaml"
  jv "$d"
  assert_eq 0 "$JV_RC"
  assert_eq 1 "$(jv_n 'WARN not-a-job: x')" "$JV_OUT"
}

test_name_clash_warning() {
  jv_repo
  local d
  d=$(jv_job)
  jv_clean "$d"
  mk_job_files "$HOME/.claude/agents/j"
  jv "$d"
  assert_eq 0 "$JV_RC"
  assert_eq 1 "$(jv_n 'WARN name-clash')" "$JV_OUT"
  printf 'j\n' > "$HOME/r/.claude/agents/disabled-jobs"
  jv_clean "$d"
}

# plugin_tree <version>: a plugin tree with the daily-journal lead at <version> and a change record.
plugin_tree() {
  local t="$HOME/plug"
  rm -rf "$t"
  mkdir -p "$t/examples/daily-journal"
  printf -- '---\ncc-session-scribe: daily-journal\ntemplate: daily-journal@v%s\n---\nbody\n' "$1" > "$t/examples/daily-journal/agent.md"
  printf '# Template changes\n\n## daily-journal@v1\n\nFirst version.\n\n## daily-journal@v2\n\nThe lead writes the branch line.\n' > "$t/changes.md"
  printf '%s\n' "$t"
}

test_template_drift_reminder_copy_unchanged() {
  jv_repo
  mk_skill_dirs
  local d t before after
  d=$(copy_tpl daily-journal)
  # The copy is an old one: its template key names v1, whatever the shipped version is.
  sed 's/^template: daily-journal@v.*/template: daily-journal@v1/' "$d/agent.md" > "$d/agent.md.new" && mv "$d/agent.md.new" "$d/agent.md"
  t=$(plugin_tree 2)
  before=$(cd "$d" && find . -type f | LC_ALL=C sort | xargs shasum -a 256)
  SS_JOB_AUTHOR_DIR="$t" jv "$d"
  after=$(cd "$d" && find . -type f | LC_ALL=C sort | xargs shasum -a 256)
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 1 "$(jv_n 'WARN template')" "$JV_OUT"
  assert_contains "$JV_OUT" 'v2'
  assert_contains "$JV_OUT" 'The lead writes the branch line.'
  assert_not_contains "$JV_OUT" 'First version'
  assert_eq "$before" "$after"
  t=$(plugin_tree 1)
  SS_JOB_AUTHOR_DIR="$t" jv "$d"
  assert_eq 0 "$(jv_n 'WARN template')" "$JV_OUT"
}

# The shipped daily-journal is at v4. A copy at v3 gets a reminder with the v4 changes only.
# Positive twin: a copy at v4 gets no reminder.
test_template_drift_shipped_journal_v3_to_v4() {
  jv_repo
  mk_skill_dirs
  local d
  d=$(copy_tpl daily-journal)
  sed 's/^template: daily-journal@v.*/template: daily-journal@v3/' "$d/agent.md" > "$d/agent.md.new" && mv "$d/agent.md.new" "$d/agent.md"
  jv "$d"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 1 "$(jv_n 'WARN template')" "$JV_OUT"
  assert_contains "$JV_OUT" 'the shipped daily-journal is at v4 and this copy is at v3'
  assert_contains "$JV_OUT" 'v4:'
  assert_contains "$JV_OUT" 'compact'
  assert_not_contains "$JV_OUT" 'v3:'
  sed 's/^template: daily-journal@v.*/template: daily-journal@v4/' "$d/agent.md" > "$d/agent.md.new" && mv "$d/agent.md.new" "$d/agent.md"
  jv "$d"
  assert_eq 0 "$(jv_n 'WARN template')" "$JV_OUT"
}

test_prompt_text_no_finding() {
  jv_repo
  mk_skill_dirs
  local d
  d=$(copy_tpl daily-journal)
  printf 'Write to /Users/jane/private/notes and greet Jane Smith. Run rm -rf. TODO(lei)\n' >> "$d/agent.md"
  printf 'Secret plan of Jane at /Users/jane/x.\n' >> "$d/dream/agent.md"
  jv "$d"
  assert_eq 0 "$JV_RC"
  assert_eq "$(jv_n 'FLAG write-back')" "$(printf '%s\n' "$JV_OUT" | grep -c .)"
}

test_cwd_is_project_root() {
  jv_repo
  mkdir -p "$HOME/r/.claude/skills/ps" "$HOME/other"
  printf 'x\n' > "$HOME/r/.claude/skills/ps/SKILL.md"
  local d
  d=$(jv_job 'skills: [ps]')
  jv_clean "$d"
  cd "$HOME/other" || return 1
  jv "$d"
  assert_eq 1 "$JV_RC"
  assert_contains "$JV_OUT" 'ERROR skills: ps'
}

test_environment_comments_ignored() {
  jv_repo
  local d
  d=$(jv_job)
  printf 'config:\n  type: cloud\n  networking:\n    # type: unrestricted\n    type: limited  # not unrestricted\n    # allowed_hosts: [x.example.com]\n' > "$d/environment.yaml"
  jv_clean "$d"
  # positive control: the same lines without the comment mark are read
  printf 'config:\n  type: cloud\n  networking:\n    type: unrestricted\n    allowed_hosts: [x.example.com]\n' > "$d/environment.yaml"
  jv "$d"
  assert_eq 1 "$(jv_n 'FLAG networking')" "$JV_OUT"
  assert_eq 1 "$(jv_n 'FLAG allowed_hosts')" "$JV_OUT"
  printf 'config: {type: cloud, networking: {type: limited}}  # networking: {type: unrestricted}\n# allowed_hosts: [x]\n' > "$d/environment.yaml"
  jv_clean "$d"
}

test_missing_networking_flag() {
  jv_repo
  local d
  d=$(jv_job)
  printf 'name: x\nconfig: {type: cloud}\n' > "$d/environment.yaml"
  jv "$d"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 1 "$(jv_n 'FLAG networking')" "$JV_OUT"
}

test_web_tools_default_on_flag() {
  jv_repo
  local d
  d=$(jv_job)
  jv_clean "$d"
  # a bare toolset turns both web tools on
  printf -- '---\nname: cc-session-scribe/<project-id>/j/scribe\nmodel: m\ntools:\n  - type: agent_toolset_20260401\n---\nbody\n' > "$d/scribe/agent.md"
  jv "$d"
  assert_eq 0 "$JV_RC" "$JV_OUT"
  assert_eq 2 "$(jv_n 'FLAG web-tools')" "$JV_OUT"
  # one tool set off: the other one stays flagged
  printf -- '---\nname: n\nmodel: m\ntools:\n  - type: agent_toolset_20260401\n    configs:\n      - name: web_search\n        enabled: false\n---\nbody\n' > "$d/scribe/agent.md"
  jv "$d"
  assert_eq 1 "$(jv_n 'FLAG web-tools')" "$JV_OUT"
  assert_contains "$JV_OUT" 'web_fetch'
}

test_git_ref_must_be_text() {
  jv_repo
  jv "$(jv_job 'write-back:' '  - {from: b, to: "~/y", method: git, ref: [a, b]}')"
  assert_eq 1 "$(jv_n 'ERROR write-back')" "$JV_OUT"
  jv "$(jv_job 'write-back:' '  - {from: b, to: "~/y", method: git, ref: r/b}')"
  assert_eq 0 "$(jv_n 'ERROR write-back')" "$JV_OUT"
}

# --- A write-back into the framework state (final fix wave item 1) ---

test_writeback_into_state_dir_is_error() {
  jv_repo
  jv "$(jv_job 'write-back:' '  - {from: d, to: "~/.cc-session-scribe/<project-id>/j", method: copy}')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR write-back: entry 1 writes into the framework state')"
  # positive: a declared sub dir is no error
  jv "$(jv_job 'write-back:' '  - {from: d, to: "~/.cc-session-scribe/<project-id>/j/patches", method: copy}')"
  assert_eq 0 "$(jv_n 'ERROR')"
}

# --- A .. part in to (owner fix wave item 3) ---

test_writeback_dotdot_part_is_error() {
  jv_repo
  jv "$(jv_job 'write-back:' '  - {from: d, to: "<project-root>/../x", method: copy}')"
  assert_eq 1 "$JV_RC"
  assert_eq 1 "$(jv_n 'ERROR write-back: entry 1 has a .. part in to')"
  # positive: two dots inside a name are no .. part
  jv "$(jv_job 'write-back:' '  - {from: d, to: "<project-root>/a..b", method: copy}')"
  assert_eq 0 "$(jv_n 'ERROR')"
}

# --- Job names and roster paths (final fix wave items 17, 18) ---

test_job_name_with_bad_characters_is_error() {
  jv_repo
  d=$(jv_job)
  _jo_sub "$d/agent.md" 'cc-session-scribe: j' 'cc-session-scribe: "j k"'
  jv "$d"
  assert_eq 1 "$(jv_n 'ERROR identification: the job name')"
  # positive: a plain name is no error
  jv "$(jv_job)"
  assert_eq 0 "$(jv_n 'ERROR identification')"
}

test_roster_path_outside_helper_form_is_error() {
  jv_repo
  d=$(jv_job)
  _jo_sub "$d/agent.md" '      - ./scribe/agent.md' '      - ./a/b/agent.md'
  jv "$d"
  assert_eq 1 "$(jv_n 'ERROR roster: the roster path ./a/b/agent.md')"
  _jo_sub "$d/agent.md" '      - ./a/b/agent.md' '      - ../x.md'
  jv "$d"
  assert_eq 1 "$(jv_n 'ERROR roster: the roster path ../x.md')"
  # positive: the helper form is no error, in the block list and in a flow list
  jv "$(jv_job)"
  assert_eq 0 "$(jv_n 'ERROR roster')"
  d=$(jv_job)
  _jo_sub "$d/agent.md" '    predefined_agents:' '    predefined_agents: ["./scribe/agent.md"]'
  _jo_sub "$d/agent.md" '      - ./scribe/agent.md' ''
  jv "$d"
  assert_eq 0 "$(jv_n 'ERROR roster')"
}

test_history_days_value_errors() {
  jv_repo
  local bad
  for bad in 0 -3 7.5 abc '"x"' true ''; do
    jv "$(jv_job "history-days: $bad")"
    assert_eq 1 "$JV_RC" "history-days: $bad $JV_OUT"
    assert_eq 1 "$(jv_n 'ERROR grammar')" "history-days: $bad $JV_OUT"
  done
  jv_clean "$(jv_job 'history-days: 7')"
  jv_clean "$(jv_job 'history-days: 365')"
}

# Compact: each name is lead or a helper of the roster, each threshold a positive integer.
test_compact_errors() {
  local bad
  jv_repo
  for bad in '{lead: 150000, dream: 80000}' '{scribe: 0}' '{lead: -5}' '{scribe: 8.5}' \
    '{lead: abc}' '{scribe: [1]}' '{scribe: 080000}' '[lead]' 'lead'; do
    jv "$(jv_job "compact: $bad")"
    assert_eq 1 "$JV_RC" "compact: $bad $JV_OUT"
    assert_eq 1 "$(jv_n 'ERROR compact')" "compact: $bad $JV_OUT"
  done
  # positive: lead and a roster helper with positive integers
  jv_clean "$(jv_job 'compact: {lead: 150000, scribe: 80000}')"
  jv_clean "$(jv_job 'compact: {scribe: 1}')"
}
