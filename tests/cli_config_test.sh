#!/bin/bash
# Tests for `brewau config add|remove|set` on a copy of brewau.conf.

set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
PAYLOAD="${HERE}/../payload/opt/brewau"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

# The checkout's CLI against the checkout's libexec, without running a command.
# sudo is a stub, so nothing here can reach the installed jobs.
sed -e "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" -e '/^case "${1:-}" in/,$d' \
  -e 's#/usr/bin/sudo#sudo#' \
  "${PAYLOAD}/bin/brewau" >"${WORK}/brewau"
# shellcheck source=/dev/null
source "${WORK}/brewau"

check() {
  local want="$1" got="$2" what="$3"
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "${what}" "${want}" "${got}"
  fi
}

CONF="${WORK}/brewau.conf"
reset() { cp "${PAYLOAD}/share/brewau.conf.default" "${CONF}"; }
# change <args...>: runs config_change on the copy; prints ok or failed.
change() { (config_change "$1" "${CONF}" "${@:2}") >/dev/null 2>&1 && echo ok || echo failed; }
line() { grep -E "^$1=" "${CONF}"; }

reset
check ok "$(change add ALLOWED_TAPS openai/tools)" "add a tap"
check 'ALLOWED_TAPS="openai/tools"' "$(line ALLOWED_TAPS)" "the tap is written"
check ok "$(change add allowed_taps Acme/Tools openai/tools)" "add another tap, key in lower case"
check 'ALLOWED_TAPS="openai/tools acme/tools"' "$(line ALLOWED_TAPS)" "taps are lowered and not repeated"
check ok "$(change remove ALLOWED_TAPS OpenAI/Tools)" "remove a tap"
check 'ALLOWED_TAPS="acme/tools"' "$(line ALLOWED_TAPS)" "only that tap is removed"
check ok "$(change add EXTRA_ALLOWED_OPTIONS "--no-binaries,--foo")" "commas separate entries in add"
check 'EXTRA_ALLOWED_OPTIONS="--no-binaries --foo"' "$(line EXTRA_ALLOWED_OPTIONS)" "and are written as spaces"
check ok "$(change set UPGRADE_MODE weekly)" "set a value"
check 'UPGRADE_MODE="weekly"' "$(line UPGRADE_MODE)" "the value is replaced"
check 1 "$(grep -c '^UPGRADE_MODE=' "${CONF}")" "the key stays on one line"
check ok "$(change set FORBIDDEN_CASKS)" "set a list to empty"
check 'FORBIDDEN_CASKS=""' "$(line FORBIDDEN_CASKS)" "the list is empty"

printf 'UPGRADE_MODE="daily"\n' >"${CONF}"
check ok "$(change add ALLOWED_SERVICES tailscale)" "add a key the file does not have yet"
check 'ALLOWED_SERVICES="tailscale"' "$(line ALLOWED_SERVICES)" "the key is appended"

reset
check failed "$(change add UPGRADE_MODE daily)" "add refuses a setting that is not a list"
check failed "$(change set FORBIDDEN_CASKS 'a,b')" "set refuses commas"
check failed "$(change set FORBIDDEN_CASKS "$(printf 'a"\nALLOWED_TAPS="evil/tap')")" "set refuses quotes and newlines"
check failed "$(change set 'X=1 #' 1)" "set refuses an invalid key"
check failed "$(change add ALLOWED_TAPS)" "add needs a value"
check "" "$(grep -E '^ALLOWED_TAPS="evil' "${CONF}")" "no line was injected"

# A time set by hand must win over the UPGRADE_TIMES the app saved.
reset
change set UPGRADE_TIMES "870 900" >/dev/null
output="$(config_change set "${CONF}" UPGRADE_HOUR 5)"
check 'UPGRADE_TIMES=""' "$(line UPGRADE_TIMES)" "setting the hour clears UPGRADE_TIMES"
check yes "$([[ "${output}" == *"cleared UPGRADE_TIMES (870 900)"*"05:00"* ]] && echo yes || echo "${output}")" \
  "and says so, with the time that now applies"
check "" "$(config_change set "${CONF}" UPGRADE_HOUR 6 | grep UPGRADE_TIMES)" "nothing is reported when it was already empty"
change set UPGRADE_TIMES 870 >/dev/null
change set UPGRADE_MINUTE 30 >/dev/null
check 'UPGRADE_TIMES=""' "$(line UPGRADE_TIMES)" "setting the minute clears UPGRADE_TIMES"
change set UPGRADE_TIMES 870 >/dev/null
output="$(config_change set "${CONF}" UPGRADE_HOUR 24 2>&1)"
check 'UPGRADE_TIMES="870"' "$(line UPGRADE_TIMES)" "an invalid hour leaves UPGRADE_TIMES alone"
check 'UPGRADE_HOUR="24"' "${output}" "and does not claim to have cleared it"
reset
change set UPGRADE_TIMES 870 >/dev/null
change set UPGRADE_MODE weekly >/dev/null
check 'UPGRADE_TIMES="870"' "$(line UPGRADE_TIMES)" "other settings leave UPGRADE_TIMES alone"

# --- cmd_config: the app saves the same file under settings.lock ------------
mkdir "${WORK}/etc" "${WORK}/libexec" "${WORK}/bin"
LOCK="${WORK}/etc/settings.lock"
LIVE="${WORK}/etc/brewau.conf"
# Stands in for `brewau-setup reload`; it may only start once the lock is free.
cat >"${WORK}/libexec/brewau-setup" <<EOF
#!/bin/bash
/usr/bin/perl -MFcntl=:flock -e 'open(my \$l, ">>", \$ARGV[0]) or exit 1; exit(flock(\$l, LOCK_EX | LOCK_NB) ? 0 : 1)' "${LOCK}" &&
  echo "reloaded: \$*"
