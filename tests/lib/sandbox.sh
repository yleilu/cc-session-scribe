# Test helpers: repos, jobs, transcripts, hook events and stub ant control.
# Later tasks add helpers to this file.

# mk_repo <dir>: git init and one commit.
mk_repo() {
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" symbolic-ref HEAD refs/heads/main
  printf 'test\n' > "$1/README.md"
  git -C "$1" add README.md
  git -C "$1" commit -q -m init
}

# mk_job_files <job-dir> [<extra lead frontmatter line>...]
# Writes the job files of the job <basename job-dir> into the dir. No repo, no commit.
mk_job_files() {
  local d="$1" job line
  job=$(basename "$d")
  shift
  mkdir -p "$d/scribe"
  {
    echo '---'
    echo "cc-session-scribe: $job"
    echo "name: cc-session-scribe/<project-id>/$job"
    echo 'model: claude-sonnet-4-6'
    echo 'tools:'
    echo '  - type: agent_toolset_20260401'
    echo '    default_config: {permission_policy: {type: always_allow}}'
    echo 'metadata: {cc-session-scribe: <project-id>}'
    echo 'multiagent:'
    echo '  type: multiagent_20261001'
    echo '  subagents:'
    echo '    type: enabled'
    echo '    predefined_agents:'
    echo '      - ./scribe/agent.md'
    echo '    inline_agents: {type: disabled}'
    echo '  workflows: {type: disabled}'
    for line in "$@"; do printf '%s\n' "$line"; done
    echo '---'
    echo "Route each scribe message to the scribe helper."
  } > "$d/agent.md"
  {
    echo '---'
    echo "name: cc-session-scribe/<project-id>/$job/scribe"
    echo 'model: claude-sonnet-4-6'
    echo 'tools:'
    echo '  - type: agent_toolset_20260401'
    echo '    default_config: {permission_policy: {type: always_allow}}'
    echo 'metadata: {cc-session-scribe: <project-id>}'
    echo '---'
    echo "Write notes."
  } > "$d/scribe/agent.md"
  {
    echo "name: cc-session-scribe/<project-id>/$job"
    echo 'config: {type: cloud, networking: {type: limited}}'
    echo 'metadata: {cc-session-scribe: <project-id>}'
  } > "$d/environment.yaml"
  {
    echo "name: cc-session-scribe/<project-id>/$job"
    echo 'metadata: {cc-session-scribe: <project-id>}'
  } > "$d/memory_store.yaml"
}

# mk_job <root> <job> [<extra lead frontmatter line>...]
# Creates a valid job dir under <root>/.claude/agents/<job>/ and commits it.
mk_job() {
  local root="$1" job="$2"
  shift 2
  [ -d "$root/.git" ] || mk_repo "$root"
  mk_job_files "$root/.claude/agents/$job" "$@"
  git -C "$root" add .claude
  git -C "$root" commit -q -m "add job $job"
}

# setup_export: repo $HOME/r with the committed job j. Sets JD (the job dir) and
# PID (the project ID).
setup_export() {
  load_lib
  mk_job "$HOME/r" j
  JD="$HOME/r/.claude/agents/j"
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
}

# mk_transcript <path> <n-lines>
mk_transcript() {
  local i=0
  mkdir -p "$(dirname "$1")"
  : > "$1"
  while [ "$i" -lt "$2" ]; do
    i=$((i + 1))
    printf '{"type":"user","message":{"role":"user","content":"line %s"}}\n' "$i" >> "$1"
  done
}

# stop_event <cwd> <cc-session-id> <transcript> [true|false]: the hook JSON.
stop_event() {
  jq -nc --arg cwd "$1" --arg sid "$2" --arg tp "$3" --argjson active "${4:-false}" \
    '{session_id:$sid, transcript_path:$tp, cwd:$cwd, hook_event_name:"Stop", stop_hook_active:$active}'
}

# fixture <name>: the path of tests/fixtures/ant/<name>.
fixture() {
  printf '%s\n' "$REPO/tests/fixtures/ant/$1"
}

