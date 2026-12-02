# Tests of scripts/schedule: the cron and launchd backends, with the stub crontab and launchctl.

TAB=$(printf '\t')
NLN='
'
CT() { printf '%s\n' "$HOME/.stub/crontab"; }
sched() { "$REPO/scripts/schedule" "$@"; }
cron_sched() { SS_SCHED_BACKEND=cron "$REPO/scripts/schedule" "$@"; }
n_lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

test_cron_install_2h() {
  cron_sched install P j scribe 2h /r
  assert_lines 1 "$(CT)"
  grep -q '^0 \*/2 \* \* \* .* # cc-session-scribe P j scribe$' "$(CT)" || fail "no 2h line: $(cat "$(CT)")"
  assert_eq "scribe${TAB}2h" "$(cron_sched list P j)"
}

test_cron_count_cadence_no_entry() {
  cron_sched install P j scribe 5msg /r
  assert_eq 0 "$(cron_sched list P j | wc -l | tr -d ' ')"
}

test_cron_count_cadence_removes_old_entry() {
  cron_sched install P j scribe 2h /r
  cron_sched install P j scribe 5msg /r
  assert_eq 0 "$(cron_sched list P j | wc -l | tr -d ' ')"
}

test_cron_union_cadence_one_entry() {
  cron_sched install P j scribe '5msg | 30m' /r
  assert_lines 1 "$(CT)"
  grep -q '^\*/30 \* \* \* \* ' "$(CT)" || fail "no 30m line: $(cat "$(CT)")"
}

test_cron_two_times() {
  cron_sched install P j dream '08:00, 20:00' /r
  assert_lines 2 "$(CT)"
  assert_eq 2 "$(grep -c ' # cc-session-scribe P j dream$' "$(CT)")"
  grep -q '^0 8 ' "$(CT)" || fail "no 08:00"
  grep -q '^0 20 ' "$(CT)" || fail "no 20:00"
  assert_eq "dream${TAB}08:00, 20:00" "$(cron_sched list P j)"
}

test_cron_anchored() {
  cron_sched install P j dream '6h @ 08:00' /r
  assert_lines 4 "$(CT)"
  for h in 8 14 20 2; do grep -q "^0 $h " "$(CT)" || fail "no hour $h"; done
}

test_cron_interval_forms() {
  cron_sched install P j dream 1d /r
  grep -q '^0 0 \* \* \* ' "$(CT)" || fail "1d"
  cron_sched install P j dream 3d /r
  assert_lines 1 "$(CT)"
  grep -q '^0 0 \*/3 \* \* ' "$(CT)" || fail "3d"
  cron_sched install P j dream 6h /r
  grep -q '^0 \*/6 \* \* \* ' "$(CT)" || fail "6h"
  cron_sched install P j dream 15m /r
  grep -q '^\*/15 \* \* \* \* ' "$(CT)" || fail "15m"
  assert_eq "dream${TAB}15m" "$(cron_sched list P j)"
  cron_sched install P j dream 7h /r
  assert_lines 4 "$(CT)"
  for h in 0 7 14 21; do grep -q "^0 $h " "$(CT)" || fail "7h hour $h"; done
}

test_cron_90m_expands() {
  cron_sched install P j dream 90m /r
  assert_lines 16 "$(CT)"
  grep -q '^30 1 ' "$(CT)" || fail "no 01:30"
}

test_cron_install_is_idempotent() {
  cron_sched install P j scribe 2h /r
  cron_sched install P j scribe 2h /r
  assert_lines 1 "$(CT)"
}

test_cron_install_replaces_entry() {
  cron_sched install P j dream '08:00, 20:00' /r
  cron_sched install P j dream 03:00 /r
  assert_lines 1 "$(CT)"
  grep -q '^0 3 ' "$(CT)" || fail "no 03:00"
}

test_cron_keeps_foreign_lines() {
  mkdir -p "$HOME/.stub"
  echo '5 5 * * * /bin/true' > "$(CT)"
  cron_sched install P j scribe 2h /r
  cron_sched install P other scribe 2h /r
  assert_eq 1 "$(grep -c '^5 5 \* \* \* /bin/true$' "$(CT)")"
  cron_sched remove P j
  cron_sched remove P other
  assert_eq '5 5 * * * /bin/true' "$(cat "$(CT)")"
}

