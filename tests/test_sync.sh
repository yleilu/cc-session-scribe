# Tests of scripts/lib-sync.sh: the sync list, the deny list, the redaction, the transcript
# parts, the change check and the batches. The bundle tests are in test_bundle.sh.

P=p1
J=j

# plan_of <sid> <list-file>: the plan of the session, in $HOME/plan.
plan_of() { ss_plan_uploads "$P" "$J" "$1" "$2" > "$HOME/plan"; }
# list_of <kind> <path>...: a sync list file $HOME/list.
list_of() {
  local k="$1"
  shift
  : > "$HOME/list"
  for p in "$@"; do printf '%s\t%s\n' "$k" "$p" >> "$HOME/list"; done
}
# up <path> <size> <hash> <sid>: one attached up line.
up() { ss_manifest_add "$P" "$J" up "$1" "$2" "$3" file_01TEST1 copy_01TEST1 sesrsc_01TEST1 "$4" attached; }
size_of() { wc -c < "$1" | tr -d ' '; }
hash_of() { ss_hash < "$1"; }
log_text() { cat "$SS_LOG" 2>/dev/null || true; }
col() { cut -f"$1" "$HOME/plan"; }

# mk_worktree_dirs: repo $HOME/r, worktree $HOME/w, a projects dir for each.
mk_worktree_dirs() {
  load_lib
  mk_repo "$HOME/r"
  git -C "$HOME/r" worktree add -q "$HOME/w" -b wt
  R=$(_ss_canon "$HOME/r")
  W=$(_ss_canon "$HOME/w")
  mkdir -p "$HOME/.claude/projects/$(ss_encode "$R")" "$HOME/.claude/projects/$(ss_encode "$W")"
}

test_sync_merge_includes_worktree_dirs() {
  mk_worktree_dirs
  out=$(ss_cc_dirs "$R" merge)
  assert_contains "$out" "$HOME/.claude/projects/$(ss_encode "$W")"
  assert_contains "$out" "$HOME/.claude/projects/$(ss_encode "$R")"
}

test_sync_separate_only_worktree() {
  mk_worktree_dirs
  out=$(ss_cc_dirs "$W" separate)
  assert_eq "$HOME/.claude/projects/$(ss_encode "$W")" "$out"
}

test_sync_dirs_only_existing() {
  mk_worktree_dirs
  rmdir "$HOME/.claude/projects/$(ss_encode "$W")"
  assert_eq "$HOME/.claude/projects/$(ss_encode "$R")" "$(ss_cc_dirs "$R" merge)"
}

test_sync_global_adds_dispatch_sessions() {
  load_lib
  G=$(ss_claude_id)
  mkdir -p "$SS_STATE_DIR/$G/$J/dispatch" "$HOME/.claude/projects/P" "$HOME/.claude/projects/Q/s2"
  echo 0 > "$SS_STATE_DIR/$G/$J/dispatch/s1"
  echo 0 > "$SS_STATE_DIR/$G/$J/dispatch/s2"
  mk_transcript "$HOME/.claude/projects/P/s1.jsonl" 1
  mk_transcript "$HOME/.claude/projects/Q/s2.jsonl" 1
  mk_transcript "$HOME/.claude/projects/Q/s3.jsonl" 1
  echo sub > "$HOME/.claude/projects/Q/s2/tool.txt"
  out=$(ss_sync_list "$G" "$J" "$(ss_claude_root)" '{}')
  assert_contains "$out" "transcript	$HOME/.claude/projects/P/s1.jsonl"
  assert_contains "$out" "transcript	$HOME/.claude/projects/Q/s2.jsonl"
  assert_contains "$out" "text	$HOME/.claude/projects/Q/s2/tool.txt"
  assert_not_contains "$out" s3.jsonl
  assert_eq 2 "$(printf '%s\n' "$out" | grep -c '\.jsonl$')"
}

test_sync_project_job_no_dispatch_sessions() {
  load_lib
  mk_repo "$HOME/r"
  R=$(_ss_canon "$HOME/r")
  mkdir -p "$SS_STATE_DIR/$P/$J/dispatch" "$HOME/.claude/projects/Q"
  echo 0 > "$SS_STATE_DIR/$P/$J/dispatch/s9"
  mk_transcript "$HOME/.claude/projects/Q/s9.jsonl" 1
  assert_not_contains "$(ss_sync_list "$P" "$J" "$R" '{}')" s9.jsonl
}