# stub ant control. A reply is a file, or "-" for stdin.
# stub_ant_reply <key> <file|-> [exit]: add one reply to the queue of <key>.
stub_ant_reply() {
  local key="$1" src="$2" code="${3:-}" d n name last
  d="$STUB_ANT_DIR/$key"
  mkdir -p "$d/used"
  last=$(ls "$d" "$d/used" 2>/dev/null | grep -E '^[0-9]{4}$' | sort | tail -n 1)
  n=$(( 10#${last:-0} + 1 ))
  name=$(printf '%04d' "$n")
  if [ "$src" = "-" ]; then cat > "$d/$name"; else cp "$src" "$d/$name"; fi
  [ -z "$code" ] || printf '%s\n' "$code" > "$d/$name.exit"
}

# stub_ant_default <key> <file|->
stub_ant_default() {
  mkdir -p "$STUB_ANT_DIR"
  if [ "$2" = "-" ]; then cat > "$STUB_ANT_DIR/$1.default"; else cp "$2" "$STUB_ANT_DIR/$1.default"; fi
}

# stub_ant_count <key>
stub_ant_count() {
  [ -f "$STUB_ANT_LOG" ] || { echo 0; return 0; }
  jq -sr --arg k "$1" '[.[] | select(.key == $k)] | length' "$STUB_ANT_LOG"
}

# stub_ant_argv <key> <n>: JSON array of call n (1-based).
stub_ant_argv() {
  jq -sc --arg k "$1" --argjson n "$2" '[.[] | select(.key == $k)][$n - 1].argv' "$STUB_ANT_LOG"
}

# stub_ant_stdin <key> <n>
stub_ant_stdin() {
  jq -sr --arg k "$1" --argjson n "$2" '[.[] | select(.key == $k)][$n - 1].stdin' "$STUB_ANT_LOG"
}

# load_lib: source scripts/lib.sh into the current test shell.
load_lib() {
  . "$REPO/scripts/lib.sh"
}

# wait_for_path <path> [<tries>]: poll (0.05 s) until the path exists. Fails after <tries> (default 200).
wait_for_path() {
  local n=0 max="${2:-200}"
  while [ ! -e "$1" ]; do
    n=$((n + 1))
    [ "$n" -le "$max" ] || fail "wait_for_path: $1 did not appear"
    sleep 0.05
  done
}

# dead_pid: print the PID of a process that has ended.
dead_pid() {
  local p
  ( : ) &
  p=$!
  wait "$p"
  printf '%s\n' "$p"
}

# hold_lock <name> <secs>: a background subshell takes the lock and keeps it for <secs>.
# Returns when the lock is held.
hold_lock() {
  ( ss_lock_take "$1" 5 && sleep "$2" ) >/dev/null 2>&1 &
  wait_for_path "$SS_LOCKS_DIR/$1/pid"
}

# setup_collect [<project-root>]: the shared state of the collect tests.
# Repo <root> (default $HOME/r) with the job daily-journal and the copy entry
# {from: journal, to: "<project-root>/daily-journal"}, a jobs row
# state=applied session-id=sesn_01TEST2 last-cost=1, and the stub replies:
# retrieve session-idle.json, files list files-scope-journal.jsonl, events events-s2.jsonl,
# download "entry". Sets CR (the root) and CP (the project ID).
setup_collect() {
  CR="${1:-$HOME/r}"
  load_lib
  mk_job "$CR" daily-journal 'write-back:' \
    '  - {from: journal, to: "<project-root>/daily-journal", method: copy}'
  CP=$(ss_encode "$CR")
  ss_jobs_set "$CP" daily-journal state=applied session-id=sesn_01TEST2 last-cost=1
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:files.list "$(fixture files-scope-journal.jsonl)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  stub_ant_default files.download - <<< 'entry'
}

# mk_bundle_repo: repo $HOME/src on the branch scribe/insight-observer with one commit,
# bundled to $HOME/b.bundle.
mk_bundle_repo() {
  mk_repo "$HOME/src"
  git -C "$HOME/src" branch -q -m scribe/insight-observer
  rm -f "$HOME/b.bundle"
  git -C "$HOME/src" bundle create -q "$HOME/b.bundle" scribe/insight-observer
}
