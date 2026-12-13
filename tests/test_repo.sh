# Repository tests: no cloud ID in the tree, the fixtures exist and are scoped,
# and the fixtures README marks each synthetic fixture.
# The tree on the VM has no .git, so these tests use grep -r, never git grep.

RECORDED_FIXTURES="session-s2.json events-s2.jsonl threads-s2.jsonl files-scope-s2.jsonl
resources-s3-page.jsonl memories.jsonl agents.jsonl environments.jsonl
memory-stores.jsonl vaults.jsonl apply-dry-run-unchanged.txt"

SYNTHETIC_FIXTURES="session-idle.json session-budget-reached.json session-running.json
events-s6.jsonl lock-spike.json session-create.json resource-add.json file-upload.json
events-send.json credential-create.json apply-dry-run-new.txt apply-yes.txt files-scope-journal.jsonl
events-unprocessed.jsonl events-requires-action.jsonl"

# scan_cloud_ids <dir>: print each real cloud ID under <dir>. A _01TEST ID is a fixture ID.
scan_cloud_ids() {
  local out rc=0
  out=$(grep -rEoh --exclude-dir=.git \
    '(sesn|agent|env|memstore|file|sesrsc|vlt|sthr|skill)_01[A-Za-z0-9]{8,}|wrkspc_[A-Za-z0-9]{8,}' \
    "$1") || rc=$?
  # grep exits 1 when nothing matches. Any other code is a read error.
  [ "$rc" -le 1 ] || fail "scan_cloud_ids: grep failed with $rc on $1"
  printf '%s\n' "$out" | grep -v '_01TEST' || true
}

test_no_cloud_ids_committed() {
  local seed hits
  # positive: the scan finds a real-looking ID and skips a fixture ID
  seed="$HOME/seed"
  mkdir -p "$seed"
  # The literals are split, so that this file does not match its own scan.
  printf 'x %s_01ABCDEFGHIJ y %s_01ABCDEFGHIJ z %s_01TEST1\n' sesn wrkspc agent > "$seed/f.txt"
  hits=$(scan_cloud_ids "$seed")
  assert_contains "$hits" "sesn_01ABC"
  assert_contains "$hits" "wrkspc_01ABC"
  assert_not_contains "$hits" "_01TEST1"
  # negative: the tree holds no real ID
  hits=$(scan_cloud_ids "$REPO")
  assert_eq "" "$hits" "cloud IDs in the tree"
}

test_fixtures_present() {
  local f
  for f in $RECORDED_FIXTURES $SYNTHETIC_FIXTURES; do
    assert_file "$(fixture "$f")"
  done
  assert_file "$REPO/tests/fixtures/README.md"
}

