#!/usr/bin/env bash
# lib-export.sh: the source and the hash of the job files, and their export for the apply program.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Apply gate and The background apply.
# bash 3.2: no associative arrays and no bash 4 array builtins.

# _ss_job_files <job-dir>: each file under the dir, relative, sorted. A .git file or dir at any
# depth is no job file: a job dir that is its own repository (or a submodule) holds one, and its
# content changes with each git operation. ss_export copies only these files.
_ss_job_files() {
  (cd "$1" && find . -name .git -prune -o -type f -print | sed 's|^\./||' | LC_ALL=C sort)
}

# ss_job_source <job-dir>: "git" when the dir is in a work tree and HEAD holds each file
# on disk. Else "disk". Two git calls in all: the work-tree check, then one batch check.
ss_job_source() {
  local info prefix files want have f
  info=$(git -C "$1" rev-parse --is-inside-work-tree --show-prefix 2>/dev/null) || { echo disk; return 0; }
  [ "$(printf '%s\n' "$info" | sed -n 1p)" = true ] || { echo disk; return 0; }
  prefix=$(printf '%s\n' "$info" | sed -n 2p)
  files=$(_ss_job_files "$1")
  [ -n "$files" ] || { echo disk; return 0; }
  want=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
  have=$(while IFS= read -r f; do printf 'HEAD:%s%s\n' "$prefix" "$f"; done <<< "$files" |
    git -C "$1" cat-file --batch-check 2>/dev/null | grep -c ' blob ' || true)
  if [ "$have" = "$want" ]; then echo git; else echo disk; fi
}

# ss_job_hash <job-dir> <git|disk>: one hash of the job files.
ss_job_hash() {
  local files f
  if [ "$2" = git ]; then
    git -C "$1" ls-tree -r HEAD -- . | ss_hash
    return
  fi
  files=()
  while IFS= read -r f; do files+=("$f"); done < <(_ss_job_files "$1")
  [ "${#files[@]}" -gt 0 ] || { printf '' | ss_hash; return; }
  (cd "$1" && shasum -a 256 -- "${files[@]}") | ss_hash
}

# ss_export <project-id> <job> <job-dir> <git|disk>: copy the job files to
# <export-dir>/src/, write the project ID, strip the framework keys of the lead and
# write them to <export-dir>/keys.json. Prints the files that the apply program names.
ss_export() {
  local pid="$1" job="$2" jd="$3" source="$4" dir src rel f tmp rc=0
  dir=$(ss_export_dir "$pid" "$job") || return 1
  src="$dir/src"
  rm -rf "$src" "$dir/keys.json"
  mkdir -p "$src" || return 1
  if [ "$source" = git ]; then
    while IFS= read -r -d '' rel; do
      mkdir -p "$src/$(dirname "$rel")" || return 1
      git -C "$jd" show "HEAD:./$rel" > "$src/$rel" || return 1
    done < <(git -C "$jd" ls-tree -r -z --name-only HEAD -- .)
  else
    while IFS= read -r rel; do
      mkdir -p "$src/$(dirname "$rel")" || return 1
      cp "$jd/$rel" "$src/$rel" || return 1
    done < <(_ss_job_files "$jd")
  fi
  tmp="$dir/.tmp"
  while IFS= read -r f; do
    case $(basename "$f") in
      agent.md | environment.yaml | memory_store.yaml)
        sed "s|<project-id>|$pid|g" "$f" > "$tmp" && mv "$tmp" "$f" || return 1
        ;;
    esac
  done < <(find "$src" -type f)
  ss_fm_json "$src/agent.md" > "$dir/keys.json" || return $?
  ss_fm_strip "$src/agent.md" > "$tmp" || rc=$?
  [ "$rc" = 0 ] || return "$rc"
  mv "$tmp" "$src/agent.md" || return 1
  printf '%s\n' src/agent.md src/environment.yaml src/memory_store.yaml
}

# --- The deny list ---

