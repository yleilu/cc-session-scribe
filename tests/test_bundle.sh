# Tests of the repository bundles in scripts/lib-sync.sh.

P=p1
J=j

log_text() { cat "$SS_LOG" 2>/dev/null || true; }
commit_one() {
  echo "$1" > "$HOME/r/$1.txt"
  git -C "$HOME/r" add "$1.txt"
  git -C "$HOME/r" commit -q -m "$1"
}
# bundle_up <hash> <sid>: one attached bundle up line.
bundle_up() {
  ss_manifest_add "$P" "$J" up "$SS_STATE_DIR/$P/$J/bundles/full-1.bundle" 10 "$1" \
    file_01TEST1 copy_01TEST1 sesrsc_01TEST1 "$2" attached
}
setup_bundle() {
  load_lib
  mk_repo "$HOME/r"
  printf 'bundle\t%s\n' "$HOME/r" > "$HOME/list"
}

test_bundle_full_first() {
  setup_bundle
  git -C "$HOME/r" branch side
  ss_bundle_make "$HOME/r" - "$HOME/b1"
  assert_exit 0 git -C "$HOME/r" bundle verify "$HOME/b1"
  assert_contains "$(git -C "$HOME/r" bundle list-heads "$HOME/b1")" refs/heads/side
}

test_bundle_incremental_after_commit() {
  setup_bundle
  t1=$(ss_bundle_tips "$HOME/r")
  commit_one c2
  ss_bundle_make "$HOME/r" "$t1" "$HOME/b2"
  assert_contains "$(git -C "$HOME/r" bundle verify "$HOME/b2" 2>&1)" requires
}

test_bundle_no_new_commit() {
  setup_bundle
  assert_exit 1 ss_bundle_make "$HOME/r" "$(ss_bundle_tips "$HOME/r")" "$HOME/b3"
  assert_no_file "$HOME/b3"
}

test_bundle_excludes_uncommitted() {
  setup_bundle
  echo u > "$HOME/r/untracked.txt"
  ss_bundle_make "$HOME/r" - "$HOME/b4"
  git clone -q "$HOME/b4" "$HOME/clone"
  assert_file "$HOME/clone/README.md"
  assert_no_file "$HOME/clone/untracked.txt"
}

test_bundle_hash_form() {
  setup_bundle
  git -C "$HOME/r" branch side
  git -C "$HOME/r" tag v1
  out=$(ss_bundle_tips "$HOME/r")
  case "$out" in tips:*) ;; *) fail "no tips: prefix in [$out]" ;; esac
  # main, side and v1 point at one commit. The last item is the branch of HEAD.
  assert_eq "tips:$(git -C "$HOME/r" rev-parse HEAD),head:refs/heads/main" "$out"
}

# heads_of <bundle>: the list-heads output of the bundle.
heads_of() { git -C "$HOME/r" bundle list-heads "$1"; }

test_bundle_full_has_head() {
  setup_bundle
  ss_bundle_make "$HOME/r" - "$HOME/b5"
  assert_contains "$(heads_of "$HOME/b5")" "$(git -C "$HOME/r" rev-parse HEAD) HEAD"
  assert_contains "$(heads_of "$HOME/b5")" refs/heads/main
}

# A stash and a remote ref stay out. Positive twin: the branch of the same repo goes in.
test_bundle_no_stash_no_remote_ref() {
  setup_bundle
  git -C "$HOME/r" update-ref refs/remotes/origin/x HEAD
  echo s >> "$HOME/r/README.md"
  git -C "$HOME/r" stash -q
  ss_bundle_make "$HOME/r" - "$HOME/b6"
  assert_not_contains "$(heads_of "$HOME/b6")" refs/stash
  assert_not_contains "$(heads_of "$HOME/b6")" refs/remotes
  assert_contains "$(heads_of "$HOME/b6")" refs/heads/main
}

test_bundle_incremental_has_head() {
  setup_bundle
  t1=$(ss_bundle_tips "$HOME/r")
  commit_one c2
  ss_bundle_make "$HOME/r" "$t1" "$HOME/b7"
  assert_contains "$(heads_of "$HOME/b7")" "$(git -C "$HOME/r" rev-parse HEAD) HEAD"
}