test_fixture_names_scoped() {
  local f line n bad
  for f in agents.jsonl environments.jsonl memory-stores.jsonl vaults.jsonl; do
    n=$(wc -l < "$(fixture "$f")" | tr -d ' ')
    # The org has no vault with the spike prefix, so vaults.jsonl is empty (fixtures README).
    [ "$f" = vaults.jsonl ] || [ "$n" -ge 1 ] || fail "$f has no line"
    # positive: each line has at least one name field, so the check is active
    while IFS= read -r line; do
      [ -n "$(printf '%s' "$line" | jq -r '(.name // .display_name // empty)')" ] \
        || fail "$f: a line has no name or display_name"
      bad=$(printf '%s' "$line" | jq -r '[.name, .display_name] | map(select(. != null))[]
        | select((startswith("cc-session-scribe/") or startswith("cc-session-scribe-spike/")) | not)')
      assert_eq "" "$bad" "$f: name outside the scope"
    done < "$(fixture "$f")"
  done
  # the check rejects a name outside the scope
  bad=$(printf '%s\n' '{"name":"other/thing"}' | jq -r '[.name, .display_name] | map(select(. != null))[]
    | select((startswith("cc-session-scribe/") or startswith("cc-session-scribe-spike/")) | not)')
  assert_eq "other/thing" "$bad"
}

test_fixtures_readme_marks_synthetic() {
  local readme="$REPO/tests/fixtures/README.md" f
  assert_file "$readme"
  # Each README row starts with the fixture name in backticks.
  for f in $SYNTHETIC_FIXTURES; do
    grep -E -- "^\| \`$f\`" "$readme" | grep -q 'synthetic' || fail "README: row of $f is not marked synthetic"
  done
  # positive: a recorded fixture has a row that does not say synthetic
  for f in $RECORDED_FIXTURES; do
    grep -E -- "^\| .*\`$f\`" "$readme" | grep -vq 'synthetic' || fail "README: no row without synthetic for $f"
  done
}

# --- Repository checks that grep can decide (overview and distribution criteria) ---
# Each scan has a positive test next to it: a seeded file proves that the pattern finds a hit.

# rscan <ERE> <path>...: print each matching line under the paths. Paths are relative to the repo.
# grep exits 1 for no match. Any other code is a read error.
rscan() {
  local re="$1" out rc=0
  shift
  out=$(cd "$REPO" && grep -rnE --exclude-dir=.git -- "$re" "$@") || rc=$?
  [ "$rc" -le 1 ] || fail "rscan: grep failed with $rc"
  printf '%s\n' "$out"
}

# sscan <ERE> <dir>: the same scan on a seed dir with an absolute path.
sscan() {
  local out rc=0
  out=$(grep -rnE -- "$1" "$2") || rc=$?
  [ "$rc" -le 1 ] || fail "sscan: grep failed with $rc"
  printf '%s\n' "$out"
}

SHELL_PATHS="scripts skills/job-author/job-verify"
RE_OLD_IDENT='tmux|claude -p|SCRIBE_RESULT|watermark|cursors|ss_run_worker|--add-dir'
RE_CLAUDE_CMD='(^|[^-/.a-z])claude [a-z-]'
RE_PORTABLE='sed -i|stat -[cf]|date -[djr]|%N|find [^|]*-printf|readlink -f|grep -P|xargs -r|base64 -w|(^|[ ;])timeout |flock|BASHPID|declare -A|mapfile'
PROBE_TAG='# ss-platform-probe'

test_old_scripts_gone() {
  local f
  for f in hook-dispatcher.sh dream-trigger.sh recycle.sh spawn-worker.sh; do
    assert_no_file "$REPO/scripts/$f"
  done
  # positive: the current scripts exist, so the check looks at the right dir
  assert_file "$REPO/scripts/lib.sh"
  assert_file "$REPO/scripts/hook.sh"
}

test_no_old_identifiers() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed"
  printf 'x tmux y\nclaude -p z\n--add-dir w\n' > "$seed/f"
  hits=$(sscan "$RE_OLD_IDENT" "$seed")
  assert_contains "$hits" "tmux"
  assert_contains "$hits" "claude -p"
  assert_contains "$hits" "--add-dir"
  hits=$(rscan "$RE_OLD_IDENT" scripts hooks commands skills tools)
  assert_eq "" "$hits" "old identifiers in the tree"
}

test_no_claude_command_in_scripts() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed"
  printf 'claude --resume\nx=$(claude doctor)\nthe ~/.claude dir\nnot a Claude process\n' > "$seed/f"
  hits=$(sscan "$RE_CLAUDE_CMD" "$seed")
  assert_contains "$hits" "claude --resume"
  assert_contains "$hits" "claude doctor"
  assert_not_contains "$hits" "~/.claude dir"
  hits=$(rscan "$RE_CLAUDE_CMD" scripts)
  assert_eq "" "$hits" "claude command in scripts"
}

test_no_helper_names_in_scripts() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed"
  printf 'cat scribe/agent.md\n' > "$seed/f"
  hits=$(sscan '(scribe|dream|reviewer)/agent\.md' "$seed")
  assert_contains "$hits" "scribe/agent.md"
  hits=$(rscan '(scribe|dream|reviewer)/agent\.md' scripts)
  assert_eq "" "$hits" "helper agent names in scripts"
}

# files_with <ERE> <dir>: the files under the dir that hold the pattern, relative, sorted.
files_with() {
  local out rc=0
  out=$(cd "$REPO" && grep -rlE --exclude-dir=.git -- "$1" "$2") || rc=$?
  [ "$rc" -le 1 ] || fail "files_with: grep failed with $rc"
  printf '%s\n' "$out" | sort
}

test_launchctl_only_in_schedule() {
  # positive: schedule holds launchctl, so the scan is active
  assert_eq "scripts/schedule" "$(files_with 'launchctl' scripts)"
}

