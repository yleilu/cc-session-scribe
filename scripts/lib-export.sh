#!/usr/bin/env bash
# lib-export.sh: the source and the hash of the job files, and their export for ant apply.
# Sourced by lib.sh. Serves docs/specs/overview.md -> Apply gate and The background apply.
# bash 3.2: no associative arrays, no mapfile.

# _ss_job_files <job-dir>: each file under the dir, relative, sorted.
_ss_job_files() {
  (cd "$1" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
}

# ss_job_source <job-dir>: "git" when the dir is in a work tree and HEAD holds each file
# on disk. Else "disk". Two git calls in all: the work-tree check, then one batch check.
ss_job_source() {
  local info prefix files want have
  info=$(git -C "$1" rev-parse --is-inside-work-tree --show-prefix 2>/dev/null) || { echo disk; return 0; }
  [ "$(printf '%s\n' "$info" | sed -n 1p)" = true ] || { echo disk; return 0; }
  prefix=$(printf '%s\n' "$info" | sed -n 2p)
  files=$(_ss_job_files "$1")
  [ -n "$files" ] || { echo disk; return 0; }
  want=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
  have=$(printf '%s\n' "$files" | sed "s|^|HEAD:$prefix|" |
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
# write them to <export-dir>/keys.json. Prints the files that ant apply names.
ss_export() {
  local pid="$1" job="$2" jd="$3" source="$4" dir src rel f tmp rc=0
  dir=$(ss_export_dir "$pid" "$job") || return 1
  src="$dir/src"
  rm -rf "$src" "$dir/keys.json"
  mkdir -p "$src" || return 1
  if [ "$source" = git ]; then
    while IFS= read -r rel; do
      mkdir -p "$src/$(dirname "$rel")" || return 1
      git -C "$jd" show "HEAD:./$rel" > "$src/$rel" || return 1
    done < <(git -C "$jd" ls-tree -r --name-only HEAD -- .)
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