# A branch switch with no new commit still gives a bundle, and its HEAD is the new branch.
test_bundle_head_moved_no_commit() {
  setup_bundle
  git -C "$HOME/r" checkout -q -b side
  commit_one c2
  git -C "$HOME/r" checkout -q main
  t1=$(ss_bundle_tips "$HOME/r")
  git -C "$HOME/r" checkout -q side
  assert_ne "$t1" "$(ss_bundle_tips "$HOME/r")"
  ss_bundle_make "$HOME/r" "$t1" "$HOME/b8"
  assert_contains "$(heads_of "$HOME/b8")" "$(git -C "$HOME/r" rev-parse side) HEAD"
}

# A switch to a branch whose commit an old tip already holds: the bundle still holds HEAD.
test_bundle_head_moved_to_ancestor() {
  setup_bundle
  git -C "$HOME/r" branch old
  commit_one c2
  t1=$(ss_bundle_tips "$HOME/r")
  git -C "$HOME/r" checkout -q old
  ss_bundle_make "$HOME/r" "$t1" "$HOME/b9"
  assert_contains "$(heads_of "$HOME/b9")" "$(git -C "$HOME/r" rev-parse old) HEAD"
}

test_no_bundle_outside_git() {
  load_lib
  mkdir -p "$HOME/plain"
  assert_not_contains "$(ss_sync_list "$P" "$J" "$HOME/plain" '{}')" bundle
}

test_bundle_line_in_git_repo() {
  setup_bundle
  R=$(_ss_canon "$HOME/r")
  assert_eq "bundle	$R" "$(ss_sync_list "$P" "$J" "$R" '{}')"
}

test_new_session_gets_full_bundle() {
  setup_bundle
  SS_FAKE_NOW=1700000000
  bundle_up "$(ss_bundle_tips "$HOME/r")" sid-old
  ss_plan_uploads "$P" "$J" sid-new "$HOME/list" > "$HOME/plan"
  b="$SS_STATE_DIR/$P/$J/bundles/full-1700000000.bundle"
  assert_eq "bundle	$b	$b	0	$(wc -c < "$b" | tr -d ' ')	$(ss_bundle_tips "$HOME/r")" \
    "$(cut -f1-6 "$HOME/plan")"
  assert_file "$b"
}

test_bundle_incr_path_for_same_session() {
  setup_bundle
  SS_FAKE_NOW=1700000001
  bundle_up "$(ss_bundle_tips "$HOME/r")" sid
  commit_one c2
  ss_plan_uploads "$P" "$J" sid "$HOME/list" > "$HOME/plan"
  assert_contains "$(cut -f2 "$HOME/plan")" "$SS_STATE_DIR/$P/$J/bundles/incr-1700000001.bundle"
  assert_file "$SS_STATE_DIR/$P/$J/bundles/incr-1700000001.bundle"
}

test_bundle_same_tips_no_line() {
  setup_bundle
  bundle_up "$(ss_bundle_tips "$HOME/r")" sid
  ss_plan_uploads "$P" "$J" sid "$HOME/list" > "$HOME/plan"
  assert_lines 0 "$HOME/plan"
}

test_bundle_over_max_skipped() {
  setup_bundle
  SS_UPLOAD_MAX=10
  ss_plan_uploads "$P" "$J" sid "$HOME/list" > "$HOME/plan"
  assert_lines 0 "$HOME/plan"
  assert_contains "$(log_text)" 'skip-large path='
  assert_eq '' "$(ls "$SS_STATE_DIR/$P/$J/bundles")"
}

test_bundle_excludes_stash() {
  setup_bundle
  echo 'K=1' > "$HOME/r/.env"
  git -C "$HOME/r" stash -q -u
  git -C "$HOME/r" rev-parse -q --verify refs/stash >/dev/null
  ss_bundle_make "$HOME/r" - "$HOME/b5"
  heads=$(git -C "$HOME/r" bundle list-heads "$HOME/b5")
  assert_contains "$heads" refs/heads/main
  assert_not_contains "$heads" stash
  git clone -q "$HOME/b5" "$HOME/clone"
  assert_no_file "$HOME/clone/.env"
  assert_eq '' "$(git -C "$HOME/clone" log --all --format=%H -- .env)"
}
