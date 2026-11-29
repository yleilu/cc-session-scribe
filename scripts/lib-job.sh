#!/usr/bin/env bash
# lib-job.sh: project identity (project ID, worktree merge and separate) and the job set.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Project identity and job set.
# bash 3.2: no associative arrays and no bash 4 array builtins.

# _ss_canon <dir>: the canonical path of a dir. The input when the dir is missing.
_ss_canon() {
  (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# ss_agents_rel <root>: sets SS_AGENTS_REL, the job dir parent below <root>. It is "agents" for the
# ~/.claude project root (global jobs live at ~/.claude/agents/<job>/) and ".claude/agents" for
# each other root. It forks only when HOME changes.
ss_agents_rel() {
  if [ "${_SS_CROOT_HOME:-}" != "$HOME" ]; then
    _SS_CROOT=$(ss_claude_root)
    _SS_CROOT_HOME=$HOME
  fi
  if [ "$1" = "$_SS_CROOT" ]; then SS_AGENTS_REL=agents; else SS_AGENTS_REL=.claude/agents; fi
}

# ss_roots <cwd>: "<main-root>\t<worktree-root>". Both are the cwd outside a repository.
ss_roots() {
  local cwd common top out
  cwd=$(_ss_canon "${1:-$PWD}")
  if out=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir --show-toplevel 2>/dev/null) &&
    [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 2 ]; then
    common=$(printf '%s\n' "$out" | sed -n 1p)
    top=$(printf '%s\n' "$out" | sed -n 2p)
    printf '%s\t%s\n' "$(_ss_canon "$(dirname "$common")")" "$(_ss_canon "$top")"
  else
    printf '%s\t%s\n' "$cwd" "$cwd"
  fi
}

# ss_encode <path>: each character outside [A-Za-z0-9-] becomes one - for each UTF-16 unit, the
# same as Claude Code: a 4-byte UTF-8 character gives --. It reads bytes in the C locale, so
# that no locale changes the result: drop each continuation byte, then change each other byte.
ss_encode() {
  local lead4=$'\xf0'-$'\xf7' cont=$'\x80'-$'\xbf'
  printf '%s\n' "$1" | LC_ALL=C sed -e "s/[$lead4]/--/g" -e "s/[$cont]//g" -e 's/[^A-Za-z0-9-]/-/g'
}

# ss_claude_root: the canonical ~/.claude project root.
ss_claude_root() {
  _ss_canon "$HOME/.claude"
}

# ss_claude_id: the project ID of ~/.claude.
ss_claude_id() {
  ss_encode "$(ss_claude_root)"
}

# ss_job_name_ok <name>: exit 0 for a job name of the letters, the digits, ".", "_" and "-",
# other than "." and "..". A lead with another name is no job.
ss_job_name_ok() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$1" != . ] && [ "$1" != .. ]
}

