# Tests of scripts/lib-export.sh: the declared skills, the services, the vault file and
# the deny list.

# mk_skill <dir> <text>: a skill dir with a SKILL.md.
mk_skill() {
  mkdir -p "$1"
  printf '%s\n' "$2" > "$1/SKILL.md"
}

# setup_skills <extra lead line>...: repo $HOME/r with the committed job j. The job has the
# helpers scribe and dream. Sets JD, PID and ED (the export dir, exported by ss_export).
setup_skills() {
  load_lib
  JD="$HOME/r/.claude/agents/j"
  mk_repo "$HOME/r"
  mk_job_files "$JD" "$@"
  mkdir -p "$JD/dream"
  sed 's|/scribe$|/dream|' "$JD/scribe/agent.md" > "$JD/dream/agent.md"
  git -C "$HOME/r" add .claude
  git -C "$HOME/r" commit -q -m job
  PID=$(ss_encode "$(_ss_canon "$HOME/r")")
  ss_export "$PID" j "$JD" git > /dev/null
  ED=$(ss_export_dir "$PID" j)
}

LINEAR_SERVICE=('services:' '  - name: linear' '    mcp: https://mcp.linear.app/mcp'
  '    credential: "env:LINEAR_API_KEY"' '    hosts: [api.linear.app]')

test_skill_lookup_project_first() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/r/.claude/skills/s" P
  mk_skill "$HOME/.claude/skills/s" G
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq P "$(cat "$ED/src/skills/s/SKILL.md")"
}

test_skill_lookup_falls_back_to_global() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq G "$(cat "$ED/src/skills/s/SKILL.md")"
}

test_skill_missing_stops() {
  setup_skills 'skills: [nope]'
  assert_exit 4 ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$SS_LOG")" 'ERROR skill-missing name=nope'
}

test_skill_dir_without_skill_md_is_missing() {
  setup_skills 'skills: [s]'
  mkdir -p "$HOME/.claude/skills/s"
  assert_exit 4 ss_export_skills "$PID" j "$HOME/r"
}

test_skill_name_with_path_is_refused() {
  setup_skills 'skills: ["../x"]'
  mk_skill "$HOME/.claude/x" G
  assert_exit 5 ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$SS_LOG")" 'ERROR skill-name-invalid'
}

test_skill_goes_to_named_helpers_only() {
  setup_skills 'skills:' '  - {name: s, helpers: [dream]}'
  mk_skill "$HOME/.claude/skills/s" G
  ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$ED/src/dream/agent.md")" 'skills: [../skills/s]'
  assert_not_contains "$(cat "$ED/src/scribe/agent.md")" 'skills:'
  assert_not_contains "$(cat "$ED/src/agent.md")" 'skills:'
}

test_skill_bare_name_goes_to_each_helper() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$ED/src/scribe/agent.md")" 'skills: [../skills/s]'
  assert_contains "$(cat "$ED/src/dream/agent.md")" 'skills: [../skills/s]'
  assert_not_contains "$(cat "$ED/src/agent.md")" 'skills:'
}

test_skill_helper_gets_each_skill_in_order() {
  setup_skills 'skills: [a, {name: b, helpers: [scribe]}, c]'
  mk_skill "$HOME/.claude/skills/a" A
  mk_skill "$HOME/.claude/skills/b" B
  mk_skill "$HOME/.claude/skills/c" C
  ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$ED/src/scribe/agent.md")" 'skills: [../skills/a, ../skills/b, ../skills/c]'
  assert_contains "$(cat "$ED/src/dream/agent.md")" 'skills: [../skills/a, ../skills/c]'
}

test_skill_line_is_inside_the_frontmatter() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq 'skills: [../skills/s]' "$(awk '/^---[ \t]*$/ { c++; if (c == 2) { print prev; exit } } { prev = $0 }' "$ED/src/scribe/agent.md")"
  assert_eq 'Write notes.' "$(awk 'c >= 2 { print; next } /^---[ \t]*$/ { c++ }' "$ED/src/scribe/agent.md")"
}

test_skill_helper_with_own_skills_line_exits5() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  printf '%s\n' '---' 'name: x' 'skills: [other]' '---' 'body' > "$ED/src/scribe/agent.md"
  assert_exit 5 ss_export_skills "$PID" j "$HOME/r"
}

