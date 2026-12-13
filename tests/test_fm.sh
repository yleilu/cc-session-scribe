# Tests of scripts/lib-fm.sh: framework keys, key removal and the two grammars.

FM_DIR() { printf '%s\n' "$REPO/tests/fixtures/fm"; }

test_fm_json_scalars_lists_maps() {
  load_lib
  local j
  j=$(ss_fm_json "$(FM_DIR)/lead-full.md")
  assert_eq daily-journal "$(printf '%s' "$j" | jq -r '."cc-session-scribe"')"
  assert_eq merge "$(printf '%s' "$j" | jq -r '."write-back"[1].allow[0]')"
  assert_eq api.linear.app "$(printf '%s' "$j" | jq -r '.services[0].hosts[0]')"
  assert_eq linear-workflow "$(printf '%s' "$j" | jq -r '.skills[2]')"
  assert_eq dream "$(printf '%s' "$j" | jq -r '.skills[0].helpers[0]')"
  # quoting forms and values
  assert_eq '5msg | 30m' "$(printf '%s' "$j" | jq -r '."scribe-cadence"')"
  assert_eq 02:00 "$(printf '%s' "$j" | jq -r '."dream-schedule"')"
  assert_eq '~/notes dir' "$(printf '%s' "$j" | jq -r '.sync[1]')"
  assert_eq '<project-root>/daily-journal' "$(printf '%s' "$j" | jq -r '."write-back"[0].to')"
  assert_eq 'https://mcp.linear.app/mcp' "$(printf '%s' "$j" | jq -r '.services[0].mcp')"
  assert_eq 80000 "$(printf '%s' "$j" | jq -r '.compact.scribe')"
  assert_eq 'secrets/*' "$(printf '%s' "$j" | jq -r '.deny[0]')"
  assert_eq 3 "$(printf '%s' "$j" | jq -r '.skills | length')"
}

test_fm_json_ignores_cloud_and_extra_keys() {
  load_lib
  local j
  j=$(ss_fm_json "$(FM_DIR)/lead-full.md")
  assert_eq null "$(printf '%s' "$j" | jq -c '.multiagent')"
  assert_eq null "$(printf '%s' "$j" | jq -c '.tools')"
  assert_eq null "$(printf '%s' "$j" | jq -c '.foo')"
  # positive: a framework key of the same file is read
  assert_eq 150000 "$(printf '%s' "$j" | jq -r '.compact.lead')"
}

# compact is the one key with a flow map value. A block map and a flow map of a different key
# stay unreadable.
test_fm_json_compact_map() {
  load_lib
  local f="$HOME/lead.md"
  printf -- '---\ncompact: {lead: 150000, scribe: 80000}\n---\n' > "$f"
  assert_eq '{"lead":"150000","scribe":"80000"}' "$(ss_fm_json "$f" | jq -c .compact)"
  printf -- '---\ncompact:\n  lead: 150000\n---\n' > "$f"
  assert_exit 3 ss_fm_json "$f"
  printf -- '---\nsync: {lead: 1}\n---\n' > "$f"
  assert_exit 3 ss_fm_json "$f"
}

test_fm_json_unreadable_form_fails() {
  load_lib
  local rc=0
  ss_fm_json "$(FM_DIR)/lead-block-scalar.md" >/dev/null || rc=$?
  assert_eq 3 "$rc"
  assert_ne '' "$SS_FM_ERR"
  # positive: the readable fixture gives exit 0 and an empty error
  rc=0
  ss_fm_json "$(FM_DIR)/lead-full.md" >/dev/null || rc=$?
  assert_eq 0 "$rc"
  assert_eq '' "$SS_FM_ERR"
}

