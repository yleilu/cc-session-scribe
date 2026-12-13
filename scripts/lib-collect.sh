#!/usr/bin/env bash
# lib-collect.sh: the manifest, the collect, the copy and git write-back, the notice and the
# release of uploads. Sourced by lib.sh. Serves docs/specs/dream.md -> Collect, Write-back,
# Write-back errors, and docs/specs/scribe.md -> Resource lifecycle.
# The caller of each manifest write and of ss_collect holds the sender lock of the job pair.
# bash 3.2: no associative arrays and no bash 4 array builtins.

SS_FILES_BETA=managed-agents-2026-04-01

# --- Manifest: TSV direction path size hash file-id copy-id resource-id session-id state mount ---
# The state of an up line: attached, released or orphan (a resource of a failed send, with no
# path). The state of a down line: "-" (written back), failed (one failed download) or skipped.
# mount is the mount path of an up line below /mnt/session/uploads.
ss_manifest() {
  printf '%s/%s/%s/manifest\n' "$SS_STATE_DIR" "$1" "$2"
}

# ss_manifest_add <project-id> <job> <dir> <path> <size> <hash> <file-id> <copy-id>
#   <resource-id> <session-id> <state> [<mount>]: append one line. An empty field is "-".
ss_manifest_add() {
  local pid="$1" job="$2" line='' f
  shift 2
  [ "$#" != 9 ] || set -- "$@" -
  if [ "$#" != 10 ] || ! _ss_name_ok "$pid" || ! _ss_name_ok "$job"; then
    ss_log - - manifest-add-refused reason=bad-argument
    return 1
  fi
  for f in "$@"; do
    [ -n "$f" ] || f=-
    if ! _ss_plain "$f"; then
      ss_log "$pid" "$job" manifest-add-refused reason=control-char
      return 1
    fi
    line="${line:+$line$SS_TAB}$f"
  done
  SS_LINE="$line" ss_tsv_update "$(ss_manifest "$pid" "$job")" - 0 \
    awk '{ print } END { print ENVIRON["SS_LINE"] }'
}

# ss_manifest_set_state <project-id> <job> <resource-id> <state>: the state of the up line of
# the resource. Exit 1 when no such line.
ss_manifest_set_state() {
  _ss_name_ok "$1" && _ss_name_ok "$2" && _ss_plain "$3" && _ss_plain "$4" || return 1
  SS_R="$3" SS_S="$4" ss_tsv_update "$(ss_manifest "$1" "$2")" - 0 awk '
    BEGIN { FS = OFS = "\t" }
    $1 == "up" && ($7 "") == (ENVIRON["SS_R"] "") { $9 = ENVIRON["SS_S"]; f = 1 }
    { print }
    END { exit !f }'
}

# _ss_attached <project-id> <job> <sid>: "<resource-id>\t<copy-id>" of each attached or orphan
# upload. Each one holds a slot of the session until a release.
_ss_attached() {
  local m
  m=$(ss_manifest "$1" "$2")
  [ -f "$m" ] || return 0
  SS_SID="$3" awk -F'\t' '$1 == "up" && ($8 "") == (ENVIRON["SS_SID"] "") && ($9 == "attached" || $9 == "orphan") { print $7 "\t" $6 }' "$m"
}

# ss_attached_mounts <project-id> <job> <sid>: the mount path of each attached upload of the
# session, in manifest order. A resend after a failed turn lists them again (scribe intent 11).
ss_attached_mounts() {
  local m
  m=$(ss_manifest "$1" "$2")
  [ -f "$m" ] || return 0
  SS_SID="$3" awk -F'\t' '$1 == "up" && ($8 "") == (ENVIRON["SS_SID"] "") && $9 == "attached" && $10 != "" && $10 != "-" { print $10 }' "$m"
}

# --- Write-back helpers ---
# _ss_replace_all <text> <token> <value>: each token replaced. No pattern rules apply.
_ss_replace_all() {
  local s="$1" t="$2" v="$3" out=''
  while :; do
    case "$s" in *"$t"*) ;; *) break ;; esac
    out="$out${s%%"$t"*}$v"
    s=${s#*"$t"}
  done
  printf '%s\n' "$out$s"
}

# ss_wb_expand <path> <project-root> <project-id>: a leading ~, <project-root>, <project-id>.
ss_wb_expand() {
  local p="$1"
  case "$p" in
    '~') p=$HOME ;;
    '~/'*) p="$HOME/${p#'~/'}" ;;
  esac
  p=$(_ss_replace_all "$p" '<project-root>' "$2")
  _ss_replace_all "$p" '<project-id>' "$3"
}

