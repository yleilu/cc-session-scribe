# Tests of scripts/lib-job.sh: project identity, worktree rules and the job set.

# canon <dir>: the canonical path of an existing dir.
canon() { (cd "$1" && pwd -P); }

# row_of <rows> <job>: the row of one job.
row_of() { printf '%s\n' "$1" | awk -F'\t' -v j="$2" '$1 == j'; }

# field <row> <n>
field() { printf '%s\n' "$1" | awk -F'\t' -v n="$2" '{print $n}'; }

# mk_worktree <repo> <dir>: a linked worktree on a new branch.
mk_worktree() {
  git -C "$1" worktree add -q -b "wt-$(basename "$2")" "$2"
}

test_encode() {
  load_lib
  assert_eq -Users-x-My-Projects-a-b "$(ss_encode '/Users/x/My Projects/a.b')"
  assert_eq -Users-x--claude "$(ss_encode /Users/x/.claude)"
  assert_eq -a-b-c "$(ss_encode /a/b_c)"
}

# Claude Code 2.1.285 on the VM (2026-11-29) names the dir of "/x/a_b c <e-acute>.x" as
# -x-a-b-c---x and the dir of "/x/e<grinning face>f" as -x-e--f: one "-" for each UTF-16 unit.
# The locale must not change the result. In en_US.UTF-8, [A-Za-z] of GNU sed holds the e-acute.
test_encode_non_ascii_each_locale() {
  load_lib
  local l e=$'\xc3\xa9' face=$'\xf0\x9f\x98\x80'
  for l in C C.UTF-8 en_US.UTF-8; do
    assert_eq -x-a-b-c---x "$(LC_ALL=$l ss_encode "/x/a_b c $e.x")"
    assert_eq -x-e--f "$(LC_ALL=$l ss_encode "/x/e${face}f")"
  done
}

# Positive twin: the ASCII letters, digits and "-" stay in each locale.
test_encode_ascii_kept_each_locale() {
  load_lib
  local l
  for l in C C.UTF-8 en_US.UTF-8; do
    assert_eq -Ab-09-z "$(LC_ALL=$l ss_encode /Ab-09.z)"
  done
}

test_claude_root_and_id() {
  load_lib
  mkdir -p "$HOME/.claude"
  assert_eq "$(canon "$HOME/.claude")" "$(ss_claude_root)"
  assert_eq "$(ss_encode "$(canon "$HOME/.claude")")" "$(ss_claude_id)"
}

test_roots_linked_worktree() {
  load_lib
  mk_repo "$HOME/r"
  mk_worktree "$HOME/r" "$HOME/w"
  assert_eq "$(canon "$HOME/r")${SS_TAB}$(canon "$HOME/w")" "$(ss_roots "$HOME/w")"
  assert_eq "$(canon "$HOME/r")${SS_TAB}$(canon "$HOME/r")" "$(ss_roots "$HOME/r")"
}

test_roots_subdir_of_repo() {
  load_lib
  mk_repo "$HOME/r"
  mkdir -p "$HOME/r/sub/deep"
  assert_eq "$(canon "$HOME/r")${SS_TAB}$(canon "$HOME/r")" "$(ss_roots "$HOME/r/sub/deep")"
}

test_roots_non_git() {
  load_lib
  mkdir -p "$HOME/x"
  assert_eq "$(canon "$HOME/x")${SS_TAB}$(canon "$HOME/x")" "$(ss_roots "$HOME/x")"
}

test_dir_without_key_is_not_job() {
  load_lib
  mkdir -p "$HOME/r/.claude/agents/x"
  printf 'name: x\n' > "$HOME/r/.claude/agents/x/environment.yaml"
  assert_eq "" "$(ss_job_leads "$HOME/r")"
  # a lead with frontmatter but no key
  printf -- '---\nname: y\n---\nbody\n' > "$HOME/r/.claude/agents/x/agent.md"
  assert_eq "" "$(ss_job_leads "$HOME/r")"
}

test_job_leads_finds_job() {
  load_lib
  mk_job "$HOME/r" daily-journal
  assert_eq "daily-journal${SS_TAB}$HOME/r/.claude/agents/daily-journal" "$(ss_job_leads "$HOME/r")"
}

test_key_in_body_is_not_job() {
  load_lib
  mkdir -p "$HOME/r/.claude/agents/x"
  printf -- '---\nname: x\n---\ncc-session-scribe: x\n' > "$HOME/r/.claude/agents/x/agent.md"
  assert_eq "" "$(ss_job_leads "$HOME/r")"
}

test_disabled_jobs_skips_blank_and_comments() {
  load_lib
  mkdir -p "$HOME/r/.claude/agents"
  printf '# off\n\n  alpha  \nbeta\n' > "$HOME/r/.claude/agents/disabled-jobs"
  assert_eq "alpha${SS_NL}beta" "$(ss_disabled_jobs "$HOME/r")"
  assert_eq "" "$(ss_disabled_jobs "$HOME/none")"
}

