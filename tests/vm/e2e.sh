#!/usr/bin/env bash
# tests/vm/e2e.sh: the paid VM end-to-end checks E1 to E21 of Task 25.
# Run it on the VM, with a test HOME, and the key in the environment of this one command only.
# The key comes on stdin, never in argv:
#   <key pipe> | ssh <vm> 'IFS= read -r ANTHROPIC_API_KEY && export ANTHROPIC_API_KEY \
#     ANTHROPIC_WORKSPACE_ID=<workspace> && env HOME=$HOME/vmtest/home bash ~/cc-session-scribe-dev/tests/vm/e2e.sh <step>...'
# A step is specs, e1 to e21, fixtures or cleanup. Each check step prints "PASS E<n>",
# "FAIL E<n> <reason>", "PARTLY E<n> <reason>" or "SKIP E<n> spend-guard". The details of a step
# go to $E2E/E<n>.txt, and each result line also goes to $E2E/results.
# spend-guard.sh runs before each step that creates a session or sends a message. Each new
# session ID goes to ~/vmtest/sessions. The inputs are synthetic. No real transcript is used.
# This file holds no cloud ID. It archives only the test sessions that it created (cleanup, E20).
set -u

REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
REAL_HOME=$(getent passwd "$(id -un)" | cut -d: -f6)
E2E="$REAL_HOME/vmtest/e2e"
SESSIONS="$REAL_HOME/vmtest/sessions"
GUARD="$REPO/tests/vm/spend-guard.sh"
# Provisional, not measured: the longest wait for one turn and its collect.
TURN_LIMIT=${E2E_TURN_LIMIT:-1500}
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

if [ -z "$REAL_HOME" ] || [ "$HOME" = "$REAL_HOME" ]; then
  echo 'e2e.sh: run it with a test HOME, for example HOME=~/vmtest/home' >&2
  exit 2
fi
[ -n "${ANTHROPIC_API_KEY:-}" ] && [ -n "${ANTHROPIC_WORKSPACE_ID:-}" ] || {
  echo 'e2e.sh: the key wrapper must set ANTHROPIC_API_KEY and ANTHROPIC_WORKSPACE_ID' >&2
  exit 2
}
mkdir -p "$E2E/raw" "$E2E/bin"
unset CC_SESSION_SCRIBE_DIR SS_EXPORT_ROOT

# The ant shim records the key paths (never the values) of the replies that the synthetic
# fixtures copy. The real ant does each call.
# A shell over ssh has no login PATH, so the ant of ~/.local/bin goes first on PATH.
PATH="$REAL_HOME/.local/bin:$PATH"
REAL_ANT=$(command -v ant) || { echo 'e2e.sh: no ant on PATH' >&2; exit 2; }
cat > "$E2E/bin/ant" <<EOF
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
  'beta:sessions create' | 'beta:sessions:resources add' | 'files upload' | 'beta:sessions:events send' | \
  'beta:vaults:credentials create')
    out=\$('$REAL_ANT' "\$@"); rc=\$?
    printf '%s' "\$out" | jq -c '{paths: [paths(scalars) | map(if type == "number" then "[]" else . end) | join(".")] | unique,
      amount_type: (.usage.list_cost.amount | type)}' > "$E2E/raw/\${1//:/_}-\${2}-\$(date +%s)-\$\$.json" 2>/dev/null
    printf '%s\n' "\$out"; exit \$rc ;;
esac
exec '$REAL_ANT' "\$@"
EOF
chmod +x "$E2E/bin/ant"
PATH="$E2E/bin:$PATH"

fail() { echo "e2e.sh: $*" >&2; return 1; }
. "$REPO/tests/lib/sandbox.sh"
. "$REPO/scripts/lib.sh"

