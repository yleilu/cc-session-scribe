---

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
