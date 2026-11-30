# Tests of scripts/lib-collect.sh: manifest, collect, copy write-back, notice, cost and release.

J=daily-journal

# list_with <jq-filter>: a files list built from files-scope-journal.jsonl.
list_with() {
  jq -c "$1" "$(fixture files-scope-journal.jsonl)"
}

# down_lines: the down lines of the manifest of the job.
down_lines() {
  local m
  m=$(ss_manifest "$CP" "$J")
  [ -f "$m" ] || return 0
  awk -F'\t' '$1 == "down"' "$m"
}

# add_attached: one attached upload of sesn_01TEST2.
add_attached() {
  ss_manifest_add "$CP" "$J" up "$HOME/x.jsonl" 10 h1 file_01TEST7 file_01TEST8 sesrsc_01TEST9 sesn_01TEST2 attached
}

upload_state() {
  awk -F'\t' '$1 == "up" && $7 == "sesrsc_01TEST9" { print $9 }' "$(ss_manifest "$CP" "$J")"
}

notice_file() { printf '%s\n' "$SS_STATE_DIR/$CP/$J/notice"; }

test_collect_copies_journal() {
  setup_collect
  local out
  out=$(ss_collect "$CP" "$J" "$CR" sesn_01TEST2)
  assert_eq freed=0 "$out"
  assert_file "$CR/daily-journal/2026-11-29.md"
  assert_eq entry "$(cat "$CR/daily-journal/2026-11-29.md")"
  assert_eq 1 "$(down_lines | wc -l | tr -d ' ')"
  assert_eq journal--2026-11-29.md "$(down_lines | cut -f2)"
  assert_eq file_01TEST21 "$(down_lines | cut -f5)"
  assert_eq 6 "$(down_lines | cut -f3)"
  assert_eq sesn_01TEST2 "$(down_lines | cut -f8)"
  assert_no_file "$(notice_file)"
  # the temporary download dir is gone
  assert_eq '' "$(find "$SS_STATE_DIR/$CP/$J" -mindepth 1 -maxdepth 1 -type d)"
}

test_collect_list_call_form() {
  setup_collect
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  local argv
  argv=$(stub_ant_argv beta:files.list 1)
  assert_eq sesn_01TEST2 "$(printf '%s' "$argv" | jq -r '.[index("--scope-id") + 1]')"
  assert_eq managed-agents-2026-04-01 "$(printf '%s' "$argv" | jq -r '.[index("--beta") + 1]')"
  argv=$(stub_ant_argv files.download 1)
  assert_eq file_01TEST21 "$(printf '%s' "$argv" | jq -r '.[index("--file-id") + 1]')"
}

test_collect_skips_not_downloadable() {
  setup_collect
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 1 "$(stub_ant_count files.download)"
  assert_eq file_01TEST21 "$(stub_ant_argv files.download 1 | jq -r '.[index("--file-id") + 1]')"
}

test_collect_retries_empty_list() {
  setup_collect
  list_with 'select(.downloadable == false)' | stub_ant_reply beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  # the first list holds no output; the retry gets the default list with the output
  assert_eq 2 "$(stub_ant_count beta:files.list)"
  assert_file "$CR/daily-journal/2026-11-29.md"
}

test_collect_retry_bound() {
  setup_collect
  list_with 'select(.downloadable == false)' | stub_ant_default beta:files.list -
  SS_LIST_RETRIES=2 ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 3 "$(stub_ant_count beta:files.list)"
  assert_eq 0 "$(stub_ant_count files.download)"
}

test_collect_skips_known_down_line() {
  setup_collect
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 1 "$(stub_ant_count files.download)"
  assert_eq 1 "$(down_lines | wc -l | tr -d ' ')"
}

test_collect_new_size_downloads_again() {
  setup_collect
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  list_with 'if .downloadable then .size_bytes = 9 else . end' | stub_ant_default beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 2 "$(stub_ant_count files.download)"
}