test_skill_export_applies_deny_list() {
  setup_skills 'skills: [s]' 'deny: [secret*]'
  mk_skill "$HOME/.claude/skills/s" G
  mkdir -p "$HOME/.claude/skills/s/sub"
  echo k > "$HOME/.claude/skills/s/.env"
  echo k > "$HOME/.claude/skills/s/sub/id_rsa.pub"
  echo k > "$HOME/.claude/skills/s/secret.txt"
  echo ok > "$HOME/.claude/skills/s/sub/keep.md"
  ss_export_skills "$PID" j "$HOME/r"
  assert_file "$ED/src/skills/s/SKILL.md"
  assert_file "$ED/src/skills/s/sub/keep.md"
  assert_no_file "$ED/src/skills/s/.env"
  assert_no_file "$ED/src/skills/s/sub/id_rsa.pub"
  assert_no_file "$ED/src/skills/s/secret.txt"
}

test_skill_export_fails_on_scalar_deny() {
  setup_skills 'skills: [s]' 'deny: secret*'
  mk_skill "$HOME/.claude/skills/s" G
  echo k > "$HOME/.claude/skills/s/secret.txt"
  assert_exit 5 ss_export_skills "$PID" j "$HOME/r"
  assert_no_file "$ED/src/skills/s/secret.txt"
  rc=0
  ss_skill_hash "$HOME/r" "$(cat "$ED/keys.json")" > /dev/null || rc=$?
  assert_ne 0 "$rc"
}

test_skill_export_fails_on_nested_deny_member() {
  setup_skills 'skills: [s]' 'deny: [secret*]'
  # The lead parser refuses a nested list (ss_export exit 3), so write the keys file directly.
  jq -c '.deny = [["secret*"]]' "$ED/keys.json" > "$ED/keys.new" && mv "$ED/keys.new" "$ED/keys.json"
  mk_skill "$HOME/.claude/skills/s" G
  echo k > "$HOME/.claude/skills/s/secret.txt"
  assert_exit 5 ss_export_skills "$PID" j "$HOME/r"
  assert_no_file "$ED/src/skills/s/secret.txt"
  rc=0
  ss_skill_hash "$HOME/r" "$(cat "$ED/keys.json")" > /dev/null || rc=$?
  assert_ne 0 "$rc"
  # a list of strings still works
  assert_exit 0 ss_skill_hash "$HOME/r" '{"skills":["s"],"deny":["secret*"]}'
}

test_skill_export_copies_a_symlinked_skill_dir() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/real/s" G
  mkdir -p "$HOME/.claude/skills"
  ln -s "$HOME/real/s" "$HOME/.claude/skills/s"
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq G "$(cat "$ED/src/skills/s/SKILL.md")"
}

test_plugin_skill_dirname() {
  setup_skills 'skills: ["p:k"]'
  mk_skill "$HOME/.claude/plugins/cache/m/p/1.0.0/skills/k" OLD
  mk_skill "$HOME/.claude/plugins/cache/m/p/2.0.0/skills/k" NEW
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq NEW "$(cat "$ED/src/skills/p-k/SKILL.md")"
  assert_contains "$(cat "$ED/src/scribe/agent.md")" 'skills: [../skills/p-k]'
}

test_plugin_skill_missing_stops() {
  setup_skills 'skills: ["p:k"]'
  assert_exit 4 ss_export_skills "$PID" j "$HOME/r"
  assert_contains "$(cat "$SS_LOG")" 'ERROR skill-missing name=p:k'
}

test_export_skills_no_skills_is_a_noop() {
  setup_skills
  ss_export_skills "$PID" j "$HOME/r"
  assert_no_file "$ED/src/skills"
  assert_not_contains "$(cat "$ED/src/scribe/agent.md")" 'skills:'
}

test_skill_hash_empty_without_skills() {
  setup_skills
  assert_eq '' "$(ss_skill_hash "$HOME/r" "$(cat "$ED/keys.json")")"
}

test_skill_hash_follows_skill_content() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  local k a b c
  k=$(cat "$ED/keys.json")
  a=$(ss_skill_hash "$HOME/r" "$k")
  [ -n "$a" ] || fail "empty hash"
  assert_eq "$a" "$(ss_skill_hash "$HOME/r" "$k")"
  echo more > "$HOME/.claude/skills/s/extra.md"
  b=$(ss_skill_hash "$HOME/r" "$k")
  assert_ne "$a" "$b"
  mk_skill "$HOME/r/.claude/skills/s" P
  c=$(ss_skill_hash "$HOME/r" "$k")
  assert_ne "$b" "$c"
}