# _ss_job_leads_fm <root>: "<job>\t<job-dir>\t<worktrees>\t<frontmatter-json>" for each lead
# that has the key in its frontmatter. Each lead is parsed one time, and one jq call reads the
# job name and the worktrees key of all leads.
_ss_job_leads_fm() {
  local hits f line i=0 dirs=() fms=()
  ss_agents_rel "$1"
  set -- "$1/$SS_AGENTS_REL"/*/agent.md
  [ -e "$1" ] || return 0
  # One grep over the glob finds the candidates. The frontmatter reader confirms each.
  hits=$(grep -l 'cc-session-scribe:' "$@" 2>/dev/null) || true
  [ -n "$hits" ] || return 0
  while IFS= read -r f; do
    if _ss_fm_parse "$f" 2>/dev/null; then
      dirs[${#dirs[@]}]=${f%/agent.md}
      fms[${#fms[@]}]=$SS_FM_JSON
    else
      ss_log - - job-lead-unreadable "file=$f"
    fi
  done <<< "$hits"
  [ "${#dirs[@]}" -gt 0 ] || return 0
  while IFS= read -r line; do
    case $line in
      "$SS_TAB"*) ;;
      *)
        if ss_job_name_ok "${line%%"$SS_TAB"*}"; then
          printf '%s\t%s\t%s\n' "${line%%"$SS_TAB"*}" "${dirs[$i]}" "${line#*"$SS_TAB"}$SS_TAB${fms[$i]}"
        else
          ss_log - - job-name-invalid "file=${dirs[$i]}/agent.md"
        fi ;;
    esac
    i=$((i + 1))
  done <<< "$(printf '%s\n' "${fms[@]}" | jq -r '[(."cc-session-scribe" // "" | tostring), (.worktrees // "" | tostring)] | @tsv')"
}

# ss_job_leads <root>: "<job>\t<job-dir>" for each lead that has the key in its frontmatter.
ss_job_leads() {
  _ss_job_leads_fm "$1" | cut -f1,2
}

# ss_disabled_jobs <root>: the job names of <root>/.claude/agents/disabled-jobs.
ss_disabled_jobs() {
  ss_agents_rel "$1"
  local f="$1/$SS_AGENTS_REL/disabled-jobs"
  [ -f "$f" ] || return 0
  awk '{ sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, ""); if ($0 != "" && $0 !~ /^#/) print }' "$f"
}

# ss_job_set <cwd> [<roots>]: "<job>\t<project-id>\t<project-root>\t<job-dir>\t<project|global>\t<fm-json>".
# The last column is the frontmatter JSON of the lead in <job-dir> (ss_fm_json), so that a
# caller never parses the lead again. A caller that has the ss_roots line of <cwd> can give it
# as <roots>, so that the git calls of ss_roots run only one time.
ss_job_set() {
  local roots="${2:-}" main wt croot job dir wkey fm wdir names="" disabled leads line mid wid
  [ -n "$roots" ] || roots=$(ss_roots "${1:-$PWD}")
  main=${roots%%"$SS_TAB"*}
  wt=${roots#*"$SS_TAB"}
  croot=$(ss_claude_root)
  _SS_CROOT=$croot _SS_CROOT_HOME=$HOME   # the job-reading subshells below reuse it
  mid=$(ss_encode "$main")
  wid=$mid
  [ "$wt" = "$main" ] || wid=$(ss_encode "$wt")

  # Project jobs. The main-root copy decides worktrees.
  leads=$(_ss_job_leads_fm "$main")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    job=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
    dir=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
    wkey=${line%%"$SS_TAB"*} fm=${line#*"$SS_TAB"}
    names="$names$job$SS_NL"
    if [ "$wt" != "$main" ] && [ "$wkey" = separate ]; then
      ss_agents_rel "$wt"
      wdir="$wt/$SS_AGENTS_REL/$(basename "$dir")"
      [ -f "$wdir/agent.md" ] || continue
      if ! _ss_fm_parse "$wdir/agent.md" 2>/dev/null; then
        ss_log - - job-lead-unreadable "file=$wdir/agent.md"
        continue
      fi
      printf '%s\t%s\t%s\t%s\tproject\t%s\n' "$job" "$wid" "$wt" "$wdir" "$SS_FM_JSON"
    else
      printf '%s\t%s\t%s\t%s\tproject\t%s\n' "$job" "$mid" "$main" "$dir" "$fm"
    fi
  done <<< "$leads"

  # A job that only the worktree holds counts when its own copy says separate.
  if [ "$wt" != "$main" ]; then
    leads=$(_ss_job_leads_fm "$wt")
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      job=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
      dir=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
      wkey=${line%%"$SS_TAB"*} fm=${line#*"$SS_TAB"}
      case "$SS_NL$names" in *"$SS_NL$job$SS_NL"*) continue ;; esac
      [ "$wkey" = separate ] || continue
      names="$names$job$SS_NL"
      printf '%s\t%s\t%s\t%s\tproject\t%s\n' "$job" "$wid" "$wt" "$dir" "$fm"
    done <<< "$leads"
  fi

  # The global jobs. The ~/.claude project has no second copy.
  [ "$main" != "$croot" ] || return 0
  leads=$(_ss_job_leads_fm "$croot")
  [ -n "$leads" ] || return 0
  disabled=$(ss_disabled_jobs "$main")
  mid=$(ss_encode "$croot")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    job=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
    dir=${line%%"$SS_TAB"*} line=${line#*"$SS_TAB"}
    fm=${line#*"$SS_TAB"}
    case "$SS_NL$names" in *"$SS_NL$job$SS_NL"*) continue ;; esac
    case "$SS_NL$disabled$SS_NL" in *"$SS_NL$job$SS_NL"*) continue ;; esac
    printf '%s\t%s\t%s\t%s\tglobal\t%s\n' "$job" "$mid" "$croot" "$dir" "$fm"
  done <<< "$leads"
}
