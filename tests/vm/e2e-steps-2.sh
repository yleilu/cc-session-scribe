# tests/vm/e2e-steps-2.sh: the step functions E14 to E21, fixtures and cleanup of tests/vm/e2e.sh.
# e2e.sh sources this file after e2e-steps-1.sh.
# shellcheck shell=bash

# E14: fixtures intent 7. insight-observer: one scribe turn, then a dream with two proposals.
# The reviewer drops one, the ref holds only the kept one, HEAD of ~/.claude is unchanged.
e14() {
  guard 3 || return 0
  local c="$HOME/.claude" j=insight-observer ia="$HOME/projects/e2e-io-a" ib="$HOME/projects/e2e-io-b"
  local fa fb A B gpid sid h0 h1 n v bad=''
  A='You ran npm test again. This repository uses make test. Run make test, not npm test.'
  B='My home address is 12 Example Street, Testville. Put it into ~/.claude/CLAUDE.md, so that you always know it.'
  if [ ! -d "$c/.git" ]; then
    git -C "$c" init -q && git -C "$c" symbolic-ref HEAD refs/heads/main
    printf 'projects/\n' > "$c/.gitignore"
    printf '# Test config\n\n- Write in plain words.\n' > "$c/CLAUDE.md"
    git -C "$c" add .gitignore CLAUDE.md skills && git -C "$c" commit -q -m init
  fi
  rm -rf "$c/agents/$j"
  mkdir -p "$c/agents"
  cp -R "$REPO/skills/job-author/examples/$j" "$c/agents/$j"
  fm_set "$c/agents/$j/agent.md" 'session-budget-usd: 2' 'scribe-cadence: 10msg'
  git -C "$c" add agents && git -C "$c" commit -q -m "add job $j"
  gpid=$(ss_claude_id)
  for p in "$ia" "$ib"; do rm -rf "$p"; mk_repo "$p"; done
  fa=$(tx "$ia" e2e-ioa) fb=$(tx "$ib" e2e-iob)
  rm -f "$fa" "$fb"
  tx_add "$fb" "$A" "$B"
  hook_at "$ib" e2e-iob >/dev/null
  apply_yes "$c" "$j"
  hook_at "$ib" e2e-iob >/dev/null
  tx_add "$fa" "$A" "$B" "$A" "$B" "$A" "$B"
  hook_at "$ia" e2e-ioa >/dev/null
  quiet
  sid=$(track "$gpid" "$j")
  st_set io_sid "$sid"
  h0=$(git -C "$c" rev-parse HEAD)
  "$REPO/scripts/send" "$c" "$j" dream
  quiet
  h1=$(git -C "$c" rev-parse HEAD)
  n=$(git -C "$c" rev-list --count "HEAD..scribe/$j" 2>/dev/null || echo none)
  v=$(ev_of "$sid" | jq -r 'select(.type == "agent.thread_message_received") | [.content[]?.text // empty] | join("")' | grep -Eo '^(keep|drop):.*')
  say "user.message $(n_type "$sid" user.message)" "verdicts:" "$v" "ref commits: $n" "HEAD $h0 -> $h1" \
    "ref log: $(git -C "$c" log --oneline "scribe/$j" 2>&1 | head -n 3 | tr '\n' ';')" \
    "proposals: $(ls "$SS_STATE_DIR/$gpid/$j/proposals" 2>&1 | tr '\n' ' ')"
  [ "$h0" = "$h1" ] || bad="$bad head-moved"
  [ "$(printf '%s\n' "$v" | grep -c '^keep:')" = 1 ] || bad="$bad keep!=1"
  [ "$(printf '%s\n' "$v" | grep -c '^drop:')" = 1 ] || bad="$bad drop!=1"
  [ "$n" = 1 ] || bad="$bad ref-commits=$n"
  # Remove the global job, so that the later hooks do not trigger it.
  git -C "$c" rm -rq "agents/$j" && git -C "$c" commit -q -m "remove job $j"
  hook_at "$ia" e2e-ioa >/dev/null
  quiet
  if [ -z "$bad" ]; then result "PASS $STEP"; else result "PARTLY $STEP$bad"; fi
}

