#!/usr/bin/env bash
# tests/vm/checks.sh: the VM checks of Task 24 that send no message.
# Run it on the VM, in ~/cc-session-scribe-dev, with a test HOME:
#   HOME=~/vmtest/home bash tests/vm/checks.sh [<n>...]      checks 2, 3, 4 and 9 (default: all)
#   HOME=~/vmtest/home bash tests/vm/checks.sh prep <root> [<lead line>...]
# "prep" writes the daily-journal copy of the manual checks 5 to 7 into the git repository
# <root>. Each <lead line> goes into the lead frontmatter. A line "<key>: <value>" whose key the
# lead already has replaces that line.
# Check 4 calls the real API (ant apply --dry-run only, $0). It needs ANTHROPIC_API_KEY and
# ANTHROPIC_WORKSPACE_ID in the environment. Checks 2, 3 and 9 need no key.
# Each check prints "PASS <n>", "FAIL <n> <reason>" or "UNDECIDED <n> <reason>".
# The output of each check goes to $HOME/checks-out/<n>.txt.
# This file never runs "ant apply --yes", never creates a session and never deletes a piece.
set -u

REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
OUT="$HOME/checks-out"
REAL_HOME=$(getent passwd "$(id -un)" | cut -d: -f6)
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
HOOK_MAX=0.25   # the ruling of Task 17 accepts about 0.2 s (scribe intent 1 states 100 ms)
HOOK_RUNS=5

if [ -z "$REAL_HOME" ] || [ "$HOME" = "$REAL_HOME" ]; then
  echo 'checks.sh: run it with a test HOME, for example HOME=~/vmtest/home' >&2
  exit 2
fi
mkdir -p "$OUT"

# fail is the name that tests/lib/sandbox.sh calls on an error.
fail() { echo "checks.sh: $*" >&2; return 1; }
. "$REPO/tests/lib/sandbox.sh"

# prep_job <root> [<lead line>...]: a git repository <root> with the committed daily-journal
# copy. The copy has no skills block: an apply of a custom skill is outside these checks.
prep_job() {
  local root="$1" d line key
  shift
  rm -rf "$root"
  mk_repo "$root" || return 1
  d="$root/.claude/agents/daily-journal"
  mkdir -p "$root/.claude/agents"
  cp -R "$REPO/skills/job-author/examples/daily-journal" "$d" || return 1
  awk 'skip && /^  - / { next } { skip = 0 } /^skills:/ { skip = 1; next } { print }' \
    "$d/agent.md" > "$d/agent.md.tmp" || return 1
  for line in "$@"; do
    key=${line%%:*}
    awk -v k="$key" -v l="$line" '
      BEGIN { n = 0 }
      /^---$/ { n++ }
      n == 1 && index($0, k ":") == 1 { if (!done) print l; done = 1; next }
      n == 2 && !done { print l; done = 1 }
      { print }' "$d/agent.md.tmp" > "$d/agent.md.new" && mv "$d/agent.md.new" "$d/agent.md.tmp" || return 1
  done
  mv "$d/agent.md.tmp" "$d/agent.md"
  git -C "$root" add .claude && git -C "$root" commit -q -m 'add job daily-journal'
}

# hook_times <n-project-jobs>: in a fresh sub HOME, <n> applied project jobs and one applied
# global job, each with its hashes equal and its lead in the lock file. Prints the time of one
# warm-up run, then HOOK_RUNS times, one per line.
hook_times() (
  HOME="$HOME/.t24-hook-$1"
  rm -rf "$HOME"
  mkdir -p "$HOME"
  export HOME SS_EXPORT_ROOT="$HOME/.export" SS_SEND_CMD=/bin/true SS_APPLY_CMD=/bin/true
  unset CC_SESSION_SCRIBE_DIR
  . "$REPO/scripts/lib.sh"
  local root="$HOME/r" pid job i=0 t TIMEFORMAT=%R
  mk_repo "$root" || return 1
  pid=$(ss_encode "$(_ss_canon "$root")")
  while [ "$i" -lt "$1" ]; do
    i=$((i + 1))
    mk_job "$root" "j$i" || return 1
    mk_applied_row "$pid" "j$i" "$root/.claude/agents/j$i" || return 1
  done
  mk_job "$HOME/.claude" g || return 1
  mk_applied_row "$(ss_claude_id)" g "$(ss_claude_root)/agents/g" || return 1
  t="$HOME/.claude/projects/$pid/s1.jsonl"
  mk_transcript "$t" 3
  stop_event "$root" s1 "$t" > "$HOME/event"
  i=0
  while [ "$i" -le "$HOOK_RUNS" ]; do
    # The hook stderr goes to a file, so that only the time reaches the timing list.
    { time "$REPO/scripts/hook.sh" < "$HOME/event" > "$HOME/hook.out" 2> "$HOME/hook.err"; } 2>&1
    [ ! -s "$HOME/hook.out" ] || { echo "hook printed: $(cat "$HOME/hook.out")"; return 1; }
    [ ! -s "$HOME/hook.err" ] || { echo "hook stderr: $(cat "$HOME/hook.err")"; return 1; }
    i=$((i + 1))
  done
)

