---
title: Fixtures Spec History
created: 2026-11-27T16:47:35+08:00
tags:
  - note
  - cc-session-scribe
  - fixtures
type: note
related:
  - "[[cc-session-scribe/docs/specs/fixtures]]"
---

# Fixtures Spec History

This note holds status text that the spec migration on 2026-11-27 removed from
[[cc-session-scribe/docs/specs/fixtures|fixtures]]. A spec holds design only. The text below is
quoted from the spec as it was at commit `981df3b`, the baseline of the migration. It is a record, not design.

## Status line (old intro)

> Status: `live`. [...] The worker transport shown is the **headless `claude -p`
> design** (3ST-7); the framework code still uses tmux until the 3ST-7 code follow-up (truth
> priority: spec > code).

## Check marks (old *Design checks*)

Each design check had a ✅ mark (the check passed) or a ⚠️ mark (an open question, or a minor
point). The spec keeps the text of each check. The ⚠️ open questions moved to the
`## Open questions` section of the spec. The old `## Gaps surfaced (for action)` section also
moved there, except its `allow-bash` coverage item, which now follows the coverage matrix.