test_cron_remove_one_kind() {
  cron_sched install P j scribe 2h /r
  cron_sched install P j dream 08:00 /r
  cron_sched remove P j scribe
  assert_eq "dream${TAB}08:00" "$(cron_sched list P j)"
}

test_cron_malformed_value_fails() {
  assert_exit 2 cron_sched install P j dream '25:00' /r
  assert_exit 2 cron_sched install P j scribe 'bogus' /r
  assert_no_file "$(CT)"
}

test_entry_uses_login_shell() {
  SHELL=/bin/zsh cron_sched install P j scribe 2h /r
  assert_contains "$(cat "$(CT)")" "'/bin/zsh' -lc "
  SHELL= cron_sched install P j scribe 2h /r
  assert_contains "$(cat "$(CT)")" "'/bin/sh' -lc "
  assert_not_contains "$(cat "$(CT)")" zsh
}

test_launchd_calendar_plist() {
  SS_SCHED_BACKEND=launchd sched install P j dream 08:00 /r
  local p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
  assert_file "$p"
  assert_contains "$(cat "$p")" '<key>StartCalendarInterval</key>'
  assert_contains "$(cat "$p")" '<key>Hour</key>'
  assert_contains "$(cat "$HOME/.stub/launchctl.log")" "bootstrap gui/$(id -u) $p"
  assert_eq "dream${TAB}08:00" "$(SS_SCHED_BACKEND=launchd sched list P j)"
  SS_SCHED_BACKEND=launchd sched remove P j dream
  assert_no_file "$p"
  assert_contains "$(cat "$HOME/.stub/launchctl.log")" "bootout gui/$(id -u)/cc-session-scribe.P.j.dream"
}

test_launchd_interval_plist() {
  SS_SCHED_BACKEND=launchd sched install P j dream 6h /r
  local p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
  assert_contains "$(cat "$p")" '<integer>21600</integer>'
  assert_contains "$(cat "$p")" '<key>StartInterval</key>'
  assert_eq "dream${TAB}6h" "$(SS_SCHED_BACKEND=launchd sched list P j)"
}

test_launchd_label_replaces_odd_characters() {
  SS_SCHED_BACKEND=launchd sched install '-Users-My Pr' 'j+1' dream 6h /r
  assert_file "$HOME/Library/LaunchAgents/cc-session-scribe.-Users-My_Pr.j_1.dream.plist"
}

test_launchd_count_cadence_no_plist() {
  SS_SCHED_BACKEND=launchd sched install P j scribe 5msg /r
  assert_no_file "$HOME/Library/LaunchAgents/cc-session-scribe.P.j.scribe.plist"
}