test_collect_unknown_prefix_reports() {
  setup_collect
  list_with 'if .downloadable then .filename = "other--x.md" else . end' | stub_ant_default beta:files.list -
  local rc=0
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(cat "$SS_LOG")" ' ERROR '
  assert_contains "$(cat "$SS_LOG")" 'other--x.md'
  assert_lines 1 "$(notice_file)"
  assert_contains "$(cat "$(notice_file)")" 'other--x.md'
  assert_eq '' "$(down_lines)"
  assert_no_file "$CR/daily-journal"
}

test_collect_failed_download_no_partial() {
  setup_collect
  stub_ant_reply files.download - 1 <<< 'partial'
  local rc=0
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$CR/daily-journal/2026-11-29.md"
  assert_lines 1 "$(notice_file)"
  assert_eq '' "$(down_lines | awk -F'\t' '$9 != "failed"')"
  # positive: the next collect downloads the file again and writes it
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq entry "$(cat "$CR/daily-journal/2026-11-29.md")"
}

test_collect_target_path_with_space() {
  setup_collect "$HOME/My Projects/a.b"
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_file "$HOME/My Projects/a.b/daily-journal/2026-11-29.md"
  assert_no_file "$HOME/My"
}

test_collect_same_name_newest_wins() {
  setup_collect
  # the list gives the newer file first, so only a sort by created_at downloads t1 first
  jq -nc '{type:"file",id:"file_01TEST31",size_bytes:4,created_at:"2026-11-29T06:00:00Z",filename:"journal--a.md",downloadable:true},
          {type:"file",id:"file_01TEST30",size_bytes:4,created_at:"2026-11-29T05:00:00Z",filename:"journal--a.md",downloadable:true}' \
    | stub_ant_default beta:files.list -
  stub_ant_reply files.download - <<< 'old'
  stub_ant_reply files.download - <<< 'new'
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq file_01TEST30 "$(stub_ant_argv files.download 1 | jq -r '.[index("--file-id") + 1]')"
  assert_eq file_01TEST31 "$(stub_ant_argv files.download 2 | jq -r '.[index("--file-id") + 1]')"
  assert_eq new "$(cat "$CR/daily-journal/a.md")"
}

test_collect_cost_when_session_matches() {
  setup_collect
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 2 "$(ss_ledger_sum "$(ss_month)" "$CP" "$J")"
  assert_eq 3 "$(ss_jobs_get "$CP" "$J" | cut -f6)"
  assert_eq sesn_01TEST2 "$(stub_ant_argv beta:sessions.retrieve 1 | jq -r '.[index("--session-id") + 1]')"
}

test_collect_cost_empty_last_cost() {
  setup_collect
  ss_jobs_set "$CP" "$J" last-cost=
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 3 "$(ss_ledger_sum "$(ss_month)" "$CP" "$J")"
}

test_collect_no_cost_when_session_differs() {
  setup_collect
  ss_jobs_set "$CP" "$J" session-id=sesn_other
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 0 "$(ss_ledger_sum "$(ss_month)" "$CP" "$J")"
  assert_eq 1 "$(ss_jobs_get "$CP" "$J" | cut -f6)"
  # positive: the outputs still come down
  assert_file "$CR/daily-journal/2026-11-29.md"
}

test_collect_zero_growth_no_ledger_row() {
  setup_collect
  ss_jobs_set "$CP" "$J" last-cost=3
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_file "$CR/daily-journal/2026-11-29.md"
  assert_exit 1 ss_ledger_has "$(ss_month)" "$CP" "$J"
  assert_eq 3 "$(ss_jobs_get "$CP" "$J" | cut -f6)"
}

test_manifest_add_empty_fields_dash() {
  load_lib
  ss_manifest_add P j down out.md 3 h file_01TEST1 '' '' sesn_01TEST1 ''
  assert_eq "down${SS_TAB}out.md${SS_TAB}3${SS_TAB}h${SS_TAB}file_01TEST1${SS_TAB}-${SS_TAB}-${SS_TAB}sesn_01TEST1${SS_TAB}-${SS_TAB}-" \
    "$(cat "$(ss_manifest P j)")"
}

