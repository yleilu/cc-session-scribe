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
    echo '    configs:'
    echo '      - {name: web_search, enabled: false}'
    echo '      - {name: web_fetch, enabled: false}'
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
    echo '    configs:'
    echo '      - {name: web_search, enabled: false}'
    echo '      - {name: web_fetch, enabled: false}'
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
# Creates a valid job dir under <root>/.claude/agents/<job>/ and commits it. The ~/.claude
# root holds its jobs in <root>/agents/<job>/.
mk_job() {
  local root="$1" job="$2" rel=.claude/agents
  shift 2
  [ "$root" != "$HOME/.claude" ] || rel=agents
  [ -d "$root/.git" ] || mk_repo "$root"
  mk_job_files "$root/$rel/$job" "$@"
  git -C "$root" add "${rel%%/*}"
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

# mk_lockfile_for <project-id> <job> <version> <vault-id|->: the lock file of the project in
# the form of lock-spike.json, with the keys of ss_export_dir_rel. Each agent gets <version>.
# With "-", the file has no src/vault.yaml entry.
mk_lockfile_for() {
  local rel
  rel=$(ss_export_dir_rel "$1" "$2")
  mkdir -p "$SS_STATE_DIR/$1"
  sed "s#<EXPORT>#$rel#g" "$(fixture lock-spike.json)" |
    jq --arg v "$3" --arg vault "$4" --arg k "$rel/src/vault.yaml" '
      .resources |= with_entries(if .value.kind == "agent" then .value.version = $v else . end)
      | if $vault == "-" then del(.resources[$k]) else .resources[$k].id = $vault end' \
    > "$(ss_lockfile "$1")"
}

# stub_lock_bump <project-id> <job> <version>: after each successful "ant apply --yes", the
# lock file of the project gets <version> for each agent of the job pair. A wrapper first on
# PATH calls the stub ant, then rewrites the file.
stub_lock_bump() {
  local rel lock w="$HOME/.stub/bin/ant"
  rel=$(ss_export_dir_rel "$1" "$2")
  lock=$(ss_lockfile "$1")
  mkdir -p "$HOME/.stub/bin"
  {
    echo '#!/usr/bin/env bash'
    printf 'rc=0; %q "$@" || rc=$?\n' "$REPO/tests/stub/ant"
    echo 'case " $* " in *" --yes "*)'
    printf '  [ "$rc" = 0 ] && [ "$1" = apply ] && jq --arg p %q --arg v %q ' "$rel/" "$3"
    echo "'.resources |= with_entries(if (.key | startswith(\$p)) and .value.kind == \"agent\" then .value.version = \$v else . end)' \\"
    printf '    %q > %q && mv %q %q ;;\n' "$lock" "$lock.new" "$lock.new" "$lock"
    echo 'esac'
    echo 'exit "$rc"'
  } > "$w"
  chmod +x "$w"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

# stub_lists_with_names <project-id> <job>: the agents, environments, memory stores and vaults
# lists hold the pieces of the job pair, with its names and metadata. The lead is
# agent_01TEST1, the helper scribe agent_01TEST2, then env_01TEST1, memstore_01TEST1, vlt_01TEST1.
stub_lists_with_names() {
  local n="cc-session-scribe/$1/$2" m
  m=$(jq -nc --arg p "$1" --arg j "$2" '{project: $p, job: $j}')
  jq -nc --arg n "$n" --argjson m "$m" '
    {id: "agent_01TEST1", type: "agent", name: $n, version: 1, metadata: $m, archived_at: null},
    {id: "agent_01TEST2", type: "agent", name: ($n + "/scribe"), version: 1, metadata: ($m + {helper: "scribe"}), archived_at: null}' |
    stub_ant_default beta:agents.list -
  jq -nc --arg n "$n" --argjson m "$m" '{id: "env_01TEST1", type: "environment", name: $n, metadata: $m, archived_at: null}' |
    stub_ant_default beta:environments.list -
  jq -nc --arg n "$n" --argjson m "$m" '{id: "memstore_01TEST1", type: "memory_store", name: $n, metadata: $m, archived_at: null}' |
    stub_ant_default beta:memory-stores.list -
  jq -nc --arg n "$n" --argjson m "$m" '{id: "vlt_01TEST1", type: "vault", display_name: $n, metadata: $m, archived_at: null}' |
    stub_ant_default beta:vaults.list -
}

# setup_apply: setup_export, the cron backend, the lock file of j at version 1 with no vault,
# the apply reply apply-yes.txt, and the cwd $HOME/r.
setup_apply() {
  setup_export
  SS_SCHED_BACKEND=cron
  # A placeholder key: apply reads the key from the environment (a test of no key clears it).
  ANTHROPIC_API_KEY=test-placeholder
  export SS_SCHED_BACKEND ANTHROPIC_API_KEY
  mk_lockfile_for "$PID" j 1 -
  stub_ant_default apply "$(fixture apply-yes.txt)"
  cd "$HOME/r"
}

# fake_login_shell <exports>: a $SHELL stub. It records its arguments, runs <exports> (shell text)
# as the login profile, then runs the -lc script like a login shell.
fake_login_shell() {
  cat > "$HOME/zsh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$HOME/fake-shell.calls"
$1
shift
s=\$1
shift
exec bash -c "\$s" "\$@"
EOF
  chmod +x "$HOME/zsh"
  SHELL="$HOME/zsh"
  export SHELL
}
shell_calls() { { cat "$HOME/fake-shell.calls" 2>/dev/null || true; } | wc -l | tr -d ' '; }
# setup_cred: setup_apply, then a committed lead with the service linear (credential
# "env:LINEAR_API_KEY", host api.linear.app), the lock file with the vault vlt_01TEST1 and the
# state needs-credential. The create reply is credential-create.json. The cwd is $HOME/r.
setup_cred() {
  setup_apply
  mk_job_files "$JD" 'services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]'
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m "add services"
  mk_lockfile_for "$PID" j 1 vlt_01TEST1
  ss_jobs_set "$PID" j state=needs-credential
  stub_ant_default beta:vaults:credentials.create "$(fixture credential-create.json)"
}

# dispatch_file <project-id> <job> <cc-session-id>: the path of the dispatch file.
dispatch_file() {
  printf '%s/%s/%s/dispatch/%s\n' "$SS_STATE_DIR" "$1" "$2" "$3"
}

# stub_create_resources: a wrapper first on PATH calls the stub ant. It keeps a copy of each
# uploaded file in $HOME/.stub/uploads/. For a session create that
# succeeds, it sets the resources of the reply from the request body: one file resource for
# each "- {type: file, ...}" line, with the ID sesrsc_01TESTc<n>, the session copy ID
# file_01TESTc<n> and the mount path /mnt/session/uploads<mount-path>, in body order.
stub_create_resources() {
  local w="$HOME/.stub/bin/ant"
  mkdir -p "$HOME/.stub/bin"
  cat > "$w" <<'EOS'
#!/usr/bin/env bash
# Keep a copy of each uploaded file in $HOME/.stub/uploads/<n>-<name>, so a test can read it.
case " $* " in *" files upload "*)
  prev=''
  for a in "$@"; do
    if [ "$prev" = --file ]; then
      mkdir -p "$HOME/.stub/uploads"
      n=$(ls "$HOME/.stub/uploads" | wc -l | tr -d ' ')
      cp "$a" "$HOME/.stub/uploads/$((n + 1))-${a##*/}"
    fi
    prev=$a
  done ;;
esac
case " $* " in *" beta:sessions create "*) ;; *) exec "$REPO/tests/stub/ant" "$@" ;; esac
body=$(cat)
rc=0
out=$(printf '%s\n' "$body" | "$REPO/tests/stub/ant" "$@") || rc=$?
if [ "$rc" != 0 ]; then printf '%s\n' "$out"; exit "$rc"; fi
res=$(printf '%s\n' "$body" | sed -n 's/^ *- {type: file, file_id: [^,]*, mount_path: \(.*\)}$/\1/p' | jq -sc '
  to_entries | map({type: "file", id: ("sesrsc_01TESTc" + (.key + 1 | tostring)),
    file_id: ("file_01TESTc" + (.key + 1 | tostring)), mount_path: ("/mnt/session/uploads" + .value)})')
printf '%s\n' "$out" | jq -c --argjson r "$res" '.resources = $r'
EOS
  chmod +x "$w"
  PATH="$HOME/.stub/bin:$PATH"
  export PATH
}