test_job_set_cwd_claude_root() {
  load_lib
  mk_job "$HOME/.claude" g
  local rows
  rows=$(ss_job_set "$HOME/.claude")
  assert_eq 1 "$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
  assert_eq g "$(field "$rows" 1)"
  assert_eq "$(ss_claude_id)" "$(field "$rows" 2)"
  assert_eq "$(ss_claude_root)" "$(field "$rows" 3)"
  assert_eq "$(ss_claude_root)/agents/g" "$(field "$rows" 4)"
  assert_eq project "$(field "$rows" 5)"
}

test_job_set_project_and_global() {
  load_lib
  mk_job "$HOME/r" daily-journal
  mk_job "$HOME/.claude" insight-observer
  local rows p g
  rows=$(ss_job_set "$HOME/r")
  p=$(row_of "$rows" daily-journal)
  g=$(row_of "$rows" insight-observer)
  assert_eq "daily-journal${SS_TAB}$(ss_encode "$(canon "$HOME/r")")${SS_TAB}$(canon "$HOME/r")${SS_TAB}$(canon "$HOME/r")/.claude/agents/daily-journal${SS_TAB}project" "$(printf '%s\n' "$p" | cut -f1-5)"
  assert_eq "$(ss_claude_id)" "$(field "$g" 2)"
  assert_eq "$(ss_claude_root)" "$(field "$g" 3)"
  assert_eq global "$(field "$g" 5)"
}

test_job_set_disabled_global() {
  load_lib
  mk_job "$HOME/r" daily-journal
  mk_job "$HOME/.claude" insight-observer
  printf 'insight-observer\n' > "$HOME/r/.claude/agents/disabled-jobs"
  local rows
  rows=$(ss_job_set "$HOME/r")
  assert_eq "" "$(row_of "$rows" insight-observer)"
  assert_ne "" "$(row_of "$rows" daily-journal)"
}

test_job_set_global_not_disabled_by_other_name() {
  load_lib
  mk_job "$HOME/r" daily-journal
  mk_job "$HOME/.claude" insight-observer
  printf 'something-else\n' > "$HOME/r/.claude/agents/disabled-jobs"
  assert_ne "" "$(row_of "$(ss_job_set "$HOME/r")" insight-observer)"
}

test_job_set_clash_project_wins() {
  load_lib
  mk_job "$HOME/r" a
  mk_job "$HOME/.claude" a
  local rows
  rows=$(ss_job_set "$HOME/r")
  assert_eq 1 "$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
  assert_eq project "$(field "$(row_of "$rows" a)" 5)"
  assert_eq "$(canon "$HOME/r")" "$(field "$(row_of "$rows" a)" 3)"
}

test_worktree_merge_uses_main_copy() {
  load_lib
  mk_job "$HOME/r" j
  mk_worktree "$HOME/r" "$HOME/w"
  local row
  row=$(row_of "$(ss_job_set "$HOME/w")" j)
  assert_eq "$(canon "$HOME/r")" "$(field "$row" 3)"
  assert_eq "$(ss_encode "$(canon "$HOME/r")")" "$(field "$row" 2)"
  assert_eq "$(canon "$HOME/r")/.claude/agents/j" "$(field "$row" 4)"
}

test_worktree_separate_uses_worktree_copy() {
  load_lib
  mk_job "$HOME/r" j 'worktrees: separate'
  mk_worktree "$HOME/r" "$HOME/w"
  local row
  row=$(row_of "$(ss_job_set "$HOME/w")" j)
  assert_eq "$(ss_encode "$(canon "$HOME/w")")" "$(field "$row" 2)"
  assert_eq "$(canon "$HOME/w")" "$(field "$row" 3)"
  assert_eq "$(canon "$HOME/w")/.claude/agents/j" "$(field "$row" 4)"
  # the main checkout itself still uses its own copy
  row=$(row_of "$(ss_job_set "$HOME/r")" j)
  assert_eq "$(ss_encode "$(canon "$HOME/r")")" "$(field "$row" 2)"
}

test_worktree_main_merge_beats_worktree_separate() {
  load_lib
  mk_job "$HOME/r" j
  mk_worktree "$HOME/r" "$HOME/w"
  # the worktree copy says separate, the main copy says nothing
  awk '{ print } /^cc-session-scribe: j$/ { print "worktrees: separate" }' "$HOME/w/.claude/agents/j/agent.md" > "$HOME/lead.tmp"
  cp "$HOME/lead.tmp" "$HOME/w/.claude/agents/j/agent.md"
  assert_eq separate "$(ss_fm_value "$HOME/w/.claude/agents/j/agent.md" worktrees)"
  local row
  row=$(row_of "$(ss_job_set "$HOME/w")" j)
  assert_eq "$(canon "$HOME/r")" "$(field "$row" 3)"
}

