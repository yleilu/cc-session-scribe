#!/usr/bin/env bash
# lib-sync.sh: the sync list, the redaction, the transcript parts, the repository bundles, the
# upload plan and the batches. Sourced by lib.sh. Serves docs/specs/scribe.md -> Sync in,
# Resource lifecycle, Upload safety: the deny list and the redaction.
# The caller of ss_plan_uploads holds the sender lock of the job pair.
# bash 3.2: no associative arrays and no bash 4 array builtins. Each TSV loop reads whole lines and uses cut.

# --- The sync list ---

# ss_cc_dirs <project-root> <merge|separate>: each existing dir under ~/.claude/projects/ of
# the project. Under merge: the main root and each worktree of git worktree list.
ss_cc_dirs() {
  local root="$1" mode="${2:-merge}" d
  {
    printf '%s\n' "$root"
    if [ "$mode" != separate ]; then
      git -C "$root" worktree list --porcelain 2>/dev/null </dev/null | sed -n 's/^worktree //p'
    fi
  } | while IFS= read -r d; do
    d="$HOME/.claude/projects/$(ss_encode "$(_ss_canon "$d")")"
    [ -d "$d" ] && printf '%s\n' "$d"
  done | awk '!seen[$0]++'
}

# _ss_list_emit <path> <relpath>: one sync list line, unless the deny list matches. The kind:
# transcript for a *.jsonl under ~/.claude/projects/ (parts at line boundaries), text for each
# other file there and each other *.jsonl (whole, redacted), file for the rest (whole).
# The caller sets SS_DENY_X (the extra patterns), SS_SYNC_PID and SS_SYNC_JOB.
_ss_list_emit() {
  local k=file
  if ! _ss_plain "$1"; then
    ss_log "$SS_SYNC_PID" "$SS_SYNC_JOB" sync-skip reason=bad-name "path=$1"
    return 0
  fi
  ss_deny_match "$2" ${SS_DENY_X[@]+"${SS_DENY_X[@]}"} && return 0
  case "$1" in
    "$HOME/.claude/projects/"*.jsonl) k=transcript ;;
    "$HOME/.claude/projects/"* | *.jsonl) k=text ;;
  esac
  printf '%s\t%s\n' "$k" "$1"
}

# _ss_list_tree <file-or-dir> [<days>]: each file of the tree, in sorted order. With <days>, a
# file whose modification time is <days> days old or older stays out (find -mtime, on BSD and GNU).
_ss_list_tree() {
  local top="$1" f
  set -- ${2:+-mtime "-$2"}
  if [ -f "$top" ]; then
    _ss_list_emit "$top" "${top##*/}"
    return 0
  fi
  [ -d "$top" ] || return 0
  find "$top" -type f ${1+"$@"} -print0 2>/dev/null | LC_ALL=C sort -z | while IFS= read -r -d '' f; do
    _ss_list_emit "$f" "${f#"$top"/}"
  done
}