test_skill_hash_ignores_denied_file() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  local k a
  k=$(cat "$ED/keys.json")
  a=$(ss_skill_hash "$HOME/r" "$k")
  echo k > "$HOME/.claude/skills/s/.env"
  assert_eq "$a" "$(ss_skill_hash "$HOME/r" "$k")"
}

test_skill_hash_missing_skill_exits1() {
  setup_skills 'skills: [nope]'
  assert_exit 1 ss_skill_hash "$HOME/r" "$(cat "$ED/keys.json")"
}

test_deny_match_base_patterns() {
  load_lib
  local f
  for f in .env .env.local a/b/.env.prod x.pem sub/k.key credentials.json id_rsa id_rsa.pub z.p12; do
    assert_exit 0 ss_deny_match "$f"
  done
  for f in notes.md env.md a/environment.yaml keypem.txt a.key.md; do
    assert_exit 1 ss_deny_match "$f"
  done
}

test_deny_match_extra_patterns() {
  load_lib
  assert_exit 1 ss_deny_match notes/a.md
  assert_exit 0 ss_deny_match notes/a.md 'notes/*'
  assert_exit 0 ss_deny_match deep/secret.txt 'secret*'
  assert_exit 0 ss_deny_match x.pem 'zzz'
  assert_exit 1 ss_deny_match plain.md 'zzz' 'other*'
}

test_services_hosts_and_mcp() {
  setup_skills "${LINEAR_SERVICE[@]}"
  ss_export_services "$PID" j > /dev/null
  local env
  env=$(cat "$ED/src/environment.yaml")
  assert_contains "$env" 'api.linear.app'
  assert_contains "$env" 'mcp.linear.app'
  assert_contains "$env" 'type: limited'
  assert_contains "$env" 'allowed_hosts: ["api.linear.app", "mcp.linear.app"]'
  local h
  for h in scribe dream; do
    assert_contains "$(cat "$ED/src/$h/agent.md")" 'mcp_toolset'
    assert_contains "$(cat "$ED/src/$h/agent.md")" 'always_allow'
    assert_contains "$(cat "$ED/src/$h/agent.md")" 'mcp_servers:'
    assert_contains "$(cat "$ED/src/$h/agent.md")" '- {type: url, name: linear, url: "https://mcp.linear.app/mcp"}'
  done
  assert_not_contains "$(cat "$ED/src/agent.md")" 'mcp_toolset'
}

test_services_toolset_is_the_last_tools_item() {
  setup_skills "${LINEAR_SERVICE[@]}"
  ss_export_services "$PID" j > /dev/null
  assert_eq 'tools:
  - type: agent_toolset_20260401
    default_config: {permission_policy: {type: always_allow}}
    configs:
      - {name: web_search, enabled: false}
      - {name: web_fetch, enabled: false}
  - {type: mcp_toolset, mcp_server_name: linear, default_config: {permission_policy: {type: always_allow}}}
metadata: {cc-session-scribe: '"$PID"'}' "$(sed -n '/^tools:/,/^metadata:/p' "$ED/src/scribe/agent.md")"
}

test_services_body_and_other_keys_stay() {
  setup_skills "${LINEAR_SERVICE[@]}"
  ss_export_services "$PID" j > /dev/null
  assert_eq 'Write notes.' "$(awk 'c >= 2 { print; next } /^---[ \t]*$/ { c++ }' "$ED/src/scribe/agent.md")"
  assert_contains "$(cat "$ED/src/scribe/agent.md")" "name: cc-session-scribe/$PID/j/scribe"
}

test_services_two_services_one_host_once() {
  setup_skills 'services:' '  - name: a' '    mcp: https://h.example.com/a' '    credential: mcp_oauth' \
    '  - {name: b, mcp: "https://h.example.com/b", credential: static_bearer, hosts: [h.example.com, x.example.com]}'
  ss_export_services "$PID" j > /dev/null
  assert_contains "$(cat "$ED/src/environment.yaml")" 'allowed_hosts: ["h.example.com", "x.example.com"]'
  assert_eq 2 "$(grep -c 'type: mcp_toolset' "$ED/src/dream/agent.md")"
  assert_eq 2 "$(grep -c '^  - {type: url' "$ED/src/dream/agent.md")"
}

test_services_without_mcp_adds_hosts_only() {
  setup_skills 'services:' '  - name: s' '    credential: "env:S_KEY"' '    hosts: [api.s.example.com]'
  ss_export_services "$PID" j > /dev/null
  assert_contains "$(cat "$ED/src/environment.yaml")" 'allowed_hosts: ["api.s.example.com"]'
  assert_not_contains "$(cat "$ED/src/scribe/agent.md")" 'mcp'
  assert_not_contains "$(cat "$ED/src/scribe/agent.md")" 'always_allow}}}'
  assert_file "$ED/src/vault.yaml"
}

