#!/usr/bin/env bash
# Sanitize the raw API output before it enters the repository.
# Usage: sanitize.sh <raw-dir> <out-dir>
# - Maps each cloud ID to <prefix>_01TEST<n>, in the order of first appearance
#   (files in name order). One map for all files, so the links between objects stay.
# - Removes each workspace ID value.
# - Changes the spike name prefix to the test project name.
# - Changes the VM home path.
set -eu

raw="${1:?usage: sanitize.sh <raw-dir> <out-dir>}"
out="${2:?usage: sanitize.sh <raw-dir> <out-dir>}"
[ -d "$raw" ] || { echo "sanitize.sh: no raw dir $raw" >&2; exit 2; }
mkdir -p "$out"

umask 077
map="$raw/.idmap.sed"
files=$(cd "$raw" && LC_ALL=C ls | grep -v '^\.')

# An ID is a lower-case prefix, "_01" and 8 or more alphanumeric characters.
( cd "$raw" && for f in $files; do
    grep -oE '\b[a-z]+_01[A-Za-z0-9]{8,}\b' "$f" || true
  done ) | awk '!seen[$0]++' | awk '{
    split($0, p, "_"); n[p[1]]++
    printf "s/%s/%s_01TEST%d/g\n", $0, p[1], n[p[1]]
  }' > "$map"

for f in $files; do
  sed -E -f "$map" "$raw/$f" \
    | sed -E \
        -e 's/wrkspc_[A-Za-z0-9]+//g' \
        -e 's#cc-session-scribe-spike/spike/spikejob#cc-session-scribe/-test-project/testjob#g' \
        -e 's#/home/[A-Za-z0-9_.-]+#/home/test#g' \
    > "$out/$f"
done