# Each unreadable form gives exit 3, and a readable twin gives exit 0.
test_fm_json_each_unreadable_form() {
  load_lib
  local f="$HOME/lead.md" rc form
  for form in \
    'skills: >' \
    'skills: &a [x]' \
    'skills: *a' \
    'skills: !!str x' \
    'skills: [a, b' \
    'services: {name: x}' \
    'write-back: [{from: a,' \
    'skills: [[a]]' \
    'skills: [a,]' \
    'skills: "open' \
    'skills: [{name: x, helpers: {a: b}}]'; do
    printf -- '---\n%s\n---\nbody\n' "$form" > "$f"
    rc=0
    ss_fm_json "$f" >/dev/null || rc=$?
    assert_eq 3 "$rc" "form [$form]"
  done
  # nested block map under a framework key
  printf -- '---\nservices:\n  linear:\n    hosts: x\n---\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 3 "$rc" nested-block-map
  # a block map item with a nested block value
  printf -- '---\nservices:\n  - name: a\n    hosts:\n      - x\n---\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 3 "$rc" nested-block-in-item
  # a value that continues on the next line
  printf -- '---\ndream-schedule: 6h\n  more\n---\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 3 "$rc" continued-scalar
  # a duplicate framework key
  printf -- '---\nsync: [a]\nsync: [b]\n---\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 3 "$rc" duplicate-key
  # no closing line
  printf -- '---\nsync: [a]\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 3 "$rc" unterminated
  # positive twins
  printf -- '---\nskills: [a, "b c"]\nservices:\n  - name: x\n    hosts: [h]\n---\n' > "$f"
  rc=0; ss_fm_json "$f" >/dev/null || rc=$?
  assert_eq 0 "$rc" twin
}

test_fm_json_no_frontmatter_and_unreadable_file() {
  load_lib
  printf 'just text\n' > "$HOME/plain.md"
  assert_eq '{}' "$(ss_fm_json "$HOME/plain.md")"
  assert_exit 1 ss_fm_json "$HOME/missing.md"
}

test_fm_json_escapes_and_empty_key() {
  load_lib
  printf -- '---\ndeny: ["a\\"b", '"'it''s'"']\ntemplate:\nsync: x # c\n---\n' > "$HOME/e.md"
  local j
  j=$(ss_fm_json "$HOME/e.md")
  assert_eq 'a"b' "$(printf '%s' "$j" | jq -r '.deny[0]')"
  assert_eq "it's" "$(printf '%s' "$j" | jq -r '.deny[1]')"
  assert_eq null "$(printf '%s' "$j" | jq -c '.template')"
  assert_eq x "$(printf '%s' "$j" | jq -r '.sync')"
}

test_fm_value_scalar_and_absent() {
  load_lib
  local f="$(FM_DIR)/lead-full.md"
  assert_eq daily-journal "$(ss_fm_value "$f" cc-session-scribe)"
  assert_eq merge "$(ss_fm_value "$f" worktrees)"
  assert_eq '' "$(ss_fm_value "$f" no-such-key)"
  assert_eq '' "$(ss_fm_value "$f" foo)"
  assert_exit 3 ss_fm_value "$(FM_DIR)/lead-block-scalar.md" worktrees
}

test_fm_block_lines() {
  load_lib
  printf -- '---\na: 1\nb: 2\n---\nbody\n---\nx: y\n' > "$HOME/b.md"
  assert_eq 'a: 1
b: 2' "$(ss_fm_block "$HOME/b.md")"
  printf 'no fm\n---\n' > "$HOME/n.md"
  assert_eq '' "$(ss_fm_block "$HOME/n.md")"
}

test_fm_strip_removes_only_framework_keys() {
  load_lib
  ss_fm_strip "$(FM_DIR)/lead-full.md" > "$HOME/out.md"
  cmp -s "$HOME/out.md" "$(FM_DIR)/lead-full.stripped.md" || {
    diff "$HOME/out.md" "$(FM_DIR)/lead-full.stripped.md" >&2
    fail 'strip output differs from lead-full.stripped.md'
  }
  # the input file stays unchanged: the stripped copy still holds no framework key
  assert_eq '{}' "$(ss_fm_json "$HOME/out.md")"
  # positive: the source still holds its keys
  assert_eq daily-journal "$(ss_fm_value "$(FM_DIR)/lead-full.md" cc-session-scribe)"
}

test_fm_strip_blank_and_comment_rules() {
  load_lib
  printf -- '---\nsync:\n  - a\n\n  - b\n# c\nname: n\nskills:\n  - x\n\n---\nbody\n' > "$HOME/s.md"
  ss_fm_strip "$HOME/s.md" > "$HOME/s.out"
  # blank inside the block is dropped, comment at column 0 ends the block and stays,
  # blank before the closing line stays
  printf -- '---\n# c\nname: n\n\n---\nbody\n' > "$HOME/s.want"
  cmp -s "$HOME/s.out" "$HOME/s.want" || { diff "$HOME/s.out" "$HOME/s.want" >&2; fail strip-rules; }
  # no frontmatter: the whole file stays
  printf 'sync:\n  - a\n' > "$HOME/p.md"
  assert_eq "$(cat "$HOME/p.md")" "$(ss_fm_strip "$HOME/p.md")"
}

