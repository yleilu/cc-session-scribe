# Tests of ss_wb_git (scripts/lib-collect.sh): new ref, fast-forward, merge only with allow,
# and each write-back error leaves the target as it was.

REF=scribe/insight-observer

# src_commit <content>: one more commit of README.md in src, then a new bundle.
src_commit() {
  printf '%s\n' "$1" > "$HOME/src/README.md"
  git -C "$HOME/src" commit -q -am "src $1"
  rm -f "$HOME/b.bundle"
  git -C "$HOME/src" bundle create -q "$HOME/b.bundle" "$REF"
}

# local_commit <content>: one commit of README.md on REF in t, made in a clone, so that t
# never checks out REF.
local_commit() {
  rm -rf "$HOME/c"
  git clone -q "$HOME/t" "$HOME/c"
  git -C "$HOME/c" checkout -q "$REF"
  printf '%s\n' "$1" > "$HOME/c/README.md"
  git -C "$HOME/c" commit -q -am "local $1"
  git -C "$HOME/t" fetch -q "$HOME/c" "refs/heads/$REF:refs/heads/$REF"
}

ref_of() { git -C "$HOME/t" rev-parse -q --verify "refs/heads/$REF"; }
worktrees() { git -C "$HOME/t" worktree list --porcelain | grep -c '^worktree '; }

# setup_wb: the bundle repo, a fresh target t, and the first write-back (a new ref).
setup_wb() {
  load_lib
  mk_bundle_repo
  mk_repo "$HOME/t"
}

test_git_new_ref_head_unchanged() {
  setup_wb
  local head
  head=$(git -C "$HOME/t" symbolic-ref HEAD)
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  assert_eq "$head" "$(git -C "$HOME/t" symbolic-ref HEAD)"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
  assert_eq '' "$(git -C "$HOME/t" status --porcelain)"
}

test_git_fast_forward() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  src_commit two
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
}

test_git_bundle_behind_ref_is_ok() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
  local_commit ahead
  local before rc=0
  before=$(ref_of)
  assert_ne "$(git -C "$HOME/src" rev-parse HEAD)" "$before"
  # the old bundle holds only commits that the ref already has
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t" || rc=$?
  assert_eq 0 "$rc"
  assert_eq "$before" "$(ref_of)"
}

test_git_non_ff_without_allow() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  local_commit local
  src_commit two
  local before rc=0
  before=$(ref_of)
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq "$before" "$(ref_of)"
  assert_eq '' "$(git -C "$HOME/t" for-each-ref --format='%(refname)' "refs/heads/$REF-*")"
  assert_eq "refs/heads/main refs/heads/$REF" "$(git -C "$HOME/t" for-each-ref --format='%(refname)' refs/heads | tr '\n' ' ' | sed 's/ $//')"
  assert_contains "$(cat "$SS_LOG")" 'not a fast-forward'
  assert_eq 1 "$(worktrees)"
}

test_git_allow_merge_two_parents() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  printf 'other\n' > "$HOME/src/b.txt"
  git -C "$HOME/src" add b.txt
  git -C "$HOME/src" commit -q -m 'src b'
  rm -f "$HOME/b.bundle"
  git -C "$HOME/src" bundle create -q "$HOME/b.bundle" "$REF"
  local_commit local
  local before
  before=$(ref_of)
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 1 "$HOME/t"
  assert_ne "$before" "$(ref_of)"
  assert_eq 3 "$(git -C "$HOME/t" rev-list --parents -n 1 "refs/heads/$REF" | wc -w | tr -d ' ')"
  assert_eq "$before" "$(git -C "$HOME/t" rev-parse "refs/heads/$REF^1")"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(git -C "$HOME/t" rev-parse "refs/heads/$REF^2")"
  assert_eq '' "$(git -C "$HOME/t" status --porcelain)"
  assert_eq 1 "$(worktrees)"
}