# age_days <days> <file>...: set the file time to that many days ago.
age_days() {
  local d="$1"
  shift
  touch -t "$(ss_epoch_fmt $(($(ss_now) - d * 86400)) %Y%m%d%H%M)" "$@"
}

# mk_history_dir: repo $HOME/r with its projects dir $HD. One old and one new transcript, one old
# and one new text file. Sets R and HD.
mk_history_dir() {
  load_lib
  mk_repo "$HOME/r"
  R=$(_ss_canon "$HOME/r")
  HD="$HOME/.claude/projects/$(ss_encode "$R")"
  mkdir -p "$HD/old-s"
  mk_transcript "$HD/old.jsonl" 1
  mk_transcript "$HD/new.jsonl" 1
  echo a > "$HD/old-s/tool.txt"
  echo b > "$HD/new.txt"
  age_days 10 "$HD/old.jsonl" "$HD/old-s/tool.txt"
  age_days 1 "$HD/new.jsonl" "$HD/new.txt"
}

test_sync_history_days_leaves_out_old_files() {
  mk_history_dir
  out=$(ss_sync_list "$P" "$J" "$R" '{"history-days":7}')
  assert_contains "$out" "transcript	$HD/new.jsonl"
  assert_contains "$out" "text	$HD/new.txt"
  assert_not_contains "$out" old.jsonl
  assert_not_contains "$out" tool.txt
  assert_contains "$(log_text)" 'sync-history-skip days=7 count=2'
}

test_sync_history_days_absent_lists_each_file() {
  mk_history_dir
  out=$(ss_sync_list "$P" "$J" "$R" '{}')
  assert_contains "$out" "$HD/old.jsonl"
  assert_contains "$out" "$HD/old-s/tool.txt"
  assert_contains "$out" "$HD/new.jsonl"
  assert_not_contains "$(log_text)" sync-history-skip
}

test_sync_history_days_old_file_that_changes_goes_up() {
  mk_history_dir
  assert_not_contains "$(ss_sync_list "$P" "$J" "$R" '{"history-days":7}')" old.jsonl
  echo '{"type":"user","n":2}' >> "$HD/old.jsonl"
  out=$(ss_sync_list "$P" "$J" "$R" '{"history-days":7}')
  assert_contains "$out" "transcript	$HD/old.jsonl"
  list_of transcript "$HD/old.jsonl"
  plan_of s1 "$HOME/list"
  assert_eq 1 "$(wc -l < "$HOME/plan" | tr -d ' ')"
  assert_contains "$(col 3)" "old.jsonl.part-0"
}

test_sync_history_days_spares_sync_paths_and_bundle() {
  mk_history_dir
  mkdir "$HOME/extra"
  echo x > "$HOME/extra/old.md"
  age_days 30 "$HOME/extra/old.md"
  out=$(ss_sync_list "$P" "$J" "$R" '{"history-days":7,"sync":["~/extra"]}')
  assert_contains "$out" "$HOME/extra/old.md"
  assert_contains "$out" "bundle	$R"
}

test_sync_history_days_bad_value_fails_closed() {
  mk_history_dir
  local bad rc
  for bad in 0 -3 7.5 '"x"' true; do
    rc=0
    ss_sync_list "$P" "$J" "$R" "{\"history-days\":$bad}" > "$HOME/out" || rc=$?
    assert_eq 1 "$rc" "history-days $bad"
    assert_eq '' "$(cat "$HOME/out")"
  done
  assert_contains "$(log_text)" sync-list-failed
}

test_deny_base_patterns() {
  load_lib
  for f in .env .env.local x.pem x.key credentials.json id_rsa id_rsa.pub a.p12; do
    assert_exit 0 ss_deny_match "$f"
  done
  assert_exit 1 ss_deny_match notes.md
  assert_exit 1 ss_deny_match secret.txt
  assert_exit 0 ss_deny_match secret.txt 'secret*'
}

