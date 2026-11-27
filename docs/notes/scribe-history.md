---
title: Scribe Spec History
created: 2026-11-27T16:45:26+08:00
tags:
  - note
  - cc-session-scribe
  - scribe
type: note
---

# Scribe Spec History

This note holds the status text and the migration history that were in
[[cc-session-scribe/docs/specs/scribe|the scribe spec]] before its migration to the spec
template on 2026-11-27. The spec keeps only the design. This text is a record. It is not
design, and it can be out of date.

## Status line at the top of the spec

> Status: design = headless `claude -p --resume` (3ST-7, LOCKED + VM-gate-verified 2026-06-23);
> this spec is the normative design. The framework **code** still uses the tmux transport — the
> code migration to the headless `ss_run_worker` primitive is the 3ST-7 code follow-up (a separate
> proposal; see *Porting & migration*).

## From *Trigger & front-end*

- `hook-dispatcher.sh` was "ported from the proven M1 scribe".

## From *Per-(session × job) warm workers*

- The worker-session-id "**replaces** the old deterministic tmux window name."
- On the out-of-scope write refusal: "the structural `acceptEdits` denial is a code-phase gate
  still to force-test (V5)".

## From *Caching*

- "**VM-verified (3ST-8):** a bare-resume out-of-scope write succeeded; re-passing the flags denied
  it on resume with `cache_read > 0`, `input_tokens ~= 2`."

## From *Porting & migration*

The spec renamed this section to *Headless transport* and kept its rules there.

> **Status:** this spec is the **design** (truth priority: spec > code). The framework **code** still
> uses the interactive-tmux transport; migrating it to the headless `ss_run_worker` primitive is the
> **3ST-7 code follow-up** (a separate proposal). The notes below describe the target headless
> design, not the current code.

- The headless transport **deletes** the entire pane-driving subsystem the M1 scribe relied on: the
  `cc-session-scribe` tmux session, `send-keys`, pane capture/polling, the `(-- INSERT --|❯ )` ready
  pattern, the trust-dialog false-match handling, the M1 cksum / quiescence pane-watch, and the
  per-turn nonce.
- **`spawn-worker.sh` is removed.** The new headless drive primitive is `ss_run_worker`.
- On the out-of-scope write refusal: "the structural `acceptEdits` denial is a code-phase gate still
  to force-test — V5".
- "the deny-on-prompt driver of the interactive transport is gone."