test_worktree_only_job_separate_uses_worktree() {
  load_lib
  mk_repo "$HOME/r"
  mk_worktree "$HOME/r" "$HOME/w"
  # mk_job cannot run in a linked worktree (its .git is a file). Build the jobs in a scratch repo.
  mk_job "$HOME/s" k 'worktrees: separate'
  mk_job "$HOME/s" m
  mkdir -p "$HOME/w/.claude"
  cp -R "$HOME/s/.claude/agents" "$HOME/w/.claude/agents"
  local rows
  rows=$(ss_job_set "$HOME/w")
  assert_eq "$(ss_encode "$(canon "$HOME/w")")" "$(field "$(row_of "$rows" k)" 2)"
  # a worktree-only job with no separate key has no main copy to use
  assert_eq "" "$(row_of "$rows" m)"
}

test_job_set_path_with_space() {
  load_lib
  mkdir -p "$HOME/My Projects"
  mk_job "$HOME/My Projects/a.b" j
  local id
  id=$(field "$(ss_job_set "$HOME/My Projects/a.b")" 2)
  case "$id" in *-My-Projects-a-b) ;; *) fail "id [$id] does not end with -My-Projects-a-b" ;; esac
  assert_not_contains "$id" ' '
  assert_not_contains "$id" '.'
  assert_eq "$(ss_encode "$(canon "$HOME/My Projects/a.b")")" "$id"
}

test_job_set_non_git_cwd() {
  load_lib
  mkdir -p "$HOME/p"
  assert_eq "" "$(ss_job_set "$HOME/p")"
  mk_job "$HOME/.claude" g
  assert_eq global "$(field "$(ss_job_set "$HOME/p")" 5)"
}

test_unreadable_lead_is_skipped_and_logged() {
  load_lib
  mk_job "$HOME/r" good
  mkdir -p "$HOME/r/.claude/agents/bad"
  # the frontmatter has no closing line
  printf -- '---\ncc-session-scribe: bad\nname: bad\n' > "$HOME/r/.claude/agents/bad/agent.md"
  assert_eq "good${SS_TAB}$HOME/r/.claude/agents/good" "$(ss_job_leads "$HOME/r")"
  assert_contains "$(cat "$SS_LOG")" job-lead-unreadable
}

test_worktree_separate_without_worktree_copy_has_no_row() {
  load_lib
  mk_job "$HOME/r" j 'worktrees: separate'
  mk_job "$HOME/r" k
  mk_worktree "$HOME/r" "$HOME/w"
  rm -rf "$HOME/w/.claude/agents/j"
  local rows
  rows=$(ss_job_set "$HOME/w")
  assert_eq "" "$(row_of "$rows" j)"
  # positive: a merge job of the same worktree still resolves to the main copy
  assert_eq "$(canon "$HOME/r")" "$(field "$(row_of "$rows" k)" 3)"
}

# Column 6 of the job set is the frontmatter JSON of the lead that the row uses.
test_job_set_emits_frontmatter_json() {
  load_lib
  mk_job "$HOME/r" daily-journal 'scribe-cadence: 2h'
  mk_job "$HOME/.claude" insight-observer
  local rows
  rows=$(ss_job_set "$HOME/r")
  assert_eq "$(ss_fm_json "$HOME/r/.claude/agents/daily-journal/agent.md")" "$(row_of "$rows" daily-journal | cut -f6)"
  assert_eq 2h "$(row_of "$rows" daily-journal | cut -f6 | jq -r '."scribe-cadence"')"
  assert_eq "$(ss_fm_json "$HOME/.claude/agents/insight-observer/agent.md")" "$(row_of "$rows" insight-observer | cut -f6)"
}

# The worktree copy of a separate job gives its own frontmatter.
test_job_set_frontmatter_of_separate_copy() {
  load_lib
  mk_job "$HOME/r" j 'worktrees: separate'
  mk_worktree "$HOME/r" "$HOME/w"
  mk_job_files "$HOME/w/.claude/agents/j" 'worktrees: separate' 'scribe-cadence: 9msg'
  assert_eq 9msg "$(row_of "$(ss_job_set "$HOME/w")" j | cut -f6 | jq -r '."scribe-cadence"')"
}

# Each lead is parsed one time.
test_job_set_parses_each_lead_once() {
  load_lib
  mk_job "$HOME/r" a
  mk_job "$HOME/r" b
  mk_job "$HOME/.claude" g
  eval "$(declare -f _ss_fm_parse | sed '1s/_ss_fm_parse/_ss_fm_parse_orig/')"
  _ss_fm_parse() { echo x >> "$HOME/parses"; _ss_fm_parse_orig "$@"; }
  assert_eq 3 "$(ss_job_set "$HOME/r" | wc -l | tr -d ' ')"
  assert_lines 3 "$HOME/parses"
}

# --- Job names (final fix wave item 18) ---

test_job_name_with_bad_characters_skipped() {
  load_lib
  mk_job "$HOME/r" good
  mk_job "$HOME/r" bad
  _jo_sub "$HOME/r/.claude/agents/bad/agent.md" 'cc-session-scribe: bad' "cc-session-scribe: \"a b'c\""
  assert_eq good "$(ss_job_set "$HOME/r" | cut -f1 | tr '\n' ' ' | sed 's/ $//')"
  assert_contains "$(cat "$SS_LOG")" 'job-name-invalid'
}
