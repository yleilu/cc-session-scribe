#!/bin/bash
# tools/test-reinstall.sh — MAINTAINER test/migration reinstall helper for the
# cc-session-scribe plugin. Re-applies the in-progress WORKING TREE to an install,
# deterministically, for the migrate -> test loop.
#
#   tools/test-reinstall.sh --vm             # rsync + (re)install on the OCI VM (integration test)
#   tools/test-reinstall.sh --local --yes    # reinstall on the LIVE dev Mac (go-live; needs --yes)
#
# NOT a user install path — end users follow the README marketplace flow. This lives
# OUTSIDE scripts/ on purpose: scripts/ is copied into the plugin cache; this must not be.
#
# Determinism: the plugin cache is version-keyed (.../<plugin>/<version>/), so a
# same-version `plugin update` silently no-ops. This always UNINSTALLS + removes the
# version cache dir + reinstalls, then VERIFIES the cache equals the source (diff over
# the runtime dirs) — failing loudly rather than leaving stale code "live".
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="$(jq -r .name "$REPO_ROOT/.claude-plugin/plugin.json")"
VERSION="$(jq -r .version "$REPO_ROOT/.claude-plugin/plugin.json")"
MARKET="$(jq -r .name "$REPO_ROOT/.claude-plugin/marketplace.json")"
# The VM host comes only from the environment. No committed file holds it.
VM_HOST="${SS_VM_HOST:-${SS_VM:-}}"

usage(){ echo "usage: tools/test-reinstall.sh (--vm | --local [--yes])" >&2; exit 2; }

TARGET=""; YES=0
for a in "$@"; do
  case "$a" in
    --vm) TARGET=vm ;;
    --local) TARGET=local ;;
    --yes) YES=1 ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $a" >&2; usage ;;
  esac
done
[[ -n "$TARGET" ]] || usage

# Emit the deterministic reinstall+verify command sequence for the TARGET shell.
# $HOME / $CACHE / $sub / $FAILED stay literal (escaped) so the EXECUTING shell (local
# bash, or the VM's bash over ssh) expands them; $cb (claude bin), $src (marketplace
# source dir) and the manifest values are interpolated here. The verify is the gate.
build_cmds(){  # <claude_bin> <market_src>
  local cb="$1" src="$2"
  cat <<CMDS
set -uo pipefail
CACHE="\$HOME/.claude/plugins/cache/$MARKET/$PLUGIN/$VERSION"
echo "reinstall: uninstall (if present)"; $cb plugin uninstall $PLUGIN 2>/dev/null || true
echo "reinstall: drop version-keyed cache \$CACHE"; rm -rf "\$CACHE"
echo "reinstall: marketplace add/update + install"
$cb plugin marketplace add "$src" 2>/dev/null || $cb plugin marketplace update $MARKET 2>/dev/null || true
$cb plugin install ${PLUGIN}@${MARKET}
echo "verify: source<->cache compare (runtime dirs)"
FAILED=
for sub in scripts hooks commands skills; do
  [ -d "$src/\$sub" ] || continue
  if diff -rq "$src/\$sub" "\$CACHE/\$sub" >/dev/null 2>&1; then echo "  ok: \$sub"; else echo "  FAIL: \$sub differs"; FAILED=1; fi
done
if [ -n "\$FAILED" ]; then echo "VERIFY_FAILED (cache != source — stale install)"; exit 1; fi
echo "VERIFY_OK cache=\$CACHE"
CMDS
}

if [[ "$TARGET" == local ]]; then
  [[ "$YES" == 1 ]] || { echo "refusing: --local touches the LIVE dev Mac; pass --yes" >&2; exit 2; }
  echo "[local] reinstalling from $REPO_ROOT"
  bash -c "$(build_cmds claude "$REPO_ROOT")" || { echo "[local] FAILED — cache may be stale; do NOT trust the live plugin" >&2; exit 1; }
  echo "[local] DONE — restart Claude Code to apply, then smoke-check ~/.cc-session-scribe/log after the next observed Stop"
else
  [[ -n "$VM_HOST" ]] || { echo "set SS_VM (or SS_VM_HOST) to the test VM host" >&2; exit 2; }
  echo "[vm] rsync working tree -> $VM_HOST:~/cc-session-scribe"
  rsync -az --delete --exclude='.git' "$REPO_ROOT/" "$VM_HOST:cc-session-scribe/" || { echo "[vm] rsync FAILED" >&2; exit 1; }
  echo "[vm] reinstalling on the VM"
  ssh "$VM_HOST" bash -s <<<"$(build_cmds '$HOME/.local/bin/claude' '$HOME/cc-session-scribe')" || { echo "[vm] FAILED" >&2; exit 1; }
  echo "[vm] DONE — the plugin copy on the VM matches the working tree"
fi
