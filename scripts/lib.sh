#!/bin/bash
# lib.sh: shared helpers of cc-session-scribe.
# Paths, time, log, locks, atomic TSV writes, config, jobs file, ledger.
# Sourced by each entry script. It sets no shell option: the entry script does.
# Runs under bash 3.2 (macOS) and bash 4+ (Linux).

# --- Plugin root (overview -> Plugin root) ---
SS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SS_PLUGIN_ROOT="${SS_PLUGIN_ROOT:-$(dirname "$SS_LIB_DIR")}"

# --- Local state (overview -> Local state) ---
SS_STATE_DIR="${CC_SESSION_SCRIBE_DIR:-$HOME/.cc-session-scribe}"
SS_LOG="$SS_STATE_DIR/log"
SS_LOCKS_DIR="$SS_STATE_DIR/locks"
SS_CONFIG="$SS_STATE_DIR/config"
SS_LEDGER="$SS_STATE_DIR/ledger"

# The state dir holds the manifest, the bundles and the log: only the user can read it.
[ -d "$SS_STATE_DIR" ] || (umask 077 && mkdir -p "$SS_STATE_DIR") 2>/dev/null

# --- Values that the specs fix ---
SS_SESSION_BUDGET_USD=20           # overview -> Budgets and the ledger
SS_MONTHLY_CAP_USD=150             # default of monthly-cap-usd in config
SS_SCRIBE_CADENCE_DEFAULT=5msg     # job-agent: cadence when the key is absent
SS_WAIT_BOUND_SECS="${SS_WAIT_BOUND_SECS:-1800}"   # waiter bound and rotation bound
SS_FILE_RESOURCE_LIMIT=500         # file resources of a session
SS_THREAD_LIMIT=25                 # child threads of a session
SS_UPLOAD_MAX="${SS_UPLOAD_MAX:-523239424}"        # 499 MiB, the largest upload
SS_UPLOAD_EXPIRY_MIN=3600
SS_UPLOAD_EXPIRY_MAX=7776000
SS_DENY_BASE='.env* *.pem *.key credentials* id_rsa* *.p12 .credentials* id_ed25519* id_ecdsa* id_dsa* .netrc .pgpass *.pfx'   # base deny list (globs)
SS_ROSTER_MAX=20                   # helpers in a roster
SS_HOOK_MAX_MS=250                 # the hook exits in less time (scribe intent 1)

# --- Values that this plan picks. A runner or a test may override each one. ---
SS_RESOURCE_MARGIN="${SS_RESOURCE_MARGIN:-20}"     # free slots kept below 500
SS_THREAD_ROTATE_AT="${SS_THREAD_ROTATE_AT:-22}"
SS_UPLOAD_EXPIRY_SECS="${SS_UPLOAD_EXPIRY_SECS:-86400}"
# A key block BEGIN line with no END in the next N lines is a mention, not a block.
SS_KEY_BLOCK_MAX_LINES="${SS_KEY_BLOCK_MAX_LINES:-200}"
SS_LOCK_WAIT="${SS_LOCK_WAIT:-10}"
SS_HOOK_FILE_LOCK_WAIT="${SS_HOOK_FILE_LOCK_WAIT:-0.05}"
SS_LIST_RETRIES="${SS_LIST_RETRIES:-2}"
SS_LIST_RETRY_SLEEP="${SS_LIST_RETRY_SLEEP:-2}"
SS_POLL_SECS="${SS_POLL_SECS:-5}"
# A rotation that defers this many times for one session clears it with a WARN line.
SS_ROTATE_MAX_TRIES="${SS_ROTATE_MAX_TRIES:-3}"
# A download that fails this many times for one file is skipped with a WARN line.
SS_DOWNLOAD_MAX_TRIES="${SS_DOWNLOAD_MAX_TRIES:-3}"
# The wait for the project file lock of the lock file (scripts/apply). Provisional, not measured.
SS_PROJECT_LOCK_WAIT="${SS_PROJECT_LOCK_WAIT:-600}"
SS_DISPATCH_IDLE_SECS="${SS_DISPATCH_IDLE_SECS:-86400}"
SS_OK_STOP_REASONS="${SS_OK_STOP_REASONS:-end_turn}"
# The export root is under the state dir: it does not change with TMPDIR, and no other user can
# create it first. ss_export_dir creates it with mode 0700.
SS_EXPORT_ROOT="${SS_EXPORT_ROOT:-$SS_STATE_DIR/export}"
# Step of a lock wait. A wait of N seconds makes N / SS_LOCK_STEP tries. Provisional, not measured.
SS_LOCK_STEP=0.05

