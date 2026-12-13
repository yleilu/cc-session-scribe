# Tests of scripts/lib-export.sh: job source, job hash and the export of the job files.

# git_wrapper <log>: a git wrapper first on PATH that logs each call.
git_wrapper() {
  local real
  real=$(command -v git)
  mkdir -p "$HOME/gw"
  {
    echo '#!/bin/sh'
    echo "echo x >> '$1'"
    echo "exec '$real' \"\$@\""
  } > "$HOME/gw/git"
  chmod +x "$HOME/gw/git"
  PATH="$HOME/gw:$PATH"
}

commit_all() { git -C "$HOME/r" add -A && git -C "$HOME/r" commit -q -m "$1"; }

test_source_git_and_disk() {
  setup_export
  assert_eq git "$(ss_job_source "$JD")"
  echo extra > "$JD/new.md"
  assert_eq disk "$(ss_job_source "$JD")"
}

test_source_staged_new_file_is_disk() {
  setup_export
  assert_eq git "$(ss_job_source "$JD")"
  echo extra > "$JD/new.md"
  git -C "$HOME/r" add "$JD/new.md"
  assert_eq disk "$(ss_job_source "$JD")"
}

test_source_disk_without_repo() {
  load_lib
  mk_job_files "$HOME/plain/j"
  assert_eq disk "$(ss_job_source "$HOME/plain/j")"
}

test_source_one_git_call() {
  setup_export
  local i=0
  while [ "$i" -lt 3 ]; do echo "f$i" > "$JD/scribe/f$i.md"; i=$((i + 1)); done
  commit_all more
  git_wrapper "$HOME/gitcalls"
  assert_eq git "$(ss_job_source "$JD")"
  [ "$(wc -l < "$HOME/gitcalls" | tr -d ' ')" -ge 1 ] || fail "the git wrapper saw no call"
  [ "$(wc -l < "$HOME/gitcalls" | tr -d ' ')" -le 2 ] || fail "more than 2 git calls: $(wc -l < "$HOME/gitcalls")"
}

test_job_hash_ignores_uncommitted_edit() {
  setup_export
  local a b
  a=$(ss_job_hash "$JD" git)
  echo EDIT >> "$JD/scribe/agent.md"
  b=$(ss_job_hash "$JD" git)
  assert_eq "$a" "$b"
}

test_job_hash_changes_on_commit() {
  setup_export
  local a b
  a=$(ss_job_hash "$JD" git)
  echo EDIT >> "$JD/scribe/agent.md"
  commit_all edit
  b=$(ss_job_hash "$JD" git)
  assert_ne "$a" "$b"
}

test_job_hash_disk_follows_content() {
  setup_export
  local a b c
  a=$(ss_job_hash "$JD" disk)
  assert_eq "$a" "$(ss_job_hash "$JD" disk)"
  echo EDIT >> "$JD/scribe/agent.md"
  b=$(ss_job_hash "$JD" disk)
  assert_ne "$a" "$b"
  echo more > "$JD/new.md"
  c=$(ss_job_hash "$JD" disk)
  assert_ne "$b" "$c"
}

test_export_uses_head_content() {
  setup_export
  echo EDIT >> "$JD/scribe/agent.md"
  local dir
  ss_export "$PID" j "$JD" git >/dev/null
  dir=$(ss_export_dir "$PID" j)
  assert_not_contains "$(cat "$dir/src/scribe/agent.md")" EDIT
}

test_export_disk_uses_disk_content() {
  setup_export
  echo EDIT >> "$JD/scribe/agent.md"
  local dir
  ss_export "$PID" j "$JD" disk >/dev/null
  dir=$(ss_export_dir "$PID" j)
  assert_contains "$(cat "$dir/src/scribe/agent.md")" EDIT
}

