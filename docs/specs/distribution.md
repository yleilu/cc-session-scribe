---
title: cc-session-scribe Spec — Authoring & Distribution
created: 2026-05-30T22:33:14+08:00
tags:
  - spec
  - cc-session-scribe
  - distribution
type: spec
related:
  - "[[cc-session-scribe/docs/core]]"
  - "[[cc-session-scribe/docs/principles]]"
  - "[[cc-session-scribe/docs/specs/fixtures]]"
---

# cc-session-scribe Spec — Authoring & Distribution

## Requirements

### Purpose

This document describes the surface of the plugin that a user sees: how a user installs the
plugin in a project, and how a user copies and checks a job. It also holds the rules
for the dev and test work of the maintainer.

### Intent

1. *(proposed)* The `job-author` skill must guide a user to author a valid job: the job dir, the framework keys of the lead frontmatter, the roster and the routing prompt, the two entry points and the safety envelope.
2. *(proposed)* The `job-author` skill must run `job-verify` on the job dir before the user commits the job, and must show each finding to the user.
3. *(proposed)* The plugin must ship the three reference jobs of the fixture spec as templates. A template must never run as a job until a user copies it into a project.
4. *(proposed)* The README must cover the requirements, the install at project scope, the copy of a job from a template, the first apply, the API credential, the service credentials and the budgets.
5. *(proposed)* A user must install the plugin through the Claude Code plugin system and enable it at project scope, so that its `Stop` hook runs in the sessions of that project.
6. *(proposed)* The maintainer reinstall script must apply the working tree to an install the same way each time, and must check that the cache equals the source.
7. *(proposed)* An end user must never need the maintainer reinstall script.
9. *(proposed)* All plugin testing must run on the test VM, never on the dev machine that runs the live plugin, so that test work never mixes with the live system.
10. *(proposed)* A user must install a job as a copy of a template in the project. The copy must record its source template and version in the `template` key. `job-verify` must report a newer template with its changes, and must never merge the template into the copy.
11. *(proposed)* A user may enable the plugin at user scope in `~/.claude`, but the install docs must recommend the project scope.
14. *(proposed)* The framework must migrate no state, no job and no output of the old system. A new install starts with no state from the old system.
15. *(proposed)* Each `ant` call of the maintainer that costs money or changes a cloud piece must run only after a yes of the maintainer. All VM test sessions together must spend at most $20 of the monthly API credit.

## Design

### Plugin layout

Serves intent 3.

The distribution unit is one plugin. The plugin file tree, the responsibility of each script and
the local state are in [[cc-session-scribe/docs/specs/overview|overview]] → *Plugin file structure*
and *Local state*. The plugin ships no worker agent. Each job runs as a Managed Agents session in
the cloud, from the job files that the user owns in the project.

### Install at project scope

Serves intents 5 and 11.

A user installs the plugin through the Claude Code plugin system. Register the marketplace, then
install the plugin from it:

```bash
claude plugin marketplace add <path|git-url>
claude plugin install cc-session-scribe@<marketplace>
```

Then the user enables the plugin at project scope. The result is an entry in
`<repo>/.claude/settings.json`, so the `Stop` hook runs only in the sessions of that project. The
exact enable command is an open question (see *Open questions*).

A project-scope enable is the recommended path. A user can also enable the plugin at user scope,
in `~/.claude/settings.json`. Then the `Stop` hook runs in each session of each project, also in a
project with no job. The install docs name this path as allowed, not recommended.

A global job observes only the sessions where the `Stop` hook runs. With a project-scope enable,
those are the sessions of the projects that enable the plugin. The global jobs, the job set of a
session and `disabled-jobs` are in [[cc-session-scribe/docs/specs/overview|overview]] → *Project
identity and job set*.

A marketplace plugin goes into the plugin cache at `~/.claude/plugins/cache/<plugin-id>/`. A
directory marketplace copies the working tree of the source, uncommitted edits included, not git
`HEAD`.

### Jobs from templates

Serves intents 3 and 10.

The templates live under `skills/job-author/examples/<job>/`, in the job dir form of
[[cc-session-scribe/docs/specs/fixtures|fixtures]]. A template never runs as a job, for two
reasons:

