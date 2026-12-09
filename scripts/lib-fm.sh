#!/usr/bin/env bash
# lib-fm.sh: the lead frontmatter. Framework keys to JSON, key removal at export,
# and the scribe-cadence and dream-schedule grammars.
# Sourced by lib.sh. The YAML subset that bash reads is in
# docs/specs/job-agent.md (framework keys). The awk programs use only POSIX awk.
# They hold no single quote: a single quote in awk text is written as \047.

SS_FW_KEYS="cc-session-scribe scribe-cadence dream-schedule worktrees history-days sync write-back skills services compact session-budget-usd monthly-budget-usd template deny"

# The reader. Input: the frontmatter block on stdin. Output: one JSON object per
# framework key. On an unreadable form: "ERR: <reason>" on stdout and exit 3.
_SS_FM_AWK_JSON='
function fail(msg) {
  errmsg = msg
  if (key != "") errmsg = errmsg " (key: " key ")"
  bad = 1
  exit 3
}
function jstr(s,   out, i, c, n) {
  out = ""
  n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c == "\\") out = out "\\\\"
    else if (c == "\"") out = out "\\\""
    else if (c == "\t") out = out "\\t"
    else if (c == "\r") out = out "\\r"
    else if (c == "\n") out = out "\\n"
    else out = out c
  }
  return "\"" out "\""
}
function setS(text) { S = text; N = length(S); P = 1 }
function skipws() {
  while (P <= N && (substr(S, P, 1) == " " || substr(S, P, 1) == "\t")) P++
}
function parse_quoted(   q, out, c, d) {
  q = substr(S, P, 1)
  P++
  out = ""
  while (1) {
    if (P > N) fail("a quoted string is not closed on its line")
    c = substr(S, P, 1)
    if (q == "\047") {
      if (c == "\047") {
        if (substr(S, P + 1, 1) == "\047") { out = out "\047"; P += 2; continue }
        P++
        return out
      }
      out = out c
      P++
    } else {
      if (c == "\"") { P++; return out }
      if (c == "\\") {
        d = substr(S, P + 1, 1)
        if (d == "\"" || d == "\\" || d == "/") out = out d
        else if (d == "n") out = out "\n"
        else if (d == "t") out = out "\t"
        else fail("an escape of a quoted string is not supported")
        P += 2
        continue
      }
      out = out c
      P++
    }
  }
}
function parse_plain(flow,   st, c, s) {
  st = P
  while (P <= N) {
    c = substr(S, P, 1)
    if (flow && (c == "," || c == "]" || c == "}")) break
    if (c == "#" && P > st && (substr(S, P - 1, 1) == " " || substr(S, P - 1, 1) == "\t")) break
    if (flow && c == ":" && (P == N || substr(S, P + 1, 1) == " ")) break
    P++
  }
  s = substr(S, st, P - st)
  sub(/[ \t]+$/, "", s)
  return s
}
function parse_scalar(flow,   c, s) {
  c = substr(S, P, 1)
  if (c == "\"" || c == "\047") return parse_quoted()
  if (c == "|" || c == ">") fail("a block scalar is not supported")
  if (c == "&" || c == "*" || c == "!") fail("an anchor, an alias or a tag is not supported")
  s = parse_plain(flow)
  if (s == "") fail("an empty value in a flow form")
  return s
}
function parse_list(allow_map,   out, first, c, v) {
  P++
  out = ""
  first = 1
  skipws()
  if (substr(S, P, 1) == "]") { P++; return "[]" }
  while (1) {
    skipws()
    if (P > N) fail("a flow list is not closed on its line")
    c = substr(S, P, 1)
    if (c == "{") {
      if (!allow_map) fail("a flow map is not supported here")
      v = parse_map()
    } else if (c == "[") fail("a nested list is not supported")
    else v = jstr(parse_scalar(1))
    out = out (first ? "" : ",") v
    first = 0
    skipws()
    c = substr(S, P, 1)
    if (c == ",") { P++; continue }
    if (c == "]") { P++; break }
    if (P > N) fail("a flow list is not closed on its line")
    fail("an unexpected character in a flow list")
  }
  return "[" out "]"
}
function parse_map(   out, first, k, v, c) {
  P++
  out = ""
  first = 1
  skipws()
  if (substr(S, P, 1) == "}") { P++; return "{}" }
  while (1) {
    skipws()
    if (P > N) fail("a flow map is not closed on its line")
    k = parse_scalar(1)
    skipws()
    if (substr(S, P, 1) != ":") fail("a flow map entry has no colon")
    P++
    skipws()
    c = substr(S, P, 1)
    if (c == "[") v = parse_list(0)
    else if (c == "{") fail("a nested flow map is not supported")
    else v = jstr(parse_scalar(1))
    out = out (first ? "" : ",") jstr(k) ":" v
    first = 0
    skipws()
    c = substr(S, P, 1)
    if (c == ",") { P++; continue }
    if (c == "}") { P++; break }
    if (P > N) fail("a flow map is not closed on its line")
    fail("an unexpected character in a flow map")
  }
  return "{" out "}"
}
function finish_line() {
  skipws()
  if (P <= N && substr(S, P, 1) != "#") fail("text after the end of the value")
}
function value_top(text,   c, v) {
  setS(text)
  skipws()
  c = substr(S, P, 1)
  if (c == "[") v = parse_list(1)
  else if (c == "{") {
    # Only compact takes a map value (job-agent -> Framework keys).
    if (key != "compact") fail("a flow map is not supported as the value of a key")
    v = parse_map()
  } else v = jstr(parse_scalar(0))
  finish_line()
  return v
}
function value_item(text,   c, v) {
  setS(text)
  c = substr(S, P, 1)
  if (c == "{") v = parse_map()
  else if (c == "[") fail("a nested list is not supported")
  else v = jstr(parse_scalar(0))
  finish_line()
  return v
}
function add_item(v) { items = items (nitems ? "," : "") v; nitems++ }
function add_pair(t,   k, v, c) {
  k = substr(t, 1, index(t, ":") - 1)
  v = substr(t, index(t, ":") + 1)
  sub(/^[ \t]+/, "", v)
  if (v == "" || substr(v, 1, 1) == "#") fail("a nested block under a map entry is not supported")
  setS(v)
  c = substr(S, P, 1)
  if (c == "[") v = parse_list(0)
  else if (c == "{") fail("a flow map is not supported as a map value")
  else v = jstr(parse_scalar(0))
  finish_line()
  pairs = pairs (npairs ? "," : "") jstr(k) ":" v
  npairs++
}
function finish_item() {
  if (mapopen) { add_item("{" pairs "}"); mapopen = 0 }
}
function finish_key() {
  if (cur == "") return
  finish_item()
  if (mode == "block") val[cur] = nitems ? "[" items "]" : "null"
  cur = ""
}
BEGIN {
  n = split(keys, ka, " ")
  for (i = 1; i <= n; i++) fw[ka[i]] = 1
  cur = ""
}
{
  if ($0 ~ /^[A-Za-z0-9_][A-Za-z0-9_-]*:([ \t]|$)/) {
    finish_key()
    key = substr($0, 1, index($0, ":") - 1)
    if (key in fw) {
      if (key in seen) fail("the key appears twice")
      seen[key] = 1
      ord[++no] = key
      cur = key
      mode = "block"
      nitems = 0
      items = ""
      mapopen = 0
      rest = substr($0, index($0, ":") + 1)
      sub(/^[ \t]+/, "", rest)
      if (rest != "" && substr(rest, 1, 1) != "#") { val[cur] = value_top(rest); mode = "done" }
    }
    next
  }
  if ($0 !~ /^[ \t#-]/ && $0 != "") { finish_key(); next }
  if (cur == "") next
  if ($0 ~ /^[ \t]*$/) next
  if ($0 ~ /^ *\t/) fail("a tab in the indent")
  t = $0
  sub(/^ +/, "", t)
  indent = length($0) - length(t)
  if (substr(t, 1, 1) == "#") next
  if (indent == 0 && substr(t, 1, 1) != "-") fail("an unreadable line")
  if (mode == "done") fail("the value of the key continues on the next line")
  if (t == "-" || substr(t, 1, 2) == "- ") {
    finish_item()
    txt = substr(t, 2)
    sp = length(txt)
    sub(/^ +/, "", txt)
    if (txt == "" || substr(txt, 1, 1) == "#") fail("a nested block under a list item is not supported")
    if (txt ~ /^[A-Za-z0-9_.-]+:([ \t]|$)/) {
      mapopen = 1
      mapind = indent + 1 + (sp - length(txt))
      pairs = ""
      npairs = 0
      add_pair(txt)
    } else add_item(value_item(txt))
    next
  }
  if (mapopen && indent == mapind && t ~ /^[A-Za-z0-9_.-]+:([ \t]|$)/) { add_pair(t); next }
  fail("a block form that bash does not read")
}
END {
  if (!bad) finish_key()
  if (bad) { print "ERR: " errmsg; exit 3 }
  for (i = 1; i <= no; i++) print "{" jstr(ord[i]) ":" val[ord[i]] "}"
}
'

# The remover. Input: the whole file. Output: the file without each framework
# key line and its continuation lines.
_SS_FM_AWK_STRIP='
function flush() { if (pend != "") printf "%s", pend; pend = "" }
BEGIN {
  n = split(keys, ka, " ")
  for (i = 1; i <= n; i++) fw[ka[i]] = 1
  state = 0
}
{
  if (state == 0) { state = ($0 ~ /^---[ \t]*$/) ? 1 : 2; print; next }
  if (state == 2) { print; next }
  if ($0 ~ /^---[ \t]*$/) { flush(); skip = 0; state = 2; print; next }
  if ($0 ~ /^[A-Za-z0-9_][A-Za-z0-9_-]*:([ \t]|$)/) {
    flush()
    k = substr($0, 1, index($0, ":") - 1)
    skip = (k in fw)
    if (!skip) print
    next
  }
  if (skip) {
    if ($0 ~ /^[ \t]*$/ || $0 ~ /^#/) { pend = pend $0 "\n"; next }
    if ($0 ~ /^[ \t-]/) { pend = ""; next }
    flush()
    skip = 0
  }
  print
}
END { flush(); if (state == 1) exit 3 }
'

# _ss_fm_crlf <file>: exit 3 with SS_FM_ERR when line 1 is "---" with a CR.
_ss_fm_crlf() {
  local first=""
  IFS= read -r first < "$1" || true
  if [ "$first" = "---"$'\r' ]; then
    SS_FM_ERR="CRLF line endings"
    return 3
  fi
  return 0
}

# ss_fm_block <file>: the lines between the first two --- lines.
# Exit 3 when the opening --- has no closing ---. Empty output when line 1 is not ---.
ss_fm_block() {
  [ -r "$1" ] || return 1
  awk '
    NR == 1 { if ($0 !~ /^---[ \t]*$/) exit 0; infm = 1; next }
    infm && /^---[ \t]*$/ { closed = 1; exit 0 }
    infm { print }
    END { if (infm && !closed) exit 3 }
  ' "$1"
}

# _ss_fm_parse <file>: sets SS_FM_JSON and SS_FM_ERR in the current shell.
_ss_fm_parse() {
  local blk raw rc=0
  SS_FM_ERR=""
  SS_FM_JSON=""
  if [ ! -r "$1" ]; then
    SS_FM_ERR="cannot read $1"
    return 1
  fi
  _ss_fm_crlf "$1" || return 3
  blk=$(ss_fm_block "$1") || rc=$?
  if [ "$rc" != 0 ]; then
    SS_FM_ERR="the frontmatter has no closing ---"
    return 3
  fi
  rc=0
  raw=$(printf '%s\n' "$blk" | awk -v keys="$SS_FW_KEYS" "$_SS_FM_AWK_JSON") || rc=$?
  if [ "$rc" != 0 ]; then
    case $raw in
      'ERR: '*) SS_FM_ERR=${raw#ERR: } ;;
      *) SS_FM_ERR="the frontmatter reader failed" ;;
    esac
    return 3
  fi
  SS_FM_JSON=$(printf '%s\n' "$raw" | jq -sc 'add // {}') || {
    SS_FM_ERR="the frontmatter reader gave invalid JSON"
    return 3
  }
}

# ss_fm_json <file>: one JSON object with the framework keys of the file.
# Exit 3 on a form outside the subset, with the reason in SS_FM_ERR.
ss_fm_json() {
  _ss_fm_parse "$1" || return $?
  printf '%s\n' "$SS_FM_JSON"
}

# ss_fm_value <file> <key>: the value of one framework key. Empty when absent.
# A scalar prints as text. A list or a map prints as compact JSON.
ss_fm_value() {
  _ss_fm_parse "$1" || return $?
  printf '%s\n' "$SS_FM_JSON" |
    jq -r --arg k "$2" '.[$k] | if . == null then "" elif type == "string" then . else tojson end'
}

# ss_fm_strip <file>: the file on stdout without each framework key.
# Exit 3 when the frontmatter has no closing line.
ss_fm_strip() {
  [ -r "$1" ] || return 1
  SS_FM_ERR=""
  _ss_fm_crlf "$1" || return 3
  awk -v keys="$SS_FW_KEYS" "$_SS_FM_AWK_STRIP" "$1"
}

# --- Grammars ---
_SS_RE_MSG='^([1-9][0-9]{0,8})msg$'
_SS_RE_MH='^([1-9][0-9]{0,8})([mh])$'
_SS_RE_MHD='^([1-9][0-9]{0,8})([mhd])$'
_SS_RE_HHMM='^([01][0-9]|2[0-3]):([0-5][0-9])$'

# _ss_trim <text>: sets _ss_t.
_ss_trim() {
  _ss_t=$1
  _ss_t=${_ss_t#"${_ss_t%%[![:space:]]*}"}
  _ss_t=${_ss_t%"${_ss_t##*[![:space:]]}"}
}

# _ss_secs <n> <m|h|d>: sets _ss_s.
_ss_secs() {
  case $2 in
    m) _ss_s=$(($1 * 60)) ;;
    h) _ss_s=$(($1 * 3600)) ;;
    d) _ss_s=$(($1 * 86400)) ;;
  esac
}