test_export_writes_project_id() {
  setup_export
  local dir f
  ss_export "$PID" j "$JD" git >/dev/null
  dir=$(ss_export_dir "$PID" j)
  assert_contains "$(cat "$dir/src/agent.md")" "name: cc-session-scribe/$PID/j"
  for f in src/agent.md src/scribe/agent.md src/environment.yaml src/memory_store.yaml; do
    assert_not_contains "$(cat "$dir/$f")" '<project-id>'
  done
  assert_contains "$(cat "$JD/agent.md")" '<project-id>'
}

# body <file>: the text after the closing --- of the frontmatter.
body() { awk 'c >= 2 { print; next } /^---[ \t]*$/ { c++ }' "$1"; }

test_export_lead_without_framework_keys() {
  setup_export
  local dir k
  ss_export "$PID" j "$JD" git >/dev/null
  dir=$(ss_export_dir "$PID" j)
  for k in $SS_FW_KEYS; do
    ! grep -q "^$k:" "$dir/src/agent.md" || fail "key $k stays in the export"
  done
  assert_eq "$(body "$JD/agent.md")" "$(body "$dir/src/agent.md")"
  assert_contains "$(cat "$JD/agent.md")" 'cc-session-scribe: j'
  assert_eq j "$(jq -r '.["cc-session-scribe"] // empty' "$dir/keys.json")"
}

# The export removes the compact key from the lead copy. Positive control: the source lead holds
# the key, and keys.json holds its value.
test_export_removes_compact() {
  setup_export
  local dir
  mk_job_files "$JD" 'compact: {lead: 150000, scribe: 80000}'
  assert_contains "$(cat "$JD/agent.md")" 'compact: {lead: 150000'
  git -C "$HOME/r" commit -q -am 'compact key'
  ss_export "$PID" j "$JD" git >/dev/null
  dir=$(ss_export_dir "$PID" j)
  assert_not_contains "$(cat "$dir/src/agent.md")" compact
  assert_not_contains "$(cat "$dir/src/agent.md")" 150000
  assert_eq 80000 "$(jq -r '.compact.scribe // empty' "$dir/keys.json")"
}

test_export_twice_same_dir() {
  setup_export
  local d1 d2
  ss_export "$PID" j "$JD" git >/dev/null
  d1=$(ss_export_dir "$PID" j)
  echo stale > "$d1/src/stale.txt"
  ss_export "$PID" j "$JD" git >/dev/null
  d2=$(ss_export_dir "$PID" j)
  assert_eq "$d1" "$d2"
  assert_file "$d2/src/agent.md"
  assert_no_file "$d2/src/stale.txt"
}

test_export_names_three_files() {
  setup_export
  assert_eq 'src/agent.md
src/environment.yaml
src/memory_store.yaml' "$(ss_export "$PID" j "$JD" git)"
}

test_export_keeps_extra_user_key() {
  load_lib
  mk_job "$HOME/r" j 'foo: bar'
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
  ss_export "$PID" j "$HOME/r/.claude/agents/j" git >/dev/null
  assert_contains "$(cat "$(ss_export_dir "$PID" j)/src/agent.md")" 'foo: bar'
}

test_export_strips_multiline_framework_key() {
  load_lib
  mk_job "$HOME/r" j 'write-back:' '  - {from: out, to: "<project-root>/o", method: copy}'
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
  ss_export "$PID" j "$HOME/r/.claude/agents/j" git >/dev/null
  assert_not_contains "$(cat "$(ss_export_dir "$PID" j)/src/agent.md")" 'project-root'
  assert_contains "$(jq -c '.["write-back"]' "$(ss_export_dir "$PID" j)/keys.json")" 'project-root'
}

# A file name with a space or a non-ASCII character exports whole (git ls-tree -z).
test_export_special_file_names() {
  load_lib
  mk_repo "$HOME/r"
  JD="$HOME/r/.claude/agents/j"
  mk_job_files "$JD"
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
  echo a > "$JD/scribe/my notes.md"
  echo b > "$JD/scribe/caf$(printf '\303\251').md"
  echo c > "$JD/scribe/tab$(printf '\t')x.md"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m job
  assert_eq git "$(ss_job_source "$JD")"
  local d
  ss_export "$PID" j "$JD" git > /dev/null
  d=$(ss_export_dir "$PID" j)
  assert_eq a "$(cat "$d/src/scribe/my notes.md")"
  assert_eq b "$(cat "$d/src/scribe/caf$(printf '\303\251').md")"
  assert_eq c "$(cat "$d/src/scribe/tab$(printf '\t')x.md")"
}