test_manifest_add_refuses_tab() {
  load_lib
  assert_exit 1 ss_manifest_add P j down "a${SS_TAB}b" 3 h f '' '' s ''
  assert_no_file "$(ss_manifest P j)"
}

test_manifest_set_state() {
  load_lib
  CP=P
  add_attached
  ss_manifest_add P "$J" up "$HOME/y" 1 h2 file_01TEST10 file_01TEST11 sesrsc_01TEST12 sesn_01TEST2 attached
  ss_manifest_set_state P "$J" sesrsc_01TEST9 released
  assert_eq released "$(upload_state)"
  assert_eq attached "$(awk -F'\t' '$7 == "sesrsc_01TEST12" { print $9 }' "$(ss_manifest P "$J")")"
}

test_wb_expand() {
  load_lib
  assert_eq "$HOME/x" "$(ss_wb_expand '~/x' /r P)"
  assert_eq "$HOME" "$(ss_wb_expand '~' /r P)"
  assert_eq '/a b&c/daily-journal/P' "$(ss_wb_expand '<project-root>/daily-journal/<project-id>' '/a b&c' P)"
  assert_eq 'x~/y' "$(ss_wb_expand 'x~/y' /r P)"
}

test_wb_entry() {
  load_lib
  local wb='[{"from":"journal","to":"a","method":"copy"},{"from":"insight","to":"b","method":"git"}]'
  assert_eq "1${SS_TAB}branch--x.bundle" "$(ss_wb_entry insight--branch--x.bundle "$wb")"
  assert_eq "0${SS_TAB}a.md" "$(ss_wb_entry journal--a.md "$wb")"
  assert_exit 1 ss_wb_entry other--x.md "$wb"
  assert_exit 1 ss_wb_entry journal.md "$wb"
  assert_exit 1 ss_wb_entry journal-- "$wb"
}

test_wb_copy_failure_leaves_no_file() {
  load_lib
  printf 'x\n' > "$HOME/f"
  mkdir -p "$HOME/d/n.md"
  # the target name is a directory: refused, nothing inside it
  assert_exit 1 ss_wb_copy "$HOME/f" "$HOME/d" n.md
  assert_eq '' "$(ls -A "$HOME/d/n.md")"
  assert_exit 1 ss_wb_copy "$HOME/f" "$HOME/d" ..
  # positive: a plain name is written
  ss_wb_copy "$HOME/f" "$HOME/d" m.md
  assert_eq x "$(cat "$HOME/d/m.md")"
  assert_eq 'm.md n.md' "$(ls -A "$HOME/d" | tr '\n' ' ' | sed 's/ $//')"
}

test_wb_error_log_and_notice() {
  load_lib
  ss_wb_error P j 'write-back failed: x'
  assert_contains "$(cat "$SS_LOG")" 'P j ERROR write-back failed: x'
  assert_lines 1 "$SS_STATE_DIR/P/j/notice"
  case "$(cat "$SS_STATE_DIR/P/j/notice")" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*' write-back failed: x') ;;
    *) fail "notice line: $(cat "$SS_STATE_DIR/P/j/notice")" ;;
  esac
}

test_release_after_good_turn() {
  setup_collect
  add_attached
  local out
  out=$(ss_collect "$CP" "$J" "$CR" sesn_01TEST2)
  assert_eq freed=1 "$out"
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
  local argv
  argv=$(stub_ant_argv beta:sessions:resources.delete 1)
  assert_eq sesn_01TEST2 "$(printf '%s' "$argv" | jq -r '.[index("--session-id") + 1]')"
  assert_eq sesrsc_01TEST9 "$(printf '%s' "$argv" | jq -r '.[index("--resource-id") + 1]')"
  assert_eq released "$(upload_state)"
}