test_sync_list_applies_deny() {
  load_lib
  mk_repo "$HOME/r"
  R=$(_ss_canon "$HOME/r")
  d="$HOME/.claude/projects/$(ss_encode "$R")"
  mkdir -p "$d" "$HOME/extra"
  mk_transcript "$d/s1.jsonl" 1
  echo x > "$d/.env"
  echo x > "$d/secret.txt"
  echo x > "$HOME/extra/notes.md"
  echo x > "$HOME/extra/id_rsa"
  out=$(ss_sync_list "$P" "$J" "$R" '{"sync":["~/extra"],"deny":["secret*"]}')
  assert_contains "$out" "transcript	$d/s1.jsonl"
  assert_contains "$out" "file	$HOME/extra/notes.md"
  assert_not_contains "$out" .env
  assert_not_contains "$out" secret.txt
  assert_not_contains "$out" id_rsa
}

test_sync_path_kinds() {
  load_lib
  mkdir -p "$HOME/plain" "$HOME/extra/sub"
  mk_transcript "$HOME/extra/sub/a.jsonl" 1
  echo x > "$HOME/extra/b.txt"
  echo x > "$HOME/one.md"
  out=$(ss_sync_list "$P" "$J" "$HOME/plain" '{"sync":["~/extra/","~/one.md"]}')
  assert_contains "$out" "text	$HOME/extra/sub/a.jsonl"
  assert_contains "$out" "file	$HOME/extra/b.txt"
  assert_contains "$out" "file	$HOME/one.md"
}

test_redact_four_rules() {
  load_lib
  line='{"content":"k sk-ant-api03-abcdefghijkl t ghp_abcdefghijklmnopqrstuvwxyz a AKIAABCDEFGHIJKLMNOP p -----BEGIN RSA PRIVATE KEY-----\nMIIEabc+/=\n-----END RSA PRIVATE KEY----- end"}'
  out=$(printf '%s\n' "$line" | ss_redact)
  assert_eq 4 "$(printf '%s\n' "$out" | grep -o '\[REDACTED\]' | wc -l | tr -d ' ')"
  assert_not_contains "$out" sk-ant-
  assert_not_contains "$out" ghp_
  assert_not_contains "$out" AKIA
  assert_not_contains "$out" 'PRIVATE KEY'
  assert_contains "$out" ' end"}'
}

test_redact_open_key_block() {
  load_lib
  # With no END line, the block runs to the end of the input (fail closed).
  out=$(printf '%s\n' 'x -----BEGIN PRIVATE KEY-----MIIE' 'next' | ss_redact)
  assert_eq "x [REDACTED]" "$out"
}

test_redact_keeps_normal_text() {
  load_lib
  assert_eq 'the task is done' "$(printf 'the task is done\n' | ss_redact)"
}

test_part_ends_at_line_boundary() {
  load_lib
  printf 'a\nbb\nhalf' > "$HOME/f"
  assert_eq 5 "$(ss_part_end "$HOME/f" 0)"
  assert_eq 5 "$(ss_part_end "$HOME/f" 5)"
  printf '\n' >> "$HOME/f"
  assert_eq 10 "$(ss_part_end "$HOME/f" 5)"
}

test_new_transcript_uploads_base() {
  load_lib
  t="$HOME/t.jsonl"
  mk_transcript "$t" 2
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_eq "$t.part-0" "$(col 3)"
  assert_eq 0 "$(col 4)"
  assert_eq "$(size_of "$t")" "$(col 5)"
  assert_eq "$(hash_of "$t")" "$(col 6)"
}

test_append_uploads_part_at_offset() {
  load_lib
  t="$HOME/t.jsonl"
  mk_transcript "$t" 2
  s=$(size_of "$t")
  up "$t.part-0" "$s" "$(hash_of "$t")" sid
  printf '{"n":3}\n' >> "$t"
  n=$(( $(size_of "$t") - s ))
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_lines 1 "$HOME/plan"
  assert_eq "$t.part-$s" "$(col 3)"
  assert_eq "$s" "$(col 4)"
  assert_eq "$n" "$(col 5)"
  assert_eq "$(hash_of "$t")" "$(col 6)"
  assert_not_contains "$(log_text)" rewrite
}