# ss_cadence_parse <value>: "off", or "count=<n|-> time=<secs|->".
# An empty value gives the default 5msg. Exit 2 for a malformed value.
ss_cadence_parse() {
  local v left right
  _ss_trim "${1-}"
  v=$_ss_t
  if [ -z "$v" ]; then
    echo 'count=5 time=-'
    return 0
  fi
  if [ "$v" = off ]; then
    echo off
    return 0
  fi
  case $v in *'|'*'|'*) return 2 ;; esac
  case $v in
    *'|'*)
      _ss_trim "${v%%|*}"
      left=$_ss_t
      _ss_trim "${v#*|}"
      right=$_ss_t
      [[ $left =~ $_SS_RE_MSG ]] || return 2
      left=${BASH_REMATCH[1]}
      [[ $right =~ $_SS_RE_MH ]] || return 2
      _ss_secs "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
      echo "count=$left time=$_ss_s"
      ;;
    *)
      if [[ $v =~ $_SS_RE_MSG ]]; then
        echo "count=${BASH_REMATCH[1]} time=-"
      elif [[ $v =~ $_SS_RE_MH ]]; then
        _ss_secs "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
        echo "count=- time=$_ss_s"
      else
        return 2
      fi
      ;;
  esac
}

# ss_schedule_parse <value>: "interval <secs>" or "times <HH:MM> [<HH:MM>...]".
# Exit 2 for a malformed value.
ss_schedule_parse() {
  local v left right n u a step t m part rest more out
  _ss_trim "${1-}"
  v=$_ss_t
  [ -n "$v" ] || return 2
  case $v in
    *@*)
      case ${v#*@} in *@*) return 2 ;; esac
      _ss_trim "${v%%@*}"
      left=$_ss_t
      _ss_trim "${v#*@}"
      right=$_ss_t
      [[ $left =~ $_SS_RE_MH ]] || return 2
      n=${BASH_REMATCH[1]}
      u=${BASH_REMATCH[2]}
      [[ $right =~ $_SS_RE_HHMM ]] || return 2
      a=$((10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]}))
      if [ "$u" = h ]; then step=$((n * 60)); else step=$n; fi
      [ $((1440 % step)) -eq 0 ] || return 2
      out=""
      t=$a
      while [ "$t" -lt $((a + 1440)) ]; do
        m=$((t % 1440))
        printf -v part '%02d:%02d' $((m / 60)) $((m % 60))
        out="$out $part"
        t=$((t + step))
      done
      echo "times$out"
      return 0
      ;;
  esac
  if [[ $v =~ $_SS_RE_MHD ]]; then
    _ss_secs "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    echo "interval $_ss_s"
    return 0
  fi
  rest=$v
  out=""
  while :; do
    case $rest in
      *,*) part=${rest%%,*}; rest=${rest#*,}; more=1 ;;
      *) part=$rest; more=0 ;;
    esac
    _ss_trim "$part"
    [[ $_ss_t =~ $_SS_RE_HHMM ]] || return 2
    out="$out $_ss_t"
    [ "$more" = 1 ] || break
  done
  echo "times$out"
}