# --- Time ---
# The one platform probe: BSD date reads an epoch with -r, GNU date with -d.
# The GNU form of that flag reads a file named 0, so the probe fails or prints another year.
if [ "$(TZ=UTC0 date -r 0 +%Y 2>/dev/null)" = 1970 ]; then SS_DATE_STYLE=bsd   # ss-platform-probe
else SS_DATE_STYLE=gnu; fi                                                    # ss-platform-probe
ss_epoch_fmt() { if [ "$SS_DATE_STYLE" = bsd ]; then date -r "$1" "+$2"; else date -d "@$1" "+$2"; fi; }  # ss-platform-probe

ss_now() {
  if [ -n "${SS_FAKE_NOW:-}" ]; then printf '%s\n' "$SS_FAKE_NOW"; else date +%s; fi
}
ss_month() { ss_epoch_fmt "$(ss_now)" %Y-%m; }
ss_date() { ss_epoch_fmt "$(ss_now)" %Y-%m-%d; }
ss_hhmm() { ss_epoch_fmt "$(ss_now)" %H:%M; }

# --- Log ---
# ss_log <project-id|-> <job|-> <event> [k=v ...]
ss_log() {
  local pid="${1:--}" job="${2:--}" event="${3:-}" line
  [ "$#" -ge 3 ] && shift 3 || shift "$#"
  [ -n "$pid" ] || pid=-
  [ -n "$job" ] || job=-
  line="$(ss_epoch_fmt "$(ss_now)" '%Y-%m-%dT%H:%M:%S%z') $pid $job $event${1:+ $*}"
  line=$(printf '%s' "$line" | tr '\t\n' '  ')
  mkdir -p "$SS_STATE_DIR" 2>/dev/null || return 0
  printf '%s\n' "$line" >> "$SS_LOG" 2>/dev/null || true
}

# --- Text checks ---
SS_TAB=$(printf '\t')
SS_NL='
'
# _ss_plain <text>: exit 0 when the text is not empty and has no tab and no newline.
_ss_plain() {
  [ -n "$1" ] || return 1
  case "$1" in
    *"$SS_TAB"* | *"$SS_NL"*) return 1 ;;
  esac
  return 0
}
# _ss_name_ok <text>: a path part. Plain, and no slash.
_ss_name_ok() {
  _ss_plain "$1" || return 1
  case "$1" in */*) return 1 ;; esac
  return 0
}

# _q <text>: the text in single quotes, each single quote inside as '\''.
_q() {
  local sq="'" bs='\'
  printf "'%s'" "${1//$sq/$sq$bs$sq$sq}"
}

# --- Locks ---
# A lock is the directory <locks>/<name>. It holds the file "pid": "<pid> <start-time>".
# The start time is ps lstart in UTC and the C locale, so that two shells with
# different TZ values read the same text.

# ss_mypid: the PID of the shell that runs the command substitution. Use it as
# me=$(ss_mypid). Bash 3.2 has no PID variable for a subshell, so: the child sh reads
# its parent (the substitution), and ps reads the parent of that one.
ss_mypid() {
  sh -c 'ps -o ppid= -p $PPID' | tr -d ' '
}

_ss_lstart() {
  TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'
}

ss_lock_dir() { printf '%s/%s\n' "$SS_LOCKS_DIR" "$1"; }

# _ss_lock_write_pid <dir>: write "<pid> <start>" of the calling shell, with an atomic rename.
_ss_lock_write_pid() {
  local dir="$1" me start
  me=$(ss_mypid)
  [ -n "$me" ] || return 1
  start=$(_ss_lstart "$me")
  [ -n "$start" ] || return 1
  printf '%s %s\n' "$me" "$start" > "$dir/.pid.new" 2>/dev/null || return 1
  mv "$dir/.pid.new" "$dir/pid" 2>/dev/null || return 1
}

# _ss_lock_pause <point>: a test hook. With SS_TEST_LOCK_HOOK=<point>:<secs>, write the marker
# <locks>/.at.<point> and sleep. It does nothing in normal use.
_ss_lock_pause() {
  case "${SS_TEST_LOCK_HOOK:-}" in
    "$1":*) : > "$SS_LOCKS_DIR/.at.$1"; sleep "${SS_TEST_LOCK_HOOK#*:}" ;;
  esac
}

# _ss_lock_publish <dir>: make <dir> with the PID file of the calling shell in one step. The PID
# file goes into a new private dir first, and one rename puts that dir at the path. mv never
# replaces a dir that exists: it moves the new dir into it. So a lost race leaves the new dir
# inside the dir of the winner, and the loser removes it. No PID write ever lands in the dir of a
# different holder, and no lock dir is ever without its PID file.
_ss_lock_publish() {
  local dir="$1" t
  t=$(mktemp -d "$SS_LOCKS_DIR/.new.XXXXXX" 2>/dev/null) || return 1
  _ss_lock_write_pid "$t" || { rm -rf "$t"; return 1; }
  _ss_lock_pause publish
  _ss_dir_put "$t" "$dir" || { rm -rf "$t"; return 1; }
}

# _ss_dir_put <src-dir> <path>: rename the dir to the path, only when no dir is at the path.
# When a different dir took the path first, mv puts the source inside it: remove it from there.
_ss_dir_put() {
  local b=${1##*/}
  [ ! -e "$2" ] && mv "$1" "$2" 2>/dev/null || return 1
  [ -e "$2/$b" ] || return 0
  rm -rf "$2/$b"
  return 1
}

