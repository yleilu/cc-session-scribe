# Tests of README.md against docs/specs/distribution.md (intents 4, 7, 11) and the
# controller rulings on how the user runs apply and credential.

README="$REPO/README.md"

test_readme_sections() {
  local h
  for h in '## Install at project scope' '## Copy a job from a template' '## First apply' \
    '## The API credential' '## Service credentials' '## Budgets'; do
    grep -Fxq -- "$h" "$README" || fail "README has no section [$h]"
  done
  grep -Fq 'scripts/apply' "$README" || fail 'README does not name scripts/apply'
  grep -Fq '~/.claude' "$README" || fail 'README does not name ~/.claude'
  # positive control: the check sees a name that the README does hold
  grep -Fq 'ANTHROPIC_API_KEY' "$README" || fail 'README does not name ANTHROPIC_API_KEY'
  if grep -Fq 'test-reinstall' "$README"; then fail 'README names test-reinstall'; fi
  if grep -Fq 'design ahead of the code' "$README"; then fail 'README holds the old status note'; fi
}

test_readme_scope_sentence() {
  grep -F 'user scope' "$README" | grep -Fq 'allowed' || fail 'no line with [user scope] and [allowed]'
  grep -F 'project scope' "$README" | grep -Fq 'recommend' || fail 'no line with [project scope] and [recommend]'
}

test_readme_rulings() {
  grep -Fq "cd '<project-root>' && '<plugin-root>/scripts/apply' <job>" "$README" || fail 'no path form of apply'
  grep -Fq "'<plugin-root>/scripts/credential' set <job> <service>" "$README" || fail 'no path form of credential'
  grep -Fq 'login shell' "$README" || fail 'no login shell note'
  grep -Fq 'allow_package_managers: true' "$README" || fail 'no allow_package_managers note'
  grep -Fq 'git repository' "$README" || fail 'no git repository assumption'
  grep -Fq 'notice' "$README" || fail 'no write-back notice sentence'
}