# _ss_list_global <project-id> <job>: the transcript files of each session with a dispatch file.
_ss_list_global() {
  local s sid d
  for s in "$SS_STATE_DIR/$1/$2/dispatch"/*; do
    [ -f "$s" ] || continue
    sid=${s##*/}
    for d in "$HOME/.claude/projects"/*; do
      [ -f "$d/$sid.jsonl" ] && _ss_list_emit "$d/$sid.jsonl" "$sid.jsonl"
      [ -d "$d/$sid" ] && _ss_list_tree "$d/$sid"
    done
  done
}

# _ss_history_skip <days> <dirs>: the count of files under the dirs (one for each line) that the
# history-days rule leaves out: the files that are <days> days old or older.
_ss_history_skip() {
  local d n=0 c
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    c=$(find "$d" -type f ! -mtime "-$1" -print0 2>/dev/null | tr -dc '\0' | wc -c | tr -d ' ')
    n=$((n + c))
  done <<< "$2"
  printf '%s\n' "$n"
}

# ss_sync_list <project-id> <job> <project-root> <keys-json>: TSV "<kind>\t<abs-path>", with
# kind bundle, transcript, text or file. Each path once. Exit 1 with no list when the keys do
# not parse (fail closed: a lost deny pattern must never widen the upload). The key history-days
# leaves out each old file of the Claude Code data, and logs the count (docs/specs/scribe.md ->
# Sync in). It never touches the bundle or a sync path.
ss_sync_list() {
  local pid="$1" job="$2" root="$3" keys="$4" wt p extras syncs days dirs
  if ! extras=$(_ss_deny_extras "$keys" 2>/dev/null) ||
    ! syncs=$(printf '%s' "$keys" | jq -r '(.sync // [])[] | strings' 2>/dev/null) ||
    ! wt=$(printf '%s' "$keys" | jq -r '.worktrees // "merge"' 2>/dev/null) ||
    ! days=$(printf '%s' "$keys" | jq -r '
      if has("history-days") | not then ""
      else ."history-days" as $h
        | if ($h | type) == "number" and $h == ($h | floor) and $h > 0 then $h | tostring
          elif ($h | type) == "string" and ($h | test("^[1-9][0-9]*$")) then $h
          else error("history-days") end
      end' 2>/dev/null); then
    ss_log "$pid" "$job" sync-list-failed reason=bad-keys
    return 1
  fi
  SS_SYNC_PID=$pid SS_SYNC_JOB=$job SS_DENY_X=()
  while IFS= read -r p; do [ -n "$p" ] && SS_DENY_X+=("$p"); done <<< "$extras"
  dirs=$(ss_cc_dirs "$root" "$wt")
  [ -z "$days" ] || ss_log "$pid" "$job" sync-history-skip "days=$days" "count=$(_ss_history_skip "$days" "$dirs")"
  {
    git -C "$root" rev-parse --git-dir >/dev/null 2>&1 </dev/null && printf 'bundle\t%s\n' "$root"
    printf '%s\n' "$dirs" | while IFS= read -r p; do [ -n "$p" ] && _ss_list_tree "$p" "$days"; done
    [ "$root" != "$(ss_claude_root)" ] || _ss_list_global "$pid" "$job"
    printf '%s\n' "$syncs" | while IFS= read -r p; do
      [ -n "$p" ] || continue
      case "$p" in
        '~') p=$HOME ;;
        '~/'*) p="$HOME/${p#'~/'}" ;;
        /*) ;;
        *) p="$root/$p" ;;
      esac
      [ "$p" = / ] || p=${p%/}
      [ -e "$p" ] || { ss_log "$pid" "$job" sync-path-missing "path=$p"; continue; }
      _ss_list_tree "$p"
    done
  } | awk -F'\t' '!seen[$2]++'
}

# --- The redaction (a fixed list that the framework keeps) ---
# Two modes for a private key block (PEM, or PGP "... PRIVATE KEY BLOCK"):
#   lines:  the JSONL mode (a transcript and each *.jsonl). A JSONL line holds no raw newline, so
#           a block matches only inside one line. A BEGIN with no END on its line is redacted to
#           the end of that line. The other lines stay unchanged.
#   blocks: the text mode. A block runs from its BEGIN marker to its END marker, on one line or
#           across lines, and becomes one [REDACTED]. A line that lies whole in a block goes.
#           When the next m lines after an open BEGIN hold no END, the BEGIN is a mention: only
#           its line is redacted from the marker on, and the lines after it stay. An open block
#           at the end of the input runs to the end.
# A line of the blocks mode waits in the queue q only while a block is open, so at most m + 1
# lines wait.
_SS_AWK_KEY_LINES='
  BEGIN { BEG = "-----BEGIN [A-Z ]*PRIVATE KEY( BLOCK)?-----"; EN = "-----END [A-Z ]*PRIVATE KEY( BLOCK)?-----" }
  {
    s = $0; out = ""
    while (match(s, BEG)) {
      out = out substr(s, 1, RSTART - 1) "[REDACTED]"; s = substr(s, RSTART + RLENGTH)
      if (match(s, EN)) { s = substr(s, RSTART + RLENGTH); continue }
      s = ""
    }
    print out s
  }'
_SS_AWK_KEY_BLOCKS='
  BEGIN { qh = 0; qt = 0; BEG = "-----BEGIN [A-Z ]*PRIVATE KEY( BLOCK)?-----"; EN = "-----END [A-Z ]*PRIVATE KEY( BLOCK)?-----" }
  function emit(t) { print t }
  function free(i) { delete q[i]; delete skip[i] }
  function scan(k,   s, out) {
    s = q[k]; out = ""
    while (match(s, BEG)) {
      out = out substr(s, 1, RSTART - 1) "[REDACTED]"; s = substr(s, RSTART + RLENGTH)
      if (match(s, EN)) { s = substr(s, RSTART + RLENGTH); continue }
      inb = 1; bs = k; pend = out
      return
    }
    out = out s
    if (!(skip[k] && out == "")) emit(out)
  }
  function drain(eof,   k, i, found) {
    while (1) {
      if (!inb) {
        if (qh >= qt) return
        k = qh; scan(k)
        if (!inb) free(k)
        qh = k + 1
        continue
      }
      found = 0
      for (k = bs + 1; k < qt && k - bs <= m; k++) if (match(q[k], EN)) { found = k; break }
      if (found) {
        emit(pend)
        for (i = bs; i < found; i++) free(i)
        q[found] = substr(q[found], RSTART + RLENGTH); skip[found] = 1
        inb = 0; qh = found
        continue
      }
      if (qt - bs - 1 >= m) { emit(pend); free(bs); inb = 0; qh = bs + 1; continue }
      if (eof) { emit(pend); qh = qt }
      return
    }
  }
  { q[qt++] = $0; drain(0) }
  END { drain(1) }'

# ss_redact [lines|blocks]: stdin to stdout. The default mode is blocks.
ss_redact() {
  if [ "${1:-blocks}" = lines ]; then LC_ALL=C awk "$_SS_AWK_KEY_LINES"
  else LC_ALL=C awk -v m="$SS_KEY_BLOCK_MAX_LINES" "$_SS_AWK_KEY_BLOCKS"; fi | LC_ALL=C sed -E \
    -e 's/sk-ant-[A-Za-z0-9_-]{8,}/[REDACTED]/g' \
    -e 's/github_pat_[A-Za-z0-9_]{20,}/[REDACTED]/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{20,}/[REDACTED]/g' \
    -e 's/AKIA[0-9A-Z]{16}/[REDACTED]/g' \
    -e 's/xox[abprs]-[A-Za-z0-9-]{10,}/[REDACTED]/g'
}

# --- Transcript parts ---

# ss_part_end <file> <offset> [<project-id> <job>]: the end offset of the last complete line
# after the offset. A transcript is JSONL, and its redaction is line-local (lines mode), so no
# key block holds the end. The project ID and the job are not used. Callers keep them.
ss_part_end() {
  local f="$1" off="$2" tmp size end
  tmp=$(mktemp "${TMPDIR:-/tmp}/ss-part.XXXXXX") || return 1
  tail -c +$((off + 1)) "$f" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  size=$(wc -c < "$tmp" | tr -d ' ')
  if [ "$size" = 0 ] || [ -z "$(tail -c 1 "$tmp")" ]; then
    end=$((off + size))
  else
    end=$((off + size - $(tail -n 1 "$tmp" | wc -c)))
  fi
  rm -f "$tmp"
  printf '%s\n' "$end"
}

# --- Repository bundles ---

# ss_bundle_tips <repo>: "tips:<sha>,<sha>,...[,head:<ref>]", the sorted unique tips of the
# branches and tags, then the branch of HEAD when HEAD is on a branch. So a branch switch with no
# new commit changes the tips too.
ss_bundle_tips() {
  local t h
  t=$(git -C "$1" for-each-ref --format='%(objectname)' refs/heads refs/tags </dev/null) || return 1
  h=$(git -C "$1" symbolic-ref -q HEAD 2>/dev/null </dev/null) || h=''
  printf 'tips:%s%s\n' "$(printf '%s\n' "$t" | LC_ALL=C sort -u | paste -s -d, -)" "${h:+,head:$h}"
}

# ss_bundle_make <repo> <last-tips|-> <out>: exit 0 with a bundle, 1 when no commit is new and
# HEAD did not move, 2 when git fails. An old tip that the repo no longer holds is left out of
# --not. Only the branches, the tags and HEAD go in: no stash (it can hold uncommitted files) and
# no remote ref. When the branch of HEAD changed, each old tip that holds the HEAD commit is left
# out of --not, so that the bundle holds HEAD.
ss_bundle_make() {
  local repo="$1" last="$2" out="$3" t lh ch hc='' head=''
  git -C "$repo" rev-parse -q --verify HEAD >/dev/null 2>&1 </dev/null && head=HEAD
  set --
  if [ "$last" != - ]; then
    lh=$(printf '%s\n' "${last#tips:}" | tr ',' '\n' | sed -n 's/^head://p')
    ch=$(git -C "$repo" symbolic-ref -q HEAD 2>/dev/null </dev/null) || ch=''
    [ "$lh" = "$ch" ] || [ -z "$head" ] || hc=$(git -C "$repo" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null </dev/null)
    for t in $(printf '%s\n' "${last#tips:}" | tr ',' ' '); do
      case "$t" in *[!0-9a-f]*) continue ;; esac
      git -C "$repo" cat-file -e "$t" 2>/dev/null </dev/null || continue
      [ -n "$hc" ] && git -C "$repo" merge-base --is-ancestor "$hc" "$t" 2>/dev/null </dev/null && continue
      set -- "$@" "$t"
    done
  fi
  [ -n "$(git -C "$repo" rev-list -n 1 --branches --tags $head ${1+--not "$@"} 2>/dev/null </dev/null)" ] || return 1
  git -C "$repo" bundle create -q "$out" --branches --tags $head ${1+--not "$@"} >/dev/null 2>&1 </dev/null && return 0
  rm -f "$out"
  return 2
}

# --- The upload plan ---

# _ss_plan_bundle <project-id> <job> <repo> <ups>: the bundle line, when the tips changed.
_ss_plan_bundle() {
  local tips last dir out size rc=0
  tips=$(ss_bundle_tips "$3") || return 0
  last=$(awk -F'\t' 'index($4, "tips:") == 1 { h = $4 } END { print h }' "$4")
  [ "$tips" != "$last" ] || return 0
  dir="$SS_STATE_DIR/$1/$2/bundles"
  mkdir -p "$dir" || return 0
  if [ -z "$last" ]; then last=- out="$dir/full-$(ss_now).bundle"; else out="$dir/incr-$(ss_now).bundle"; fi
  ss_bundle_make "$3" "$last" "$out" || rc=$?
  [ "$rc" = 1 ] && return 0
  if [ "$rc" != 0 ]; then
    ss_log "$1" "$2" bundle-failed "repo=$3"
    return 0
  fi
  size=$(wc -c < "$out" | tr -d ' ')
  if [ "$size" -gt "$SS_UPLOAD_MAX" ]; then
    ss_log "$1" "$2" skip-large "path=$out" "size=$size"
    rm -f "$out"
    return 0
  fi
  printf 'bundle\t%s\t%s\t0\t%s\t%s\n' "$out" "$out" "$size" "$tips"
}

# _ss_plan_transcript <project-id> <job> <path> <ups>: the next part, or a new base after a rewrite.
_ss_plan_transcript() {
  local p="$3" cur last lp prefix start=0 up end len
  [ -f "$p" ] || return 0
  cur=$(wc -c < "$p" | tr -d ' ')
  last=$(SS_P="$p." awk -F'\t' '
    BEGIN { p = ENVIRON["SS_P"] }
    index($2, p) == 1 && substr($2, length(p) + 1) ~ /^(r[0-9]+\.)?part-[0-9]+$/ { l = $2 "\t" $3 "\t" $4 }
    END { print l }' "$4")
  prefix=$p
  if [ -n "$last" ]; then
    lp=$(printf '%s\n' "$last" | cut -f1)
    up=$(( ${lp##*.part-} + $(printf '%s\n' "$last" | cut -f2) ))
    if [ "$cur" -lt "$up" ] || [ "$(head -c "$up" "$p" | ss_hash)" != "$(printf '%s\n' "$last" | cut -f3)" ]; then
      ss_log "$1" "$2" rewrite "path=$p"
      prefix="$p.r$(ss_now)"
    else
      prefix=${lp%.part-*}
      start=$up
    fi
  fi
  end=$(ss_part_end "$p" "$start" "$1" "$2") || return 0
  [ "$end" -gt "$start" ] || return 0
  len=$((end - start))
  if [ "$len" -gt "$SS_UPLOAD_MAX" ]; then
    ss_log "$1" "$2" skip-large "path=$p" "size=$len"
    return 0
  fi
  printf 'transcript\t%s\t%s\t%s\t%s\t%s\n' "$p" "$prefix.part-$start" "$start" "$len" \
    "$(head -c "$end" "$p" | ss_hash)"
}

# _ss_plan_file <project-id> <job> <path> <ups> <file|text>: the whole file, when its hash
# changed. The sender redacts a text item.
_ss_plan_file() {
  local p="$3" size h
  [ -f "$p" ] || return 0
  size=$(wc -c < "$p" | tr -d ' ')
  if [ "$size" -gt "$SS_UPLOAD_MAX" ]; then
    ss_log "$1" "$2" skip-large "path=$p" "size=$size"
    return 0
  fi
  h=$(ss_hash < "$p")
  [ "$(SS_P="$p" awk -F'\t' '($2 "") == (ENVIRON["SS_P"] "") { h = $4 } END { print h }' "$4")" != "$h" ] || return 0
  printf '%s\t%s\t%s\t0\t%s\t%s\n' "$5" "$p" "$p" "$size" "$h"
}

# _ss_batch_sort: plan lines in the batch order. The full bundle, the incremental bundle, the
# transcript parts of each file in offset order, then the other files in their order.
_ss_batch_sort() {
  awk -F'\t' -v OFS='\t' '{
    k = 3; t = ""
    if ($1 == "bundle") { b = $3; sub(/.*\//, "", b); k = (b ~ /^full-/) ? 0 : 1 }
    else if ($1 == "transcript") { k = 2; t = $2 }
    print k, t, $4 + 0, NR, $0 }' | LC_ALL=C sort -t "$SS_TAB" -k1,1n -k2,2 -k3,3n -k4,4n | cut -f5-
}

# ss_plan_uploads <project-id> <job> <sid> <sync-list-file>: TSV "<kind>\t<abs-path>\t
# <manifest-path>\t<offset>\t<len>\t<hash>\t<mount-path>" for each new or changed item, in the
# batch order. The change check reads only the up lines of <sid>.
ss_plan_uploads() {
  local pid="$1" job="$2" sid="$3" list="$4" m ups raw line kind p n rc=0
  m=$(ss_manifest "$pid" "$job")
  ups=$(mktemp "${TMPDIR:-/tmp}/ss-ups.XXXXXX") || return 1
  raw=$(mktemp "${TMPDIR:-/tmp}/ss-plan.XXXXXX") || { rm -f "$ups"; return 1; }
  [ ! -f "$m" ] || SS_SID="$sid" awk -F'\t' '$1 == "up" && ($8 "") == (ENVIRON["SS_SID"] "")' "$m" > "$ups"
  # fd 3 keeps the loop input away from each command in the loop.
  while IFS= read -r line <&3; do
    kind=$(printf '%s\n' "$line" | cut -f1)
    p=$(printf '%s\n' "$line" | cut -f2)
    case "$kind" in
      bundle) _ss_plan_bundle "$pid" "$job" "$p" "$ups" ;;
      transcript) _ss_plan_transcript "$pid" "$job" "$p" "$ups" ;;
      file | text) _ss_plan_file "$pid" "$job" "$p" "$ups" "$kind" ;;
    esac
  done 3< "$list" > "$raw" || rc=1
  n=$(wc -l < "$ups" | tr -d ' ')
  _ss_batch_sort < "$raw" | awk -F'\t' -v OFS='\t' -v n="$n" -v h="$HOME/" '{
    r = $3
    if (index(r, h) == 1) r = substr(r, length(h) + 1); else sub(/^\/+/, "", r)
    print $0, "/s" (n + NR) "/" $1 "/" r }'
  rm -f "$ups" "$raw"
  return "$rc"
}

# ss_batch <plan-file> <free-slots>: the first items that fit, in the batch order. Exit 3 when
# items stay.
ss_batch() {
  local free="$2" total
  case "$free" in '' | *[!0-9]*) free=0 ;; esac
  total=$(wc -l < "$1" | tr -d ' ')
  _ss_batch_sort < "$1" | awk -v n="$free" 'NR <= n'
  [ "$total" -le "$free" ] || return 3
}

# --- The dispatch files (scribe -> The `dispatch` files, dream -> The flush) ---
# The caller holds the sender lock of the job pair.

# ss_uploaded_end <manifest> <transcript>: the offset plus the size of the last part of the
# transcript in the manifest, or 0.
ss_uploaded_end() {
  [ -f "$1" ] || { echo 0; return 0; }
  SS_P="$2." awk -F'\t' '
    BEGIN { p = ENVIRON["SS_P"]; u = 0 }
    $1 == "up" && index($2, p) == 1 && substr($2, length(p) + 1) ~ /^(r[0-9]+\.)?part-[0-9]+$/ {
      o = $2; sub(/.*\.part-/, "", o); u = o + $3 }
    END { printf "%d\n", u }' "$1"
}

# _ss_dispatch_transcript <dispatch-file>: the first transcript of the Claude Code session of the
# file, under ~/.claude/projects/. Exit 1 when none exists.
_ss_dispatch_transcript() {
  local t
  for t in "$HOME/.claude/projects"/*/"${1##*/}.jsonl"; do
    [ -f "$t" ] && { printf '%s\n' "$t"; return 0; }
  done
  return 1
}