test_unchanged_transcript_no_part() {
  load_lib
  t="$HOME/t.jsonl"
  mk_transcript "$t" 2
  up "$t.part-0" "$(size_of "$t")" "$(hash_of "$t")" sid
  printf 'half' >> "$t"
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_lines 0 "$HOME/plan"
}

test_rewrite_uploads_new_base() {
  load_lib
  SS_FAKE_NOW=1700000000
  t="$HOME/t.jsonl"
  mk_transcript "$t" 4
  up "$t.part-0" "$(size_of "$t")" "$(hash_of "$t")" sid
  head -n 2 "$t" > "$HOME/half" && mv "$HOME/half" "$t"
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_eq "$t.r1700000000.part-0" "$(col 3)"
  assert_eq 0 "$(col 4)"
  assert_eq "$(size_of "$t")" "$(col 5)"
  assert_contains "$(log_text)" "rewrite path=$t"
}

test_rewrite_by_hash_same_size() {
  load_lib
  t="$HOME/t.jsonl"
  printf '{"a":1}\n' > "$t"
  up "$t.part-0" "$(size_of "$t")" "$(hash_of "$t")" sid
  printf '{"a":2}\n{"b":3}\n' > "$t"
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_contains "$(col 3)" "$t.r"
  assert_contains "$(log_text)" "rewrite path=$t"
}

test_part_after_rewrite_keeps_r_name() {
  load_lib
  t="$HOME/t.jsonl"
  mk_transcript "$t" 2
  up "$t.part-0" 999 h-old sid
  s=$(size_of "$t")
  up "$t.r1700000000.part-0" "$s" "$(hash_of "$t")" sid
  printf '{"n":3}\n' >> "$t"
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_eq "$t.r1700000000.part-$s" "$(col 3)"
  assert_not_contains "$(log_text)" rewrite
}

test_changed_whole_file_by_hash() {
  load_lib
  x="$HOME/x.txt"
  echo one > "$x"
  up "$x" "$(size_of "$x")" "$(hash_of "$x")" sid
  echo two > "$x"
  list_of file "$x"
  plan_of sid "$HOME/list"
  assert_eq "$x" "$(col 3)"
  assert_eq 0 "$(col 4)"
  assert_eq "$(hash_of "$x")" "$(col 6)"
}

test_same_session_unchanged_file_skipped() {
  load_lib
  x="$HOME/x.txt"
  echo one > "$x"
  up "$x" "$(size_of "$x")" "$(hash_of "$x")" sid
  list_of file "$x"
  plan_of sid "$HOME/list"
  assert_lines 0 "$HOME/plan"
}

test_other_session_lines_ignored() {
  load_lib
  x="$HOME/x.txt"
  t="$HOME/t.jsonl"
  echo one > "$x"
  mk_transcript "$t" 2
  up "$x" "$(size_of "$x")" "$(hash_of "$x")" sid-old
  up "$t.part-0" "$(size_of "$t")" "$(hash_of "$t")" sid-old
  { printf 'file\t%s\n' "$x"; printf 'transcript\t%s\n' "$t"; } > "$HOME/list"
  plan_of sid-new "$HOME/list"
  assert_lines 2 "$HOME/plan"
  assert_contains "$(cat "$HOME/plan")" "$t.part-0"
  assert_contains "$(col 3)" "$x"
}

test_mount_paths_count_session_lines() {
  load_lib
  S=$HOME
  mkdir -p "$S/out" "$S/h"
  echo o > "$S/out/o.txt"
  echo a > "$S/h/a.txt"
  HOME="$S/h"
  up "$HOME/old" 1 h sid
  up "$HOME/old2" 1 h sid-other
  { printf 'file\t%s\n' "$HOME/a.txt"; printf 'file\t%s\n' "$S/out/o.txt"; } > "$S/list"
  ss_plan_uploads "$P" "$J" sid "$S/list" > "$S/plan"
  HOME=$S
  assert_eq "/s2/file/a.txt${SS_NL}/s3/file/${S#/}/out/o.txt" "$(col 7)"
}

