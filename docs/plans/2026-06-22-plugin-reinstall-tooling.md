---
title: Test/Migration Reinstall Helper — tools/test-reinstall.sh + plugin-reinstall skill
created: 2026-06-22T16:22:58+08:00
tags:
  - plan
  - cc-session-scribe
  - tooling
  - distribution
type: plan
related:
  - "[[docs/specs/distribution]]"
  - "[[.claude/skills/testing-on-vm/SKILL]]"
---

# Reinstall Helper — `tools/test-reinstall.sh` + `plugin-reinstall` skill

> **For agentic workers:** implement task-by-task; steps use `- [ ]` checkboxes.
> **Dev tooling — NO Linear proposal** (maintainer install plumbing, not a product/
> contract change). **Not a user install path** — end users follow the README
> marketplace flow.

**Goal:** one deterministic command to re-apply the in-progress **working-tree**
plugin to an install — `--vm` (integration test) or `--local` (dev-Mac go-live) —
for the migrate→test loop, replacing the manual reinstall steps. Plus a project-local
**`plugin-reinstall`** skill that documents the workflow.

**Why:** the manual reinstall is multi-step and has a footgun — the plugin cache is
**version-keyed** (`…/cc-session-scribe/<version>/`), so a same-version
`plugin update` silently no-ops and leaves stale code live. The script makes the
refresh **deterministic** (uninstall + reinstall) and **proves** it landed (source↔
cache compare) before reporting success.

## Design recap (user-approved)

