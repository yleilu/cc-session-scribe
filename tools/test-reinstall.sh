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
TMUX_SESSION="cc-session-scribe"
VM_HOST="${SS_VM_HOST:-ubuntu@158.179.177.121}"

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
for sub in scripts hooks agents; do
  [ -d "$src/\$sub" ] || continue
  if diff -rq "$src/\$sub" "\$CACHE/\$sub" >/dev/null 2>&1; then echo "  ok: \$sub"; else echo "  FAIL: \$sub differs"; FAILED=1; fi
done
if [ -n "\$FAILED" ]; then echo "VERIFY_FAILED (cache != source — stale install)"; exit 1; fi
echo "VERIFY_OK cache=\$CACHE"
CMDS
}

# 3ST-10 guard — worker-completion-contract consistency (LIVE deploy only).
# lib.sh accepts ONLY the bare sentinel  <TOKEN>[: =]+(wrote|noop)  (TOKEN = SCRIBE_RESULT |
# DREAM_RESULT); it CANNOT parse the legacy nonce form  <TOKEN>(<nonce>): wrote . Reinstalling
# this bare-matcher framework while a registered ~/.claude/agents job-agent still emits the nonce
# form aborts EVERY dispatch until the agents are flipped (the 2026-06-23 ~6.5h broken window —
# an explicit reinstall of in-progress code before the atomic agent flip). Refuse unless they agree.
guard_local_contract(){  # <repo_root>
  local src="$1" agents="$HOME/.claude/agents"
  [ -d "$agents" ] || return 0
  if grep -qF '${token}[: =]+(wrote|noop)' "$src/scripts/lib.sh" 2>/dev/null; then
    local bad; bad=$(grep -rlE 'SCRIBE_RESULT\(|DREAM_RESULT\(' "$agents" 2>/dev/null || true)
    if [ -n "$bad" ]; then
      echo "[local] GUARD_FAIL (3ST-10): registered job-agent(s) still emit the legacy nonce sentinel," >&2
      echo "        which this bare-sentinel framework cannot parse — every dispatch would abort:" >&2
      printf '          - %s\n' $bad >&2
      echo "        Flip them to bare 'SCRIBE_RESULT/DREAM_RESULT: wrote|noop' BEFORE reinstalling" >&2
      echo "        (atomic cutover — framework and registered agents must agree). Aborting." >&2
      exit 1
    fi
    echo "[local] guard ok: framework=bare-sentinel; no registered agent emits the nonce form"
  else
    echo "[local] GUARD_WARN (3ST-10): bare-sentinel matcher not found in lib.sh — the worker-contract" >&2
    echo "        guard is calibrated to it; re-check the guard if the completion contract changed." >&2
  fi
}

if [[ "$TARGET" == local ]]; then
  [[ "$YES" == 1 ]] || { echo "refusing: --local touches the LIVE dev Mac; pass --yes" >&2; exit 2; }
  guard_local_contract "$REPO_ROOT"
  N=$(tmux list-windows -t "$TMUX_SESSION" 2>/dev/null | wc -l | tr -d ' ')
  echo "[local] killing tmux session '$TMUX_SESSION' (${N:-0} windows) so workers respawn cold on new code"
  tmux kill-session -t "$TMUX_SESSION" 2>/dev/null || true
  echo "[local] reinstalling from $REPO_ROOT"
  bash -c "$(build_cmds claude "$REPO_ROOT")" || { echo "[local] FAILED — cache may be stale; do NOT trust the live plugin" >&2; exit 1; }
  echo "[local] DONE — restart Claude Code to apply, then smoke-check ~/.cc-session-scribe/log after the next observed Stop"
else
  echo "[vm] rsync working tree -> $VM_HOST:~/cc-session-scribe"
  rsync -az --delete --exclude='.git' "$REPO_ROOT/" "$VM_HOST:cc-session-scribe/" || { echo "[vm] rsync FAILED" >&2; exit 1; }
  EXP=$(ssh "$VM_HOST" 'jq -r ".claudeAiOauth.expiresAt // 0" ~/.claude/.credentials.json 2>/dev/null' 2>/dev/null || echo 0)
  NOWMS=$(( $(date +%s) * 1000 ))
  if [[ "$EXP" =~ ^[0-9]+$ ]] && (( EXP < NOWMS )); then
    echo "[vm] WARN: VM claude OAuth token EXPIRED — turn-level tests will 401 until interactive /login (see the testing-on-vm skill)"
  fi
  echo "[vm] killing any VM test tmux session"; ssh "$VM_HOST" "tmux kill-session -t $TMUX_SESSION 2>/dev/null || true"
  echo "[vm] reinstalling on the VM"
  ssh "$VM_HOST" bash -s <<<"$(build_cmds '$HOME/.local/bin/claude' '$HOME/cc-session-scribe')" || { echo "[vm] FAILED" >&2; exit 1; }
  echo "[vm] DONE — dream runs directly on the VM (dream-trigger.sh; no launchd)"
fi
