#!/usr/bin/env bash
# Record the Managed Agents API response shapes with free calls (list and retrieve only).
# Run on the test VM, with the API key on the first line of stdin through the spike
# wrapper. See tests/fixtures/README.md. No create, update, delete, archive or send call.
#   security find-generic-password ... -w \
#     | ssh "$SS_VM" '~/spike/k.sh bash ~/vmtest/record-fixtures.sh ~/vmtest/<spike-note>.md'
# The script reads the object IDs from the spike note at run time. No committed file holds one.
# Raw output stays in $RAW. Only sanitize.sh output goes to $OUT.
set -eu
set -o pipefail

note="${1:?usage: record-fixtures.sh <spike-note>}"
base="${SS_VMTEST_DIR:-$HOME/vmtest}"
RAW="$base/raw"
OUT="$base/out"
ANT="${ANT:-$HOME/.local/bin/ant}"
SPIKE_JOB="${SS_SPIKE_JOB:-$HOME/spike/job}"
SPIKE_LOCK="${SS_SPIKE_LOCK:-$HOME/spike/state/job-lock.json}"
SCOPE='cc-session-scribe-spike/'

[ -n "${ANTHROPIC_API_KEY:-}" ] || { echo 'record-fixtures.sh: no ANTHROPIC_API_KEY in the environment' >&2; exit 2; }
[ -f "$note" ] || { echo "record-fixtures.sh: no spike note $note" >&2; exit 2; }

# id_of <first-column label> <prefix>: the ID in column 2 of a table row of the note.
id_of() {
  local v
  v=$(awk -F'|' -v k="$1" '{ a = $2; gsub(/^ +| +$/, "", a); if (a == k) { b = $3; gsub(/[ `]/, "", b); print b; exit } }' "$note")
  case "$v" in
    "$2"_*) printf '%s\n' "$v" ;;
    *) echo "record-fixtures.sh: no $2 ID for $1 in the note" >&2; return 1 ;;
  esac
}

S2=$(id_of S2 sesn)
S3=$(id_of S3 sesn)
STORE=$(id_of 'Memory store' memstore)

umask 077
rm -rf "$RAW" "$OUT"
mkdir -p "$RAW" "$OUT"

# --max-items 3 keeps one page: the CLI follows next_page by itself and would write all 500 rows.
# Keep only the objects of the spike scope.
scope_filter() {
  jq -c --arg s "$SCOPE" 'select(((.name // .display_name // "") | startswith($s)))'
}

"$ANT" beta:sessions retrieve --session-id "$S2" --format json > "$RAW/session-s2.json"
"$ANT" beta:sessions:events list --session-id "$S2" --format jsonl > "$RAW/events-s2.jsonl"
"$ANT" beta:sessions:threads list --session-id "$S2" --format jsonl > "$RAW/threads-s2.jsonl"
"$ANT" beta:files list --scope-id "$S2" --beta managed-agents-2026-04-01 --format jsonl > "$RAW/files-scope-s2.jsonl"
"$ANT" beta:sessions:resources list --session-id "$S3" --limit 3 --max-items 3 --format jsonl > "$RAW/resources-s3-page.jsonl"
"$ANT" beta:memory-stores:memories list --memory-store-id "$STORE" --path-prefix / --format jsonl > "$RAW/memories.jsonl"

"$ANT" beta:agents list --max-items -1 --format jsonl | scope_filter > "$RAW/agents.jsonl"
"$ANT" beta:environments list --max-items -1 --format jsonl | scope_filter > "$RAW/environments.jsonl"
"$ANT" beta:memory-stores list --max-items -1 --format jsonl | scope_filter > "$RAW/memory-stores.jsonl"
"$ANT" beta:vaults list --max-items -1 --format jsonl | scope_filter > "$RAW/vaults.jsonl"

( cd "$SPIKE_JOB" && "$ANT" apply --dry-run -v --lock-file "$SPIKE_LOCK" \
    ./agent.md ./environment.yaml ./memory_store.yaml ) > "$RAW/apply-dry-run-unchanged.txt" 2>&1

bash "$(dirname "$0")/sanitize.sh" "$RAW" "$OUT"
echo "record-fixtures.sh: wrote $(ls "$OUT" | wc -l | tr -d ' ') fixtures to $OUT"
