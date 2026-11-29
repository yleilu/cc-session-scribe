#!/usr/bin/env bash
# lib-job.sh: project identity (project ID, worktree merge and separate) and the job set.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Project identity and job set.
# bash 3.2: no associative arrays, no mapfile.

# _ss_canon <dir>: the canonical path of a dir. The input when the dir is missing.
_ss_canon() {
  (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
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

# ss_encode <path>: each character outside [A-Za-z0-9-] becomes -.
ss_encode() {
  printf '%s\n' "$1" | sed 's/[^A-Za-z0-9-]/-/g'
}

# ss_claude_root: the canonical ~/.claude project root.
ss_claude_root() {
  _ss_canon "$HOME/.claude"
}

# ss_claude_id: the project ID of ~/.claude.
ss_claude_id() {
  ss_encode "$(ss_claude_root)"
}

# ss_job_leads <root>: "<job>\t<job-dir>" for each lead that has the key in its frontmatter.
ss_job_leads() {
  local hits f job
  set -- "$1"/.claude/agents/*/agent.md
  [ -e "$1" ] || return 0
  # One grep over the glob finds the candidates. The frontmatter reader confirms each.
  hits=$(grep -l 'cc-session-scribe:' "$@" 2>/dev/null) || true
  [ -n "$hits" ] || return 0
  while IFS= read -r f; do
    job=$(ss_fm_value "$f" cc-session-scribe 2>/dev/null) || {
      ss_log - - job-lead-unreadable "file=$f"
      continue
    }
    [ -n "$job" ] || continue
    printf '%s\t%s\n' "$job" "$(dirname "$f")"
  done <<< "$hits"
}

# ss_disabled_jobs <root>: the job names of <root>/.claude/agents/disabled-jobs.
ss_disabled_jobs() {
  local f="$1/.claude/agents/disabled-jobs"
  [ -f "$f" ] || return 0
  awk '{ sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, ""); if ($0 != "" && $0 !~ /^#/) print }' "$f"
}

# _ss_in_list <list> <name>: exit 0 when the name is a line of the list.
_ss_in_list() {
  printf '%s\n' "$1" | grep -Fxq -- "$2"
}

# ss_job_set <cwd>: "<job>\t<project-id>\t<project-root>\t<job-dir>\t<project|global>".
ss_job_set() {
  local roots main wt croot job dir wdir wkey names="" disabled leads line
  roots=$(ss_roots "${1:-$PWD}")
  main=${roots%%"$SS_TAB"*}
  wt=${roots#*"$SS_TAB"}
  croot=$(ss_claude_root)

  # Project jobs. The main-root copy decides worktrees.
  leads=$(ss_job_leads "$main")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    job=$(printf '%s\n' "$line" | cut -f1)
    dir=$(printf '%s\n' "$line" | cut -f2-)
    names="$names$job$SS_NL"
    wkey=$(ss_fm_value "$dir/agent.md" worktrees 2>/dev/null) || wkey=""
    if [ "$wt" != "$main" ] && [ "$wkey" = separate ]; then
      wdir="$wt/.claude/agents/$(basename "$dir")"
      [ -f "$wdir/agent.md" ] || continue
      printf '%s\t%s\t%s\t%s\tproject\n' "$job" "$(ss_encode "$wt")" "$wt" "$wdir"
    else
      printf '%s\t%s\t%s\t%s\tproject\n' "$job" "$(ss_encode "$main")" "$main" "$dir"
    fi
  done <<< "$leads"

  # A job that only the worktree holds counts when its own copy says separate.
  if [ "$wt" != "$main" ]; then
    leads=$(ss_job_leads "$wt")
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      job=$(printf '%s\n' "$line" | cut -f1)
      dir=$(printf '%s\n' "$line" | cut -f2-)
      _ss_in_list "$names" "$job" && continue
      wkey=$(ss_fm_value "$dir/agent.md" worktrees 2>/dev/null) || wkey=""
      [ "$wkey" = separate ] || continue
      names="$names$job$SS_NL"
      printf '%s\t%s\t%s\t%s\tproject\n' "$job" "$(ss_encode "$wt")" "$wt" "$dir"
    done <<< "$leads"
  fi

  # The global jobs. The ~/.claude project has no second copy.
  [ "$main" != "$croot" ] || return 0
  disabled=$(ss_disabled_jobs "$main")
  leads=$(ss_job_leads "$croot")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    job=$(printf '%s\n' "$line" | cut -f1)
    dir=$(printf '%s\n' "$line" | cut -f2-)
    _ss_in_list "$names" "$job" && continue
    _ss_in_list "$disabled" "$job" && continue
    printf '%s\t%s\t%s\t%s\tglobal\n' "$job" "$(ss_encode "$croot")" "$croot" "$dir"
  done <<< "$leads"
}
