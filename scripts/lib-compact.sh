#!/usr/bin/env bash
# lib-compact.sh: the thread list and the handoff message of the compaction step. Sourced by
# lib.sh. Serves docs/specs/dream.md -> Compaction, steps 1 to 3 and The handoff message. The
# waiter runs the other steps. bash 3.2: no associative arrays and no bash 4 array builtins.

# ss_compact_plan <sid> <compact-json>: the threads of the compaction step, one line for each
# thread: "<name>\t<thread-id>\t<size|->". The name of the primary thread is lead. A helper thread
# has the last "/" part of its agent name. An archived thread does not count. A name with no valid
# threshold (a positive integer) has no size. When the lead is at or above its threshold, the list
# holds the lead and each helper thread that is not archived. Else it holds each helper thread at
# or above its threshold. Empty when no thread is at or above its threshold. Exit 1 on an ant error.
ss_compact_plan() {
  local sid="$1" compact="$2" rows live name tid thr size all='' over='' lead=0
  rows=$(ss_ant_list beta:sessions:threads list --session-id "$sid") || return 1
  live=$(printf '%s\n' "$rows" | jq -r 'select(type == "object" and .archived_at == null and (.id | type) == "string")
    | [(if .parent_thread_id == null then "lead" else ((.agent.name // "") | split("/") | last) end), .id] | @tsv') || return 1
  while IFS="$SS_TAB" read -r name tid; do
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] && [[ "$tid" =~ ^[A-Za-z0-9_-]+$ ]] || continue
    thr=$(printf '%s' "$compact" | jq -r --arg n "$name" '.[$n] // empty | tostring') || thr=''
    size=-
    if [[ "$thr" =~ ^[1-9][0-9]*$ ]]; then
      size=$(ss_thread_size "$sid" "$tid") || return 1
      if [ "$size" -ge "$thr" ]; then
        over="$over$name$SS_TAB$tid$SS_TAB$size$SS_NL"
        [ "$name" != lead ] || lead=1
      fi
    fi
    all="$all$name$SS_TAB$tid$SS_TAB$size$SS_NL"
  done <<< "$live"
  if [ "$lead" = 1 ]; then
    # The lead first, then each helper thread.
    printf '%s' "$all" | awk -F'\t' '$1 == "lead"'
    printf '%s' "$all" | awk -F'\t' '$1 != "lead"'
  else
    printf '%s' "$over"
  fi
}

# ss_handoff_message: the text of a handoff message for the plan lines on stdin (dream -> The
# handoff message). The header holds each name one time. The message holds no upload.
ss_handoff_message() {
  local names
  names=$(cut -f1 | awk 'NF && !seen[$0]++' | awk '{ printf "%s%s", (NR > 1 ? ", " : ""), $0 }')
  printf 'phase: handoff\n'
  printf 'date: %s\ntime: %s\n' "$(ss_date)" "$(ss_hhmm)"
  printf 'utc-offset: %s\n' "$(ss_utc_offset)"
  printf 'threads: [%s]\n\n' "$names"
  echo 'Each thread in the threads list writes its handoff note now.'
  echo 'After this turn, the framework starts each thread in the list again with an empty context.'
}
