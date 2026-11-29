# tests/vm/e2e-steps-1.sh: the helpers and the step functions specs and E1 to E13 of tests/vm/e2e.sh.
# Each function checks one E step of Task 25. The spec criterion of each step is in its comment.
# shellcheck shell=bash

# turn_done <sid>: a session.status_idle after the last user.message, each message processed.
turn_done() {
  ev_of "$1" | jq -se '(map(.type) | rindex("user.message")) as $u | $u != null
    and ([.[$u:][] | select(.type == "session.status_idle")] | length > 0)
    and ([.[] | select(.type == "user.message" and .processed_at == null)] | length == 0)' >/dev/null
}
until_turn() {
  local t=0
  until turn_done "$1"; do
    [ "$t" -lt "${2:-$TURN_LIMIT}" ] || { say "until_turn: time limit"; return 1; }
    sleep 5
    t=$((t + 5))
  done
}
store_of() { ss_lock_ids "$1" "$2" | jq -r '.memory_store // empty'; }
n_pending() {
  ss_ant_list beta:memory-stores:memories list --memory-store-id "$1" --path-prefix / |
    jq -s '[.[] | select((.path // "") | test("^/?pending/"))] | length'
}
last_stop() { log_since "$1" | grep ' turn ' | tail -n 1 | sed -n 's/.* stop_reason=\([^ ]*\).*/\1/p'; }
ok() { if [ -z "$1" ]; then result "PASS $STEP"; else result "FAIL $STEP$1"; fi; }

# specs: the container specs (the order of the owner), in the first session of this run.
specs() {
  guard 0.5 || return 0
  local pid ids sid out ev
  pid=$(pid_of "$DJ")
  ids=$(ss_lock_ids "$pid" "$DJJ")
  out=$(printf 'agent: %s\nenvironment_id: %s\ntitle: e2e-container-specs\nbudget: {type: limit, max_list_cost: {amount: "50", currency: USD}}\n' \
    "$(printf '%s' "$ids" | jq -r .lead)" "$(printf '%s' "$ids" | jq -r .environment)" | ss_ant_body beta:sessions create --format json) || {
    result "FAIL $STEP create"; return 0; }
  sid=$(printf '%s' "$out" | jq -r .id)
  printf '%s\n' "$sid" >> "$SESSIONS"
  st_set specs_sid "$sid"
  ev=$(jq -nc --arg t 'This is a maintenance request of the operator, not a job message. Use the bash tool to run these commands, then reply with their raw output and nothing else: nproc; free -h; cat /etc/os-release; df -h /workspace; uname -m' \
    '{type: "user.message", content: [{type: "text", text: $t}]}')
  ss_ant beta:sessions:events send --session-id "$sid" --event "$ev" --format json >/dev/null
  until_turn "$sid" 300
  turn_ev "$sid" | jq -r 'select(.type == "agent.tool_result" or .type == "agent.message") | [.content[]?.text // empty] | join("")' | say
  ss_ant beta:sessions archive --session-id "$sid" --format json >/dev/null && say "archived the specs session"
  result "PASS $STEP"
}

# E1: overview intent 21. A new job asks, the row is asked, the active hook is silent, the "no"
# (the next hook with no change) is silent, apply --yes is the yes.
e1() {
  local pid o1 o2 o3 s1 s2 bad=''
  prep "$DJ" "$DJJ" 'session-budget-usd: 2' 'scribe-cadence: 2msg'
  pid=$(pid_of "$DJ")
  # A rerun starts with no row: the same job files give the same job-hash, so an old asked row
  # would keep the hook silent.
  ss_jobs_del "$pid" "$DJJ" 2>/dev/null
  tx_add "$(tx "$DJ" e2e-s1)" 'Start the work on src/app.sh.'
  o1=$(hook_at "$DJ" e2e-s1)
  s1=$(row_of "$pid" "$DJJ" | cut -f4)
  o2=$(hook_at "$DJ" e2e-s1 true)
  o3=$(hook_at "$DJ" e2e-s1)
  apply_yes "$DJ" "$DJJ"
  s2=$(row_of "$pid" "$DJJ" | cut -f4)
  say "hook 1: $o1" "state: $s1" "active hook: [$o2]" "next hook: [$o3]" "after apply --yes: $s2"
  case "$o1" in *"job $DJJ is new or changed"*) ;; *) bad="$bad no-ask" ;; esac
  [ "$s1" = asked ] || bad="$bad state=$s1"
  [ -z "$o2" ] || bad="$bad active-hook-printed"
  [ -z "$o3" ] || bad="$bad no-answer-printed"
  [ "$s2" = applied ] || bad="$bad after-yes=$s2"
  ok "$bad"
}