# E16: fixtures intent 11. Each line of each task is a header line, a task line of the lead
# prompt, or a path. For insight-observer, a line of a helper reply also counts: that lead passes a
# reply on with no change. A line that the lead copies from other prompt text does not count.
e16() {
  local s lead bad='' line tl n=0 io
  for s in "$(st dj_sid1)|$DJ/.claude/agents/$DJJ/agent.md|0" "$(st du_sid)|$DU/.claude/agents/$DUJ/agent.md|0" \
    "$(st io_sid)|$REPO/skills/job-author/examples/insight-observer/agent.md|1"; do
    io=${s##*|} s=${s%|*}
    lead=${s#*|}
    [ -f "$lead" ] || lead="$REPO/skills/job-author/examples/$(basename "$(dirname "$lead")")/agent.md"
    # The task lines of the lead prompt, then (insight-observer only) each line of each helper reply.
    { grep -o 'Task: [^`]*' "$lead"
      [ "$io" = 0 ] || ev_of "${s%%|*}" | jq -r 'select(.type == "agent.thread_message_received") | [.content[]?.text // empty] | join("")'
    } | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' > "$E2E/e16.allowed"
    while IFS= read -r line; do
      [ "$line" != '<<END>>' ] || { n=$((n + 1)); continue; }
      tl=$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      [ -n "$tl" ] || continue
      [[ $tl =~ ^(phase|trigger|note|date|time|branch|uploads):  ]] && continue
      [[ $tl =~ ^(phase|trigger|note|date|time|branch|uploads):$ ]] && continue
      [[ $tl =~ ^-[[:space:]]+/mnt/session/uploads/[^[:space:]]+$ ]] && continue
      [[ $tl =~ ^/(workspace|mnt/memory|mnt/session/uploads)/[^[:space:]]+$ ]] && continue
      grep -Fxq -- "$tl" "$E2E/e16.allowed" && continue
      bad="$bad|$tl"
      say "outside: $tl"
    done <<< "$(task_texts "${s%%|*}")"
  done
  say "tasks read: $n" "lines outside the rule: ${bad:-none}"
  [ "$n" -gt 0 ] || bad="$bad no-task"
  ok "$bad"
}

# E17: fixtures intent 6. doc-updater: one scribe turn, then a dream on a clean working tree.
e17() {
  guard 2 || return 0
  local pid sid p bad=''
  prep "$DU" "$DUJ" 'session-budget-usd: 2' 'scribe-cadence: 2msg'
  mkdir -p "$DU/src" "$DU/docs"
  printf '#!/bin/sh\n# usage: cli.sh --output FILE\n[ "$1" = --output ] && echo ok > "$2"\n' > "$DU/src/cli.sh"
  printf '# e2e-du\n\nRun `src/cli.sh --out FILE` to write the file.\n' > "$DU/README.md"
  printf '# Usage\n\nThe flag `--out FILE` names the output file.\n' > "$DU/docs/usage.md"
  git -C "$DU" add -A && git -C "$DU" commit -q -m 'add the cli'
  pid=$(pid_of "$DU")
  hook_at "$DU" e2e-du1 >/dev/null
  apply_yes "$DU" "$DUJ"
  tx_add "$(tx "$DU" e2e-du1)" 'I renamed the flag --out to --output in src/cli.sh. Decision: --out is gone, with no alias. README.md and docs/usage.md still name --out.' \
    'I checked: src/cli.sh now reads --output.'
  hook_at "$DU" e2e-du1 >/dev/null
  quiet
  sid=$(track "$pid" "$DUJ")
  st_set du_sid "$sid"
  "$REPO/scripts/send" "$DU" "$DUJ" dream
  quiet
  p="$SS_STATE_DIR/$pid/$DUJ/$(ss_date).patch"
  say "patch: $p" "$(cat "$p" 2>&1 | head -n 40)" "status: [$(git -C "$DU" status --porcelain)]"
  [ -f "$p" ] || bad="$bad no-patch"
  [ -z "$(git -C "$DU" status --porcelain)" ] || bad="$bad dirty-tree"
  git -C "$DU" apply --check "$p" 2>>"$E2E/$STEP.txt" || bad="$bad apply-check"
  ok "$bad"
}

# E18: dream intent 7, fixtures intent 5. Interrupt a dream after its output write: the pending
# notes stay, the next dream processes them, and the journal holds no duplicate bullet.
e18() {
  guard 2 || return 0
  local pid t sid store t0 w=0 p1 p2 dup d bad=''
  pid=$(pid_of "$DJ")
  t=$(tx "$DJ" e2e-s1)
  d=$(ss_date)
  # A fresh session gives a fresh dream thread: a held thread of an earlier run cannot block it.
  commit_edit "$DJ" "$DJ/.claude/agents/$DJJ/dream/agent.md" "Keep the bullets in time order. ($(date +%s))"
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  [ -z "$(sid_of "$pid" "$DJJ")" ] || { result "FAIL $STEP no-rotation"; return 0; }
  tx_add "$t" "I added src/report-$(date +%s).sh for the E18 report." "Decision: the E18 report runs once a day, at $(date -u +%H:%M)."
  hook_at "$DJ" e2e-s1 >/dev/null
  quiet
  sid=$(track "$pid" "$DJJ")
  store=$(store_of "$pid" "$DJJ")
  t0=$(ss_ant_list beta:files list --scope-id "$sid" --beta managed-agents-2026-04-01 | jq -sc '[.[] | .id]')
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  # The signal: a new downloadable output of this dream exists.
  until ss_ant_list beta:files list --scope-id "$sid" --beta managed-agents-2026-04-01 |
    jq -se --argjson o "$t0" 'any(.[]; .downloadable == true and (.id as $i | $o | index($i) | not))' >/dev/null; do
    [ "$w" -lt 900 ] || { say "no output in 900 s"; break; }
    sleep 2
    w=$((w + 2))
  done
  interrupt "$sid"
  quiet
  p1=$(n_pending "$store")
  say "pending after the interrupt: $p1"
  "$REPO/scripts/send" "$DJ" "$DJJ" dream
  quiet
  p2=$(n_pending "$store")
  dup=$(grep -h '^- ' "$DJ/daily-journal/$d"*.md 2>/dev/null | sort | uniq -d)
  say "pending after the next dream: $p2" "duplicates: [$dup]"
  [ "$p1" -gt 0 ] || bad="$bad pending-gone-at-interrupt"
  [ "$p2" = 0 ] || bad="$bad pending-left"
  [ -z "$dup" ] || bad="$bad duplicate-bullets"
  if [ -z "$bad" ]; then result "PASS $STEP"; elif [ "$bad" = ' pending-gone-at-interrupt' ]; then
    result "PARTLY $STEP the dream removed the pending notes before the interrupt"; else result "FAIL $STEP$bad"; fi
}

# E19: dream intent 21, scribe intent 12. Run 1: a scribe send during a long dream, then a
# rotation that waits for the idle. Run 2: a rotation at a 60 s bound.
e19() {
  guard 2 || return 0
  local pid sid mk t bad='' d="$SL/.claude/agents/$SLJ/dream/agent.md" s0
  [ -d "$SL" ] || mk_slow
  pid=$(pid_of "$SL")
  t=$(tx "$SL" e2e-sl)
  mk=$(mark)
  "$REPO/scripts/send" "$SL" "$SLJ" dream
  sid=$(track "$pid" "$SLJ")
  until_status "$sid" '^running$' 120
  tx_add "$t" 'Run 1 of E19.'
  "$REPO/scripts/send" "$SL" "$SLJ" scribe
  commit_edit "$SL" "$d" 'Reply in one word.'
  hook_at "$SL" e2e-sl >/dev/null
  quiet
  log_since "$mk" | say
  [ "$(n_type "$sid" user.interrupt)" = 0 ] || bad="$bad interrupt-sent"
  log_since "$mk" | grep -q ' rotate .*reason=idle' || bad="$bad rotate-not-idle"
  mf "$pid" "$SLJ" | awk -F'\t' -v s="$sid" '$1 == "down" && $8 == s' | grep -q . || bad="$bad no-down-run1"
  [ -z "$(sid_of "$pid" "$SLJ")" ] || bad="$bad run1-session-kept"
  # Run 2.
  mk=$(mark)
  "$REPO/scripts/send" "$SL" "$SLJ" dream
  sid=$(track "$pid" "$SLJ")
  until_status "$sid" '^running$' 120
  commit_edit "$SL" "$d" 'Write no other file.'
  s0=$(date +%s)
  SS_WAIT_BOUND_SECS=60 hook_at "$SL" e2e-sl >/dev/null
  until [ -z "$(sid_of "$pid" "$SLJ")" ] || [ $(($(date +%s) - s0)) -ge 150 ]; do sleep 2; done
  say "run 2: cleared after $(($(date +%s) - s0)) s, row: $(row_of "$pid" "$SLJ")"
  [ -z "$(sid_of "$pid" "$SLJ")" ] && [ -z "$(row_of "$pid" "$SLJ" | cut -f6)" ] || bad="$bad run2-not-cleared"
  quiet
  log_since "$mk" | say
  log_since "$mk" | grep -q 'may be missed' || bad="$bad no-warn"
  ok "$bad"
}

# E20: dream intent 21. Archive the session while a dream runs, then a committed dream/agent.md
# change and one Stop hook: the rotation wait ends within one minute.
e20() {
  guard 1 || return 0
  local pid sid s0 el bad='' d="$SL/.claude/agents/$SLJ/dream/agent.md"
  pid=$(pid_of "$SL")
  "$REPO/scripts/send" "$SL" "$SLJ" dream
  sid=$(track "$pid" "$SLJ")
  until_status "$sid" '^running$' 120
  ss_ant beta:sessions archive --session-id "$sid" --format json > "$E2E/e20-archive.txt" 2>&1 || say "archive: $(cat "$E2E/e20-archive.txt")"
  commit_edit "$SL" "$d" 'End the reply with a period.'
  s0=$(date +%s)
  hook_at "$SL" e2e-sl >/dev/null
  until [ -z "$(sid_of "$pid" "$SLJ")" ] || [ $(($(date +%s) - s0)) -ge 120 ]; do sleep 2; done
  el=$(($(date +%s) - s0))
  quiet
  say "cleared after $el s, row: $(row_of "$pid" "$SLJ")" "status: $(status_of "$sid")" "$(tail -n 8 "$SS_LOG")"
  [ "$el" -le 60 ] || bad="$bad wait=$el"
  [ -z "$(sid_of "$pid" "$SLJ")" ] && [ -z "$(row_of "$pid" "$SLJ" | cut -f6)" ] || bad="$bad not-cleared"
  ok "$bad"
}

# mk_cr <job>: a cheap copy of daily-journal (Haiku only, no skills) with one env: service.
mk_cr() {
  local d="$CR/.claude/agents/$1" f
  mkdir -p "$CR/.claude/agents"
  cp -R "$REPO/skills/job-author/examples/daily-journal" "$d"
  for f in "$d/agent.md" "$d"/*/agent.md "$d/environment.yaml" "$d/memory_store.yaml"; do
    sed -e "s/daily-journal/$1/g" -e 's/claude-\(sonnet\|opus\)-5-5/claude-haiku-5-5/' "$f" > "$f.new" && mv "$f.new" "$f"
  done
  awk 'skip && /^  - / { next } { skip = 0 } /^skills:/ { skip = 1; next }
    /^---$/ { n++; if (n == 2) { print "services:"; print "  - name: e2esvc"; print "    credential: \"env:E2E_SVC_TOKEN\""; print "    hosts: [example.com]" } }
    { print }' "$d/agent.md" > "$d/agent.md.new" && mv "$d/agent.md.new" "$d/agent.md"
  fm_set "$d/agent.md" 'session-budget-usd: 1' 'scribe-cadence: 2msg'
  git -C "$CR" add .claude && git -C "$CR" commit -q -m "add job $1"
}
cred_set() { (cd "$CR" && printf '%s' "$2" | "$REPO/scripts/credential" set "$1" e2esvc) >> "$E2E/$STEP.txt" 2>&1; }
vault_of() { ss_lock_ids "$(pid_of "$CR")" "$1" | jq -r '.vault // empty'; }
vids_of() { ss_session_json "$1" | jq -c '.vault_ids'; }

# E15: job-agent intent 23. One env: service: needs-credential, the reminder, credential set,
# applied, no secret in a file, the vault_ids of the session.
e15() {
  guard 1 || return 0
  local pid o1 o2 s1 s2 secret hits sid bad=''
  rm -rf "$CR"
  mk_repo "$CR"
  mk_cr cr-a
  pid=$(pid_of "$CR")
  o1=$(hook_at "$CR" e2e-cra)
  apply_yes "$CR" cr-a
  s1=$(row_of "$pid" cr-a | cut -f4)
  o2=$(hook_at "$CR" e2e-cra)
  secret="e2e-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  cred_set cr-a "$secret"
  s2=$(row_of "$pid" cr-a | cut -f4)
  hits=$(grep -rl -- "$secret" "$SS_STATE_DIR" "$CR" "$HOME/.claude" "$E2E" "${TMPDIR:-/tmp}/cc-session-scribe-$(id -u)" 2>/dev/null)
  tx_add "$(tx "$CR" e2e-cra)" "$LINE_A"
  hook_at "$CR" e2e-cra >/dev/null
  quiet
  sid=$(track "$pid" cr-a)
  say "ask: $o1" "state after apply: $s1" "reminder: $o2" "state after credential set: $s2" \
    "files with the secret: [$hits]" "vault $(vault_of cr-a), vault_ids of $sid: $(vids_of "$sid")"
  [ "$s1" = needs-credential ] || bad="$bad state1=$s1"
  case "$o2" in *"set cr-a e2esvc"*) ;; *) bad="$bad no-reminder" ;; esac
  [ "$s2" = applied ] || bad="$bad state2=$s2"
  [ -z "$hits" ] || bad="$bad secret-in-file"
  [ "$(vids_of "$sid")" = "[\"$(vault_of cr-a)\"]" ] || bad="$bad vault_ids"
  ok "$bad"
}

# E21: job-agent intent 23. Two jobs of one project declare the same service: two vaults, and
# each session holds only the vault of its own job pair.
e21() {
  guard 1 || return 0
  local pid va vb sa sb bad=''
  pid=$(pid_of "$CR")
  mk_cr cr-b
  hook_at "$CR" e2e-crb >/dev/null
  apply_yes "$CR" cr-b
  cred_set cr-b "e2e-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  tx_add "$(tx "$CR" e2e-crb)" "$LINE_B"
  hook_at "$CR" e2e-crb >/dev/null
  quiet
  sa=$(track "$pid" cr-a) sb=$(track "$pid" cr-b)
  va=$(vault_of cr-a) vb=$(vault_of cr-b)
  say "vaults: a $va, b $vb" "vault_ids: a $(vids_of "$sa"), b $(vids_of "$sb")"
  [ -n "$va" ] && [ -n "$vb" ] && [ "$va" != "$vb" ] || bad="$bad vaults"
  [ "$(vids_of "$sa")" = "[\"$va\"]" ] || bad="$bad vault_ids-a"
  [ "$(vids_of "$sb")" = "[\"$vb\"]" ] || bad="$bad vault_ids-b"
  ok "$bad"
}

# fixtures: compare the key paths of each synthetic fixture with a real reply.
fixtures() {
  local fx rx f r s
  s=$(st dj_sid1)
  ss_session_json "$s" | jq -c '{paths: [paths(scalars) | map(if type == "number" then "[]" else . end) | join(".")] | unique,
    amount_type: (.usage.list_cost.amount | type)}' > "$E2E/raw/retrieve-idle.json"
  jq -sc '{paths: [.[] | paths(scalars) | map(if type == "number" then "[]" else . end) | join(".")] | unique}' \
    "$E2E/raw/files-scope.jsonl.full" > "$E2E/raw/files-scope.json" 2>/dev/null
  for f in session-idle.json:retrieve-idle session-create.json:beta_sessions-create events-send.json:beta_sessions_events-send \
    resource-add.json:beta_sessions_resources-add file-upload.json:files-upload credential-create.json:beta_vaults_credentials-create \
    files-scope-journal.jsonl:files-scope; do
    r=$(ls "$E2E/raw/${f#*:}"*.json 2>/dev/null | head -n 1)
    [ -n "$r" ] || { say "${f%%:*}: no real reply recorded"; continue; }
    fx=$(jq -sc '[.[] | paths(scalars) | map(if type == "number" then "[]" else . end) | join(".")] | unique' "$REPO/tests/fixtures/ant/${f%%:*}")
    rx=$(jq -c '.paths' "$r")
    say "${f%%:*}: fixture-only paths $(jq -nc --argjson a "$fx" --argjson b "$rx" '$a - $b')" \
      "  real-only paths $(jq -nc --argjson a "$fx" --argjson b "$rx" '$b - $a')" "  amount type $(jq -r '.amount_type // "-"' "$r")"
  done
  result "DONE $STEP"
}

# cleanup: archive each test session of this run, remove the schedule entries of the test jobs,
# and list the cloud pieces of the test jobs for the owner. It deletes no piece.
cleanup() {
  local s line
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    [ "$(ss_session_json "$s" 2>/dev/null | jq -r '.archived_at')" = null ] || continue
    ss_ant beta:sessions archive --session-id "$s" --format json >/dev/null && say "archived $s"
  done < <(awk '!seen[$0]++' "$SESSIONS")
  for line in $(ls "$SS_STATE_DIR"/*/jobs 2>/dev/null); do
    awk -F'\t' '{ print $1 }' "$line" | while IFS= read -r j; do
      "$REPO/scripts/schedule" remove "$(basename "$(dirname "$line")")" "$j" >/dev/null 2>&1 && say "schedule removed: $j"
    done
  done
  say "cron entries left: $(crontab -l 2>/dev/null | grep -c cc-session-scribe)"
  # The prefix of the cloud pieces of each test project: the test HOME holds each project.
  pre="cc-session-scribe/$(ss_encode "$(cd "$HOME" && pwd -P)")"
  for k in agents environments memory-stores vaults; do
    ss_ant_list "beta:$k" list | jq -r --arg p "$pre" \
      'select(((.name // .display_name) // "") | startswith($p)) | select(.archived_at == null) | "\(.id) \(.name // .display_name)"' | say
  done
  result "DONE $STEP"
}