# ss_lock_is_stale <dir>: exit 0 when no live process holds the lock.
# With a PID file: stale when the PID is not alive, or its start time differs (the PID was
# reused), and the PID file still holds the same line after that check. With no valid PID file:
# stale when the dir is older than 60 s.
ss_lock_is_stale() {
  local dir="$1" line pid start now
  line=$(head -n 1 "$dir/pid" 2>/dev/null) || line=''
  pid=${line%% *}
  case "$pid" in
    '' | *[!0-9]*)
      [ -n "$(find "$dir" -maxdepth 0 -mmin +1 2>/dev/null)" ] && return 0
      return 1
      ;;
  esac
  if [ "$line" = "$pid" ]; then start=''; else start=${line#* }; fi
  if kill -0 "$pid" 2>/dev/null; then
    now=$(_ss_lstart "$pid")
    # A live PID with no start time is a process that exits now: it is stale only after it is gone.
    if [ -z "$now" ]; then kill -0 "$pid" 2>/dev/null && return 1
    elif [ "$now" = "$start" ]; then return 1; fi
  fi
  # The holder is gone. A holder that dropped its lock moved the dir away first, so the lock is
  # stale only when the dir still holds the same PID line. A different line or no dir is a new
  # holder or a free lock.
  [ "$(head -n 1 "$dir/pid" 2>/dev/null)" = "$line" ]
}