# ss_deny_match <relpath> [<extra-pattern>...]: exit 0 when the base name of the path matches
# a base pattern (SS_DENY_BASE) or an extra pattern. An extra pattern also matches the whole
# relative path. The patterns are shell case globs. This is the one definition of the list.
ss_deny_match() {
  local rel="$1" base p bp
  shift
  base="${rel##*/}"
  IFS=' ' read -r -a bp <<< "$SS_DENY_BASE"
  for p in "${bp[@]}" ${1+"$@"}; do
    case $base in $p) return 0 ;; esac
  done
  for p in ${1+"$@"}; do
    case $rel in $p) return 0 ;; esac
  done
  return 1
}

# --- Declared skills ---

# A skill name is <name> or <plugin>:<skill>. No "/", no leading ".", no newline.
_SS_JQ_SKILL_NAMES='
  def okpart: test("^[A-Za-z0-9_][A-Za-z0-9._-]*$") and (contains("\n") | not);
  def okname: type == "string" and (split(":") | length <= 2 and all(.[]; okpart));
  (.skills // []) | .[]
  | (if type == "string" then {name: .} else . end)
  | .name | if okname then . else error("skill-name-invalid") end'

# _ss_skill_names <keys-json>: each declared skill name, once, in order. Exit 1 on a bad name.
_ss_skill_names() {
  printf '%s' "$1" | jq -r "$_SS_JQ_SKILL_NAMES" | awk '!seen[$0]++'
  [ "${PIPESTATUS[1]}" = 0 ] || return 1
}

# _ss_deny_extras <keys-json>: the extra deny patterns of the job, one per line. Exit nonzero
# when the keys do not parse, deny is not a list, or a member is not a string (fail closed).
_ss_deny_extras() {
  printf '%s' "$1" | jq -r '(.deny // [])
    | if type != "array" then error("deny-not-list") else .[] end
    | if type == "string" then . else error("deny-member-not-string") end'
}

# ss_skill_resolve <project-root> <name>: print the skill dir. Exit 1 when no dir has a SKILL.md.
ss_skill_resolve() {
  local d m
  case $2 in
    *:*)
      # The version is the dir two levels above skills/<skill>. Sort by its numeric parts.
      m=$(for d in "$HOME/.claude/plugins/cache"/*/"${2%%:*}"/*/skills/"${2#*:}"; do
        [ -f "$d/SKILL.md" ] || continue
        printf '%s\t%s\n' "$(basename "$(dirname "$(dirname "$d")")")" "$d"
      done | awk -F'\t' '{ split($1, p, "."); printf "%09d%09d%09d\t%s\n", p[1] + 0, p[2] + 0, p[3] + 0, $2 }' |
        LC_ALL=C sort | tail -n 1 | cut -f2-)
      [ -n "$m" ] || return 1
      printf '%s\n' "$m"
      ;;
    *)
      for d in "$1/.claude/skills/$2" "$HOME/.claude/skills/$2"; do
        if [ -f "$d/SKILL.md" ]; then printf '%s\n' "$d"; return 0; fi
      done
      return 1
      ;;
  esac
}

# _ss_skill_files <dir>: each file of a skill dir, "./"-relative, NUL-separated, sorted. The skill
# top dir can be a symlink. No symlink below it is followed, so a link never exports its target.
_ss_skill_files() {
  (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z)
}

# ss_skill_hash <project-root> <keys-json>: one hash of each declared skill dir, minus the
# deny list. Prints nothing when the job declares no skill. Exit 1 when a skill does not resolve.
ss_skill_hash() {
  local names name dir f rel acc='' extras=() e dx
  names=$(_ss_skill_names "$2") || return 1
  [ -n "$names" ] || return 0
  dx=$(_ss_deny_extras "$2" 2>/dev/null) || { echo "deny is not a list of strings" >&2; return 1; }
  while IFS= read -r e; do [ -n "$e" ] && extras+=("$e"); done <<< "$dx"
  while IFS= read -r name; do
    dir=$(ss_skill_resolve "$1" "$name") || { echo "skill not found: $name" >&2; return 1; }
    acc="$acc@ $name"$'\n'
    while IFS= read -r -d '' f; do
      rel="${f#./}"
      ! ss_deny_match "$rel" ${extras[@]+"${extras[@]}"} || continue
      acc="$acc$(ss_hash < "$dir/$rel") $rel"$'\n'
    done < <(_ss_skill_files "$dir")
  done <<< "$(printf '%s\n' "$names" | LC_ALL=C sort)"
  printf '%s' "$acc" | ss_hash
}