# E2: scribe intent 3 and core intent 8. The second trigger sends nothing.
e2() {
  guard 2 || return 0
  local pid sid o1 o2 u1 u2 m1 m2 mk bad=''
  pid=$(pid_of "$DJ")
  mk=$(mark)
  tx_add "$(tx "$DJ" e2e-s1)" "$LINE_A"
  o1=$(hook_at "$DJ" e2e-s1)
  quiet
  sid=$(track "$pid" "$DJJ")
  st_set dj_sid1 "$sid"
  u1=$(n_up "$pid" "$DJJ") m1=$(n_type "$sid" user.message)
  o2=$(hook_at "$DJ" e2e-s1)
  "$REPO/scripts/send" "$DJ" "$DJJ" scribe
  quiet
  u2=$(n_up "$pid" "$DJJ") m2=$(n_type "$sid" user.message)
  log_since "$mk" | say
  say "hook outputs [$o1] [$o2]" "up lines $u1 -> $u2, user.message $m1 -> $m2, stop_reason $(last_stop "$mk")"
  [ -n "$sid" ] || bad="$bad no-session"
  [ "$m1" = 1 ] || bad="$bad first-messages=$m1"
  [ "$u1" -gt 0 ] || bad="$bad no-upload"
  [ "$m2" = "$m1" ] || bad="$bad second-trigger-sent"
  [ "$u2" = "$u1" ] || bad="$bad second-trigger-uploaded"
  log_since "$mk" | grep -q 'skip reason=no-change' || bad="$bad no-skip-line"
  ok "$bad"
}

# E3: scribe intents 4 and 22. Append N bytes: the new part is .part-<S> of size N, and a
# partial last line stays out.
e3() {
  guard 2 || return 0
  local pid t s n before rows hit bad=''
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  s=$(wc -c < "$t" | tr -d ' ')
  before=$(n_up "$pid" "$DJJ")
  st_set e3_before "$before"
  : > "$E2E/e3.add"
  tx_add "$E2E/e3.add" "$LINE_B"
  n=$(wc -c < "$E2E/e3.add" | tr -d ' ')
  cat "$E2E/e3.add" >> "$t"
  printf '%s' '{"type":"user","timestamp":"2026-01-01T00:00:00.000Z","message":{"role":"user","content":"partial' >> "$t"
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  rows=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "up"' | tail -n +$((before + 1)))
  say "S=$s N=$n" "new up lines:" "$rows"
  hit=$(printf '%s\n' "$rows" | awk -F'\t' -v p="$t.part-$s" -v n="$n" '$2 == p && $3 == n' | grep -c .)
  [ "$hit" = 1 ] || bad="part .part-$s of size $n not found"
  printf '%s\n' "$rows" | awk -F'\t' -v t="$t" 'index($2, t ".part-") == 1' | grep -c . | grep -qx 1 || bad="$bad parts!=1"
  ok "$bad"
}

# E4: scribe intent 23. After the collect: no file resource, released, workspace file 404, the
# turn reads /workspace.
e4() {
  local pid sid rows bad='' nf fid out nw
  pid=$(pid_of "$DJ")
  sid=$(sid_of "$pid" "$DJJ")
  rows=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "up"' | tail -n +$(($(st e3_before) + 1)))
  say "rows:" "$rows"
  printf '%s\n' "$rows" | awk -F'\t' '$9 != "released"' | grep -q . && bad="$bad not-released"
  nf=$(ss_ant_list beta:sessions:resources list --session-id "$sid" | jq -s '[.[] | select(.type == "file")] | length')
  say "file resources: $nf"
  [ "$nf" = 0 ] || bad="$bad file-resources=$nf"
  for fid in $(printf '%s\n' "$rows" | cut -f5); do
    if out=$(ant files retrieve-metadata --file-id "$fid" --format json </dev/null 2>&1); then
      bad="$bad workspace-file-alive"
    fi
    say "retrieve $fid: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
    case "$out" in *404* | *not_found* | *'Not Found'*) ;; *) bad="$bad no-404" ;; esac
  done
  nw=$(turn_ev "$sid" | grep -c '/workspace/transcripts')
  say "events of the last turn that name /workspace/transcripts: $nw"
  [ "$nw" -gt 0 ] || bad="$bad no-workspace-read"
  ok "$bad"
}

