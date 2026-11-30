#!/usr/bin/env bash
# lib-lock.sh: the locks. Sourced by lib.sh. Serves docs/specs/overview.md -> Locks.
# bash 3.2: a subshell reads its PID with ps, and no lock binary is used.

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

# _ss_lock_pause <point>: a test hook. SS_TEST_LOCK_HOOK holds "<point>:<secs>" entries, split by
# spaces. At a named point, write the marker <locks>/.at.<point> and sleep. It does nothing in
# normal use.
_ss_lock_pause() {
  local e
  for e in ${SS_TEST_LOCK_HOOK:-}; do
    case "$e" in "$1":*) : > "$SS_LOCKS_DIR/.at.$1"; sleep "${e#*:}" ;; esac
  done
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
# Exit 0 only when the path then holds the PID line of the source. When a different dir took the
# path first, mv puts the source inside it: remove it from there. A different holder can also drop
# its dir with the nested source in it, and a third one can publish a new dir. The PID line check
# covers both cases.
_ss_dir_put() {
  local b=${1##*/} line
  line=$(head -n 1 "$1/pid" 2>/dev/null) || line=''
  [ ! -e "$2" ] || return 1
  _ss_lock_pause put-checked
  mv "$1" "$2" 2>/dev/null || return 1
  _ss_lock_pause put-moved
  if [ -n "$line" ] && [ ! -e "$2/$b" ] && [ "$(head -n 1 "$2/pid" 2>/dev/null)" = "$line" ]; then
    return 0
  fi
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
  local dir="$1" line t b moved kind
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
    case "$b" in *.claim) kind=claim ;; *) kind=lock ;; esac
    _ss_dir_put "$t/$b" "$dir" || ss_log - - lock-restore-failed "kind=$kind" "dir=$b"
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
  local dir="$1" claim="$1.claim" mine me
  ss_lock_is_stale "$dir" || return 1
  me=$(ss_mypid)
  mine="$me $(_ss_lstart "$me")"
  # A claim with the own PID line is the own claim: a put back after this shell gave it up.
  if ! { [ ! -e "$claim" ] && _ss_lock_publish "$claim"; } \
    && [ "$(head -n 1 "$claim/pid" 2>/dev/null)" != "$mine" ]; then
    _ss_remove_stale "$claim"
    return 1
  fi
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

# _ss_lock_try <dir>: one try. A held lock costs no publish: the wait counts tries, so each try
# stays short.
_ss_lock_try() {
  if [ ! -e "$1" ]; then
    _ss_lock_publish "$1" && return 0
  fi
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

# ss_lock_drop <name>: remove the lock, only when its PID line is the line of the calling shell.
# A lock of a different holder stays. A stale removal never takes a live lock, so the dir cannot
# change between the check and the move.
ss_lock_drop() {
  local dir me
  dir=$(ss_lock_dir "$1")
  [ -d "$dir" ] || return 0
  me=$(ss_mypid)
  if [ "$(head -n 1 "$dir/pid" 2>/dev/null)" = "$me $(_ss_lstart "$me")" ]; then
    _ss_lock_remove "$dir"
  else
    ss_log - - lock-drop-skipped "lock=$1" reason=not-own
  fi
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