| Decision | Choice |
|---|---|
| Form / name | `tools/test-reinstall.sh` (repo, **outside** `scripts/` so it's never copied into the cache) |
| Targets | parameterized `--vm` / `--local`, shared core |
| Refresh | **uninstall + reinstall + verify** (deterministic; no version churn) |
| Verify | **source↔cache content compare** (migration-agnostic — no per-migration marker) |
| `--local` safety | refuses without **`--yes`** (no interactive prompt); `--vm` runs freely |
| Process | dev tooling, no proposal; noted in `distribution.md`, not the README user-install |
| Skill | `.claude/skills/plugin-reinstall/SKILL.md` (dot-claude worktree, `project/cc-session-scribe`) |

**Resolved facts (from the live system, 2026-06-22):** marketplace `cc-session-scribe-dev`;
plugin `cc-session-scribe`; cache `~/.claude/plugins/cache/cc-session-scribe-dev/cc-session-scribe/<version>/`;
tmux session `cc-session-scribe`; VM `ubuntu@158.179.177.121`, repo `~/cc-session-scribe`;
install = `claude plugin marketplace add <path>` + `claude plugin install cc-session-scribe@cc-session-scribe-dev`.

---

## Phase 1 — Scaffold, args, constants

- [ ] **Create `tools/test-reinstall.sh`** (executable, `#!/bin/bash`, `set -uo pipefail`,
      bash-3.2 / BSD-safe). Header comment: *maintainer test/migration helper; NOT the
      user install path (users follow the README marketplace flow)*.
- [ ] **Resolve constants from the manifests (don't hardcode the version):**

```bash
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="$(jq -r .name "$REPO_ROOT/.claude-plugin/plugin.json")"            # cc-session-scribe
VERSION="$(jq -r .version "$REPO_ROOT/.claude-plugin/plugin.json")"        # 0.0.1
MARKET="$(jq -r .name "$REPO_ROOT/.claude-plugin/marketplace.json")"       # cc-session-scribe-dev
TMUX_SESSION="cc-session-scribe"
VM_HOST="ubuntu@158.179.177.121"; VM_REPO="cc-session-scribe"             # ~/cc-session-scribe on the VM
```

- [ ] **Arg parsing:** exactly one of `--vm` / `--local`; optional `--yes`. On bad
      args print usage to stderr and `exit 2`. On `--local` without `--yes`:
      `echo "refusing: --local needs --yes (touches the LIVE dev Mac)" >&2; exit 2`.

## Phase 2 — Shared helpers

- [ ] **`verify_cache <source_root> <cache_root> [runner]`** — prove the cache equals
      the source for the runtime dirs. `runner` is empty (local) or `ssh $VM_HOST`
      (VM). Compares `scripts/`, `hooks/`, `agents/` (the dirs that carry migrations):

```bash
verify_cache() {
  local src="$1" cache="$2" run="${3:-}" sub rc=0
  for sub in scripts hooks agents; do
    if ! $run diff -rq "$src/$sub" "$cache/$sub" >/dev/null 2>&1; then
      echo "VERIFY FAIL: '$sub' differs between source and cache (refresh did not land)" >&2
      rc=1
    fi
  done
  return $rc
}
```

- [ ] **`reinstall_core <runner> <market_source> <cache_parent>`** — the deterministic
      refresh, run locally or via `ssh`:

```bash
reinstall_core() {
  local run="$1" market_src="$2" cache_parent="$3"
  $run claude plugin uninstall "$PLUGIN" 2>/dev/null || true     # ok if not installed
  $run rm -rf "$cache_parent/$VERSION"                           # drop the version-keyed cache
  $run claude plugin marketplace add "$market_src" 2>/dev/null || \
    $run claude plugin marketplace update "$MARKET" 2>/dev/null || true   # add if new, else refresh
  $run claude plugin install "${PLUGIN}@${MARKET}"
}
```

(`marketplace add` is idempotent-ish: it errors if already added, so fall through to
`marketplace update`. The `rm -rf <version>` is the belt that defeats the
version-keyed-cache no-op.)

## Phase 3 — `--local` flow (dev Mac, live; needs `--yes`)

- [ ] Compute the local cache parent: `LOCAL_CACHE_PARENT="$HOME/.claude/plugins/cache/$MARKET/$PLUGIN"`.
- [ ] **Kill the live tmux session FIRST** (the reinstall gotcha): print the window
      count, then `tmux kill-session -t "$TMUX_SESSION" 2>/dev/null || true`.
- [ ] `reinstall_core "" "$REPO_ROOT" "$LOCAL_CACHE_PARENT"` (local marketplace source
      is the repo working tree).
- [ ] `verify_cache "$REPO_ROOT" "$LOCAL_CACHE_PARENT/$VERSION"` → on failure `exit 1`
      with the loud message.
- [ ] On success print: cache path + **"⟳ restart Claude Code to apply"** + smoke-check
      hint (`tail ~/.cc-session-scribe/log` after the next observed Stop).

## Phase 4 — `--vm` flow (OCI VM integration test)

- [ ] **rsync the working tree** (per `testing-on-vm`):
      `rsync -az --delete --exclude='.git' "$REPO_ROOT/" "$VM_HOST:~/$VM_REPO/"`.
- [ ] **Warn on expired VM auth** (the gotcha): read
      `ssh $VM_HOST 'jq -r .claudeAiOauth.expiresAt ~/.claude/.credentials.json'` and,
      if `< now*1000`, print a warning that turn-level tests will 401 until interactive
      `/login` (cross-ref `testing-on-vm`). Non-fatal (install still works).
- [ ] `VM_CACHE_PARENT='$HOME/.claude/plugins/cache/'"$MARKET/$PLUGIN"` (expanded on the VM).
- [ ] **Kill any VM test session:** `ssh $VM_HOST "tmux kill-session -t $TMUX_SESSION 2>/dev/null || true"`.
- [ ] `reinstall_core "ssh $VM_HOST" "~/$VM_REPO" "$VM_CACHE_PARENT"` (marketplace source =
      the synced VM repo).
- [ ] `verify_cache "$VM_REPO" "$VM_CACHE_PARENT/$VERSION" "ssh $VM_HOST"` (paths relative
      to the VM `$HOME`; resolve `~` on the VM side) → on failure `exit 1`.
- [ ] On success print the VM cache path + a note that the dream cycle runs **directly**
      on the VM (`dream-trigger.sh`, no launchd).

## Phase 5 — `plugin-reinstall` skill (dot-claude worktree)

- [ ] **Create `.claude/skills/plugin-reinstall/SKILL.md`** on the `project/cc-session-scribe`
      branch (the worktree mounted at `.claude/`). Frontmatter `name: plugin-reinstall`
      + a description whose triggers include: "reinstall the plugin", "update my local
      machine with the plugin", "go live with the migration", "refresh the VM plugin install".
- [ ] **Body covers:**
  - **When to use** — to apply an *already-verified* migration onto a machine; **not**
    the user install path (users → README marketplace flow).
  - **The command** — `bash tools/test-reinstall.sh --local --yes` (dev Mac) /
    `bash tools/test-reinstall.sh --vm` (VM); what each does.
  - **Gotchas** — kill-tmux-first (handled by the script); the version-keyed cache (why
    the script uninstalls); **restart Claude Code after `--local`**; VM auth expiry
    (cross-ref `[[testing-on-vm]]`).
  - **The verify gate** — the script exits non-zero if the cache ≠ source; never report
    "done" on a stale cache.
  - **Manual fallback** — the explicit steps (kill tmux → uninstall → rm cache →
    marketplace update → install → grep/diff verify → restart), in case the script fails.
  - **Boundary vs `testing-on-vm`** — that skill = VM env setup + seeding; this =
    the plugin install/reinstall workflow.
- [ ] **dot-claude-management check** before committing: new skill, confirm no trigger
      collision with `testing-on-vm` (distinct verbs — "reinstall/update plugin" vs
      "test on the VM"); both cross-reference.

## Phase 6 — Docs + verify the script itself

- [ ] **`docs/specs/distribution.md`** — under *Install*, add a one-line dev-note: the
      maintainer reinstall helper is `tools/test-reinstall.sh` (`--vm`/`--local`); the
      canonical user path stays the marketplace flow. (Spec touch — small, traces to the
      tooling; not a behavior change.)
- [ ] **Test the script on the VM first** (safe, disposable): `bash tools/test-reinstall.sh --vm`
      → expect rsync + idempotent install + **VERIFY pass** (cache == source). Re-run to
      confirm idempotency (uninstall+reinstall path). Deliberately stale the cache (edit a
      script, don't rsync) and confirm `--vm` still ends consistent / a tampered cache
      makes `verify_cache` **fail loudly**.
- [ ] **`bash -n tools/test-reinstall.sh`** + a shellcheck pass if available.
- [ ] **`--local --yes` is the real go-live** — run it only as the user-confirmed gate
      (it kills the live session + reinstalls), then restart Claude Code and smoke-check
      `~/.cc-session-scribe/log` on the next observed Stop.

## Commit footprint

- **cc-session-scribe** (`main`): `tools/test-reinstall.sh` + the `distribution.md` note
  → e.g. `chore(tools): add test/migration reinstall helper`.
- **dot-claude worktree** (`project/cc-session-scribe`): the skill →
  `feat(plugin-reinstall): add reinstall-workflow skill` (via `/commit`, per
  dot-claude-management).

## Out of scope

- Not the user install path (README unchanged).
- No dream **launchd** management (exists on the Mac; the VM runs `dream-trigger.sh`
  directly).
- The script can't restart Claude Code — it prints the reminder for `--local`.