EOF
# The editor makes the administrator's change, then does what the test asks for.
cat >"${WORK}/bin/editor" <<'EOF'
#!/bin/bash
[[ -z "${EDIT:-}" ]] || printf '%s\n' "${EDIT}" >>"$1"
eval "${MEANWHILE:-}"
EOF
chmod 0755 "${WORK}/libexec/brewau-setup" "${WORK}/bin/editor"
# config <args...>: cmd_config as root on the fixture; the real install would need root.
config() {
  (
    BREWAU_CONF="${LIVE}" BREWAU_LIBEXEC="${WORK}/libexec" VISUAL="${WORK}/bin/editor"
    export LIVE LOCK WORK
    id() { echo 0; }
    install() { cp "${@: -2:1}" "${@: -1}"; }
    cmd_config "$@"
  ) 2>&1
}
live() { printf 'UPGRADE_MODE="daily"\n' >"${LIVE}"; }

live
output="$(EDIT='UPGRADE_HOUR="5"' config)"
check "reloaded: reload" "${output}" "an edit is installed and the lock is free during reload"
check 'UPGRADE_HOUR="5"' "$(tail -1 "${LIVE}")" "the edit reaches the live file"
check 600 "$(stat -f %Lp "${LOCK}")" "only root can open, and so hold, the settings lock"
output="$(config set UPGRADE_MODE weekly)"
check yes "$([[ "${output}" == *"reloaded: reload" ]] && grep -qx 'UPGRADE_MODE="weekly"' "${LIVE}" && echo yes || echo "${output}")" \
  "config set is installed too"

live
output="$(EDIT='UPGRADE_HOUR="5"' MEANWHILE='echo "UPGRADE_TIMES=\"870\"" >>"${LIVE}"' config)"
check 'UPGRADE_TIMES="870"' "$(tail -1 "${LIVE}")" "a schedule saved while editing is kept"
check "" "$(grep -E 'UPGRADE_HOUR|reloaded' "${LIVE}" <(echo "${output}"))" "the older copy is neither installed nor reloaded"
kept="$(grep -oE '/tmp/brewau-conf[^ ]*' <<<"${output}" | head -1)"
check 'UPGRADE_HOUR="5"' "$(tail -1 "${kept:-/dev/null}")" "the administrator's copy is kept and its path is shown"
[[ "${kept}" != /tmp/brewau-conf.*/* ]] || rm -rf "${kept%/*}"

live
output="$(MEANWHILE='echo "UPGRADE_TIMES=\"870\"" >>"${LIVE}"' config)"
check "reloaded: reload" "${output}" "closing the editor without changes is no conflict"
check 'UPGRADE_TIMES="870"' "$(tail -1 "${LIVE}")" "and leaves the saved schedule in place"

# The app holds the lock while it saves: compare only after it lets go.
live
rm -f "${WORK}/edited" "${WORK}/held"
/usr/bin/perl -MFcntl=:flock -e '
  my ($lock, $live, $work) = @ARGV;
  open(my $l, ">>", $lock) or die $!;
  flock($l, LOCK_EX) or die $!;
  open(my $held, ">", "$work/held") or die $!;
  for (1..500) { last if -e "$work/edited"; select(undef, undef, undef, 0.02); }
  select(undef, undef, undef, 0.5);
  open(my $f, ">>", $live) or die $!;
  print {$f} qq(UPGRADE_TIMES="870"\n);
  close($f);
' "${LOCK}" "${LIVE}" "${WORK}" &
holder=$!
for ((i = 0; i < 250; i++)); do [[ ! -e "${WORK}/held" ]] || break; sleep 0.02; done
output="$(EDIT='UPGRADE_HOUR="5"' MEANWHILE='touch "${WORK}/edited"' config)"
wait "${holder}"
check 'UPGRADE_MODE="daily" UPGRADE_TIMES="870"' "$(paste -sd' ' "${LIVE}")" "a save in progress is waited for and kept"
kept="$(grep -oE '/tmp/brewau-conf[^ ]*' <<<"${output}" | head -1)"
[[ "${kept}" != /tmp/brewau-conf.*/* ]] || rm -rf "${kept%/*}"

# --- run and scan -----------------------------------------------------------
check "" "$(grep -n '/usr/bin/sudo' "${WORK}/brewau")" "sudo is stubbed"
in_users_group() { return 0; }
sudo() { echo "$*" >"${WORK}/sudo-args"; }
output="$(cmd_run)"
check yes "$([[ "${output}" == "Upgrade requested."* && "${output}" != *started* ]] && echo yes || echo "${output}")" \
  "run only claims to have asked for an upgrade"
output="$(cmd_run com.kastruppro.brewau.scan)"
check yes "$([[ "${output}" == "Scan requested."* ]] && echo yes || echo "${output}")" "scan says scan"
check "-n /bin/launchctl kickstart system/com.kastruppro.brewau.scan" "$(cat "${WORK}/sudo-args")" "and starts the scan job"
sudo() { echo refused; return 1; }
brewau_daemon_loaded() { return 0; }
check "brewau: could not start the scan: refused" "$( (cmd_run com.kastruppro.brewau.scan) 2>&1)" "a failed scan is not called an upgrade"

echo "cli config tests: ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