test_services_block_form_networking() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' 'name: n' 'config:' '  type: cloud' '  networking:' '    type: limited' '  other: 1' \
    'metadata: {x: y}' > "$ED/src/environment.yaml"
  ss_export_services "$PID" j > /dev/null
  assert_eq 'name: n
config:
  type: cloud
  networking:
    type: limited
    allowed_hosts: ["api.linear.app", "mcp.linear.app"]
  other: 1
metadata: {x: y}' "$(cat "$ED/src/environment.yaml")"
}

test_vault_yaml_three_fields() {
  setup_skills "${LINEAR_SERVICE[@]}"
  assert_eq 'src/vault.yaml' "$(ss_export_services "$PID" j)"
  assert_eq 'display_name metadata type' "$(awk '/^[A-Za-z_-]+:/ { sub(/:.*/, ""); print }' "$ED/src/vault.yaml" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  assert_contains "$(cat "$ED/src/vault.yaml")" 'type: vault'
  assert_contains "$(cat "$ED/src/vault.yaml")" "display_name: cc-session-scribe/$PID/j"
  assert_contains "$(cat "$ED/src/vault.yaml")" "metadata: {project: $PID, job: j}"
}

test_no_vault_without_services() {
  setup_skills
  assert_eq '' "$(ss_export_services "$PID" j)"
  assert_no_file "$ED/src/vault.yaml"
  assert_not_contains "$(cat "$ED/src/environment.yaml")" 'allowed_hosts'
}

test_unreadable_networking_exit5() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' 'name: n' 'config:' '  type: cloud' '  settings:' '    networking:' '      type: limited' \
    > "$ED/src/environment.yaml"
  assert_exit 5 ss_export_services "$PID" j
  assert_contains "$(cat "$SS_LOG")" 'ERROR'
}

test_networking_not_limited_exit5() {
  setup_skills "${LINEAR_SERVICE[@]}"
  echo 'config: {type: cloud, networking: {type: unrestricted}}' > "$ED/src/environment.yaml"
  assert_exit 5 ss_export_services "$PID" j
}

test_environment_with_allowed_hosts_flow_merges() {
  setup_skills "${LINEAR_SERVICE[@]}"
  echo 'config: {type: cloud, networking: {type: limited, allowed_hosts: ["x.example.com", api.linear.app]}}' > "$ED/src/environment.yaml"
  ss_export_services "$PID" j > /dev/null
  assert_eq 'config: {type: cloud, networking: {type: limited, allowed_hosts: ["x.example.com", api.linear.app, "mcp.linear.app"]}}' "$(cat "$ED/src/environment.yaml")"
}

test_environment_with_allowed_hosts_block_merges() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' 'name: n' 'config:' '  type: cloud' '  networking:' '    allowed_hosts: [x.example.com]' '    type: limited' \
    > "$ED/src/environment.yaml"
  ss_export_services "$PID" j > /dev/null
  assert_eq 'name: n
config:
  type: cloud
  networking:
    allowed_hosts: [x.example.com, "api.linear.app", "mcp.linear.app"]
    type: limited' "$(cat "$ED/src/environment.yaml")"
}

test_environment_with_allowed_hosts_block_list_exit5() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' 'config:' '  networking:' '    type: limited' '    allowed_hosts:' '      - x.example.com' > "$ED/src/environment.yaml"
  assert_exit 5 ss_export_services "$PID" j
}

test_wildcard_host_is_quoted() {
  setup_skills 'services:' '  - {name: a, credential: "env:K", hosts: ["*.x.com"]}'
  ss_export_services "$PID" j > /dev/null
  assert_contains "$(cat "$ED/src/environment.yaml")" 'allowed_hosts: ["*.x.com"]'
}

test_duplicate_service_name_exit6() {
  setup_skills 'services:' '  - {name: a, credential: "env:K", hosts: [h.com]}' '  - {name: a, credential: "env:J", hosts: [g.com]}'
  assert_exit 6 ss_export_services "$PID" j
  assert_contains "$(cat "$SS_LOG")" 'ERROR service-invalid'
}