test_release_other_session_untouched() {
  setup_collect
  ss_manifest_add "$CP" "$J" up "$HOME/x.jsonl" 10 h1 file_01TEST7 file_01TEST8 sesrsc_01TEST9 sesn_01TEST5 attached
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 0 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq attached "$(upload_state)"
}

test_no_release_after_failed_turn() {
  setup_collect
  add_attached
  stub_ant_default beta:sessions:events.list "$(fixture events-s6.jsonl)"
  local out
  out=$(ss_collect "$CP" "$J" "$CR" sesn_01TEST2)
  assert_eq freed=0 "$out"
  assert_eq 0 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq attached "$(upload_state)"
}

test_no_release_while_running() {
  setup_collect
  add_attached
  stub_ant_default beta:sessions.retrieve "$(fixture session-running.json)"
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq 0 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq attached "$(upload_state)"
}

test_release_delete_failure_keeps_attached() {
  setup_collect
  add_attached
  stub_ant_default beta:sessions:resources.delete - <<< 'Internal server error'
  printf '1\n' > "$STUB_ANT_DIR/beta:sessions:resources.delete.default.exit"
  local out rc=0
  out=$(ss_collect "$CP" "$J" "$CR" sesn_01TEST2) || rc=$?
  assert_eq 1 "$rc"
  assert_eq freed=0 "$out"
  assert_eq attached "$(upload_state)"
  assert_eq 0 "$(stub_ant_count files.delete)"
}

test_release_archived_uses_files_delete() {
  setup_collect
  add_attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Cannot delete resources from an archived session'
  ss_release_all "$CP" "$J" sesn_01TEST2 >/dev/null
  assert_eq 1 "$(stub_ant_count files.delete)"
  assert_eq file_01TEST8 "$(stub_ant_argv files.delete 1 | jq -r '.[index("--file-id") + 1]')"
  assert_eq released "$(upload_state)"
}

test_release_all_files_delete_failure_keeps_attached() {
  setup_collect
  add_attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Cannot delete resources from an archived session'
  stub_ant_reply files.delete - 1 <<< 'error'
  local rc=0
  ss_release_all "$CP" "$J" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq attached "$(upload_state)"
}

test_release_turn_uses_resource_delete() {
  setup_collect
  add_attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Cannot delete resources from an archived session'
  local out
  out=$(ss_release_turn "$CP" "$J" sesn_01TEST2)
  assert_eq 1 "$out"
  assert_eq 1 "$(stub_ant_count beta:sessions:resources.delete)"
  assert_eq file_01TEST8 "$(stub_ant_argv files.delete 1 | jq -r '.[index("--file-id") + 1]')"
  assert_eq released "$(upload_state)"
}

test_collect_git_entry_uses_wb_git() {
  load_lib
  mk_bundle_repo
  mk_repo "$HOME/t"
  CR="$HOME/r"
  mk_job "$CR" "$J" 'sync: ["~/t"]' 'write-back:' \
    '  - {from: insight, to: "~/t", method: git, ref: scribe/insight-observer}'
  CP=$(ss_encode "$CR")
  ss_jobs_set "$CP" "$J" state=applied session-id=sesn_01TEST2 last-cost=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  list_with 'if .downloadable then .filename = "insight--branch.bundle" else . end' | stub_ant_default beta:files.list -
  stub_ant_reply files.download "$HOME/b.bundle"
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(git -C "$HOME/t" rev-parse refs/heads/scribe/insight-observer)"
  assert_eq insight--branch.bundle "$(down_lines | cut -f2)"
}

# --- No write-back into the framework state (final fix wave item 1) ---

# collect_to <to>: the job daily-journal with the one copy entry from journal to <to>, committed.
collect_to() {
  mk_job_files "$CR/.claude/agents/$J" 'write-back:' "  - {from: journal, to: \"$1\", method: copy}"
  git -C "$CR" add .claude
  git -C "$CR" commit -q -m "to $1"
}