test_export_special_file_names_disk() {
  load_lib
  mk_repo "$HOME/r"
  JD="$HOME/r/.claude/agents/j"
  mk_job_files "$JD"
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
  echo a > "$JD/scribe/my notes.md"
  echo b > "$JD/scribe/caf$(printf '\303\251').md"
  assert_eq disk "$(ss_job_source "$JD")"
  ss_export "$PID" j "$JD" disk > /dev/null
  assert_eq b "$(cat "$(ss_export_dir "$PID" j)/src/scribe/caf$(printf '\303\251').md")"
}

# A repo-relative prefix with "|" or "&" must not break the batch check of the source.
test_source_git_with_special_prefix() {
  load_lib
  mk_repo "$HOME/r"
  JD="$HOME/r/a|b&c/j"
  mk_job_files "$JD"
  git -C "$HOME/r" add .
  git -C "$HOME/r" commit -q -m job
  assert_eq git "$(ss_job_source "$JD")"
  echo extra > "$JD/new.md"
  assert_eq disk "$(ss_job_source "$JD")"
}

# setup_nested: repo $HOME/r, and the job n in a job dir that is its own repository (ND).
setup_nested() {
  load_lib
  mk_repo "$HOME/r"
  ND="$HOME/r/.claude/agents/n"
  mk_job_files "$ND"
  git -C "$ND" init -q
  git -C "$ND" add -A .
  git -C "$ND" commit -q -m "nested job"
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
}

test_source_nested_repo_is_git() {
  setup_nested
  assert_eq git "$(ss_job_source "$ND")"
  # Positive twin: an uncommitted new file still makes it a disk source.
  echo extra > "$ND/new.md"
  assert_eq disk "$(ss_job_source "$ND")"
}

# The hash of a job repository changes only with its commits, not with the git internals.
test_job_hash_nested_repo_stable_over_git_internals() {
  setup_nested
  local h1 d1
  h1=$(ss_job_hash "$ND" git)
  d1=$(ss_job_hash "$ND" disk)
  git -C "$ND" gc -q
  git -C "$ND" update-ref refs/remotes/origin/main HEAD
  printf 'x\n' > "$ND/.git/FETCH_HEAD"
  assert_eq "$h1" "$(ss_job_hash "$ND" git)"
  assert_eq "$d1" "$(ss_job_hash "$ND" disk)"
  echo changed >> "$ND/scribe/agent.md"
  git -C "$ND" commit -qam change
  assert_ne "$h1" "$(ss_job_hash "$ND" git)"
}

test_export_nested_repo_holds_no_git() {
  setup_nested
  local ed
  ss_export "$PID" n "$ND" git > /dev/null
  ed=$(ss_export_dir "$PID" n)
  assert_file "$ed/src/scribe/agent.md"
  assert_no_file "$ed/src/.git"
  ss_export "$PID" n "$ND" disk > /dev/null
  assert_file "$ed/src/scribe/agent.md"
  assert_no_file "$ed/src/.git"
}

# A .git file (the form of a submodule) at any depth is no job file.
test_job_files_skip_git_file_at_any_depth() {
  setup_export
  printf 'gitdir: ../x\n' > "$JD/.git"
  printf 'gitdir: ../y\n' > "$JD/scribe/.git"
  assert_not_contains "$(_ss_job_files "$JD")" '.git'
  assert_contains "$(_ss_job_files "$JD")" 'scribe/agent.md'
  ss_export "$PID" j "$JD" disk > /dev/null
  assert_no_file "$(ss_export_dir "$PID" j)/src/.git"
  assert_no_file "$(ss_export_dir "$PID" j)/src/scribe/.git"
}