- The framework reads jobs only from `<repo>/.claude/agents/` and `~/.claude/agents/`.
- No cloud `agent.md` has a `description`, so Claude Code registers no template file as a local
  agent.

To install a job, the user copies the template dir into `<repo>/.claude/agents/<job>/`. The
install writes `template: <name>@v<n>` into the lead frontmatter. Then the user edits the copy for
the requirements of the project, and commits it. Each project owns its copy, so two projects can
have different jobs from one template.

A fix of a template does not reach the copies. `job-verify` compares the `template` key of the copy
with the version of the shipped template. When the shipped template is newer, `job-verify` reports
a reminder with the change record of each newer version. It never edits the copy and never merges.
The builder fixes the form of the version and of the change record.

### First run

Serves intents 4 and 5.

1. Install and enable the plugin at project scope.
2. Set the API key in the environment variable `ANTHROPIC_API_KEY`, the standard variable of
   `ant`. When the key has no workspace scope, also set `ANTHROPIC_WORKSPACE_ID` in the
   environment. The framework and `ant` read the key only from the environment. The framework
   never reads the Keychain and never writes the key to a file. A user who keeps the key in the
   macOS Keychain exports it into the variable, for example in the shell profile:

   ```bash
   export ANTHROPIC_API_KEY="$(security find-generic-password -s <service> -a <account> -w)"
   ```

   A user with no Keychain sets the variable by any means. The framework supports both kinds of
   user. No key goes into a repository.

   A schedule entry runs a login shell of the user (overview → *Schedule entries*). So the export
   goes into a file that a login shell reads: `~/.zprofile` for zsh, and `~/.bash_profile` or
   `~/.profile` for bash. For zsh, `~/.zshenv` works too. A zsh login shell with no terminal does
   not read `~/.zshrc`, so an export there does not reach a schedule entry.

   A `Stop` hook gives the send the environment of Claude Code. A session that started before the
   export has no key. So a send with no key runs itself one time again in a login shell, and the
   login profile files supply the key (overview → *The sender*). The login shell is a second read of
   the environment, not a read of the Keychain. A send that still finds no key sends nothing and
   writes a notice line, and the next `Stop` hook reports it.
3. Copy a template into the project, and commit it.
4. Stop one turn. The apply gate finds a new job and asks. Claude shows the apply plan.
5. Answer yes. Claude runs the apply by its path, from the project root:
   `cd '<project-root>' && '<plugin-root>/scripts/apply' <job> --yes`. The hook message names the
   full command. The apply creates the cloud pieces and installs the schedule entries of the job
   pair.
6. When the job declares a service, run
   `cd '<project-root>' && '<plugin-root>/scripts/credential' set <job> <service>` for each
   credential. Until then, the job row is `needs-credential`, and the sender skips the job.
7. Optional: set `session-budget-usd` and `monthly-budget-usd` in the lead, and `monthly-cap-usd`
   in `~/.cc-session-scribe/config`.

### job-author skill

Serves intents 1 and 2.

The skill guides the user through a job: the job dir, the framework keys of the lead, the cloud
fields of each `agent.md`, the roster and the routing prompt, the scribe message and the dream
message, and the safety envelope with its opt-ins. It starts each new job from a template. It runs
`job-verify` on the job dir before the user commits the job, and shows each finding. The rules of
`job-verify` are in [[cc-session-scribe/docs/specs/job-agent|job-agent]] → *job-verify*. The
plugin command that runs a phase early is in overview → *Plugin command*.

The plugin has no `/verify-job` command and no framework agent that reads the skill. `job-verify`
runs through the `job-author` skill only.

### User docs

Serves intent 4.

The README has one section for each of these topics: the requirements, the install at project
scope, the copy of a job from a template, the first apply, the API credential, the service
credentials and the budgets. The README install steps name only the commands of *Install at project
scope*.

- **The requirements** name macOS or Linux with bash 3.2 or later, git, jq, Claude Code, and the
  `ant` CLI 2.14.0 or later with an Anthropic API key. The section says that the job sessions run
  on the API and cost money.
- **The copy of a job** tells the user to keep the `template:` key of the copy.
- **The API credential** names the login profile files of *First run*, step 2.
- **The first apply** and **the service credentials** name each command by its path, from the
  project root, as *First run* does.

### Maintainer reinstall

