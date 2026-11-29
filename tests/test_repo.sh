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