test_cadence_grammar() {
  load_lib
  assert_eq 'count=5 time=-' "$(ss_cadence_parse 5msg)"
  assert_eq 'count=- time=1800' "$(ss_cadence_parse 30m)"
  assert_eq 'count=5 time=7200' "$(ss_cadence_parse '5msg|2h')"
  assert_eq 'count=5 time=7200' "$(ss_cadence_parse '  5msg  |  2h ')"
  assert_eq off "$(ss_cadence_parse off)"
  assert_eq 'count=5 time=-' "$(ss_cadence_parse '')"
  assert_eq 'count=- time=7200' "$(ss_cadence_parse 2h)"
  local bad
  for bad in 0msg 5 5d '30m | 5msg' '5msg | 6msg' 1.5h -1m 05msg 'off | 5msg' '5msg |' \
    '5msg | 1h | 2h' '5 msg' 5MSG; do
    assert_exit 2 ss_cadence_parse "$bad"
  done
}

test_schedule_grammar() {
  load_lib
  assert_eq 'interval 21600' "$(ss_schedule_parse 6h)"
  assert_eq 'interval 86400' "$(ss_schedule_parse 1d)"
  assert_eq 'interval 5400' "$(ss_schedule_parse 90m)"
  assert_eq 'times 08:00' "$(ss_schedule_parse 08:00)"
  assert_eq 'times 08:00 20:00' "$(ss_schedule_parse '08:00, 20:00')"
  assert_eq 'times 08:00 20:00' "$(ss_schedule_parse '08:00,20:00')"
  assert_eq 'times 08:00 14:00 20:00 02:00' "$(ss_schedule_parse '6h @ 08:00')"
  assert_eq 'times 08:00 16:00 00:00' "$(ss_schedule_parse '8h@08:00')"
  local t
  t=$(ss_schedule_parse '30m @ 00:00')
  assert_eq 49 "$(printf '%s\n' "$t" | wc -w | tr -d ' ')"
  assert_eq 23:30 "${t##* }"
  assert_eq 'times 00:00 00:30' "$(printf '%s\n' "$t" | cut -d' ' -f1-3)"
  local bad
  for bad in 25:00 8:00 0h '6h @ 25:00' '08:00,' 5msg '' '1d @ 08:00' '6h @ 08:00 @ 09:00' \
    '08:00 @ 6h' '08:60' 06h5 '-6h' '7h @ 08:00' '5h@08:00' '48h @ 08:00' '1441m @ 08:00'; do
    assert_exit 2 ss_schedule_parse "$bad"
  done
}

test_fw_keys_list() {
  load_lib
  assert_eq 'cc-session-scribe scribe-cadence dream-schedule worktrees history-days sync write-back skills services compact session-budget-usd monthly-budget-usd template deny' "$SS_FW_KEYS"
}

test_fm_noframework_key_forms_end_block() {
  load_lib
  local f="$HOME/k.md" form j
  for form in 'foo.bar: 1' 'my key: 2' 'é: 3'; do
    printf -- '---\nsync:\n  - a\n%s\ntemplate: t@v1\nname: n\n---\nbody\n' "$form" > "$f"
    j=$(ss_fm_json "$f")
    assert_eq a "$(printf '%s' "$j" | jq -r '.sync[0]')" "$form"
    assert_eq t@v1 "$(printf '%s' "$j" | jq -r '.template')" "$form"
    ss_fm_strip "$f" > "$HOME/k.out"
    printf -- '---\n%s\nname: n\n---\nbody\n' "$form" > "$HOME/k.want"
    cmp -s "$HOME/k.out" "$HOME/k.want" || { diff "$HOME/k.out" "$HOME/k.want" >&2; fail "strip [$form]"; }
  done
}

test_fm_crlf_is_exit_3() {
  load_lib
  local rc=0
  printf -- '---\r\nsync: [a]\r\n---\r\nbody\r\n' > "$HOME/c.md"
  ss_fm_json "$HOME/c.md" >/dev/null || rc=$?
  assert_eq 3 "$rc"
  assert_eq 'CRLF line endings' "$SS_FM_ERR"
  rc=0
  ss_fm_strip "$HOME/c.md" >/dev/null || rc=$?
  assert_eq 3 "$rc"
  # positive: the same text with LF endings reads
  printf -- '---\nsync: [a]\n---\nbody\n' > "$HOME/l.md"
  assert_eq a "$(ss_fm_value "$HOME/l.md" sync | jq -r '.[0]')"
}