test_ant_apply_only_in_apply() {
  assert_eq "scripts/apply" "$(files_with 'ss_ant apply|ss_ant_body apply|ant apply' scripts)"
}

test_no_keychain() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed"
  printf 'security find-generic-password\n' > "$seed/f"
  hits=$(sscan '(^|[^a-z])security ' "$seed")
  assert_contains "$hits" "security find"
  hits=$(rscan '(^|[^a-z])security ' $SHELL_PATHS)
  assert_eq "" "$hits" "keychain call in scripts"
}

test_no_agents_dir() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed/agents"
  : > "$seed/agents/a.md"
  hits=$(find "$seed" -path '*/agents/*' -print)
  assert_contains "$hits" "agents/a.md"
  hits=$(find "$REPO" -path "$REPO/.git" -prune -o -path '*/agents/*' -print)
  assert_eq "" "$hits" "an agents dir in the tree"
}

test_plugin_json_declares_no_agent() {
  assert_eq "false" "$(jq 'has("agents")' "$REPO/.claude-plugin/plugin.json")"
  # positive: jq sees the key when it is there
  assert_eq "true" "$(printf '{"agents":[]}' | jq 'has("agents")')"
}

test_manifest_versions() {
  assert_eq "0.1.0" "$(jq -r .version "$REPO/.claude-plugin/plugin.json")"
  assert_eq "0.1.0" "$(jq -r '.plugins[0].version' "$REPO/.claude-plugin/marketplace.json")"
}

test_no_gnu_or_bsd_only_flags() {
  local seed="$HOME/seed" hits
  mkdir -p "$seed"
  printf 'sed -i s/a/b/ f\nreadlink -f x\ndate -r 0 +%%Y   # ss-platform-probe\n' > "$seed/f"
  hits=$(sscan "$RE_PORTABLE" "$seed" | grep -vF -- "$PROBE_TAG" || true)
  assert_contains "$hits" "sed -i"
  assert_contains "$hits" "readlink -f"
  assert_not_contains "$hits" "date -r"
  hits=$(rscan "$RE_PORTABLE" $SHELL_PATHS | grep -vF -- "$PROBE_TAG" || true)
  assert_eq "" "$hits" "platform-bound flags outside the probe"
}

test_probe_tag_only_in_lib() {
  assert_eq "scripts/lib.sh" "$(files_with "$PROBE_TAG" scripts; files_with "$PROBE_TAG" skills tools hooks commands | grep . || true)"
  assert_eq "3" "$(rscan "$PROBE_TAG" scripts/lib.sh | grep -c .)"
}

test_no_tab_ifs_read() {
  local seed="$HOME/seed" hits rc=0
  mkdir -p "$seed"
  printf "%s\n" "while IFS=\$'\\t' read -r a b; do" > "$seed/f"
  hits=$(grep -rnF -- "IFS=\$'\\t' read" "$seed")
  assert_contains "$hits" "IFS="
  hits=$(cd "$REPO" && grep -rnF --exclude-dir=.git -- "IFS=\$'\\t' read" $SHELL_PATHS) || rc=$?
  [ "$rc" -le 1 ] || fail "grep failed with $rc"
  assert_eq "" "$hits" "tab IFS read in scripts"
}

test_no_transform_flag() {
  local seed="$HOME/seed" hits rc=0
  mkdir -p "$seed"
  printf 'tar --transform x\n' > "$seed/f"
  assert_contains "$(grep -rn -- '--transform' "$seed")" "--transform"
  hits=$(cd "$REPO" && grep -rn -- '--transform' scripts) || rc=$?
  [ "$rc" -le 1 ] || fail "grep failed with $rc"
  assert_eq "" "$hits" "--transform in scripts"
}

test_reinstall_checks_runtime_dirs() {
  local f="$REPO/tools/test-reinstall.sh"
  assert_contains "$(cat "$f")" "for sub in scripts hooks commands skills; do"
  assert_not_contains "$(cat "$f")" "tmux"
  assert_not_contains "$(cat "$f")" "guard_local_contract"
  assert_not_contains "$(cat "$f")" "SCRIBE_RESULT"
  assert_not_contains "$(cat "$f")" "3ST-10"
}