test_skip_over_max() {
  load_lib
  SS_UPLOAD_MAX=10
  printf '0123456789\n' > "$HOME/big.txt"
  list_of file "$HOME/big.txt"
  plan_of sid "$HOME/list"
  assert_lines 0 "$HOME/plan"
  assert_contains "$(log_text)" "skip-large path=$HOME/big.txt size=11"
}

test_under_max_uploaded() {
  load_lib
  SS_UPLOAD_MAX=10
  printf '012345678\n' > "$HOME/ok.txt"
  list_of file "$HOME/ok.txt"
  plan_of sid "$HOME/list"
  assert_lines 1 "$HOME/plan"
  assert_not_contains "$(log_text)" skip-large
}

test_batch_order_and_rest() {
  load_lib
  d="$SS_STATE_DIR/$P/$J/bundles"
  {
    printf 'file\t/h/f1\t/h/f1\t0\t1\th\t/s1/file/f1\n'
    printf 'transcript\t/h/t\t/h/t.part-9\t9\t1\th\t/s2/transcript/t.part-9\n'
    printf 'transcript\t/h/t\t/h/t.part-5\t5\t4\th\t/s3/transcript/t.part-5\n'
    printf 'file\t/h/f2\t/h/f2\t0\t1\th\t/s4/file/f2\n'
    printf 'transcript\t/h/t\t/h/t.part-0\t0\t5\th\t/s5/transcript/t.part-0\n'
    printf 'bundle\t%s/incr-2.bundle\t%s/incr-2.bundle\t0\t1\ttips:a\t/s6/bundle/i\n' "$d" "$d"
  } > "$HOME/plan"
  rc=0
  ss_batch "$HOME/plan" 3 > "$HOME/batch" || rc=$?
  assert_eq 3 "$rc"
  assert_lines 3 "$HOME/batch"
  assert_contains "$(sed -n 1p "$HOME/batch")" incr-2.bundle
  assert_contains "$(sed -n 2p "$HOME/batch")" .part-0
  assert_contains "$(sed -n 3p "$HOME/batch")" .part-5
}

test_batch_all_fit() {
  load_lib
  printf 'file\t/h/f1\t/h/f1\t0\t1\th\t/s1/file/f1\n' > "$HOME/plan"
  rc=0
  ss_batch "$HOME/plan" 3 > "$HOME/batch" || rc=$?
  assert_eq 0 "$rc"
  assert_lines 1 "$HOME/batch"
  rc=0
  ss_batch "$HOME/plan" 0 > "$HOME/batch" || rc=$?
  assert_eq 3 "$rc"
  assert_lines 0 "$HOME/batch"
}

test_plan_full_bundle_before_incremental() {
  load_lib
  {
    printf 'bundle\t/b/incr-2.bundle\t/b/incr-2.bundle\t0\t1\ttips:a\t/s1/bundle/i\n'
    printf 'bundle\t/b/full-1.bundle\t/b/full-1.bundle\t0\t1\ttips:a\t/s2/bundle/f\n'
  } > "$HOME/plan"
  assert_contains "$(ss_batch "$HOME/plan" 1)" full-1.bundle
}

test_sync_projects_classification() {
  load_lib
  mk_repo "$HOME/r"
  R=$(_ss_canon "$HOME/r")
  d="$HOME/.claude/projects/$(ss_encode "$R")"
  mkdir -p "$d/memory" "$HOME/extra"
  mk_transcript "$d/s1.jsonl" 1
  echo m > "$d/memory/m.md"
  printf 'no newline' > "$d/tool.txt"
  mk_transcript "$HOME/extra/a.jsonl" 1
  echo b > "$HOME/extra/b.txt"
  out=$(ss_sync_list "$P" "$J" "$R" '{"sync":["~/extra"]}')
  assert_contains "$out" "transcript	$d/s1.jsonl"
  assert_contains "$out" "text	$d/memory/m.md"
  assert_contains "$out" "text	$d/tool.txt"
  assert_contains "$out" "text	$HOME/extra/a.jsonl"
  assert_contains "$out" "file	$HOME/extra/b.txt"
}

