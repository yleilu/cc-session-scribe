#!/usr/bin/env bash
# Run the test suite on the test VM.
# Usage: SS_VM=<user@host> tests/vm/run-suite.sh [file-regex] [name-regex]
# The host comes only from SS_VM. No committed file holds it.
set -u

if [ -z "${SS_VM:-}" ]; then
  echo 'run-suite.sh: set SS_VM to the test VM host (project CLAUDE.md, Test environment)' >&2
  exit 2
fi

here=$(cd "$(dirname "$0")" && pwd -P)
top=$(git -C "$here" rev-parse --show-toplevel) || exit 2

# Sync into the dev dir. Never write to ~/cc-session-scribe/ on the VM.
rsync -az --delete --exclude=.git --filter=':- .gitignore' \
  "$top/" "$SS_VM:~/cc-session-scribe-dev/" || exit $?

args=''
for a in "$@"; do
  args="$args $(printf '%q' "$a")"
done
# SS_BASH (default bash) runs the runner and each test. A local $HOME prefix is
# read as the remote $HOME, so SS_BASH=~/opt/bash-3.2/bin/bash works from the Mac.
sb="${SS_BASH:-bash}"
case "$sb" in "$HOME"/*) sb="\$HOME/${sb#"$HOME"/}" ;; esac
# A bash shim first on PATH makes "env bash" in a script resolve to the same bash.
ssh "$SS_VM" "cd ~/cc-session-scribe-dev && sb=\$(command -v $sb) && mkdir -p .shim && ln -sf \"\$sb\" .shim/bash && PATH=\"\$PWD/.shim:\$PATH\" \"\$sb\" tests/run.sh$args"