test_git_merge_conflict_aborts() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  local_commit local
  src_commit src
  local before rc=0
  before=$(ref_of)
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 1 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq "$before" "$(ref_of)"
  assert_eq '' "$(find "$HOME/t/.git" -name MERGE_HEAD)"
  assert_eq 1 "$(worktrees)"
  assert_eq '' "$(git -C "$HOME/t" status --porcelain)"
  assert_contains "$(cat "$SS_LOG")" 'merge conflict'
}

test_git_checked_out_ref() {
  setup_wb
  git -C "$HOME/t" checkout -q -b "$REF"
  local before rc=0
  before=$(ref_of)
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 1 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq "$before" "$(ref_of)"
  assert_contains "$(cat "$SS_LOG")" 'checked out'
}

test_git_missing_target() {
  setup_wb
  local rc=0
  ss_wb_git "$HOME/b.bundle" "$HOME/nope" "$REF" 0 "$HOME" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_no_file "$HOME/nope"
  assert_contains "$(cat "$SS_LOG")" 'target missing'
}

test_git_target_not_in_sync_input() {
  setup_wb
  mkdir -p "$HOME/other"
  local rc=0
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/other" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq '' "$(ref_of || true)"
  assert_contains "$(cat "$SS_LOG")" 'target not in sync input'
  # positive: a sync root above the target counts
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/other${SS_NL}$HOME"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
}

test_git_sync_root_prefix_is_not_under() {
  setup_wb
  mk_repo "$HOME/tt"
  local rc=0
  # $HOME/t is a text prefix of $HOME/tt, but not a parent dir
  ss_wb_git "$HOME/b.bundle" "$HOME/tt" "$REF" 0 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'target not in sync input'
}

test_git_target_not_repo_root() {
  setup_wb
  mkdir -p "$HOME/t/sub"
  local rc=0 out
  out=$(ss_wb_git "$HOME/b.bundle" "$HOME/t/sub" "$REF" 0 "$HOME/t") || rc=$?
  assert_eq 1 "$rc"
  assert_eq 'target is not a repository root' "$out"
  assert_contains "$(cat "$SS_LOG")" 'target is not a repository root'
  assert_eq '' "$(ref_of || true)"
  # positive: the top level of the same work tree is accepted
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
}

test_git_target_root_through_symlink() {
  setup_wb
  ln -s "$HOME/t" "$HOME/tlink"
  # a link to the root is the same root after canonical paths
  ss_wb_git "$HOME/b.bundle" "$HOME/tlink" "$REF" 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
}

test_git_bundle_branch_ambiguous() {
  setup_wb
  git -C "$HOME/src" branch -q other
  rm -f "$HOME/b.bundle"
  git -C "$HOME/src" bundle create -q "$HOME/b.bundle" "$REF" other
  local rc=0
  # the bundle has two heads and none is the declared ref
  ss_wb_git "$HOME/b.bundle" "$HOME/t" dream/out 0 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_contains "$(cat "$SS_LOG")" 'bundle branch ambiguous'
  # positive: the declared ref is one of the heads
  ss_wb_git "$HOME/b.bundle" "$HOME/t" "$REF" 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(ref_of)"
}

test_git_single_head_other_name() {
  setup_wb
  ss_wb_git "$HOME/b.bundle" "$HOME/t" dream/out 0 "$HOME/t"
  assert_eq "$(git -C "$HOME/src" rev-parse HEAD)" "$(git -C "$HOME/t" rev-parse refs/heads/dream/out)"
}

test_git_bad_bundle() {
  setup_wb
  printf 'not a bundle\n' > "$HOME/bad.bundle"
  local rc=0
  ss_wb_git "$HOME/bad.bundle" "$HOME/t" "$REF" 0 "$HOME/t" >/dev/null || rc=$?
  assert_eq 1 "$rc"
  assert_eq '' "$(ref_of || true)"
}