test_text_file_no_final_newline_uploads_whole() {
  load_lib
  f="$HOME/tool.txt"
  printf 'abc' > "$f"
  list_of text "$f"
  plan_of sid "$HOME/list"
  assert_eq "text	$f	$f	0	3	$(hash_of "$f")" "$(cut -f1-6 "$HOME/plan")"
  printf 'abcd' > "$f"
  up "$f" 4 "$(hash_of "$f")" sid
  plan_of sid "$HOME/list"
  assert_lines 0 "$HOME/plan"
}

test_sync_list_fails_closed_on_bad_deny() {
  load_lib
  mkdir -p "$HOME/plain" "$HOME/extra"
  echo x > "$HOME/extra/notes.md"
  rc=0
  out=$(ss_sync_list "$P" "$J" "$HOME/plain" '{"sync":["~/extra"],"deny":"secret*"}') || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  rc=0
  out=$(ss_sync_list "$P" "$J" "$HOME/plain" 'not json') || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  rc=0
  out=$(ss_sync_list "$P" "$J" "$HOME/plain" '{"sync":["~/extra"],"deny":[["secret*"]]}') || rc=$?
  assert_ne 0 "$rc"
  assert_eq '' "$out"
  assert_contains "$(ss_sync_list "$P" "$J" "$HOME/plain" '{"sync":["~/extra"],"deny":["secret*"]}')" notes.md
}

test_sync_skip_logs_pid_job_path() {
  load_lib
  mkdir -p "$HOME/plain" "$HOME/extra"
  echo x > "$HOME/extra/a${SS_NL}b"
  echo x > "$HOME/extra/ok.md"
  out=$(ss_sync_list "$P" "$J" "$HOME/plain" '{"sync":["~/extra"]}')
  assert_contains "$out" ok.md
  assert_contains "$(log_text)" "$P $J sync-skip reason=bad-name path=$HOME/extra/a b"
}

test_redact_multiline_pem_text() {
  load_lib
  out=$(printf '%s\n' a '-----BEGIN RSA PRIVATE KEY-----' MIIEabc 'def+/=' '-----END RSA PRIVATE KEY-----' b | ss_redact)
  assert_eq "a${SS_NL}[REDACTED]${SS_NL}b" "$out"
}

test_redact_multiline_pem_jsonl() {
  load_lib
  out=$(printf '%s\n' '{"a":"x -----BEGIN PRIVATE KEY-----' MIIE '-----END PRIVATE KEY-----"}' '{"b":1}' | ss_redact)
  assert_eq "{\"a\":\"x [REDACTED]${SS_NL}\"}${SS_NL}{\"b\":1}" "$out"
  assert_not_contains "$out" MIIE
}

test_plan_part_holds_lone_begin_line() {
  load_lib
  t="$HOME/t.jsonl"
  printf '%s\n' '{"a":1}' '{"k":"-----BEGIN PRIVATE KEY-----' MIIE > "$t"
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_eq "$(size_of "$t")" "$(col 5)"
  assert_eq "$(hash_of "$t")" "$(col 6)"
}

# lines_file <file> <n>: append n JSONL lines.
lines_file() {
  local i=0
  while [ "$i" -lt "$2" ]; do i=$((i + 1)); printf '{"n":%s}\n' "$i" >> "$1"; done
}

test_mention_begin_then_250_lines_uploads() {
  load_lib
  t="$HOME/t.jsonl"
  printf '%s\n' '{"cmd":"grep -- -----BEGIN PRIVATE KEY----- x"}' > "$t"
  lines_file "$t" 250
  list_of transcript "$t"
  plan_of sid "$HOME/list"
  assert_eq "$(size_of "$t")" "$(col 5)"
  out=$(ss_redact < "$t")
  assert_eq 251 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  assert_eq '{"cmd":"grep -- [REDACTED]' "$(printf '%s\n' "$out" | sed -n 1p)"
  assert_eq '{"n":250}' "$(printf '%s\n' "$out" | tail -n 1)"
}