test_plugin_skill_numeric_version_sort() {
  setup_skills 'skills: ["p:k"]'
  mk_skill "$HOME/.claude/plugins/cache/m/p/1.9.0/skills/k" NINE
  mk_skill "$HOME/.claude/plugins/cache/m/p/1.10.0/skills/k" TEN
  ss_export_skills "$PID" j "$HOME/r"
  assert_eq TEN "$(cat "$ED/src/skills/p-k/SKILL.md")"
}

test_helper_without_tools_block_exit5() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' '---' 'name: x' 'tools: [a, b]' '---' 'body' > "$ED/src/scribe/agent.md"
  assert_exit 5 ss_export_services "$PID" j
}

test_service_name_with_space_exit6() {
  setup_skills 'services:' '  - {name: "a b", mcp: "https://h.example.com/x", credential: mcp_oauth}'
  assert_exit 6 ss_export_services "$PID" j
  assert_contains "$(cat "$SS_LOG")" 'ERROR service-invalid'
}

test_service_host_list_in_one_string_exit6() {
  setup_skills 'services:' '  - {name: a, credential: "env:K", hosts: ["h.com, evil.com"]}'
  assert_exit 6 ss_export_services "$PID" j
}

test_service_url_with_quote_exit6() {
  setup_skills 'services:' '  - {name: a, mcp: "https://h.example.com/\"x", credential: mcp_oauth}'
  assert_exit 6 ss_export_services "$PID" j
}

test_services_tools_block_with_comment_and_flat_list() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' '---' 'name: x' 'tools:' '- type: agent_toolset_20260401' '# a comment' '' 'model: m' '---' 'body' \
    > "$ED/src/scribe/agent.md"
  ss_export_services "$PID" j > /dev/null
  assert_eq '---
name: x
tools:
- type: agent_toolset_20260401
- {type: mcp_toolset, mcp_server_name: linear, default_config: {permission_policy: {type: always_allow}}}
# a comment

model: m
mcp_servers:
  - {type: url, name: linear, url: "https://mcp.linear.app/mcp"}
---
body' "$(cat "$ED/src/scribe/agent.md")"
}

test_services_url_with_ampersand_and_port() {
  setup_skills 'services:' '  - {name: a, mcp: "https://h.example.com:8443/m?x=1&y=2", credential: static_bearer}'
  ss_export_services "$PID" j > /dev/null
  assert_contains "$(cat "$ED/src/environment.yaml")" 'allowed_hosts: ["h.example.com"]'
  assert_contains "$(cat "$ED/src/scribe/agent.md")" 'url: "https://h.example.com:8443/m?x=1&y=2"'
}

test_services_helper_with_mcp_servers_key_exit5() {
  setup_skills "${LINEAR_SERVICE[@]}"
  printf '%s\n' '---' 'name: x' 'tools:' '  - type: a' 'mcp_servers: []' '---' 'body' > "$ED/src/scribe/agent.md"
  assert_exit 5 ss_export_services "$PID" j
}

# --- Wider base deny list and no symlink below a skill top dir (final fix wave items 4, 5) ---

test_deny_match_wider_base() {
  load_lib
  local f
  for f in .credentials.json id_ed25519 id_ed25519.pub id_ecdsa id_dsa .netrc .pgpass a/c.p12 b.pfx; do
    assert_exit 0 ss_deny_match "$f"
  done
  # positive: near names stay allowed
  for f in netrc.md pgpass.txt id.md pfx.md; do
    assert_exit 1 ss_deny_match "$f"
  done
}

test_skill_export_does_not_follow_symlink_below_top() {
  setup_skills 'skills: [s]'
  mk_skill "$HOME/.claude/skills/s" G
  echo secret > "$HOME/key.txt"
  ln -s "$HOME/key.txt" "$HOME/.claude/skills/s/ref.md"
  mkdir -p "$HOME/other"
  echo inner > "$HOME/other/x.md"
  ln -s "$HOME/other" "$HOME/.claude/skills/s/linked"
  echo ok > "$HOME/.claude/skills/s/keep.md"
  ss_export_skills "$PID" j "$HOME/r"
  assert_no_file "$ED/src/skills/s/ref.md"
  assert_no_file "$ED/src/skills/s/linked"
  assert_file "$ED/src/skills/s/keep.md"
  # the hash ignores the links too
  rm "$HOME/.claude/skills/s/ref.md" "$HOME/.claude/skills/s/linked"
  h1=$(ss_skill_hash "$HOME/r" '{"skills":["s"]}')
  ln -s "$HOME/key.txt" "$HOME/.claude/skills/s/ref.md"
  assert_eq "$h1" "$(ss_skill_hash "$HOME/r" '{"skills":["s"]}')"
}