# --- Helpers ---
st() { grep -s "^$1=" "$E2E/state" | tail -n 1 | cut -d= -f2-; }
st_set() { printf '%s=%s\n' "$1" "$2" >> "$E2E/state"; }
say() { if [ "$#" = 0 ]; then cat; else printf '%s\n' "$@"; fi | tee -a "$E2E/$STEP.txt"; }
result() { printf '%s\n' "$*" | tee -a "$E2E/results"; }
guard() {
  local out
  out=$(bash "$GUARD" "$1" 2>&1) || { result "SKIP $STEP spend-guard ($out)"; return 1; }
  say "guard: $out"
}
pid_of() { ss_encode "$(_ss_canon "$1")"; }
sid_of() { ss_jobs_get "$1" "$2" | cut -f5; }
row_of() { ss_jobs_get "$1" "$2"; }
track() {
  local s
  s=$(sid_of "$1" "$2")
  [ -z "$s" ] || grep -qx -- "$s" "$SESSIONS" 2>/dev/null || printf '%s\n' "$s" >> "$SESSIONS"
  printf '%s\n' "$s"
}
# track_all: add the session of each jobs row to the sessions file. A step that a rotation sends
# to a new session can miss it, and the guard and the cleanup must see each session.
track_all() {
  local f s
  for f in "$SS_STATE_DIR"/*/jobs; do
    [ -f "$f" ] || continue
    for s in $(cut -f5 "$f"); do
      grep -qx -- "$s" "$SESSIONS" 2>/dev/null || printf '%s\n' "$s" >> "$SESSIONS"
    done
  done
}
mark() { wc -l < "$SS_LOG" 2>/dev/null | tr -d ' ' || echo 0; }
log_since() { tail -n +$(($1 + 1)) "$SS_LOG" 2>/dev/null; }
mf() { cat "$(ss_manifest "$1" "$2")" 2>/dev/null; }
n_up() { mf "$1" "$2" | awk -F'\t' '$1 == "up"' | grep -c .; }
n_down() { mf "$1" "$2" | awk -F'\t' '$1 == "down"' | grep -c .; }
ev_of() { ss_events "$1" > "$E2E/ev.$1" 2>/dev/null; cat "$E2E/ev.$1"; }
n_type() { ev_of "$1" | jq -s --arg t "$2" '[.[] | select(.type == $t)] | length'; }
# turn_ev <sid>: the events after the last user.message.
turn_ev() { ev_of "$1" | jq -sc '(map(.type) | rindex("user.message") // 0) as $u | .[$u:][]'; }
status_of() { ss_session_json "$1" 2>/dev/null | jq -r '.status // "-"'; }
cost_of() { ss_session_json "$1" | jq -r '.usage.list_cost.amount | tonumber'; }

# quiet [limit]: wait until no hook fork, sender, waiter or apply of this checkout runs. A fork
# of the hook shows the hook command line until its exec, so the pattern holds hook.sh too.
quiet() {
  local t=0
  while pgrep -f "$REPO/scripts/(send|wait|apply|hook\.sh)( |\$)" >/dev/null; do
    [ "$t" -lt "${1:-$TURN_LIMIT}" ] || { say "quiet: time limit ${1:-$TURN_LIMIT} s"; return 1; }
    sleep 5
    t=$((t + 5))
  done
}
# until_status <sid> <regex> [limit]
until_status() {
  local t=0 s
  while :; do
    s=$(status_of "$1")
    [[ $s =~ $2 ]] && return 0
    [ "$t" -lt "${3:-$TURN_LIMIT}" ] || { say "until_status $2: time limit, status $s"; return 1; }
    sleep 3
    t=$((t + 3))
  done
}

# fm_set <lead> <line>...: replace the frontmatter line of the same key, or add the line.
fm_set() {
  local f="$1" line key
  shift
  for line in "$@"; do
    key=${line%%:*}
    awk -v k="$key" -v l="$line" '
      /^---$/ { n++ }
      n == 1 && index($0, k ":") == 1 { if (!done) print l; done = 1; next }
      n == 2 && !done { print l; done = 1 }
      { print }' "$f" > "$f.new" && mv "$f.new" "$f"
  done
}

# prep <root> <template> [<lead line>...]: a git repository with the committed job copy.
prep() {
  local root="$1" tpl="$2" d
  shift 2
  rm -rf "$root"
  mk_repo "$root"
  d="$root/.claude/agents/$tpl"
  mkdir -p "$root/.claude/agents"
  cp -R "$REPO/skills/job-author/examples/$tpl" "$d"
  [ "$#" = 0 ] || fm_set "$d/agent.md" "$@"
  git -C "$root" add .claude && git -C "$root" commit -q -m "add job $tpl"
}

# commit_edit <root> <file> <line>: append a line to a job file and commit it.
commit_edit() {
  printf '\n%s\n' "$3" >> "$2"
  git -C "$1" add -A && git -C "$1" commit -q -m "edit $(basename "$(dirname "$2")")"
}

# tx <root> <cc-session>: the transcript path of a Claude Code session of the root.
tx() { printf '%s/.claude/projects/%s/%s.jsonl\n' "$HOME" "$(pid_of "$1")" "$2"; }
# tx_add <file> <text>...: one user line and one assistant line for each text.
tx_add() {
  local f="$1" t i=0 ts
  shift
  mkdir -p "$(dirname "$f")"
  for t in "$@"; do
    i=$((i + 1))
    ts="$(date -u +%Y-%m-%dT%H:%M:%S).$(printf '%03d' "$i")Z"
    jq -nc --arg ts "$ts" --arg t "$t" '{type: "user", timestamp: $ts, message: {role: "user", content: $t}}' >> "$f"
    jq -nc --arg ts "$ts" --arg t "$t" '{type: "assistant", timestamp: $ts,
      message: {role: "assistant", content: [{type: "text", text: ("Done. " + $t)}]}}' >> "$f"
  done
}
hook_at() { stop_event "$1" "$2" "$(tx "$1" "$2")" "${3:-false}" | "$REPO/scripts/hook.sh"; }
apply_yes() { (cd "$1" && "$REPO/scripts/apply" "$2" --yes) >> "$E2E/$STEP.txt" 2>&1; }
interrupt() { ss_ant beta:sessions:events send --session-id "$1" --event '{type: user.interrupt}' --format json >/dev/null; }
# task_texts <sid>: the text of each send_to_agent task (agent.thread_message_sent).
task_texts() { ev_of "$1" | jq -r 'select(.type == "agent.thread_message_sent") | [.content[]?.text // empty] | join("") + "\n<<END>>"'; }

DJ="$HOME/projects/e2e-dj" DJJ=daily-journal
SL="$HOME/projects/e2e-slow" SLJ=e2e-slow
DU="$HOME/projects/e2e-du" DUJ=doc-updater
CR="$HOME/projects/e2e-cr"
LINE_A='I changed src/app.sh: the --verbose flag now prints each step. Decision: keep -v as an alias.'
LINE_B='Blocker: the tests in tests/run.sh fail on a path with a space. I fixed the quoting in tests/run.sh.'

. "$REPO/tests/vm/e2e-steps-1.sh"
. "$REPO/tests/vm/e2e-steps-2.sh"

for STEP in "$@"; do
  STEP=$(printf '%s' "$STEP" | tr 'a-z' 'A-Z')
  : > "$E2E/$STEP.txt"
  "$(printf '%s' "$STEP" | tr 'A-Z' 'a-z')" || true
  track_all
done