check2() {
  local n times bad=0 o="$OUT/2.txt"
  : > "$o"
  for n in 2 3; do
    times=$(hook_times "$n") || { echo "FAIL 2 fixture with $n project jobs: $times"; return; }
    printf '%s project jobs + 1 global job, warm-up then %s runs (s): %s\n' "$n" "$HOOK_RUNS" "$(echo $times)" >> "$o"
    # The warm-up run writes the dispatch file. Only the next runs count.
    printf '%s\n' "$times" | tail -n "$HOOK_RUNS" | awk -v m="$HOOK_MAX" '$1 + 0 >= m { bad = 1 } END { exit bad }' || bad=1
  done
  if [ "$bad" = 0 ]; then echo 'PASS 2'; else echo "FAIL 2 a run took ${HOOK_MAX} s or more: $(tr '\n' ';' < "$o")"; fi
}

check3() {
  local v
  v=$(ant --version 2>&1 | awk '{ print $NF }')
  echo "$v" > "$OUT/3.txt"
  if printf '%s\n' "$v" | awk -F. '{ exit !($1 > 2 || ($1 == 2 && ($2 > 14 || ($2 == 14 && $3 >= 0)))) }'; then
    echo 'PASS 3'
  else
    echo "FAIL 3 ant version $v is older than 2.14.0"
  fi
}

# check4: D9. An extra user key in the lead. Only a dry run.
check4() {
  local root="$HOME/projects/cc-session-scribe-test-d9" o="$OUT/4.txt" rc=0
  [ -n "${ANTHROPIC_API_KEY:-}" ] || { echo 'FAIL 4 no ANTHROPIC_API_KEY in the environment'; return; }
  prep_job "$root" 'foo: bar' || { echo 'FAIL 4 the job copy failed'; return; }
  grep -qx 'foo: bar' "$root/.claude/agents/daily-journal/agent.md" || { echo 'FAIL 4 no foo key in the copy'; return; }
  (cd "$root" && "$REPO/scripts/apply" daily-journal) > "$o" 2>&1 || rc=$?
  if [ "$rc" != 0 ]; then echo "FAIL 4 apply exit $rc (see $o)"
  elif grep -i 'foo' "$o" | grep -qiE 'error|unknown|invalid|not allowed'; then echo "FAIL 4 the plan names foo in an error (see $o)"
  else echo 'PASS 4'; fi
}

# check9: D22. Read only, in the real HOME.
check9() {
  local id
  id=$(ss_encode "$REAL_HOME/cc-session-scribe")
  ls "$REAL_HOME/.claude/projects/" > "$OUT/9.txt" 2>&1
  if [ -d "$REAL_HOME/.claude/projects/$id" ]; then echo 'PASS 9'
  elif [ ! -d "$REAL_HOME/cc-session-scribe" ] || ! grep -q -- '-cc-session-scribe' "$OUT/9.txt"; then
    echo "UNDECIDED 9 no Claude Code session ran in $REAL_HOME/cc-session-scribe, so no dir $id"
  else echo "FAIL 9 no dir $id, but a dir for a path with cc-session-scribe exists (see $OUT/9.txt)"; fi
}

. "$REPO/scripts/lib.sh"
if [ "${1:-}" = prep ]; then
  shift
  [ "$#" -ge 1 ] || { echo 'usage: checks.sh prep <root> [<lead line>...]' >&2; exit 2; }
  prep_job "$@"
  exit
fi
[ "$#" -gt 0 ] || set -- 2 3 4 9
for c in "$@"; do
  case $c in
    2 | 3 | 4 | 9) "check$c" ;;
    *) echo "checks.sh: no check $c (checks 1 and 5 to 8 are manual)" >&2; exit 2 ;;
  esac
done