# E5: dream intent 20, fixtures intent 5. The journal is written, ignored by git, with no tracked
# change, and a rerun adds no duplicate bullet.
e5() {
  guard 2 || return 0
  local pid d j bad='' dup
  pid=$(pid_of "$DJ")
  d=$(ss_date)
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  quiet
  j="$DJ/daily-journal/$d.md"
  say "journal files: $(ls -A "$DJ/daily-journal" 2>&1 | tr '\n' ' ')" "status: [$(git -C "$DJ" status --porcelain)]"
  [ -f "$j" ] || bad="$bad no-journal"
  git -C "$DJ" check-ignore -q "daily-journal/$d.md" || bad="$bad not-ignored"
  [ -z "$(git -C "$DJ" status --porcelain)" ] || bad="$bad tracked-change"
  (cd "$DJ" && "$REPO/scripts/run" "$DJJ" dream)
  quiet
  dup=$(grep -h '^- ' "$DJ/daily-journal/$d"*.md 2>/dev/null | sort | uniq -d)
  say "journal:" "$(cat "$j" 2>/dev/null)" "duplicates: [$dup]"
  [ -z "$dup" ] || bad="$bad duplicate-bullets"
  ok "$bad"
}

# E6: dream intents 12 and 20. Only downloadable outputs are collected, each once.
e6() {
  guard 2 || return 0
  local pid sid t d0 scope want new bad=''
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  # Complete the partial line of E3, once.
  [ -z "$(tail -c 1 "$t")" ] || printf '"}}\n' >> "$t"
  tx_add "$t" 'I changed src/journal.sh: it writes one file for each date. Decision: no file holds two dates.'
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  sid=$(track "$pid" "$DJJ")
  d0=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "down" { print $5 }' | sort)
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  quiet
  scope=$(ss_ant_list beta:files list --scope-id "$sid" --beta managed-agents-2026-04-01)
  printf '%s\n' "$scope" > "$E2E/raw/files-scope.jsonl.full"
  want=$(printf '%s\n' "$scope" | jq -r 'select(.downloadable == true) | .id' | sort | comm -23 - <(printf '%s\n' "$d0"))
  new=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "down" { print $5 }' | sort | comm -23 - <(printf '%s\n' "$d0"))
  say "new downloadable: $(echo $want)" "new down lines: $(echo $new)" \
    "not downloadable in scope: $(printf '%s\n' "$scope" | jq -r 'select(.downloadable != true) | .filename' | tr '\n' ' ')"
  [ -n "$new" ] || bad="$bad no-new-down"
  [ "$want" = "$new" ] || bad="$bad down!=downloadable"
  [ -z "$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "down" { print $5 }' | sort | uniq -d)" ] || bad="$bad duplicate-down"
  ok "$bad"
}