test_collect_refuses_job_state_dir() {
  local rc=0
  setup_collect
  collect_to "~/.cc-session-scribe/<project-id>/$J"
  list_with 'if .downloadable then .filename = "journal--manifest" else . end' | stub_ant_default beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$SS_STATE_DIR/$CP/$J/manifest"
  assert_contains "$(cat "$(notice_file)")" 'framework state'
  # the project dir and the state dir itself are refused too
  for to in "~/.cc-session-scribe/<project-id>" "~/.cc-session-scribe" "~/.cc-session-scribe/locks/x/y"; do
    assert_exit 0 ss_wb_state_target "$(ss_wb_expand "$to" "$CR" "$CP")" a.md
  done
}

test_collect_refuses_reserved_name_in_state_sub_dir() {
  local rc=0
  setup_collect
  collect_to "~/.cc-session-scribe/<project-id>/$J/patches"
  list_with 'if .downloadable then .filename = "journal--notice" else . end' | stub_ant_default beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$SS_STATE_DIR/$CP/$J/patches/notice"
  # positive: a plain name in a declared sub dir is written
  rm -f "$(notice_file)"
  list_with 'if .downloadable then .filename = "journal--2026-11-29.patch" else . end' | stub_ant_default beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq entry "$(cat "$SS_STATE_DIR/$CP/$J/patches/2026-11-29.patch")"
  assert_no_file "$(notice_file)"
}

# --- A .. part in to is a write-back error (owner fix wave item 3) ---

test_collect_refuses_dotdot_part_in_to() {
  local rc=0
  setup_collect
  collect_to "<project-root>/../escape"
  list_with 'if .downloadable then .filename = "journal--a.md" else . end' | stub_ant_default beta:files.list -
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$(dirname "$CR")/escape/a.md"
  assert_contains "$(cat "$(notice_file)")" 'has a .. part'
  # positive: two dots inside a name are no .. part
  rm -f "$(notice_file)"
  collect_to "<project-root>/a..b"
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 >/dev/null
  assert_eq entry "$(cat "$CR/a..b/a.md")"
  assert_no_file "$(notice_file)"
}

# --- A gone resource counts as released, a download that keeps failing is skipped (item 7) ---

test_release_not_found_counts_as_released() {
  setup_collect
  add_attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Error: 404 {"type":"not_found_error","message":"resource not_found"}'
  ss_release_all "$CP" "$J" sesn_01TEST2 > /dev/null
  assert_eq released "$(upload_state)"
}

test_release_copy_not_found_counts_as_released() {
  setup_collect
  add_attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Error: the session is archived'
  stub_ant_reply files.delete - 1 <<< 'Error: 404 not_found_error'
  ss_release_all "$CP" "$J" sesn_01TEST2 > /dev/null
  assert_eq released "$(upload_state)"
  # positive: another error keeps the row attached
  ss_manifest_set_state "$CP" "$J" sesrsc_01TEST9 attached
  stub_ant_reply beta:sessions:resources.delete - 1 <<< 'Error: 500 api_error'
  assert_exit 1 ss_release_all "$CP" "$J" sesn_01TEST2
  assert_eq attached "$(upload_state)"
}

test_collect_download_skipped_after_three_failures() {
  local i
  setup_collect
  echo partial | stub_ant_default files.download -
  echo 1 > "$STUB_ANT_DIR/files.download.default.exit"
  for i in 1 2; do
    ss_collect "$CP" "$J" "$CR" sesn_01TEST2 > /dev/null || true
    assert_eq 1 "$SS_COLLECT_ANT_ERR" "try $i"
  done
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 > /dev/null || true
  assert_eq 0 "$SS_COLLECT_ANT_ERR" 'try 3'
  assert_eq skipped "$(down_lines | awk -F'\t' '$9 == "skipped" { print $9 }')"
  assert_contains "$(cat "$(notice_file)")" 'skipped'
  assert_contains "$(cat "$SS_LOG")" ' WARN '
  # the skipped file is not downloaded again
  ss_collect "$CP" "$J" "$CR" sesn_01TEST2 > /dev/null || true
  assert_eq 3 "$(stub_ant_count files.download)"
}