# ss_wb_entry <filename> <write-back-json>: "<index>\t<name>" of the first entry whose from is
# the part of the filename before the first "--". Exit 1 when no entry matches.
ss_wb_entry() {
  local from name idx
  case "$1" in *--*) ;; *) return 1 ;; esac
  from=${1%%--*}
  name=${1#*--}
  [ -n "$from" ] && [ -n "$name" ] || return 1
  idx=$(printf '%s' "$2" | jq -er --arg f "$from" \
    '[to_entries[] | select((.value.from // "") == $f) | .key][0] // empty') || return 1
  printf '%s\t%s\n' "$idx" "$name"
}

# ss_wb_dotdot <to>: exit 0 when the to path has a ".." part. The framework refuses such a
# target, because a ".." part can climb out of each check of the target.
ss_wb_dotdot() {
  case "/$1/" in */../*) return 0 ;; esac
  return 1
}

# ss_wb_state_target <to-dir> [<name>]: exit 0 when a write-back to the dir would write into the
# framework state: the state dir itself, a dir less than three levels below it (the project dir
# and the job dir hold the manifest, the notice and the dispatch files), a path with a part that
# the framework uses, or a file name that the framework uses. A dir that does not resolve counts.
SS_STATE_RESERVED='manifest notice dispatch claude-lock.json jobs ledger log locks config export bundles'
ss_wb_state_target() {
  local to st
  st=$(_ss_canon_any "$SS_STATE_DIR") || return 0
  to=$(_ss_canon_any "$1") || return 0
  case "$to/" in "$st"/*) ;; *) return 1 ;; esac
  printf '%s\n' "${to#"$st"}" | SS_R="$SS_STATE_RESERVED" SS_N="${2:-}" awk -F/ '
    BEGIN { n = split(ENVIRON["SS_R"], a, " "); for (i = 1; i <= n; i++) r[a[i]] = 1 }
    { if (NF < 4) bad = 1; for (i = 2; i <= NF; i++) if ($i in r) bad = 1 }
    END { nm = ENVIRON["SS_N"]; if (nm == "manifest" || nm == "notice" || nm == "dispatch") bad = 1; exit !bad }'
}

# ss_wb_copy <file> <to-dir> <name>: a temporary file in <to-dir>, then a rename.
# Exit 1 on an error, with no file left.
ss_wb_copy() {
  local file="$1" dir="$2" name="$3"
  _ss_name_ok "$name" || return 1
  case "$name" in . | ..) return 1 ;; esac
  [ -f "$file" ] || return 1
  mkdir -p "$dir" 2>/dev/null || return 1
  # A directory at the target would take the file inside it.
  [ ! -d "$dir/$name" ] || return 1
  ss_atomic_write "$dir/$name" < "$file"
}

# ss_notice <project-id> <job> <text>: one notice line (D11). The next Stop hook shows it.
ss_notice() {
  local text dir
  text=$(printf '%s' "$3" | tr '\t\n' '  ')
  dir="$SS_STATE_DIR/$1/$2"
  mkdir -p "$dir" 2>/dev/null || return 0
  printf '%s %s\n' "$(ss_epoch_fmt "$(ss_now)" '%Y-%m-%dT%H:%M:%S%z')" "$text" >> "$dir/notice" 2>/dev/null || true
}

# ss_wb_error <project-id> <job> <text>: one ERROR log line and one notice line (D11).
ss_wb_error() {
  ss_log "$1" "$2" ERROR "$(printf '%s' "$3" | tr '\t\n' '  ')"
  ss_notice "$1" "$2" "$3"
}

# --- Git write-back (dream -> Write-back) ---
# _ss_wb_git_fail <reason> <to> <ref>: log the reason, print it, exit 1.
_ss_wb_git_fail() {
  ss_log - - wb-git-error "reason=$1" "ref=$3" "to=$2"
  printf '%s\n' "$1"
  return 1
}

# _ss_under <path> <roots>: exit 0 when the canonical path is a root or under one.
_ss_under() {
  local root c
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    c=$(_ss_canon "$root")
    [ "$c" = / ] && return 0
    case "$1/" in "$c"/*) return 0 ;; esac
  done <<< "$2"
  return 1
}

# ss_wb_git <bundle> <to-repo> <ref> <allow-merge 0|1> <sync-roots>: exit 0 when <ref> got the
# commits of the bundle. Exit 1 on each error, with the reason on stdout and in the log.
# Never a "+" refspec, never a forced ref, never an update-ref without the old value.
ss_wb_git() {
  local bundle="$1" to="$2" ref="$3" allow="$4" roots="$5" heads src bsha old tmp new rc
  [ -n "$ref" ] && git check-ref-format "refs/heads/$ref" 2>/dev/null \
    || { _ss_wb_git_fail "bad ref" "$to" "$ref"; return 1; }
  [ "$(git -C "$to" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] \
    || { _ss_wb_git_fail "target missing" "$to" "$ref"; return 1; }
  to=$(_ss_canon "$to")
  [ "$(_ss_canon "$(git -C "$to" rev-parse --show-toplevel 2>/dev/null)")" = "$to" ] \
    || { _ss_wb_git_fail "target is not a repository root" "$to" "$ref"; return 1; }
  _ss_under "$to" "$roots" || { _ss_wb_git_fail "target not in sync input" "$to" "$ref"; return 1; }

  heads=$(git -C "$to" bundle list-heads "$bundle" 2>/dev/null) \
    || { _ss_wb_git_fail "bundle unreadable" "$to" "$ref"; return 1; }
  heads=$(printf '%s\n' "$heads" | awk '$2 ~ /^refs\/heads\// { print $1 " " $2 }')
  src=$(printf '%s\n' "$heads" | awk -v r="refs/heads/$ref" '$2 == r { print $2; exit }')
  if [ -z "$src" ]; then
    [ "$(printf '%s\n' "$heads" | grep -c .)" = 1 ] \
      || { _ss_wb_git_fail "bundle branch ambiguous" "$to" "$ref"; return 1; }
    src=$(printf '%s\n' "$heads" | awk '{ print $2 }')
  fi
  bsha=$(printf '%s\n' "$heads" | awk -v s="$src" '$2 == s { print $1; exit }')

  git -C "$to" worktree list --porcelain 2>/dev/null | grep -Fxq "branch refs/heads/$ref" \
    && { _ss_wb_git_fail "ref checked out" "$to" "$ref"; return 1; }
  old=$(git -C "$to" rev-parse -q --verify "refs/heads/$ref" 2>/dev/null) || old=''

  git -C "$to" fetch -q "$bundle" "$src:refs/heads/$ref" >/dev/null 2>&1 && return 0

  # The fetch failed. A refused update keeps the objects of the bundle, so the ancestry check
  # tells a non-fast-forward from a different failure.
  if [ -z "$old" ] || ! git -C "$to" cat-file -e "$bsha^{commit}" 2>/dev/null; then
    _ss_wb_git_fail "fetch failed" "$to" "$ref"
    return 1
  fi
  # The ref already holds each commit of the bundle.
  git -C "$to" merge-base --is-ancestor "$bsha" "$old" 2>/dev/null && return 0
  if git -C "$to" merge-base --is-ancestor "$old" "$bsha" 2>/dev/null; then
    _ss_wb_git_fail "fetch failed" "$to" "$ref"
    return 1
  fi
  [ "$allow" = 1 ] || { _ss_wb_git_fail "not a fast-forward" "$to" "$ref"; return 1; }

  # allow: [merge]. Merge in a temporary worktree, never in the working tree of the user.
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ss-wb-merge.XXXXXX") \
    || { _ss_wb_git_fail "merge failed" "$to" "$ref"; return 1; }
  rc=0
  if ! git -C "$to" worktree add -q --detach "$tmp" "$old" >/dev/null 2>&1; then
    rc="merge failed"
  elif ! git -C "$tmp" fetch -q "$bundle" "$src" >/dev/null 2>&1; then
    rc="fetch failed"
  elif ! git -C "$tmp" merge --no-edit -q FETCH_HEAD >/dev/null 2>&1; then
    if git -C "$tmp" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then rc="merge conflict"
    else rc="merge failed"; fi
    git -C "$tmp" merge --abort >/dev/null 2>&1 || true
  elif ! new=$(git -C "$tmp" rev-parse HEAD 2>/dev/null) \
    || ! git -C "$to" update-ref "refs/heads/$ref" "$new" "$old" >/dev/null 2>&1; then
    rc="ref changed"
  fi
  git -C "$to" worktree remove --force "$tmp" >/dev/null 2>&1 || true
  rm -rf "$tmp"
  git -C "$to" worktree prune >/dev/null 2>&1 || true
  [ "$rc" = 0 ] && return 0
  _ss_wb_git_fail "$rc" "$to" "$ref"
}

# --- Release (scribe -> Resource lifecycle) ---
# ss_resource_delete <sid> <resource-id> <copy-id>: the resource delete. For an archived
# session, which refuses it, the files delete of the session copy. A resource or a copy that
# the API reports as not found is gone already, so it counts as released.
ss_resource_delete() {
  local out rc=0
  out=$(ss_ant beta:sessions:resources delete --session-id "$1" --resource-id "$2" --format json 2>&1) || rc=$?
  [ "$rc" = 0 ] && return 0
  case "$out" in
    *not_found*) return 0 ;;
    *archived*) ;;
    *) return 1 ;;
  esac
  case "$3" in '' | -) return 1 ;; esac
  rc=0
  out=$(ss_ant files delete --file-id "$3" --format json 2>&1) || rc=$?
  [ "$rc" = 0 ] && return 0
  case "$out" in *not_found*) return 0 ;; esac
  return 1
}

# _ss_release <project-id> <job> <sid>: delete each attached upload of the session.
# Prints the count of freed slots. Exit 1 when one delete failed.
_ss_release() {
  local rows line rid copy n=0 rc=0
  rows=$(_ss_attached "$1" "$2" "$3")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    rid=$(printf '%s\n' "$line" | cut -f1)
    copy=$(printf '%s\n' "$line" | cut -f2)
    if ss_resource_delete "$3" "$rid" "$copy" && ss_manifest_set_state "$1" "$2" "$rid" released; then
      n=$((n + 1))
    else
      ss_log "$1" "$2" release-failed "resource=$rid"
      rc=1
    fi
  done <<< "$rows"
  printf '%s\n' "$n"
  return "$rc"
}

# ss_release_turn <project-id> <job> <sid>: Collect steps 5.5 and 5.6. Release only when the
# session is idle, each user.message is processed and the last turn did not fail.
ss_release_turn() {
  local json status ev rc=0
  if [ -z "$(_ss_attached "$1" "$2" "$3")" ]; then echo 0; return 0; fi
  json=$(ss_session_json "$3") || { echo 0; return 1; }
  status=$(ss_session_status "$json")
  if [ "$status" != idle ]; then echo 0; return 0; fi
  ev=$(mktemp "${TMPDIR:-/tmp}/ss-events.XXXXXX") || { echo 0; return 1; }
  if ! ss_events "$3" > "$ev"; then
    rm -f "$ev"
    echo 0
    return 1
  fi
  if ! ss_all_processed "$ev" || ss_last_turn_failed "$ev" "$status"; then
    rm -f "$ev"
    ss_log "$1" "$2" release-skipped "session=$3"
    echo 0
    return 0
  fi
  rm -f "$ev"
  _ss_release "$1" "$2" "$3" || rc=1
  return "$rc"
}

# ss_release_orphans <project-id> <job> <sid>: delete each orphan upload of a session other than
# <sid>. A send that could not write a new session-id leaves orphan rows of a session that the
# jobs row never holds, so no release and no rotation of that session reaches them. The
# successful send of the job pair deletes them. It never archives that session.
ss_release_orphans() {
  local m rows line osid rid copy
  m=$(ss_manifest "$1" "$2")
  [ -f "$m" ] || return 0
  rows=$(SS_SID="$3" awk -F'\t' -v OFS='\t' '$1 == "up" && $9 == "orphan" && ($8 "") != (ENVIRON["SS_SID"] "") { print $8, $7, $6 }' "$m")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    osid=$(printf '%s\n' "$line" | cut -f1)
    rid=$(printf '%s\n' "$line" | cut -f2)
    copy=$(printf '%s\n' "$line" | cut -f3)
    if ss_resource_delete "$osid" "$rid" "$copy" && ss_manifest_set_state "$1" "$2" "$rid" released; then
      ss_log "$1" "$2" orphan-released "session=$osid" "resource=$rid"
    else
      ss_log "$1" "$2" release-failed "resource=$rid"
    fi
  done <<< "$rows"
}

# ss_release_all <project-id> <job> <sid>: delete each attached upload of the session, with no
# turn check (the rotation step). Prints the count. Exit 1 when one delete failed.
ss_release_all() {
  _ss_release "$1" "$2" "$3"
}

# --- Collect (dream -> Collect step 5) ---
# _ss_collect_cost <project-id> <job> <sid>: steps 5.1. The ledger gets the growth since
# last-cost, only while session-id of the jobs row is the session.
_ss_collect_cost() {
  local row json cost last growth
  row=$(ss_jobs_get "$1" "$2") || return 0
  [ "$(printf '%s\n' "$row" | cut -f5)" = "$3" ] || return 0
  json=$(ss_session_json "$3") || return 1
  cost=$(ss_cost_cents "$json") || return 1
  last=$(printf '%s\n' "$row" | cut -f6)
  [[ "$last" =~ ^[0-9]+$ ]] || last=0
  growth=$((cost - last))
  if [ "$growth" -gt 0 ]; then
    ss_ledger_add "$(ss_month)" "$1" "$2" "$growth" || return 1
  fi
  ss_jobs_set "$1" "$2" "last-cost=$cost"
}

# _ss_collect_list <sid>: the downloadable outputs, "<file-id>\t<size>\t<filename>", oldest
# first (D10). Retries when the list holds no output, because the list can lag.
_ss_collect_list() {
  local rows out tries=0
  while :; do
    rows=$(ss_ant_list beta:files list --scope-id "$1" --beta "$SS_FILES_BETA") || return 1
    out=$(printf '%s\n' "$rows" | jq -sr '
      map(select(.downloadable == true)) | sort_by(.created_at) | .[]
      | [.id, (.size_bytes | tostring), .filename] | @tsv') || return 1
    [ -z "$out" ] || break
    [ "$tries" -lt "$SS_LIST_RETRIES" ] || return 0
    tries=$((tries + 1))
    sleep "$SS_LIST_RETRY_SLEEP"
  done
  printf '%s\n' "$out"
}

# _ss_has_down <manifest> <path> <file-id> <size>: exit 0 when a down line of the output exists
# that is not a failed download (a written or a skipped output).
_ss_has_down() {
  [ -f "$1" ] || return 1
  SS_P="$2" SS_F="$3" SS_Z="$4" awk -F'\t' '
    $1 == "down" && $9 != "failed" && ($2 "") == (ENVIRON["SS_P"] "") && ($5 "") == (ENVIRON["SS_F"] "") && ($3 "") == (ENVIRON["SS_Z"] "") { f = 1; exit }
    END { exit !f }' "$1"
}

# _ss_down_fails <manifest> <file-id>: the count of failed downloads of the output.
_ss_down_fails() {
  [ -f "$1" ] || { echo 0; return 0; }
  SS_F="$2" awk -F'\t' '$1 == "down" && $9 == "failed" && ($5 "") == (ENVIRON["SS_F"] "") { n++ } END { print n + 0 }' "$1"
}

# _ss_download_failed <project-id> <job> <manifest> <filename> <size> <file-id> <sid>: record a
# failed download. After SS_DOWNLOAD_MAX_TRIES failures the output is skipped: one WARN line and
# one notice line, and the collect no longer counts it as an ant error. Exit 1 while it counts.
_ss_download_failed() {
  local n
  n=$(($(_ss_down_fails "$3" "$6") + 1))
  if [ "$n" -lt "$SS_DOWNLOAD_MAX_TRIES" ]; then
    ss_wb_error "$1" "$2" "download of $4 ($6) failed"
    ss_manifest_add "$1" "$2" down "$4" "$5" '' "$6" '' '' "$7" failed || true
    return 1
  fi
  ss_manifest_add "$1" "$2" down "$4" "$5" '' "$6" '' '' "$7" skipped || return 1
  ss_log "$1" "$2" WARN "download of $4 ($6) failed $n times, skipped"
  ss_notice "$1" "$2" "download of $4 ($6) failed $n times and is skipped"
}

# _ss_write_back <file> <filename> <wb-json> <project-root> <project-id> <sync-roots>:
# the write-back of one output. Prints the reason of an error.
_ss_write_back() {
  local entry idx name e method to ref allow
  entry=$(ss_wb_entry "$2" "$3") || { echo "no write-back entry"; return 1; }
  idx=$(printf '%s\n' "$entry" | cut -f1)
  name=$(printf '%s\n' "$entry" | cut -f2-)
  e=$(printf '%s' "$3" | jq -c --argjson i "$idx" '.[$i]')
  method=$(printf '%s' "$e" | jq -r '.method // empty')
  to=$(printf '%s' "$e" | jq -r '.to // empty')
  [ -n "$to" ] || { echo "entry has no to"; return 1; }
  if ss_wb_dotdot "$to"; then
    echo "the target $to has a .. part"
    return 1
  fi
  to=$(ss_wb_expand "$to" "$4" "$5")
  if ss_wb_state_target "$to" "$name"; then
    echo "the target $to/$name is in the framework state"
    return 1
  fi
  case "$method" in
    copy)
      ss_wb_copy "$1" "$to" "$name" || { echo "copy to $to failed"; return 1; }
      ;;
    git)
      ref=$(printf '%s' "$e" | jq -r '.ref // empty')
      allow=0
      printf '%s' "$e" | jq -e '[(.allow // [])[] | select(. == "merge")] | length > 0' >/dev/null 2>&1 && allow=1
      ss_wb_git "$1" "$to" "$ref" "$allow" "$6"
      ;;
    *)
      echo "unknown method $method"
      return 1
      ;;
  esac
}

# _ss_lead_dir <project-root> <job>: the job dir of the job.
_ss_lead_dir() {
  ss_job_leads "$1" | awk -F'\t' -v j="$2" '($1 "") == (j "") { print $2; exit }'
}

# ss_collect <project-id> <job> <project-root> <sid>: Collect step 5, sub-steps 1 to 6.
# The caller holds the sender lock. Prints "freed=<n>". Exit 1 when a step had an error.
ss_collect() {
  local pid="$1" job="$2" root="$3" sid="$4" rc=0 dir fm wb roots s list line id size fname
  local tmpd dl reason freed m
  # SS_COLLECT_ANT_ERR is 1 after an ant error. A write-back error does not set it.
  SS_COLLECT_ANT_ERR=0
  _ss_collect_cost "$pid" "$job" "$sid" || { ss_log "$pid" "$job" collect-cost-failed "session=$sid"; rc=1; SS_COLLECT_ANT_ERR=1; }

  dir=$(_ss_lead_dir "$root" "$job")
  if [ -z "$dir" ] || ! fm=$(ss_fm_json "$dir/agent.md" 2>/dev/null); then
    ss_log "$pid" "$job" collect-no-lead "root=$root"
    rc=1
  elif ! list=$(_ss_collect_list "$sid"); then
    ss_log "$pid" "$job" collect-list-failed "session=$sid"
    rc=1
    SS_COLLECT_ANT_ERR=1
  elif [ -n "$list" ]; then
    wb=$(printf '%s' "$fm" | jq -c '."write-back" // []')
    roots="$root"
    while IFS= read -r s; do
      [ -n "$s" ] && roots="$roots$SS_NL$(ss_wb_expand "$s" "$root" "$pid")"
    done <<< "$(printf '%s' "$fm" | jq -r '(.sync // [])[]')"
    m=$(ss_manifest "$pid" "$job")
    mkdir -p "$SS_STATE_DIR/$pid/$job" && tmpd=$(mktemp -d "$SS_STATE_DIR/$pid/$job/.collect.XXXXXX") || {
      ss_log "$pid" "$job" collect-tmp-failed
      tmpd=''
      rc=1
    }
    while [ -n "$tmpd" ] && IFS= read -r line; do
      [ -n "$line" ] || continue
      id=$(printf '%s\n' "$line" | cut -f1)
      size=$(printf '%s\n' "$line" | cut -f2)
      fname=$(printf '%s\n' "$line" | cut -f3-)
      _ss_has_down "$m" "$fname" "$id" "$size" && continue
      dl="$tmpd/$id"
      if ! ss_ant files download --file-id "$id" --output "$dl" >/dev/null 2>&1; then
        rc=1
        _ss_download_failed "$pid" "$job" "$m" "$fname" "$size" "$id" "$sid" || SS_COLLECT_ANT_ERR=1
      elif ! reason=$(_ss_write_back "$dl" "$fname" "$wb" "$root" "$pid" "$roots"); then
        ss_wb_error "$pid" "$job" "write-back of $fname ($id) failed: $reason"
        rc=1
      elif ! ss_manifest_add "$pid" "$job" down "$fname" "$size" "$(ss_hash < "$dl")" "$id" '' '' "$sid" ''; then
        rc=1
      fi
      rm -f "$dl"
    done <<< "$list"
    [ -z "$tmpd" ] || rm -rf "$tmpd"
  fi

  freed=$(ss_release_turn "$pid" "$job" "$sid") || { rc=1; SS_COLLECT_ANT_ERR=1; }
  printf 'freed=%s\n' "${freed:-0}"
  return "$rc"
}