# setup_send: setup_apply, "apply j --yes", the stub waiter, a placeholder ANTHROPIC_API_KEY, a 10-line transcript s1.jsonl in
# the Claude Code dir of $PID (CCD), and the default replies of a send. The cwd is $HOME/r.
setup_send() {
  setup_apply
  "$REPO/scripts/apply" j --yes >/dev/null
  SS_WAIT_CMD="$REPO/tests/stub/record-wait"
  # A placeholder key: the sender skips with no key. The stub ant never reads it.
  ANTHROPIC_API_KEY=test-placeholder
  export SS_WAIT_CMD ANTHROPIC_API_KEY
  CCD="$HOME/.claude/projects/$PID"
  mk_transcript "$CCD/s1.jsonl" 10
  stub_ant_default beta:sessions.create "$(fixture session-create.json)"
  stub_ant_default files.upload "$(fixture file-upload.json)"
  stub_ant_default beta:sessions:resources.add "$(fixture resource-add.json)"
  stub_ant_default beta:sessions.retrieve "$(fixture session-idle.json)"
  stub_ant_default beta:sessions:events.list "$(fixture events-s2.jsonl)"
  stub_create_resources
}

# setup_wait: setup_send, the jobs row session-id=sesn_01TEST2, the stream reply events-s2.jsonl
# and the files list files-scope-journal.jsonl (one downloadable output, so a collect makes one
# list call and no retry). The bound is 30 s, so that a wrong wait fails and does not hang.
setup_wait() {
  setup_send
  ss_jobs_set "$PID" j session-id=sesn_01TEST2
  stub_ant_default beta:sessions:events.stream "$(fixture events-s2.jsonl)"
  stub_ant_default beta:files.list "$(fixture files-scope-journal.jsonl)"
  SS_WAIT_BOUND_SECS=30
  export SS_WAIT_BOUND_SECS
}