# _ss_remove_stale <dir>: remove a stale lock dir or claim dir, and only that one. Exit 0 when
# it went. The dir moves to a private name in one step. When the moved dir holds a different PID
# line than the stale one, a new holder made it after the check: it goes back to its path.
_ss_remove_stale() {
  local dir="$1" line t b moved
  line=$(head -n 1 "$dir/pid" 2>/dev/null) || line=''
  ss_lock_is_stale "$dir" || return 1
  _ss_lock_pause remove-stale
  t=$(mktemp -d "$SS_LOCKS_DIR/.gone.XXXXXX" 2>/dev/null) || return 1
  b=${dir##*/}
  if ! mv "$dir" "$t/" 2>/dev/null || [ ! -d "$t/$b" ]; then
    rm -rf "$t"
    return 1
  fi
  moved=$(head -n 1 "$t/$b/pid" 2>/dev/null) || moved=''
  if [ "$moved" != "$line" ]; then
    _ss_dir_put "$t/$b" "$dir" || ss_log - - lock-claim-lost "dir=$b"
    rm -rf "$t"
    return 1
  fi
  rm -rf "$t"
  return 0
}

# _ss_lock_takeover <dir>: exit 0 when this shell now owns a stale lock.
# The claim dir <dir>.claim is outside the lock dir, so that it does not change the age of the
# lock dir. The claim holds the PID file of its claimer, so only one contender holds it, and a
# claim is stale only when its claimer is dead (a claim with no PID file: after 60 s). A live
# holder drops its lock with one atomic move (ss_lock_drop), so a lock dir that stays stale under
# the claim belongs to a holder that died with no drop. The contender moves it away, then
# publishes the lock, the same as a free lock.
_ss_lock_takeover() {
  local dir="$1" claim="$1.claim" mine
  ss_lock_is_stale "$dir" || return 1
  if ! _ss_lock_publish "$claim"; then
    _ss_remove_stale "$claim"
    return 1
  fi
  mine=$(head -n 1 "$claim/pid" 2>/dev/null)
  _ss_lock_pause claim-held
  # Only the holder of the claim removes the lock. A claim that is no longer this one means that
  # a different contender holds it now.
  if [ "$(head -n 1 "$claim/pid" 2>/dev/null)" = "$mine" ]; then
    _ss_remove_stale "$dir"
    [ "$(head -n 1 "$claim/pid" 2>/dev/null)" != "$mine" ] || _ss_lock_remove "$claim"
  fi
  _ss_lock_publish "$dir"
}

# _ss_lock_remove <dir>: move the dir out of the lock path in one step, then remove it. A reader
# never sees a lock dir that is half removed.
_ss_lock_remove() {
  local t
  [ -d "$1" ] || return 0
  t=$(mktemp -d "$SS_LOCKS_DIR/.gone.XXXXXX" 2>/dev/null) || { rm -rf "$1"; return 0; }
  mv "$1" "$t/" 2>/dev/null || true
  rm -rf "$t"
}

_ss_lock_try() {
  _ss_lock_publish "$1" && return 0
  _ss_lock_takeover "$1"
}

# ss_lock_take <name> <wait-secs>: exit 0 held, 1 not held.
ss_lock_take() {
  local name="$1" wait="${2:-$SS_LOCK_WAIT}" dir tries=0 max
  _ss_name_ok "$name" || return 1
  mkdir -p "$SS_LOCKS_DIR" 2>/dev/null || return 1
  dir=$(ss_lock_dir "$name")
  max=$(awk -v w="$wait" -v s="$SS_LOCK_STEP" 'BEGIN { printf "%d", (w / s) + 0.5 }')
  while :; do
    _ss_lock_try "$dir" && return 0
    [ "$tries" -lt "$max" ] || return 1
    tries=$((tries + 1))
    sleep "$SS_LOCK_STEP"
  done
}

ss_lock_drop() {
  _ss_lock_remove "$(ss_lock_dir "$1")"
  return 0
}

# ss_lock_held <name>: exit 0 when a live holder has the lock.
ss_lock_held() {
  local dir
  dir=$(ss_lock_dir "$1")
  [ -d "$dir" ] || return 1
  ss_lock_is_stale "$dir" && return 1
  return 0
}

# ss_with_lock <name> <wait> <cmd...>: the exit code of the command, or 1 when the lock is not held.
ss_with_lock() {
  local name="$1" wait="$2" rc=0
  shift 2
  ss_lock_take "$name" "$wait" || return 1
  "$@" || rc=$?
  ss_lock_drop "$name"
  return $rc
}

# --- Atomic files ---
# ss_atomic_write <path>: stdin to a temp file in the same dir, then mv.
ss_atomic_write() {
  local path="$1" dir tmp
  dir=$(dirname "$path")
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp=$(mktemp "$dir/.$(basename "$path").XXXXXX") || return 1
  if cat > "$tmp" && mv "$tmp" "$path"; then return 0; fi
  rm -f "$tmp"
  return 1
}

# ss_tsv_update <file> <lock-name|-> <wait> <cmd...>: the one read-modify-write of a TSV file.
# The command reads the old file on stdin (empty when the file is missing) and writes the
# new file on stdout. On a failed command the file stays unchanged.
ss_tsv_update() {
  local file="$1" lock="$2" wait="$3" out src rc=0
  shift 3
  if ! _ss_plain "$file"; then
    ss_log - - tsv-refused reason=bad-path
    return 1
  fi
  [ "$lock" = - ] || ss_lock_take "$lock" "$wait" || return 1
  out=$(mktemp "${TMPDIR:-/tmp}/ss-tsv.XXXXXX") || rc=1
  if [ "$rc" = 0 ]; then
    src=/dev/null
    [ -f "$file" ] && src=$file
    if "$@" < "$src" > "$out"; then
      ss_atomic_write "$file" < "$out" || rc=1
    else
      rc=1
    fi
    rm -f "$out"
  fi
  [ "$lock" = - ] || ss_lock_drop "$lock"
  return $rc
}

# --- Money ---
# ss_usd_to_cents <usd>: integer cents, cut after two decimals. Exit 1 when not a number.
ss_usd_to_cents() {
  local v="$1" whole frac
  [[ "$v" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)$ ]] || return 1
  whole=${v%%.*}
  case "$v" in *.*) frac=${v#*.} ;; *) frac='' ;; esac
  frac="${frac}00"
  printf '%s\n' $((10#${whole:-0} * 100 + 10#${frac:0:2}))
}

# ss_cents_amount <cents>: the JSON string form, for example "2000".
ss_cents_amount() {
  printf '"%s"\n' "$1"
}

# --- Config ---
# ss_config_get <key> <default>: config lines are "<key>: <value>".
ss_config_get() {
  local v
  if [ -f "$SS_CONFIG" ] && v=$(awk -v k="$1" '
    BEGIN { p = k ":" }
    index($0, p) == 1 { v = substr($0, length(p) + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v; f = 1; exit }
    END { exit !f }' "$SS_CONFIG"); then
    printf '%s\n' "$v"
  else
    printf '%s\n' "$2"
  fi
}

# --- Jobs file: TSV job, job-hash, skill-hash, state, session-id, last-cost, rotate-pending,
# rotate-fails, reset-month ---
# rotate-pending is 1 after an apply or a credential rotation that did not end. rotate-fails counts
# the deferred rotations of the session. reset-month is the month of the last monthly reset check.
_ss_jobs_file() { printf '%s/%s/jobs\n' "$SS_STATE_DIR" "$1"; }

_ss_jobs_col() {
  case "$1" in
    job-hash) echo 2 ;; skill-hash) echo 3 ;; state) echo 4 ;;
    session-id) echo 5 ;; last-cost) echo 6 ;; rotate-pending) echo 7 ;;
    rotate-fails) echo 8 ;; reset-month) echo 9 ;; *) return 1 ;;
  esac
}