# ss_dispatch_cleanup <project-id> <job>: remove the dispatch file of each ended session (D8)
# whose transcript the manifest covers up to its last complete line, and of each session with no
# transcript left. Keep each other dispatch file.
ss_dispatch_cleanup() {
  local d="$SS_STATE_DIR/$1/$2/dispatch" m f t end
  [ -d "$d" ] || return 0
  m=$(ss_manifest "$1" "$2")
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    if ! t=$(_ss_dispatch_transcript "$f"); then
      # No transcript is left, so nothing is left to sync.
      rm -f "$f"
      ss_log "$1" "$2" dispatch-removed "cc-session=${f##*/}" reason=no-transcript
      continue
    fi
    [ -n "$(find "$t" -mmin +$((SS_DISPATCH_IDLE_SECS / 60)) 2>/dev/null)" ] || continue
    end=$(ss_part_end "$t" 0 "$1" "$2") || continue
    if [ "$(ss_uploaded_end "$m" "$t")" -ge "$end" ]; then
      rm -f "$f"
      ss_log "$1" "$2" dispatch-removed "cc-session=${f##*/}"
    fi
  done
}

# ss_dispatch_unread_past <project-id> <job>: exit 0 when a dispatch file of the job pair holds
# unread messages in lines past the uploaded end of its transcript: lines that no upload carried.
ss_dispatch_unread_past() {
  local d="$SS_STATE_DIR/$1/$2/dispatch" m f t l b u
  [ -d "$d" ] || return 1
  m=$(ss_manifest "$1" "$2")
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    read -r l b u < "$f" || continue
    [[ ${b:-} =~ ^[0-9]+$ ]] && [[ ${u:-} =~ ^[0-9]+$ ]] && [ "$u" -gt 0 ] || continue
    t=$(_ss_dispatch_transcript "$f") || continue
    [ "$b" -le "$(ss_uploaded_end "$m" "$t")" ] || return 0
  done
  return 1
}

