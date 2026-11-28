---
title: cc-session-scribe Milestones
created: 2026-05-30T22:15:06+08:00
tags:
  - index
  - cc-session-scribe
  - milestones
type: index
related:
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/core]]"
---

# cc-session-scribe — Milestones

This folder holds the milestone records of cc-session-scribe, one file for each milestone. The
`status:` field of each record gives the state of that milestone.

| ID | Record |
|---|---|
| M0 | [[cc-session-scribe/docs/milestones/m0-plugin-skeleton\|M0 — Plugin skeleton & hook wiring]] |
| M1 | [[cc-session-scribe/docs/milestones/m1-scribe\|M1 — Scribe (multi-job)]] |
| M2 | [[cc-session-scribe/docs/milestones/m2-dream\|M2 — Dream]] |
| M3 | [[cc-session-scribe/docs/milestones/m3-authoring-distribution\|M3 — Authoring, examples & distribution]] |

## Notes

- The dependencies set the order. The order is not rigid. M0, M1 and M2 build on each other. M3
  work can start when M1 and M2 are stable.
- Each milestone adds to the one before it. A test on the OCI VM must be able to check each
  milestone. Never test on the dev Mac.
- Before you add a spec for a milestone, check the milestone against the test in the
  principles. The test asks these questions: does the milestone keep the detail with the user,
  add no third pipeline, stay within the four provisions, keep the jobs independent and keep the
  permissions minimal?
- A new milestone gets the next free serial ID and a new file `m<n>-<slug>.md` in this folder.
  Its audit log is `docs/audit/milestones/m<n>-<slug>.jsonl`.