# ss_jobs_get <project-id> <job>: the row. Exit 1 when no row.
ss_jobs_get() {
  local f
  f=$(_ss_jobs_file "$1")
  [ -f "$f" ] || return 1
  awk -F'\t' -v k="$2" '($1 "") == (k "") { print; f = 1; exit } END { exit !f }' "$f"
}

# ss_jobs_list <project-id>: the job names.
ss_jobs_list() {
  local f
  f=$(_ss_jobs_file "$1")
  [ -f "$f" ] || return 0
  cut -f1 "$f"
}

# ss_jobs_set [--wait <secs>] <project-id> <job> <col>=<value>...
ss_jobs_set() {
  local wait="$SS_LOCK_WAIT" pid job sets='' arg col idx val
  if [ "${1:-}" = --wait ]; then wait="$2"; shift 2; fi
  pid="$1" job="$2"
  shift 2
  if ! _ss_name_ok "$pid" || ! _ss_name_ok "$job"; then
    ss_log - - jobs-set-refused reason=bad-name
    return 1
  fi
  for arg in "$@"; do
    col=${arg%%=*}
    val=${arg#*=}
    if [ "$col" = "$arg" ] || ! idx=$(_ss_jobs_col "$col"); then
      ss_log "$pid" "$job" jobs-set-refused reason=bad-column
      return 1
    fi
    case "$val" in
      *"$SS_TAB"* | *"$SS_NL"*)
        ss_log "$pid" "$job" jobs-set-refused "reason=control-char column=$col"
        return 1
        ;;
    esac
    sets="${sets}${idx}=${val}${SS_NL}"
  done
  SS_K="$job" SS_SETS="$sets" ss_tsv_update "$(_ss_jobs_file "$pid")" "file.jobs.$pid" "$wait" awk '
    BEGIN { FS = OFS = "\t"; key = ENVIRON["SS_K"]; n = split(ENVIRON["SS_SETS"], sets, "\n") }
    function apply(   i, p) {
      for (i = NF + 1; i <= 9; i++) $i = ""
      for (i = 1; i <= n; i++) {
        if (sets[i] == "") continue
        p = index(sets[i], "=")
        $(substr(sets[i], 1, p - 1) + 0) = substr(sets[i], p + 1)
      }
    }
    !done && ($1 "") == (key "") { apply(); done = 1 }
    { print }
    END { if (!done) { $0 = ""; $1 = key; apply(); print } }'
}

