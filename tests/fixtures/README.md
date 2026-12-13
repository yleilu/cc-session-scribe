# API fixtures

The stub `ant` replays these files. Each file has one of two origins:

- **recorded**: output of a free `list` or `retrieve` call against the real API, after `tests/vm/sanitize.sh`.
- **synthetic**: written by hand or built with `jq` from a recorded file or from the API docs. Task 25 checks each synthetic fixture against the real API.

## Sanitizing

`tests/vm/record-fixtures.sh` reads the object IDs from the spike note at run time, calls `ant` on the VM and writes the raw output to `~/vmtest/raw/` on the VM. Raw output never leaves that folder. `tests/vm/sanitize.sh` then:

- maps each cloud ID to `<prefix>_01TEST<n>` in the order of first appearance, with one map for all files, so that the links between objects stay;
- removes each workspace ID value;
- changes the name prefix `cc-session-scribe-spike/spike/spikejob` to `cc-session-scribe/-test-project/testjob`;
- changes the VM home path to `/home/test`.

The four list outputs keep only the objects whose name starts with `cc-session-scribe-spike/`.

## Recorded fixtures

| Fixture | Source |
|---|---|
| `session-s2.json` | `ant beta:sessions retrieve` of a `terminated` spike session. The shape source of the session fixtures. The embedded agent snapshot holds the spike prompts. The memory store `mount_path` keeps the unsanitized spike name `cc-session-scribe-spike-spike-spikejob` (the mapping changes only `/`-form names) |
| `events-s2.jsonl` | `ant beta:sessions:events list` of the same session. 144 events of 15 types |
| `threads-s2.jsonl` | `ant beta:sessions:threads list` of the same session |
| `files-scope-s2.jsonl` | `ant beta:files list --scope-id` of the same session |
| `resources-s3-page.jsonl` | `ant beta:sessions:resources list --limit 3 --max-items 3` of a session with 500 resources. The CLI follows `next_page` by itself, so `--max-items 3` keeps one page of three rows |
| `memories.jsonl` | `ant beta:memory-stores:memories list --path-prefix /` of the spike store |
| `agents.jsonl`, `environments.jsonl`, `memory-stores.jsonl` | the `list` command with `--max-items -1`, after the scope filter |
| `vaults.jsonl` | the `vaults` list after the scope filter. It is empty: the org holds no vault with the spike prefix, and a vault create is not a free call. The vault shape comes from the API docs |
| `apply-dry-run-unchanged.txt` | `ant apply --dry-run -v --lock-file` on the spike job with its own lock file |

## Synthetic fixtures

| Fixture | Built from |
|---|---|
| `session-idle.json` | synthetic. The shape of `session-s2.json`, `status: idle`, `usage.list_cost.amount` `"3"`, budget amount `"2000"`. Amounts are cents in a string |
| `session-budget-reached.json` | synthetic. The same shape, `status: idle`, `usage.list_cost.amount` `"4"`, budget amount `"1"` |
| `session-running.json` | synthetic. `session-idle.json` with `status: running` |
| `session-create.json` | synthetic. `session-idle.json` with zero usage, zero stats and no resources |
| `events-s6.jsonl` | synthetic. One `user.message` with `processed_at`, then `session.status_idle` with `stop_reason.type: budget_reached`. The event shapes come from a real budget pause of a spike session |
| `lock-spike.json` | synthetic. The field names of the spike `--lock-file` (`version`, `origin`, `resources`; each resource has `kind`, `id`, `hash`, `remote_hash`, `stamp`, and agents also have `version`). The keys use the placeholder `<EXPORT>` |
| `resource-add.json` | synthetic. The shape of one row of `resources-s3-page.jsonl`, with the spike `mount_path` of a late upload |
| `file-upload.json` | synthetic. The shape of one row of `files-scope-s2.jsonl`, with an `expires_at` and no `scope` |
| `events-send.json` | synthetic. The `{data: [event]}` form of `ant beta:sessions:events send`, with `processed_at: null` for a queued event |
| `credential-create.json` | synthetic. The `environment_variable` credential of the API docs. The response holds no secret value |
| `apply-dry-run-new.txt` | synthetic. A real `ant apply --dry-run -v` against a lock file that does not exist, with the organization, the workspace and the paths replaced |
| `apply-yes.txt` | synthetic. The rows of `ant apply --yes` of the spike note, with fixture IDs |
| `files-scope-journal.jsonl` | synthetic. The shape of `files-scope-s2.jsonl`: one `downloadable: false` input copy and one `downloadable: true` output `journal--2026-11-29.md` of 6 bytes |
| `events-unprocessed.jsonl` | synthetic. The shape of `events-s2.jsonl`: one `session.status_running`, then one `user.message` with `processed_at: null` (a queued message) |
| `events-requires-action.jsonl` | synthetic. The shape of `events-s2.jsonl`: one `user.message`, one `agent.tool_use` that waits for confirmation, then `session.status_idle` with `stop_reason.type: requires_action` and `event_ids` that name the tool use. The `stop_reason` shape comes from the API docs |

`tests/test_repo.sh` checks that no real cloud ID is in the tree, that each fixture exists and that this file marks each synthetic fixture.