# date_epoch_next_month: the epoch of 00:00:10 local time on the first day of the next month.
date_epoch_next_month() {
  local e m0 hms h m s
  e=$(ss_now)
  m0=$(ss_epoch_fmt "$e" %Y-%m)
  while [ "$(ss_epoch_fmt "$e" %Y-%m)" = "$m0" ]; do e=$((e + 86400)); done
  hms=$(ss_epoch_fmt "$e" %H:%M:%S)
  h=${hms%%:*} m=${hms#*:} m=${m%%:*} s=${hms##*:}
  printf '%s\n' $((e - 10#$h * 3600 - 10#$m * 60 - 10#$s + 10))
}

# jd_root <job-dir>: the project root of a job dir. A job dir of the ~/.claude root is
# ~/.claude/agents/<job>. Each other job dir is <root>/.claude/agents/<job>.
jd_root() {
  local up
  up=$(cd "$1/../.." && pwd -P)
  if [ "$up" = "$(ss_claude_root)" ]; then printf '%s\n' "$up"; else (cd "$up/.." && pwd -P); fi
}

# mk_applied_row <project-id> <job> <job-dir> [<state>]: a jobs row with the current job-hash
# and skill-hash and the state (default applied), and the entries of the job pair in the lock
# file of the project (mk_lockfile_for, version 1, no vault). The entries of the other job
# pairs in the lock file stay.
mk_applied_row() {
  local pid="$1" job="$2" jd="$3" state="${4:-applied}" root src jh sh lock
  root=$(jd_root "$jd")
  src=$(ss_job_source "$jd")
  jh=$(ss_job_hash "$jd" "$src")
  sh=$(ss_skill_hash "$root" "$(ss_fm_json "$jd/agent.md")")
  ss_jobs_set "$pid" "$job" "job-hash=$jh" "skill-hash=$sh" "state=$state"
  lock=$(ss_lockfile "$pid")
  if [ -f "$lock" ]; then
    mv "$lock" "$lock.old"
    mk_lockfile_for "$pid" "$job" 1 -
    jq -s '(.[0].resources + .[1].resources) as $r | .[0] | .resources = $r' "$lock.old" "$lock" > "$lock.new"
    mv "$lock.new" "$lock"
    rm -f "$lock.old"
  else
    mk_lockfile_for "$pid" "$job" 1 -
  fi
}

# setup_hook: setup_apply, the recorders as SS_SEND_CMD and SS_APPLY_CMD, and T: a 3-line
# transcript s1.jsonl in the Claude Code projects dir of $PID. The cwd is $HOME/r.
setup_hook() {
  setup_apply
  SS_SEND_CMD="$REPO/tests/stub/record-send"
  SS_APPLY_CMD="$REPO/tests/stub/record-apply"
  export SS_SEND_CMD SS_APPLY_CMD
  T="$HOME/.claude/projects/$PID/s1.jsonl"
  mk_transcript "$T" 3
}

# ev [true|false]: the Stop event of the session s1 in $HOME/r with the transcript T.
ev() {
  stop_event "$HOME/r" s1 "$T" "${1:-false}"
}

# setup_run: setup_send, and the cwd $HOME/r (the project root of the command).
setup_run() {
  setup_send
  cd "$HOME/r" || return 1
}

# copy_tpl <name>: copy the template into $HOME/r/.claude/agents/<name>. Prints the dir.
copy_tpl() {
  local d="$HOME/r/.claude/agents/$1"
  mkdir -p "$HOME/r/.claude/agents"
  cp -R "$REPO/skills/job-author/examples/$1" "$d"
  printf '%s\n' "$d"
}

# mk_skill_dirs: the two skills that the templates declare, in ~/.claude/skills.
mk_skill_dirs() {
  local s
  for s in asd-ste100-skill asd-ste100-patches; do
    mkdir -p "$HOME/.claude/skills/$s"
    printf -- '---\nname: %s\n---\nbody\n' "$s" > "$HOME/.claude/skills/$s/SKILL.md"
  done
}

# _jo_sub <file> <from> <to>: replace the first fixed text of each line (no sed -i).
_jo_sub() {
  sed "s|$2|$3|" "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

# job_with_only_opt_in <opt>: $HOME/r/.claude/agents/j with the one opt-in <opt>. Prints the dir.
# opt: allowed_hosts networking web-tools workflows inline_agents sync merge services.
job_with_only_opt_in() {
  local d="$HOME/r/.claude/agents/j"
  case "$1" in
    sync) mk_job_files "$d" 'sync: ["~/data"]' ;;
    merge) mk_job_files "$d" 'write-back:' \
      '  - {from: x, to: "~/r", method: git, ref: scribe/x, allow: [merge]}' ;;
    services) mk_job_files "$d" 'services:' '  - name: linear' '    credential: "env:LINEAR_API_KEY"' \
      '    hosts: [api.linear.app]' ;;
    *) mk_job_files "$d" ;;
  esac
  case "$1" in
    allowed_hosts) _jo_sub "$d/environment.yaml" 'type: limited' 'type: limited, allowed_hosts: ["api.example.com"]' ;;
    networking) _jo_sub "$d/environment.yaml" 'type: limited' 'type: unrestricted' ;;
    web-tools) _jo_sub "$d/scribe/agent.md" '{name: web_search, enabled: false}' '{name: web_search, enabled: true}' ;;
    workflows) _jo_sub "$d/agent.md" 'workflows: {type: disabled}' 'workflows: {type: enabled}' ;;
    inline_agents) _jo_sub "$d/agent.md" 'inline_agents: {type: disabled}' 'inline_agents: {type: enabled}' ;;
  esac
  printf '%s\n' "$d"
}