test_entry_quotes_path_with_space() {
  local pr="$HOME/My Projects/it's a.b" root="$HOME/plug" line cmd
  mkdir -p "$root/scripts"
  printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done\n' > "$root/scripts/send"
  chmod +x "$root/scripts/send"
  SHELL=/bin/sh SS_PLUGIN_ROOT="$root" cron_sched install P j scribe 2h "$pr"
  line=$(cat "$(CT)")
  cmd=$(printf '%s\n' "$line" | sed -E 's/^([^ ]+ ){5}//')
  cmd=${cmd%% # cc-session-scribe*}
  out=$(sh -c "$cmd")
  assert_eq "$pr${NLN}j${NLN}scribe" "$out"
}

test_default_backend_cron_on_linux() {
  [ "$(uname)" = Linux ] || return 0
  "$REPO/scripts/schedule" install P j scribe 2h /r
  assert_lines 1 "$(CT)"
  assert_no_file "$HOME/.stub/launchctl.log"
}

test_cron_lock_held_fails() {
  load_lib
  hold_lock file.crontab 3
  assert_exit 1 env SS_LOCK_WAIT=0.2 SS_SCHED_BACKEND=cron "$REPO/scripts/schedule" install P j scribe 2h /r
  assert_no_file "$(CT)"
}

# mk_send_stub <root>: a scripts/send that prints each argument on its own line.
mk_send_stub() {
  mkdir -p "$1/scripts"
  printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done\n' > "$1/scripts/send"
  chmod +x "$1/scripts/send"
}

test_cron_entry_escapes_percent() {
  local pr="$HOME/100%/a b" root="$HOME/plug" line cmd
  mk_send_stub "$root"
  SHELL=/bin/sh SS_PLUGIN_ROOT="$root" cron_sched install P j scribe 2h "$pr"
  line=$(cat "$(CT)")
  assert_contains "$line" '100\%'
  cmd=$(printf '%s\n' "$line" | sed -E 's/^([^ ]+ ){5}//')
  cmd=${cmd%% # cc-session-scribe*}
  cmd=$(printf '%s' "$cmd" | sed 's/\\%/%/g')
  assert_eq "$pr${NLN}j${NLN}scribe" "$(sh -c "$cmd")"
}

test_launchd_plist_escapes_xml_and_quotes() {
  local pr="$HOME/a&b <c> it's" root="$HOME/plug" p inner
  mk_send_stub "$root"
  SHELL=/bin/sh SS_PLUGIN_ROOT="$root" SS_SCHED_BACKEND=launchd sched install P j dream 6h "$pr"
  p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
  assert_contains "$(cat "$p")" '&amp;b &lt;c&gt;'
  assert_not_contains "$(cat "$p")" 'a&b'
  inner=$(sed -n '/<string>-lc<\/string>/{n;s/^ *<string>\(.*\)<\/string>$/\1/p;}' "$p" \
    | sed -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g')
  assert_eq "$pr${NLN}j${NLN}dream" "$(sh -c "$inner")"
}

test_install_refuses_unplain_shell_or_root() {
  assert_exit 2 env "SHELL=/bin/a${NLN}b" SS_SCHED_BACKEND=cron "$REPO/scripts/schedule" install P j scribe 2h /r
  assert_exit 2 env "SS_PLUGIN_ROOT=/x${NLN}y" SS_SCHED_BACKEND=cron "$REPO/scripts/schedule" install P j scribe 2h /r
  assert_no_file "$(CT)"
  SHELL=/bin/sh cron_sched install P j scribe 2h /r
  assert_lines 1 "$(CT)"
}

test_launchd_bootout_always_then_bootstrap() {
  SS_SCHED_BACKEND=launchd sched install P j dream 6h /r
  local log
  log=$(cat "$HOME/.stub/launchctl.log")
  assert_contains "$log" "bootout gui/$(id -u)/cc-session-scribe.P.j.dream"
  assert_contains "$log" "bootstrap gui/$(id -u) "
}

# fail_launchctl <n>: a launchctl first on PATH whose bootstrap fails <n> times, then succeeds.
fail_launchctl() {
  mkdir -p "$HOME/fakebin"
  printf '%s\n' "$1" > "$HOME/fails"
  cat > "$HOME/fakebin/launchctl" <<'FAKE'
#!/bin/sh
echo "$*" >> "$HOME/launchctl.calls"
if [ "$1" = bootstrap ]; then
  n=$(cat "$HOME/fails")
  if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$HOME/fails"; exit 5; fi
fi
exit 0
FAKE
  chmod +x "$HOME/fakebin/launchctl"
}

test_launchd_bootstrap_retries() {
  fail_launchctl 2
  PATH="$HOME/fakebin:$PATH" SS_SCHED_RETRY_SLEEP=0 SS_SCHED_BACKEND=launchd sched install P j dream 6h /r
  assert_eq 3 "$(grep -c '^bootstrap' "$HOME/launchctl.calls")"
  assert_file "$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
}

test_launchd_bootstrap_gives_up_and_removes_plist() {
  fail_launchctl 9
  assert_exit 1 env PATH="$HOME/fakebin:$PATH" SS_SCHED_RETRY_SLEEP=0 SS_SCHED_BACKEND=launchd "$REPO/scripts/schedule" install P j dream 6h /r
  assert_eq 3 "$(grep -c '^bootstrap' "$HOME/launchctl.calls")"
  assert_no_file "$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
}

test_cron_refuses_interval_above_day_not_whole_days() {
  assert_exit 2 cron_sched install P j dream 25h /r
  assert_exit 2 cron_sched install P j scribe 2000m /r
  assert_no_file "$(CT)"
  cron_sched install P j dream 48h /r
  grep -q '^0 0 \*/2 \* \* ' "$(CT)" || fail "48h: $(cat "$(CT)")"
}

test_unknown_backend_is_usage_error() {
  assert_exit 2 env SS_SCHED_BACKEND=systemd "$REPO/scripts/schedule" list P j
  assert_exit 2 env SS_SCHED_BACKEND=systemd "$REPO/scripts/schedule" install P j scribe 2h /r
}

# --- The entry carries the PATH of the install ---

# mk_env_stub <root>: a scripts/send that prints SS_PATH.
mk_env_stub() {
  mkdir -p "$1/scripts"
  printf '#!/bin/sh\nprintf "%%s" "$SS_PATH"\n' > "$1/scripts/send"
  chmod +x "$1/scripts/send"
}

test_cron_entry_carries_ss_path() {
  local root="$HOME/plug" line cmd want="$PATH:/opt/my bin:/x&y"
  mk_env_stub "$root"
  PATH="$want" SHELL=/bin/sh SS_PLUGIN_ROOT="$root" cron_sched install P j scribe 2h /r
  line=$(cat "$(CT)")
  cmd=$(printf '%s\n' "$line" | sed -E 's/^([^ ]+ ){5}//')
  cmd=${cmd%% # cc-session-scribe*}
  cmd=$(printf '%s' "$cmd" | sed 's/\\%/%/g')
  assert_eq "$want" "$(env -u SS_PATH /bin/sh -c "$cmd")"
}

test_cron_entry_ss_path_percent_survives() {
  local root="$HOME/plug" line cmd want="$PATH:/a%b"
  mk_env_stub "$root"
  PATH="$want" SHELL=/bin/sh SS_PLUGIN_ROOT="$root" cron_sched install P j scribe 2h /r
  line=$(cat "$(CT)")
  assert_contains "$line" 'a\%b'
  cmd=$(printf '%s\n' "$line" | sed -E 's/^([^ ]+ ){5}//')
  cmd=${cmd%% # cc-session-scribe*}
  cmd=$(printf '%s' "$cmd" | sed 's/\\%/%/g')
  assert_eq "$want" "$(/bin/sh -c "$cmd")"
}

test_launchd_plist_abandons_process_group() {
  local p k spec
  for k in dream scribe; do
    spec=6h; [ "$k" = dream ] && spec=08:00
    SS_SCHED_BACKEND=launchd sched install P j "$k" "$spec" /r
    p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.$k.plist"
    assert_contains "$(grep -A1 '<key>AbandonProcessGroup</key>' "$p")" '<true/>'
  done
}

test_launchd_reinstall_adds_key_to_old_plist() {
  local p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
  mkdir -p "$HOME/Library/LaunchAgents"
  printf '<!-- cc-session-scribe-schedule: times 08:00 -->\n<plist><dict></dict></plist>\n' > "$p"
  assert_not_contains "$(cat "$p")" AbandonProcessGroup
  SS_SCHED_BACKEND=launchd sched install P j dream 08:00 /r
  assert_contains "$(grep -A1 '<key>AbandonProcessGroup</key>' "$p")" '<true/>'
}

test_launchd_plist_holds_path() {
  local root="$HOME/plug" p inner want="$PATH:/opt/my bin:/x&y"
  mk_env_stub "$root"
  PATH="$want" SHELL=/bin/sh SS_PLUGIN_ROOT="$root" SS_SCHED_BACKEND=launchd sched install P j dream 6h /r
  p="$HOME/Library/LaunchAgents/cc-session-scribe.P.j.dream.plist"
  assert_contains "$(cat "$p")" '<key>EnvironmentVariables</key>'
  assert_contains "$(cat "$p")" '<key>PATH</key>'
  assert_contains "$(cat "$p")" ':/opt/my bin:/x&amp;y</string>'
  inner=$(sed -n '/<string>-lc<\/string>/{n;s/^ *<string>\(.*\)<\/string>$/\1/p;}' "$p" \
    | sed -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g')
  assert_eq "$want" "$(env -u SS_PATH /bin/sh -c "$inner")"
}

test_install_logs_no_path_value() {
  PATH="$PATH:/secret-dir-marker" SHELL=/bin/sh SS_SCHED_BACKEND=launchd sched install P j dream 6h /r
  assert_not_contains "$(cat "$SS_LOG")" secret-dir-marker
}