# ss_jobs_del [--wait <secs>] <project-id> <job>
ss_jobs_del() {
  local wait="$SS_LOCK_WAIT" pid job
  if [ "${1:-}" = --wait ]; then wait="$2"; shift 2; fi
  pid="$1" job="$2"
  if ! _ss_name_ok "$pid" || ! _ss_name_ok "$job"; then
    ss_log - - jobs-del-refused reason=bad-name
    return 1
  fi
  [ -f "$(_ss_jobs_file "$pid")" ] || return 0
  SS_K="$job" ss_tsv_update "$(_ss_jobs_file "$pid")" "file.jobs.$pid" "$wait" awk -F'\t' '
    ($1 "") != (ENVIRON["SS_K"] "")'
}

# --- Ledger: TSV month, project-id, job, cents ---
# ss_ledger_add <month> <project-id> <job> <cents>: adds to the row of the pair and the month.
ss_ledger_add() {
  local month="$1" pid="$2" job="$3" cents="$4"
  if ! [[ "$month" =~ ^[0-9]{4}-[0-9]{2}$ ]] || ! [[ "$cents" =~ ^[0-9]+$ ]] \
    || ! _ss_name_ok "$pid" || ! _ss_name_ok "$job"; then
    ss_log - - ledger-add-refused reason=bad-argument
    return 1
  fi
  SS_M="$month" SS_P="$pid" SS_J="$job" SS_C="$cents" \
    ss_tsv_update "$SS_LEDGER" file.ledger "$SS_LOCK_WAIT" awk '
    BEGIN { FS = OFS = "\t"; m = ENVIRON["SS_M"]; p = ENVIRON["SS_P"]; j = ENVIRON["SS_J"]; c = ENVIRON["SS_C"] + 0 }
    !done && ($1 "") == (m "") && ($2 "") == (p "") && ($3 "") == (j "") { $4 = ($4 + 0) + c; done = 1 }
    { print }
    END { if (!done) print m, p, j, c }'
}

# ss_ledger_sum <month> [<project-id> <job>]: cents.
ss_ledger_sum() {
  [ -f "$SS_LEDGER" ] || { echo 0; return 0; }
  SS_M="$1" SS_P="${2:-}" SS_J="${3:-}" SS_ALL="$([ "$#" -ge 3 ] || echo 1)" awk -F'\t' '
    BEGIN { m = ENVIRON["SS_M"]; p = ENVIRON["SS_P"]; j = ENVIRON["SS_J"]; all = ENVIRON["SS_ALL"] }
    ($1 "") == (m "") && (all != "" || (($2 "") == (p "") && ($3 "") == (j ""))) { s += $4 }
    END { printf "%d\n", s }' "$SS_LEDGER"
}

# ss_ledger_has <month> <project-id> <job>: exit 0 when a row exists.
ss_ledger_has() {
  [ -f "$SS_LEDGER" ] || return 1
  SS_M="$1" SS_P="$2" SS_J="$3" awk -F'\t' '
    ($1 "") == (ENVIRON["SS_M"] "") && ($2 "") == (ENVIRON["SS_P"] "") && ($3 "") == (ENVIRON["SS_J"] "") { f = 1; exit }
    END { exit !f }' "$SS_LEDGER"
}

# --- Hash ---
ss_hash() {
  shasum -a 256 | cut -d' ' -f1
}

# --- The other libs, when they exist ---
for _ss_lib in lib-fm lib-job lib-cloud lib-collect lib-rotate lib-export lib-sync; do
  # shellcheck disable=SC1090
  [ -f "$SS_LIB_DIR/$_ss_lib.sh" ] && . "$SS_LIB_DIR/$_ss_lib.sh"
done
unset _ss_lib
