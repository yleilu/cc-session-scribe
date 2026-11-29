---
cc-session-scribe: daily-journal      # framework key: identification
template: daily-journal@v1
scribe-cadence: 5msg | 30m
dream-schedule: "02:00"
worktrees: merge
sync: ["~/.claude", '~/notes dir']
write-back:                           # a block list of entries
  - {from: journal, to: "<project-root>/daily-journal", method: copy}
  # a comment line inside the block
  - from: code
    to: "<project-root>"
    method: git
    ref: dream/out
    allow: [merge]
skills:
  - {name: asd-ste100-skill, helpers: [dream]}
  - {name: asd-ste100-patches, helpers: [dream]}

  - linear-workflow
services:
  - name: linear
    mcp: https://mcp.linear.app/mcp
    credential: env:LINEAR_API_KEY
    hosts: [api.linear.app]

compact-after-dream: true
compact-at: 50%
session-budget-usd: 20
monthly-budget-usd: 40
deny: [secrets/*, "*.pem2"]
name: cc-session-scribe/<project-id>/daily-journal
model: claude-haiku-5-5
tools:
  - type: agent_toolset_20260401
    default_config: {permission_policy: {type: always_allow}}
    configs: [{name: web_search, enabled: false}]
metadata: {project: <project-id>, job: daily-journal}
foo: bar
multiagent:
  type: multiagent_20261001
  subagents:
    type: enabled
    predefined_agents: [./scribe/agent.md, ./dream/agent.md]
---
First copy each new upload of the header into /workspace.
- skills: this body line starts with a dash and stays.
