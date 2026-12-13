#!/usr/bin/env bash
# tests/vm/spend-guard.sh <budget-usd>: the spend guard of the paid VM checks (Task 25).
# It sums usage.list_cost of each test session in the sessions file (one session ID for each
# line, outside the repository), and exits 1 when the rest of the test budget is smaller than
# <budget-usd>. The rest is the cap, minus the spend before Task 25, minus the sum.
# It needs ANTHROPIC_API_KEY and ANTHROPIC_WORKSPACE_ID in the environment. It reads only:
# each call is "ant beta:sessions retrieve".
# A session that the API no longer finds counts with its last known cost, from the cost file
# (<sessions>.cost, one "<session-id> <cents>" line for each session). A gone session with no
# known cost makes the spend unknown.
# Output: one line "spent=<usd> rest=<usd> sessions=<n>". Exit 0 when the budget fits, 1 when
# it does not fit, 2 on a usage error or a failed retrieve (the spend is then unknown).
set -u

[ "$#" = 1 ] && [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]] || {
  echo 'usage: spend-guard.sh <budget-usd>' >&2
  exit 2
}
REAL_HOME=$(getent passwd "$(id -un)" | cut -d: -f6)
SESSIONS="${E2E_SESSIONS:-$REAL_HOME/vmtest/sessions}"
# The test budget is $20. The guard stops at $15, a margin under $20 (the order of the owner).
CAP_USD="${E2E_CAP_USD:-15}"
# The spike spent $0.29 of the test budget before Task 25.
BEFORE_USD="${E2E_BEFORE_USD:-0.29}"

COSTS="$SESSIONS.cost"
sum=0 n=0
if [ -f "$SESSIONS" ]; then
  while IFS= read -r sid <&3; do
    [ -n "$sid" ] || continue
    if out=$(ant beta:sessions retrieve --session-id "$sid" --format json </dev/null 2>&1); then
      c=$(printf '%s' "$out" | jq -er '.usage.list_cost.amount | tonumber') || {
        echo "spend-guard: no usage.list_cost.amount for $sid" >&2
        exit 2
      }
      { [ ! -f "$COSTS" ] || awk -v s="$sid" '$1 != s' "$COSTS"; printf '%s %s\n' "$sid" "$c"; } > "$COSTS.new" &&
        mv "$COSTS.new" "$COSTS"
    else
      case "$out" in
        *not_found*)
          c=$( [ ! -f "$COSTS" ] || awk -v s="$sid" '$1 == s { c = $2 } END { if (c != "") print c }' "$COSTS")
          [ -n "$c" ] || { echo "spend-guard: $sid is gone and has no known cost" >&2; exit 2; } ;;
        *) echo "spend-guard: retrieve of $sid failed" >&2; exit 2 ;;
      esac
    fi
    sum=$(awk -v a="$sum" -v b="$c" 'BEGIN { printf "%.4f", a + b }')
    n=$((n + 1))
  done 3< <(awk '!seen[$0]++' "$SESSIONS")
fi
# list_cost is in cents.
awk -v s="$sum" -v cap="$CAP_USD" -v b4="$BEFORE_USD" -v need="$1" -v n="$n" 'BEGIN {
  spent = s / 100; rest = cap - b4 - spent
  printf "spent=%.2f rest=%.2f sessions=%d\n", spent, rest, n
  exit (rest < need) }'