# _ss_fm_append <file> <text>: add the text lines before the closing --- of the frontmatter.
# Exit 3 when the file has no frontmatter.
_ss_fm_append() {
  local tmp
  tmp=$(mktemp "$(dirname "$1")/.fm.XXXXXX") || return 1
  if APPEND="$2" awk '
    NR == 1 && !/^---[ \t]*$/ { exit 3 }
    /^---[ \t]*$/ { c++; if (c == 2) { print ENVIRON["APPEND"]; done = 1 } }
    { print }
    END { exit (done ? 0 : 3) }' "$1" > "$tmp"; then
    mv "$tmp" "$1"
  else
    rm -f "$tmp"
    return 3
  fi
}

# _ss_fm_has_key <file> <key>: exit 0 when the frontmatter holds the top-level key.
_ss_fm_has_key() {
  awk -v k="$2" '
    /^---[ \t]*$/ { c++; if (c == 2) exit; next }
    c == 1 && index($0, k ":") == 1 { found = 1; exit }
    END { exit (found ? 0 : 1) }' "$1"
}

# ss_export_skills <project-id> <job> <project-root>: copy each declared skill to
# <export-dir>/src/skills/<dirname>/ minus the deny list. Write "skills: [../skills/<dirname>, ...]"
# into each helper that gets a skill. Exit 4: a skill does not resolve. Exit 5: a name or a
# helper file that this function cannot use.
ss_export_skills() {
  local pid="$1" job="$2" dir src keys names name sdir dn f rel hf h list line extras=() e dx
  dir=$(ss_export_dir "$pid" "$job") || return 1
  src="$dir/src"
  keys=$(cat "$dir/keys.json") || return 1
  names=$(_ss_skill_names "$keys") || { ss_log "$pid" "$job" ERROR skill-name-invalid; return 5; }
  [ -n "$names" ] || return 0
  dx=$(_ss_deny_extras "$keys" 2>/dev/null) || { ss_log "$pid" "$job" ERROR deny-invalid; return 5; }
  while IFS= read -r e; do [ -n "$e" ] && extras+=("$e"); done <<< "$dx"
  while IFS= read -r name; do
    sdir=$(ss_skill_resolve "$3" "$name") || { ss_log "$pid" "$job" ERROR skill-missing "name=$name"; return 4; }
    dn="${name//:/-}"
    mkdir -p "$src/skills/$dn" || return 1
    while IFS= read -r -d '' f; do
      rel="${f#./}"
      ! ss_deny_match "$rel" ${extras[@]+"${extras[@]}"} || continue
      mkdir -p "$src/skills/$dn/$(dirname "$rel")" || return 1
      cp "$sdir/$rel" "$src/skills/$dn/$rel" || return 1
    done < <(_ss_skill_files "$sdir")
  done <<< "$names"
  for hf in "$src"/*/agent.md; do
    [ -f "$hf" ] || continue
    h=$(basename "$(dirname "$hf")")
    list=$(printf '%s' "$keys" | jq -r --arg h "$h" '
      (.skills // []) | .[] | (if type == "string" then {name: .} else . end)
      | select((.helpers // null) == null or ((.helpers | type) == "array" and (.helpers | index($h)) != null))
      | .name' | awk '!seen[$0]++')
    [ -n "$list" ] || continue
    line=''
    while IFS= read -r name; do line="$line${line:+, }../skills/${name//:/-}"; done <<< "$list"
    if _ss_fm_has_key "$hf" skills; then
      ss_log "$pid" "$job" ERROR helper-skills-key "helper=$h"
      return 5
    fi
    _ss_fm_append "$hf" "skills: [$line]" || { ss_log "$pid" "$job" ERROR helper-frontmatter "helper=$h"; return 5; }
  done
}

# --- Services and the vault ---

# One service per V line, one host per H line, one MCP server per S line. A bad value is an error.
_SS_JQ_SERVICES='
  def okname: type == "string" and test("^[A-Za-z0-9_-]+$") and (contains("\n") | not);
  def okhost: type == "string" and test("^[A-Za-z0-9*._-]+$") and (contains("\n") | not);
  def okurl: type == "string" and test("^https?://[A-Za-z0-9._~:/?#!$&()*+,;=%-]+$") and (contains("\n") | not);
  (.services // []) | if type != "array" then error("services") else . end | .[]
  | if type != "object" then error("service") else . end
  | (.name | if okname then . else error("name") end) as $n
  | ((.mcp // null) | if . == null then null elif okurl then . else error("mcp") end) as $u
  | ((.hosts // []) | if type == "array" and all(.[]; okhost) then . else error("hosts") end) as $hs
  | ("V " + $n), ($hs[] | "H " + .),
    (if $u then ("S " + $n + " " + $u),
       ("H " + ($u | capture("^https?://(?<h>[^/:?#]+)").h | if okhost then . else error("mcp host") end))
     else empty end)'

# _ss_env_add_hosts <file> <host>...: add each host, quoted, to allowed_hosts under limited
# networking, without a duplicate. The two forms: flow "config: {... networking: {type: limited}
# ...}" and a block "config:" with "  networking:" and "    type: limited". An existing flat
# list "allowed_hosts: [a, b]" in either form gets the new hosts. Exit 3 on each other form.
_ss_env_add_hosts() {
  local tmp merge=0 file="$1"
  shift
  grep -q 'allowed_hosts:' "$file" && merge=1
  tmp=$(mktemp "$(dirname "$file")/.env.XXXXXX") || return 1
  if MERGE="$merge" HOSTS="$(printf '%s\n' "$@")" awk '
    function leading(s) { match(s, /^ */); return RLENGTH }
    function merge(inner,   n, a, i, t, u, out, m, hs, h) {
      n = split(inner, a, ",")
      out = ""
      for (i = 1; i <= n; i++) {
        t = a[i]; gsub(/^[ \t]+|[ \t]+$/, "", t)
        if (t == "") continue
        out = out (out == "" ? "" : ", ") t
        u = t; gsub(/^["\047]|["\047]$/, "", u); seen[u] = 1
      }
      m = split(ENVIRON["HOSTS"], hs, "\n")
      for (i = 1; i <= m; i++) {
        h = hs[i]
        if (h == "" || (h in seen)) continue
        out = out (out == "" ? "" : ", ") "\"" h "\""
        seen[h] = 1
      }
      return out
    }
    /allowed_hosts:[ \t]*(#.*)?$/ { bad = 1 }
    /^config:[ \t]*\{/ && index($0, "networking: {type: limited") {
      k = index($0, "allowed_hosts: [")
      if (k) {
        st = k + length("allowed_hosts: [")
        e = index(substr($0, st), "]")
        if (!e) { bad = 1; print; next }
        print substr($0, 1, st - 1) merge(substr($0, st, e - 1)) substr($0, st + e - 1)
        done = 1
        next
      }
      pat = "networking: {type: limited}"
      i = index($0, pat)
      if (ENVIRON["MERGE"] == 1 || !i) { bad = 1; print; next }
      print substr($0, 1, i - 1) "networking: {type: limited, allowed_hosts: [" merge("") "]}" substr($0, i + length(pat))
      done = 1
      next
    }
    /networking:/ && !/^  networking:[ \t]*$/ && !/^config:[ \t]*\{/ { bad = 1 }
    /^config:[ \t]*$/ { inconf = 1; print; next }
    inconf && /^[^ \t#]/ { inconf = 0; innet = 0 }
    inconf && /^  networking:[ \t]*$/ { innet = 1; print; next }
    innet && /^[ \t]*(#.*)?$/ { print; next }
    innet && leading($0) <= 2 { innet = 0 }
    innet && leading($0) > 4 { bad = 1 }
    innet && /^    allowed_hosts: \[.*\][ \t]*$/ {
      st = index($0, "[")
      print "    allowed_hosts: [" merge(substr($0, st + 1, length($0) - st - 1 - (match($0, /[ \t]+$/) ? RLENGTH : 0) + 0)) "]"
      done = 1
      next
    }
    innet && /^    type: limited[ \t]*$/ {
      print
      if (ENVIRON["MERGE"] != 1) { print "    allowed_hosts: [" merge("") "]"; done = 1 }
      next
    }
    { print }
    END { exit (done && !bad ? 0 : 3) }' "$file" > "$tmp"; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    return 3
  fi
}

# _ss_fm_add_tools <file> <item>...: add each item at the end of the "tools:" block list of the
# frontmatter. Exit 3 when the file has no such block list.
_ss_fm_add_tools() {
  local file="$1" tmp items
  shift
  items=$(printf '%s\n' "$@")
  tmp=$(mktemp "$(dirname "$file")/.fm.XXXXXX") || return 1
  if ITEMS="$items" awk '
    function flush_items(   n, a, i) {
      n = split(ENVIRON["ITEMS"], a, "\n")
      for (i = 1; i <= n; i++) print ind "- " a[i]
      added = 1
    }
    NR == 1 && !/^---[ \t]*$/ { bad = 1; exit 3 }
    /^---[ \t]*$/ { c++ }
    c == 1 && mode == 0 && /^tools:[ \t]*$/ { mode = 1; print; next }
    c == 1 && mode == 0 && /^tools:/ { bad = 1; exit 3 }
    mode == 1 {
      if (/^[ \t]*(#.*)?$/) { pend = pend $0 "\n"; next }
      if (/^[ \t]*-([ \t]|$)/) {
        if (!seen) { match($0, /^[ \t]*/); ind = substr($0, 1, RLENGTH); seen = 1 }
        printf "%s", pend; pend = ""
        print
        next
      }
      if (/^[ \t]/) { printf "%s", pend; pend = ""; print; next }
      if (!seen) { bad = 1; exit 3 }
      flush_items()
      printf "%s", pend; pend = ""
      mode = 2
    }
    { print }
    END { if (bad || !added) exit 3 }' "$file" > "$tmp"; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    return 3
  fi
}

# ss_export_services <project-id> <job>: add the services of the job to the exported files and
# write src/vault.yaml. Prints "src/vault.yaml", or nothing for a job with no service.
# Exit 5: a file form that this function cannot edit. Exit 6: a bad service value.
ss_export_services() {
  local pid="$1" job="$2" dir src out hosts hf items block tag a b
  dir=$(ss_export_dir "$pid" "$job") || return 1
  src="$dir/src"
  out=$(jq -r "$_SS_JQ_SERVICES" "$dir/keys.json") || { ss_log "$pid" "$job" ERROR service-invalid; return 6; }
  [ -n "$out" ] || return 0
  if printf '%s\n' "$out" | awk '$1 == "V" && seen[$2]++ { d = 1 } END { exit !d }'; then
    ss_log "$pid" "$job" ERROR service-invalid name-duplicate
    return 6
  fi
  hosts=()
  while read -r tag a; do [ "$tag" = H ] && hosts+=("$a"); done < <(printf '%s\n' "$out" | awk '$1 == "H" && !seen[$2]++')
  if [ "${#hosts[@]}" -gt 0 ]; then
    _ss_env_add_hosts "$src/environment.yaml" "${hosts[@]}" ||
      { ss_log "$pid" "$job" ERROR environment-networking-form; return 5; }
  fi
  items=() block=''
  while read -r tag a b; do
    [ "$tag" = S ] || continue
    items+=("{type: mcp_toolset, mcp_server_name: $a, default_config: {permission_policy: {type: always_allow}}}")
    block="$block${block:+$'\n'}  - {type: url, name: $a, url: \"$b\"}"
  done <<< "$out"
  if [ "${#items[@]}" -gt 0 ]; then
    for hf in "$src"/*/agent.md; do
      [ -f "$hf" ] || continue
      ! _ss_fm_has_key "$hf" mcp_servers || { ss_log "$pid" "$job" ERROR helper-mcp-servers-key "file=$hf"; return 5; }
      _ss_fm_add_tools "$hf" "${items[@]}" &&
        _ss_fm_append "$hf" "mcp_servers:"$'\n'"$block" ||
        { ss_log "$pid" "$job" ERROR helper-frontmatter "file=$hf"; return 5; }
    done
  fi
  {
    echo 'type: vault'
    echo "display_name: cc-session-scribe/$pid/$job"
    echo "metadata: {project: $pid, job: $job}"
  } > "$src/vault.yaml" || return 1
  printf '%s\n' src/vault.yaml
}