test_real_key_end_at_window_edge_closes() {
  load_lib
  f="$HOME/k.txt"
  printf '%s\n' a '-----BEGIN PRIVATE KEY-----' > "$f"
  lines_file "$f" 199
  printf '%s\n' '-----END PRIVATE KEY-----' b >> "$f"
  assert_eq "a${SS_NL}[REDACTED]${SS_NL}b" "$(ss_redact < "$f")"
  assert_eq "$(size_of "$f")" "$(ss_part_end "$f" 0)"
}

test_redact_window_stops_open_block() {
  load_lib
  f="$HOME/k.txt"
  printf '%s\n' 'x -----BEGIN PRIVATE KEY-----MIIE' > "$f"
  lines_file "$f" 250
  printf '%s\n' '-----BEGIN PRIVATE KEY-----' 'MIIE' '-----END PRIVATE KEY-----' z >> "$f"
  out=$(ss_redact < "$f")
  assert_eq 'x [REDACTED]' "$(printf '%s\n' "$out" | sed -n 1p)"
  assert_eq '{"n":1}' "$(printf '%s\n' "$out" | sed -n 2p)"
  assert_eq "{\"n\":250}${SS_NL}[REDACTED]${SS_NL}z" "$(printf '%s\n' "$out" | tail -n 3)"
  assert_not_contains "$out" MIIE
}

test_redact_pgp_block() {
  load_lib
  out=$(printf '%s\n' a '-----BEGIN PGP PRIVATE KEY BLOCK-----' '' 'lQOYBF+abc' '-----END PGP PRIVATE KEY BLOCK-----' b | ss_redact)
  assert_eq "a${SS_NL}[REDACTED]${SS_NL}b" "$out"
  out=$(printf '%s\n' '{"k":"-----BEGIN PGP PRIVATE KEY BLOCK-----\\nlQOY\\n-----END PGP PRIVATE KEY BLOCK-----"}' | ss_redact)
  assert_eq '{"k":"[REDACTED]"}' "$out"
}

test_text_with_open_block_still_uploads() {
  load_lib
  f="$HOME/note.md"
  printf '%s\n' a '-----BEGIN PRIVATE KEY-----' MIIE > "$f"
  list_of text "$f"
  plan_of sid "$HOME/list"
  assert_eq "text	$f	$f	0	$(size_of "$f")" "$(cut -f1-5 "$HOME/plan")"
  assert_eq "a${SS_NL}[REDACTED]" "$(ss_redact < "$f")"
}

# --- Line-local redaction of JSONL (final fix wave item 2) ---

test_redact_lines_lone_begin_to_line_end() {
  load_lib
  out=$(printf '%s\n' '{"a":"x -----BEGIN PRIVATE KEY-----MIIE"}' '{"b":"MIIF"}' '{"c":"-----END PRIVATE KEY----- y"}' | ss_redact lines)
  assert_eq "{\"a\":\"x [REDACTED]${SS_NL}{\"b\":\"MIIF\"}${SS_NL}{\"c\":\"-----END PRIVATE KEY----- y\"}" "$out"
  assert_not_contains "$out" MIIE
}

test_redact_lines_block_on_one_line() {
  load_lib
  out=$(printf '%s\n' '{"k":"a -----BEGIN RSA PRIVATE KEY-----\\nMIIE\\n-----END RSA PRIVATE KEY----- b"}' '{"n":1}' | ss_redact lines)
  assert_eq "{\"k\":\"a [REDACTED] b\"}${SS_NL}{\"n\":1}" "$out"
  # positive: the block mode of the text kind still joins the lines of an open block
  out=$(printf '%s\n' 'x -----BEGIN PRIVATE KEY-----' MIIE '-----END PRIVATE KEY----- y' | ss_redact)
  assert_eq "x [REDACTED]${SS_NL} y" "$out"
}

test_part_end_ignores_lone_begin() {
  load_lib
  f="$HOME/t.jsonl"
  printf '%s\n' '{"a":1}' '{"k":"-----BEGIN PRIVATE KEY-----' '{"n":1}' '{"n":2}' > "$f"
  assert_eq "$(size_of "$f")" "$(ss_part_end "$f" 0)"
  # positive: a partial last line still holds the end
  printf '{"n":' >> "$f"
  assert_eq $(( $(size_of "$f") - 5 )) "$(ss_part_end "$f" 0)"
}