# ss_flush_due <project-id> <job> <lead-keys-json> <batch-file>: exit 0 when a dream send must
# flush (dream -> The flush). The job has a scribe cadence that is not off, the batch has an item,
# and the batch holds a transcript part, or a dispatch file holds unread messages that no upload
# carried. The manifest has no line of this send yet.
ss_flush_due() {
  local c
  c=$(ss_cadence_parse "$(printf '%s' "$3" | jq -r '."scribe-cadence" // "" | tostring')") || c=''
  [ "$c" != off ] && [ -s "$4" ] || return 1
  awk -F'\t' '$1 == "transcript" { f = 1 } END { exit !f }' "$4" && return 0
  ss_dispatch_unread_past "$1" "$2"
}

# ss_dispatch_reset <project-id> <job>: each dispatch file of the job pair gets the line count and
# the byte count of the uploaded end of its transcript, and unread 0. The hook counts each line
# after that end again, so a line that no upload carried stays unread. Prints the file count.
ss_dispatch_reset() {
  local d="$SS_STATE_DIR/$1/$2/dispatch" m f t u n=0
  m=$(ss_manifest "$1" "$2")
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    t=$(_ss_dispatch_transcript "$f") || continue
    u=$(ss_uploaded_end "$m" "$t")
    printf '%s %s 0\n' "$(head -c "$u" "$t" | wc -l | tr -d ' ')" "$u" | ss_atomic_write "$f" \
      || ss_log "$1" "$2" dispatch-write-failed "cc-session=${f##*/}"
    n=$((n + 1))
  done
  printf '%s\n' "$n"
}