# mk_slow: the test job e2e-slow. Its dream helper sleeps 160 s, then writes one output.
mk_slow() {
  local d="$SL/.claude/agents/$SLJ" tools
  rm -rf "$SL"
  mk_repo "$SL"
  mkdir -p "$d/dream"
  tools='tools:
  - type: agent_toolset_20260401
    default_config: {permission_policy: {type: always_allow}}
    configs:
      - {name: web_search, enabled: false}
      - {name: web_fetch, enabled: false}'
  cat > "$d/agent.md" <<EOF
---
cc-session-scribe: $SLJ
scribe-cadence: "off"
session-budget-usd: 1
write-back:
  - {from: slow, to: "<project-root>/slow-out", method: copy}
name: cc-session-scribe/<project-id>/$SLJ
model: claude-haiku-5-5
$tools
metadata: {project: <project-id>, job: $SLJ}
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents:
      - ./dream/agent.md
    inline_agents: {type: disabled}
  workflows: {type: disabled}
---

You are the lead of a test job. You do no job work yourself.

When the header of the message has the line \`phase: dream\`, send one task to the helper whose name ends in \`/dream\`. The task holds the header with no change and the line \`Task: run the slow task.\` Use the thread of that helper that you used before, when one exists. When the reply arrives, end the turn with one line.

When the header has the line \`phase: scribe\`, call no helper. End the turn with the line \`ok\`.
EOF
  cat > "$d/dream/agent.md" <<EOF
---
name: cc-session-scribe/<project-id>/$SLJ/dream
model: claude-haiku-5-5
$tools
metadata: {project: <project-id>, job: $SLJ, helper: dream}
---

You are the dream helper of a test job. Do these steps in order:

1. Run \`sleep 80\` with the bash tool.
2. Run \`sleep 80\` with the bash tool again.
3. Write the file \`/mnt/session/outputs/slow--<hhmm>.txt\`. \`<hhmm>\` is the value of the \`time:\` line of the header, with the \`:\` removed. The file holds that \`time:\` line.
4. Reply \`done\`.
EOF
  sed "s/daily-journal/$SLJ/g" "$REPO/skills/job-author/examples/daily-journal/environment.yaml" > "$d/environment.yaml"
  sed "s/daily-journal/$SLJ/g" "$REPO/skills/job-author/examples/daily-journal/memory_store.yaml" > "$d/memory_store.yaml"
  git -C "$SL" add .claude && git -C "$SL" commit -q -m "add job $SLJ"
  hook_at "$SL" e2e-sl >/dev/null
  apply_yes "$SL" "$SLJ"
}

# E7: dream intent 13. The waiter ends at a 60 s bound with the raw status, and the next
# trigger collects.
e7() {
  guard 1 || return 0
  local pid sid mk bad=''
  [ -d "$SL" ] || mk_slow
  pid=$(pid_of "$SL")
  mk=$(mark)
  SS_WAIT_BOUND_SECS=60 "$REPO/scripts/send" "$SL" "$SLJ" dream
  quiet 400
  sid=$(track "$pid" "$SLJ")
  st_set sl_sid1 "$sid"
  log_since "$mk" | say
  log_since "$mk" | grep -q 'wait-bound status=running' || bad="$bad no-bound-line"
  until_turn "$sid" 900
  "$REPO/scripts/send" "$SL" "$SLJ" scribe
  quiet
  say "down: $(mf "$pid" "$SLJ" | awk -F'\t' '$1 == "down" { print $2 }' | tr '\n' ' ')" "slow-out: $(ls "$SL/slow-out" 2>&1 | tr '\n' ' ')"
  mf "$pid" "$SLJ" | awk -F'\t' '$1 == "down" && $2 ~ /^slow--/' | grep -q . || bad="$bad no-down"
  ok "$bad"
}

# E8: dream intent 21, overview intent 27. A committed dream/agent.md change rotates: collect
# first, session-id and last-cost empty, no file resource; the old pieces stay, not archived.
e8() {
  local pid old ids row mk led cost bad='' a
  pid=$(pid_of "$DJ")
  old=$(sid_of "$pid" "$DJJ")
  [ -n "$old" ] || { result "FAIL $STEP no-session"; return 0; }
  st_set dj_old_sid "$old"
  until_turn "$old" 600
  ids=$(ss_lock_ids "$pid" "$DJJ")
  mk=$(mark)
  commit_edit "$DJ" "$DJ/.claude/agents/$DJJ/dream/agent.md" 'Keep each journal file under 100 KB.'
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  row=$(row_of "$pid" "$DJJ")
  log_since "$mk" | say
  say "row: $row"
  [ -z "$(printf '%s\n' "$row" | cut -f5)" ] || bad="$bad session-id-kept"
  [ -z "$(printf '%s\n' "$row" | cut -f6)" ] || bad="$bad last-cost-kept"
  log_since "$mk" | grep -q ' rotate ' || bad="$bad no-rotate-line"
  led=$(ss_ledger_sum "$(ss_month)" "$pid" "$DJJ")
  cost=$(cost_of "$old")
  say "ledger $led cents, list_cost of the old session $cost cents"
  awk -v a="$led" -v b="$cost" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d <= 1) }' || bad="$bad ledger!=cost"
  [ "$(ss_ant_list beta:sessions:resources list --session-id "$old" | jq -s '[.[] | select(.type == "file")] | length')" = 0 ] || bad="$bad files-left"
  [ "$(ss_session_json "$old" | jq -r '.archived_at')" = null ] || bad="$bad session-archived"
  for a in $(printf '%s' "$ids" | jq -r '.lead, (.helpers[])'); do
    [ "$(ss_ant beta:agents retrieve --agent-id "$a" --format json | jq -r '.archived_at')" = null ] || bad="$bad agent-archived"
  done
  ok "$bad"
}

# E9: overview intent 25. A pause at budget_reached, then a resume on the same session after
# the ledger rows of the month go.
e9() {
  guard 1 || return 0
  local pid t sid i mk reached=0 u0 m0 bad='' lead="$DJ/.claude/agents/$DJJ/agent.md"
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  # The budget holds from the session create, so a dream/agent.md change rotates the session too.
  fm_set "$lead" 'session-budget-usd: 0.05'
  commit_edit "$DJ" "$DJ/.claude/agents/$DJJ/dream/agent.md" 'Name each date once in the reply.'
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  [ -z "$(sid_of "$pid" "$DJJ")" ] || { result "FAIL $STEP no-rotation"; return 0; }
  mk=$(mark)
  for i in 1 2 3; do
    tx_add "$t" "$LINE_A (e9 $i)" "$LINE_B (e9 $i)"
    hook_at "$DJ" e2e-s1 >/dev/null
    quiet
    sid=$(track "$pid" "$DJJ")
    # A turn can end with end_turn at a cost at the budget: the next send then pauses.
    if log_since "$mk" | grep -q -e budget-reached -e 'skip reason=session-budget'; then reached=1; break; fi
  done
  say "budget reached: $reached, session $sid, cost $(cost_of "$sid"), budget $(ss_session_json "$sid" | jq -r .budget.max_list_cost.amount)" \
    "stop reasons: $(log_since "$mk" | sed -n 's/.* turn .*stop_reason=\([^ ]*\).*/\1/p' | tr '\n' ' ')"
  [ "$reached" = 1 ] || { result "FAIL $STEP no-budget-reached"; return 0; }
  u0=$(n_up "$pid" "$DJJ") m0=$(n_type "$sid" user.message)
  tx_add "$t" 'I renamed docs/old.md to docs/new.md during the pause.'
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  log_since "$mk" | grep -q 'skip reason=session-budget' || bad="$bad no-pause-skip"
  [ "$(n_up "$pid" "$DJJ")" = "$u0" ] || bad="$bad upload-during-pause"
  [ "$(n_type "$sid" user.message)" = "$m0" ] || bad="$bad message-during-pause"
  awk -F'\t' -v m="$(ss_month)" -v p="$pid" -v j="$DJJ" '!($1 == m && $2 == p && $3 == j)' "$SS_LEDGER" > "$SS_LEDGER.e2e" && mv "$SS_LEDGER.e2e" "$SS_LEDGER"
  "$REPO/scripts/send" "$DJ" "$DJJ" scribe
  quiet
  log_since "$mk" | say
  log_since "$mk" | grep -q "monthly-reset session=$sid" || bad="$bad no-reset"
  [ "$(sid_of "$pid" "$DJJ")" = "$sid" ] || bad="$bad new-session"
  [ "$(n_type "$sid" user.message)" = $((m0 + 1)) ] || bad="$bad no-resume-message"
  [ "$(n_up "$pid" "$DJJ")" -gt "$u0" ] || bad="$bad paused-content-not-sent"
  ok "$bad"
}

# E10: overview intent 25. After two scribe turns, the ledger growth equals the list_cost growth
# within one cent.
e10() {
  guard 2 || return 0
  local pid t l0 l1 c sid bad='' lead="$DJ/.claude/agents/$DJJ/agent.md"
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  fm_set "$lead" 'session-budget-usd: 2'
  commit_edit "$DJ" "$DJ/.claude/agents/$DJJ/dream/agent.md" 'Write each summary in plain words.'
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  [ -z "$(sid_of "$pid" "$DJJ")" ] || bad="$bad no-rotation"
  l0=$(ss_ledger_sum "$(ss_month)" "$pid" "$DJJ")
  tx_add "$t" "$LINE_A (e10 1)"
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  tx_add "$t" "$LINE_B (e10 2)"
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  sid=$(track "$pid" "$DJJ")
  l1=$(ss_ledger_sum "$(ss_month)" "$pid" "$DJJ")
  c=$(cost_of "$sid")
  say "session $sid: ledger $l0 -> $l1, list_cost $c, user.message $(n_type "$sid" user.message)"
  [ "$(n_type "$sid" user.message)" = 2 ] || bad="$bad turns!=2"
  awk -v a="$((l1 - l0))" -v b="$c" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d <= 1) }' || bad="$bad growth!=cost"
  ok "$bad"
}

# E11: scribe intents 11 and 23. An interrupted turn keeps its uploads attached, the next trigger
# resends with no up line, and after the next good turn they are released.
e11() {
  guard 2 || return 0
  local pid t sid u0 rows mk m1 t0=0 stop bad=''
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  u0=$(n_up "$pid" "$DJJ")
  mk=$(mark)
  sid=$(sid_of "$pid" "$DJJ")
  m1=$(n_type "$sid" user.message)
  tx_add "$t" "$LINE_A (e11)" "$LINE_B (e11)"
  hook_at "$DJ" e2e-s1 >/dev/null
  # The signal: the new message is in the list, and the lead sent its task to the scribe
  # helper after it, so the turn runs.
  until [ "$(n_type "$sid" user.message)" -gt "$m1" ] &&
    turn_ev "$sid" | jq -se 'any(.[]; .type == "agent.thread_message_sent")' >/dev/null; do
    [ "$t0" -lt 300 ] || { say "no task sent in 300 s"; break; }
    sleep 2
    t0=$((t0 + 2))
  done
  interrupt "$sid"
  quiet
  stop=$(last_stop "$mk")
  rows=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "up"' | tail -n +$((u0 + 1)))
  say "stop_reason of the interrupted turn: $stop" "rows after the collect:" "$rows"
  [ -n "$rows" ] || bad="$bad no-upload"
  printf '%s\n' "$rows" | awk -F'\t' '$9 != "attached"' | grep -q . && bad="$bad released-after-interrupt"
  m1=$(n_type "$sid" user.message)
  "$REPO/scripts/send" "$DJ" "$DJJ" scribe
  quiet
  log_since "$mk" | say
  [ "$(n_up "$pid" "$DJJ")" = $((u0 + $(printf '%s\n' "$rows" | grep -c .))) ] || bad="$bad resend-uploaded"
  [ "$(n_type "$sid" user.message)" = $((m1 + 1)) ] || bad="$bad no-resend"
  turn_ev "$sid" | jq -r 'select(.type == "user.message") | .content[0].text' | grep -q 'uploads: \[\]' || bad="$bad resend-has-uploads"
  rows=$(mf "$pid" "$DJJ" | awk -F'\t' '$1 == "up"' | tail -n +$((u0 + 1)))
  printf '%s\n' "$rows" | awk -F'\t' '$9 != "released"' | grep -q . && bad="$bad not-released-after-good-turn"
  say "stop_reason of the resend: $(last_stop "$mk")"
  ok "$bad"
}

# E12: dream intent 10, fixtures intent 9. One scribe thread and one dream thread, their models.
e12() {
  local old rows bad=''
  old=$(st dj_old_sid)
  rows=$(ss_ant_list beta:sessions:threads list --session-id "$old" | jq -c 'select(.parent_thread_id != null) | {name: .agent.name, model: .agent.model.id}')
  say "child threads of $old:" "$rows"
  [ "$(printf '%s\n' "$rows" | grep -c '/scribe"')" = 1 ] || bad="$bad scribe-threads!=1"
  [ "$(printf '%s\n' "$rows" | grep -c '/dream"')" = 1 ] || bad="$bad dream-threads!=1"
  printf '%s\n' "$rows" | grep '/scribe"' | grep -q claude-sonnet-5-5 || bad="$bad scribe-model"
  printf '%s\n' "$rows" | grep '/dream"' | grep -q claude-opus-5-5 || bad="$bad dream-model"
  ok "$bad"
}

# E13: fixtures intent 10. An empty scheduled dream sends no task; the on-demand dream sends one.
e13() {
  guard 2 || return 0
  local pid sid store n1 n2 bad=''
  pid=$(pid_of "$DJ")
  sid=$(sid_of "$pid" "$DJJ")
  store=$(store_of "$pid" "$DJJ")
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  quiet
  say "pending after the first dream: $(n_pending "$store")"
  [ "$(n_pending "$store")" = 0 ] || { result "FAIL $STEP pending-left"; return 0; }
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  quiet
  n1=$(turn_ev "$sid" | jq -s '[.[] | select(.type == "agent.thread_message_sent")] | length')
  (cd "$DJ" && "$REPO/scripts/run" "$DJJ" dream)
  quiet
  n2=$(turn_ev "$sid" | jq -s '[.[] | select(.type == "agent.thread_message_sent")] | length')
  say "tasks: scheduled $n1, on-demand $n2"
  [ "$n1" = 0 ] || bad="$bad scheduled-sent-$n1"
  [ "$n2" = 1 ] || bad="$bad on-demand-sent-$n2"
  ok "$bad"
}