Serves intents 6 and 7.

`tools/test-reinstall.sh (--vm | --local --yes)` applies the working tree to an install the same
way each time: uninstall, remove the version-keyed cache, reinstall, then check that the cache
equals the source. The `plugin-reinstall` skill documents the workflow. End users follow the
commands of *Install at project scope*, never this script.

A reinstall changes only the local plugin copy. It changes no cloud piece, because only the apply
gate and the `apply` program run `ant apply`.

### Dev and test rules

Serves intents 9 and 15.

- Each plugin test runs on the test VM. The dev machine runs the live plugin, and a test there
  would mix with the live system.
- On the VM, the maintainer sets `ANTHROPIC_API_KEY` in the environment, the same as on each other
  host (*First run*, step 2). The framework writes the key to no file.
- The maintainer gives a yes before each `ant` call that starts or continues a session, sends a
  message, or creates, changes, archives or deletes a cloud piece. A `list` call, a `retrieve` call
  and `ant apply --dry-run` need no yes.
- All VM test sessions together use at most $20 of the monthly API credit. Each test session gets
  a session budget that fits inside the rest of the $20. The test runner records the
  `usage.list_cost` of each finished test session. It starts no new test session when the rest is
  smaller than the budget of that session.
- This repository is public. No committed file holds an agent ID, a session ID, a workspace ID or a
  key.

### Cutover from the old system

Serves intent 14.

The framework has no migration path and no dual run. It reads no file of the old system: no old
job agent, no old cursor, no old store. It writes its new state directly in `~/.cc-session-scribe/`.
The journal files that an old job wrote into a project belong to that project. The framework never
reads, changes or removes them.

## Acceptance criteria

- [ ] The `job-author` skill names the job dir, each framework key of the lead, the roster, the routing prompt, both entry points and each opt-in of the safety envelope (intent 1).
- [ ] Ask the `job-author` skill to author a job from a template. Before the commit, the skill runs `job-verify` on the job dir and shows each finding. For an unchanged copy of each template, the findings hold no error (intent 2).
- [ ] `ls skills/job-author/examples/` prints `daily-journal`, `doc-updater` and `insight-observer`, each a job dir. A `Stop` hook in the plugin repository adds no `jobs` row for a template. After an install, no template shows as a registered agent in `/agents` (intent 3).
- [ ] The README has a section for the requirements, the install at project scope, the copy of a job from a template, the first apply, the API credential, the service credentials and the budgets (intent 4).
- [ ] The README names `~/.zprofile`, `~/.bash_profile` and `~/.profile` for the export of `ANTHROPIC_API_KEY`, and names the `apply` and `credential` commands by their path from the project root (intent 4).
- [ ] After the install commands and the project-scope enable, `<repo>/.claude/settings.json` enables the plugin, and the `Stop` hook runs on the next turn of a session of that project. A session of a different project with no enable runs no hook (intent 5).
- [ ] After `tools/test-reinstall.sh --local --yes`, the script reports that the cache equals the source, and a change in the working tree shows in the cache (intent 6).
- [ ] The README install steps do not name `tools/test-reinstall.sh` (intent 7).
- [ ] Each test step of the test docs and of the `testing-on-vm` skill runs on the VM host, and none runs on the dev machine (intent 9).
- [ ] With `template: daily-journal@v1` in a copy and the shipped template at `v2`, the `job-verify` output holds a reminder with the changes of `v2`, and `shasum` of each file of the copy is the same before and after (intent 10).
- [ ] The install docs name the user-scope enable as allowed and the project-scope enable as recommended (intent 11).
- [ ] On a host with no `~/.cc-session-scribe/`, the first apply creates the state dir, and no framework script reads a path of the old system (intent 14).
- [ ] The sum of the `usage.list_cost` of all VM test sessions is $20.00 or less (intent 15).

## Open questions

- **git-URL install.** How does a user install from a git URL: the pinning of a ref and the auth
  for a private repo? Lock the syntax against a target Claude Code version.
- **The project-scope enable command.** Which command enables the plugin at project scope,
  and which `Stop` hook entry results in `.claude/settings.json`?
- **Both scopes enabled.** When a user enables the plugin at user scope and at project scope,
  does Claude Code load its `Stop` hook one time or two times? The answer can change intent 11.
