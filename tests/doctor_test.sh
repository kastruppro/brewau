#!/bin/bash
# Account and sudoers diagnostics use read-only stubs, never the host's records.
set -u
HERE="$(cd "$(dirname "$0")" && pwd -P)"
PAYLOAD="${HERE}/../payload/opt/brewau"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0 FAIL=0
sed -e "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" -e '/^case "${1:-}" in/,$d' \
  "${PAYLOAD}/bin/brewau" >"${WORK}/brewau"
# shellcheck source=/dev/null
source "${WORK}/brewau"
check() {
  if eval "$1"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $2"; fi
}
dscl() {
  [[ "$*" == ". -read /Users/${BREWAU_USER}" ]] || return 1
  printf '%s\n' "${RECORD}"
  return "${DSCL_RC:-0}"
}
record() { printf 'UserShell: %s\ndsAttrTypeNative:IsHidden: %s\nPassword: %s\n' "$1" "$2" "$3"; }
account() { FAILED=0; OUTPUT="$(doctor_account; echo "FAILED=${FAILED}")"; }
RECORD="$(record /usr/bin/false 1 '*')"
account
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "disabled hidden account is healthy"
RECORD="$(record /usr/bin/false 1 '*')"
RECORD="${RECORD/dsAttrTypeNative:IsHidden:/IsHidden:}"
account
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "plain hidden attribute is accepted"
RECORD="$(record /usr/bin/false 1 '*')"
RECORD="${RECORD/Password:/dsAttrTypeNative:Password:}"
account
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "native password attribute is accepted"
for attribute in AuthenticationAuthority ShadowHashData; do
  for prefix in '' dsAttrTypeNative:; do
    RECORD="$(record /usr/bin/false 1 '*')"$'\n'"${prefix}${attribute}: ;ShadowHash;"
    account
    check '[[ "${OUTPUT}" == *FAILED=1 ]]' "${prefix}${attribute} warns"
  done
done
RECORD="$(record /sbin/nologin 1 '*')"
account
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "nologin is accepted"
RECORD="$(record /bin/zsh 1 '*')"
account
check '[[ "${OUTPUT}" == *"has login shell /bin/zsh"* && "${OUTPUT}" == *FAILED=1 ]]' "login shell warns"
RECORD="$(record /usr/bin/false 0 '*')"
account
check '[[ "${OUTPUT}" == *"is not hidden"* && "${OUTPUT}" == *FAILED=1 ]]' "visible account warns"
RECORD="$(record /usr/bin/false 1 '********')"
account
check '[[ "${OUTPUT}" == *"password/authentication attributes"* && "${OUTPUT}" == *FAILED=1 ]]' "password warns"
RECORD="$(record /usr/bin/false 1 '*')"$'\nAuthenticationAuthority: ;ShadowHash;'
account
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "authentication authority warns"
DSCL_RC=1
account
check '[[ "${OUTPUT}" == *"cannot read"* && "${OUTPUT}" == *FAILED=1 ]]' "unreadable account warns"
unset DSCL_RC

BREWAU_STATE_DIR="${WORK}/state"
BREWAU_LOG_DIR="${WORK}/logs"
mkdir -p "${BREWAU_STATE_DIR}" "${BREWAU_LOG_DIR}"
output="$( (
  HOMEBREW_PREFIX_PATH="${WORK}/self-cask-prefix"
  VERSION=0.10.1
  BREWAU_ROOT="${WORK}/self-cask-root"
  mkdir -p "${BREWAU_ROOT}/share"
  doctor_self_cask_record
  printf '%s\n' "${VERSION}" >"${BREWAU_ROOT}/share/VERSION.complete"
  stale="${HOMEBREW_PREFIX_PATH}/Caskroom/brewau/.metadata/0.10.0"
  mkdir -p "${stale}"
  printf '{"casks":[{"full_token":"kastruppro/tap/brewau","version":"0.10.1","installed":"0.10.0"}]}' >"${BREWAU_STATE_DIR}/catalog.json"
  doctor_self_cask_record
  rmdir "${stale}"
  printf 'after repair: %s\n' "$(doctor_self_cask_record)"
) )"
check '[[ "${output}" == *"setup did not finish"*"installed package is 0.10.1"*"sudo brewau self-update"*$'\''\nafter repair: '\'' ]]' \
  "doctor detects the stale record and stops reporting it after repair"
output="$( (
  HOMEBREW_PREFIX_PATH="${WORK}/locked-prefix"
  mkdir -p "${HOMEBREW_PREFIX_PATH}/Library/Taps/owner/homebrew-test/.git/refs"
  touch "${HOMEBREW_PREFIX_PATH}/Library/Taps/owner/homebrew-test/.git/refs/main.lock"
  pgrep() { return 1; }
  doctor_git_locks
  pgrep() { return 0; }
  printf 'while active: %s\n' "$(doctor_git_locks)"
  pgrep() { return 3; }
  printf 'unchecked: %s\n' "$(doctor_git_locks)"
) )"
check '[[ "${output}" == *"unchecked: "*"could not check whether Git is running (pgrep exit 3)"* && "${output#*unchecked: }" != *main.lock* ]]' \
  "doctor does not call locks stale if it cannot check for Git"
output="${output%$'\nunchecked: '*}"
check '[[ "${output}" == *"no Git process running"*"refs/main.lock"*"bin/brew update-reset"*$'\''\nwhile active: '\'' ]]' \
  "doctor locates leftover tap locks and suggests the policy-approved repair only after Git exits"
output="$(
  HOMEBREW_PREFIX_PATH="${WORK}/locked-prefix"
  pgrep() { [[ "${LC_ALL:-}" == C ]]; }
  doctor_git_locks
)"
check '[[ -z "${output}" ]]' "doctor looks for Git in the C locale, where no process name can stop the search"
rm -f "${BREWAU_STATE_DIR}/catalog.json"

echo 'could not protect Docker.app' >"${BREWAU_LOG_DIR}/upgrade.log"
protection() { FAILED=0; OUTPUT="$(doctor_app_protection; echo "FAILED=${FAILED}")"; }
protection
check '[[ "${OUTPUT}" == *Docker.app* && "${OUTPUT}" == *FAILED=1 ]]' "legacy log fallback names app"
printf 'bl\xe5: Docker.app: Operation not permitted\n' >"${BREWAU_LOG_DIR}/upgrade.log"
OUTPUT="$(unset LC_ALL LC_CTYPE; export LANG=en_US.UTF-8; protection; echo "${OUTPUT}")"
check '[[ "${OUTPUT}" == *Docker.app* && "${OUTPUT}" == *FAILED=1 ]]' "also in a log line that is not UTF-8"
printf '%s' '{"status":"ok","blocked":[],"errors":[]}' >"${BREWAU_STATE_DIR}/last-result.json"
protection
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "clean result overrides old protection log"
printf '%s' '{"blocked":[{"name":"docker","reason":"app-management"}]}' >"${BREWAU_STATE_DIR}/blocked-casks.json"
protection
check '[[ "${OUTPUT}" == *"Blocked cask: docker"* && "${OUTPUT}" == *FAILED=0 ]]' "persistent blocks remain visible after clean result"
check '[[ "${OUTPUT}" == *"sudo brewau clear-blocked"* ]]' "doctor shows how to retry a Homebrew block"
printf '%s' '{"items":[{"token":"paseo","version":"0.17.4","app":"/Applications/Paseo.app","operation":"pin"}]}' >"${BREWAU_STATE_DIR}/pending-protection.json"
protection
check '[[ "${OUTPUT}" == *"Paseo 0.17.4: afventer beskyttelse"*"åbn brewau-appen"*"sudo /opt/brewau/libexec/brewau-agent protect"* &&
  "${OUTPUT}" == *FAILED=0 ]]' "pending protection is visible with app and command guidance"
rm "${BREWAU_STATE_DIR}/pending-protection.json"
rm "${BREWAU_STATE_DIR}/blocked-casks.json"
printf '%s' '{"blocked":[{"name":"parallels","reason":"app-management"}],"failed":[{"name":"docker","reason":"protect-failed"}],"errors":[{"stage":"protect","reason":"protect-failed"}]}' >"${BREWAU_STATE_DIR}/last-result.json"
protection
check '[[ "${OUTPUT}" == *"Blocked cask: parallels"* && "${OUTPUT}" == *"docker is unprotected"* && "${OUTPUT}" == *FAILED=1 ]]' "current protection failures name affected casks"
printf '%s' '{"blocked":[{"name":"paseo","reason":"app-management"}],"errors":[{"stage":"protect","reason":"protect-failed"}]}' >"${BREWAU_STATE_DIR}/last-result.json"
protection
check '[[ "${OUTPUT}" == *"Blocked cask: paseo"* && "${OUTPUT}" == *"latest run could not protect"* && "${OUTPUT}" == *FAILED=1 ]]' "block guidance does not hide unrelated protection error"
printf '%s' '{"errors":[{"stage":"protect","reason":"protect-failed"}]}' >"${BREWAU_STATE_DIR}/last-result.json"
protection
check '[[ "${OUTPUT}" == *"latest run could not protect"* && "${OUTPUT}" == *FAILED=1 ]]' "unnamed protection error is reported"
echo "{broken" >"${BREWAU_STATE_DIR}/last-result.json"
protection
check '[[ "${OUTPUT}" == *"cannot read app protection state"* && "${OUTPUT}" != *Docker.app* ]]' "invalid state warns without historical log fallback"

BREWAU_APPDIR="${WORK}/Applications"
mkdir -p "${BREWAU_APPDIR}/Paseo.app"
chmod +a 'everyone deny delete' "${BREWAU_APPDIR}/Paseo.app"
printf '{"casks":[{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"%s/Paseo.app"}]}]}' \
  "${BREWAU_APPDIR}" >"${BREWAU_STATE_DIR}/catalog.json"
protection
check '[[ "${OUTPUT}" == *"Legacy brewau pin: ${BREWAU_APPDIR}/Paseo.app"* ]]' "doctor checks for live pins on installed app paths"
chmod +a# 1 'everyone deny delete,writeattr' "${BREWAU_APPDIR}/Paseo.app"
OUTPUT="$(doctor_app_protection 2>&1)"
check '[[ "${OUTPUT}" == *"Paseo.app has a legacy pin in a mixed ACL"* && "${OUTPUT}" == *"remove it manually"* ]]' \
  "doctor gives manual guidance for a mixed ACL"
chmod -N "${BREWAU_APPDIR}/Paseo.app"
protection
check '[[ "${OUTPUT}" != *"Legacy brewau pin"* ]]' "doctor stops reporting the pin after removal"

# An app that a killed run left in staging.
BREWAU_STAGING_DIR="${WORK}/staging"
mkdir -p "${BREWAU_STAGING_DIR}"
ps() { printf '%s\n' "${PROCESSES:-}"; }
staged_doctor() { FAILED=0; OUTPUT="$(doctor_staged_apps; echo "FAILED=${FAILED}")"; }
staged_doctor
check '[[ "${OUTPUT}" == FAILED=0 ]]' "nothing in staging is healthy"
STAGED_APP="${BREWAU_STAGING_DIR}/app-copy.AAAAAA"
mkdir -p "${STAGED_APP}/old/Lost.app"
printf '%s' "${BREWAU_APPDIR}/Lost.app" >"${STAGED_APP}/app"
staged_doctor
check '[[ "${OUTPUT}" == *"${BREWAU_APPDIR}/Lost.app"*"sudo brewau repair"* && "${OUTPUT}" == *FAILED=1 ]]' "a staged app is named with the repair command"
FAILED=0; OUTPUT="$(doctor_app_protection; echo "FAILED=${FAILED}")"
check '[[ "${OUTPUT}" == *"Lost.app"*"sudo brewau repair"* && "${OUTPUT}" == *FAILED=1 ]]' "brewau doctor includes that check"
chmod 000 "${STAGED_APP}"
printf '{"casks":[{"token":"lost","artifacts":[{"app":["Lost.app"],"target":"%s"}]},{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"%s"}]}]}' \
  "${BREWAU_APPDIR}/Lost.app" "${BREWAU_APPDIR}/Paseo.app" >"${BREWAU_STATE_DIR}/catalog.json"
staged_doctor
check '[[ "${OUTPUT}" == *"${BREWAU_APPDIR}/Lost.app"*"sudo brewau repair"* && "${OUTPUT}" != *Paseo.app* && "${OUTPUT}" == *FAILED=1 ]]' \
  "a user who cannot read staging gets the missing cask app named"
chmod 700 "${STAGED_APP}"
/usr/bin/perl -MFcntl=:flock -e 'open my $l, ">", $ARGV[0] or die; flock($l, LOCK_EX) or die; open my $r, ">", $ARGV[1]; close $r; sleep 30' \
  "${BREWAU_STATE_DIR}/operation.lock" "${WORK}/lock-held" & lock_pid=$!
for ((i=0; i<100; i++)); do [[ -e "${WORK}/lock-held" ]] && break; sleep 0.05; done
staged_doctor
check '[[ "${OUTPUT}" == FAILED=0 ]]' "a run that holds the operation lock may be staging"
kill "${lock_pid}"; wait "${lock_pid}" 2>/dev/null
# Users cannot open the lock file, and setup has a lock of its own: look for the holder.
real_stop_lock_free="$(declare -f stop_lock_free)"
stop_lock_free() { return 1; }
for holder in "_brewau /usr/bin/perl -e x -- /opt/brewau/var/state/operation.lock /bin/bash" \
  "root /usr/bin/perl -e x -- /opt/.brewau-setup.lock 0 /bin/bash" "_brewau /opt/brewau/libexec/brewau-agent scheduled"; do
  PROCESSES="root /sbin/launchd"$'\n'"${holder}"
  staged_doctor
  check '[[ "${OUTPUT}" == FAILED=0 ]]' "a running lock holder is recognised: ${holder:0:40}"
  PROCESSES="mallory ${holder#* }"
  staged_doctor
  check '[[ "${OUTPUT}" == *FAILED=1 ]]' "but not another user's imitation"
done
PROCESSES="root /bin/x "$'\xff\xfe\n'"root /usr/bin/perl -e x -- /opt/.brewau-setup.lock 0 /bin/bash"
OUTPUT="$(unset LC_ALL LC_CTYPE; export LANG=en_US.UTF-8; staged_doctor; echo "${OUTPUT}")"
check '[[ "${OUTPUT}" == FAILED=0 ]]' "a lock holder is also found after a command line that is not UTF-8"
# A set-uid root program that a user started shows root as its effective user only.
(exec -a "${WORK}/operation.lock" /usr/bin/top -l 0 -s 100) >/dev/null 2>&1 & top_pid=$!
ps() { /bin/ps "$@" | LC_ALL=C grep -F "${WORK}/operation.lock"; }
for ((i=0; i<200; i++)); do ps -axww -o user=,command= | grep -q '^root ' && break; sleep 0.05; done
check '[[ ${i} -lt 200 ]]' "top runs as root for this user"
staged_doctor
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "which does not hide the app either"
kill "${top_pid}"; wait "${top_pid}" 2>/dev/null
PROCESSES=""
eval "${real_stop_lock_free}"
unset -f ps
rm -rf "${STAGED_APP}" "${BREWAU_STATE_DIR}/catalog.json"

USER_PATH="${PATH}"
HOMEBREW_PREFIX_PATH="${WORK}/homebrew"
mkdir -p "${HOMEBREW_PREFIX_PATH}/lib/node_modules/npm" "${HOMEBREW_PREFIX_PATH}/lib/node_modules/@microsoft/learn-cli" "${HOMEBREW_PREFIX_PATH}/lib/node_modules/plain"
PREFIX="${WORK}/per user/new"
npm() { [[ "$*" == 'config get prefix' ]] && printf '%s\n' "${PREFIX}"; }
gem() { [[ "$*" == 'environment home' ]] && printf '%s\n' "${PREFIX}"; }
id() { if [[ "$1" == -u ]]; then echo 501; else echo tester; fi; }
languages() { FAILED=0; OUTPUT="$(doctor_language_prefixes; echo "FAILED=${FAILED}")"; }
languages
check '[[ "${OUTPUT}" == *FAILED=0 && "${OUTPUT}" == *"npm installs are writable"* && "${OUTPUT}" == *"gem installs are writable"* ]]' "missing user prefixes can be created without side effects"
check '[[ ! -e "${PREFIX}" ]]' "doctor does not create prefixes"
check '[[ "${OUTPUT}" == *"npm install -g @microsoft/learn-cli"* && "${OUTPUT}" == *"npm install -g plain"* && "${OUTPUT}" != *"shared npm global npm;"* ]]' "leftover globals include scoped packages and omit npm"
PREFIX="relative"
languages
check '[[ "${OUTPUT}" == *FAILED=1 && "${OUTPUT}" == *"not writable"* ]]' "invalid effective prefix warns"
PREFIX="${WORK}/not-a-directory"
touch "${PREFIX}"
languages
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "non-directory prefix warns"
PREFIX=''
languages
check '[[ "${OUTPUT}" == *unknown* && "${OUTPUT}" == *FAILED=1 ]]' "unknown effective prefixes cannot pass"
unset -f npm gem
USER_PATH="${WORK}/missing-tools"
languages
check '[[ "${OUTPUT}" != *"installs are writable"* && "${OUTPUT}" != *"install directory is not writable"* ]]' "absent tools skip prefix checks"
id() { echo 0; }
languages
check '[[ "${OUTPUT}" == *"as your normal user"* && "${OUTPUT}" == *FAILED=0 ]]' "root does not execute user tools"
unset -f id
USER_PATH="${PATH}"

BREWAU_SUDOERS="${WORK}/managed"
OTHER="${WORK}/other"
printf '%s ALL=(root) NOPASSWD: ALL\n' "${BREWAU_USER}" >"${BREWAU_SUDOERS}"
echo 'root ALL=(ALL) ALL' >"${OTHER}"
sudo() {
  shift
  case "$1" in
    /usr/sbin/visudo)
      [[ "${SUDO_RC:-0}" == 0 ]] || return 1
      [[ "${SUDO_EMPTY:-0}" == 0 ]] || return 0
      printf '%s: parsed OK\n' "${BREWAU_SUDOERS}" "${OTHER}"
      ;;
    /usr/bin/awk) shift; /usr/bin/awk "$@" ;;
    /usr/bin/true) [[ -n "${SUDO_TRUE:-}" ]] ;;
    *) return 1 ;;
  esac
}
audit() { FAILED=0; OUTPUT="$(doctor_sudoers; echo "FAILED=${FAILED}")"; }
audit
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "managed root rule is accepted"
printf '%s ALL=(root) NOPASSWD: ALL\n' "${BREWAU_USER}" >"${OTHER}"
audit
check '[[ "${OUTPUT}" == *"additional sudoers references"* && "${OUTPUT}" == *FAILED=1 ]]' "external account grant warns"
printf '%%%s ALL=(%s) NOPASSWD: /bin/sh\n' "${BREWAU_USERS_GROUP}" "${BREWAU_USER}" >"${OTHER}"
audit
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "group bypass of policy warns"
printf 'Runas_Alias BREW = %s\n' "${BREWAU_USER}" >"${OTHER}"
audit
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "alias references warn"
printf '# %s ALL=(root) ALL\nDefaults:%s log_allowed\n' "${BREWAU_USER}" "${BREWAU_USER}" >"${OTHER}"
audit
check '[[ "${OUTPUT}" == *FAILED=0 ]]' "comments and logging defaults do not grant access"
SUDO_RC=1
audit
check '[[ "${OUTPUT}" == *"not checked"*"sudo brewau doctor"* && "${OUTPUT}" == *FAILED=0 && "${OUTPUT}" != *✓* ]]' \
  "a user without root gets a note, not a failure or a pass"
id() { echo 0; }
audit
check '[[ "${OUTPUT}" == *"cannot inspect all sudoers"* && "${OUTPUT}" == *FAILED=1 ]]' "root failing to inspect sudoers warns"
unset -f id
SUDO_TRUE=1
audit
check '[[ "${OUTPUT}" == *"cannot inspect all sudoers"* && "${OUTPUT}" == *FAILED=1 ]]' "a user who does have root gets the failure"
unset SUDO_RC SUDO_TRUE
SUDO_EMPTY=1
audit
check '[[ "${OUTPUT}" == *"could not enumerate"* && "${OUTPUT}" == *FAILED=1 ]]' "empty enumeration cannot pass the audit"
unset SUDO_EMPTY
echo 'ALL ALL=(ALL) NOPASSWD: ALL' >"${OTHER}"
audit
check '[[ "${OUTPUT}" == *FAILED=1 ]]' "universal grant warns"

# --- The whole command on a healthy fixture, as a user and through sudo ------
D="${WORK}/doctor"
mkdir -p "${D}/root/bin" "${D}/root/share" "${D}/prefix" "${D}/home" "${D}/state/apps" "${D}/log"
printf '#!/bin/bash\n' >"${D}/root/bin/brew"
chmod 0755 "${D}/root/bin/brew"
echo 0.10.2 >"${D}/root/share/VERSION.complete"
echo 'ALLOWED_TAPS="kastruppro/tap"' >"${D}/brewau.conf"
echo 'root ALL=(ALL) ALL' >"${OTHER}"
last_run() { printf 'finished=%s\nstatus=%s\nupgraded=\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >"${D}/state/last-run"; }
# doctor <uid> <sudo user>: OUTPUT and the exit status RC of cmd_doctor.
doctor() {
  RC=0
  OUTPUT="$(
    MOCK_UID="$1" SUDO_USER="$2"
    BREWAU_ROOT="${D}/root" HOMEBREW_PREFIX_PATH="${D}/prefix" BREWAU_HOME="${D}/home"
    BREWAU_CONF="${D}/brewau.conf" BREWAU_STATE_DIR="${D}/state" BREWAU_APP_STATE_DIR="${D}/state/apps"
    BREWAU_LOG_DIR="${D}/log" BREWAU_BREW_ENV="${D}/brew.env" USER_PATH="${D}/root/bin" VERSION=0.10.2
    # The fixture is owned by whoever runs the tests.
    BREWAU_USER="$(/usr/bin/id -un)"
    RECORD="$(record /usr/bin/false 1 '*')"
    SUDO_RC=1
    if [[ "${MOCK_UID}" == 0 ]]; then SUDO_RC="${ROOT_SUDO_RC:-0}"; fi
    id() {
      case "$1" in
        (-u) echo "${MOCK_UID}" ;;
        (-un) if [[ "${MOCK_UID}" == 0 ]]; then echo root; else echo tester; fi ;;
        (-Gn) if [[ "${2:-}" == tester ]]; then echo "staff ${BREWAU_USERS_GROUP}"; else echo wheel; fi ;;
      esac
    }
    launchctl() { return 0; }
    (brewau_load_config; brewau_brew_env_block) >"${BREWAU_BREW_ENV}"
    cmd_doctor 2>&1
  )" || RC=$?
}
last_run ok
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" != *✗* ]]' "a healthy Mac passes for a user: ${OUTPUT}"
check '[[ "${OUTPUT}" == *"not checked"*"sudo brewau doctor"* && "${OUTPUT}" == *"tester is in ${BREWAU_USERS_GROUP}"* ]]' \
  "the user sees what needs root"
doctor 0 tester
check '[[ ${RC} == 0 && "${OUTPUT}" != *✗* ]]' "a healthy Mac passes with sudo: ${OUTPUT}"
check '[[ "${OUTPUT}" == *"tester is in ${BREWAU_USERS_GROUP}"* && "${OUTPUT}" == *"no additional sudoers references"* ]]' \
  "sudo checks the user who ran it, and the sudoers files"
doctor 0 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"access to brew was not checked"* ]]' "a root shell has no user to check"
doctor 0 outsider
check '[[ ${RC} == 1 && "${OUTPUT}" == *"sudo brewau allow-user outsider"* ]]' "a sudo user outside the group still fails"
doctor 501 outsider
check '[[ ${RC} == 0 && "${OUTPUT}" == *"tester is in"* ]]' "SUDO_USER means nothing without root"
ROOT_SUDO_RC=1
doctor 0 tester
check '[[ ${RC} == 1 && "${OUTPUT}" == *"cannot inspect all sudoers"* ]]' "invalid sudoers files still fail for root"
unset ROOT_SUDO_RC
last_run skipped
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"last scheduled run was skipped"* && "${OUTPUT}" != *"run succeeded"* ]]' "a skipped run is named, not failed"
last_run blocked
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"last scheduled run finished"*"blocked"* && "${OUTPUT}" != *"run succeeded"* ]]' "a blocked run is named, not failed"
for status in update-failed okay ''; do
  last_run "${status}"
  doctor 501 ""
  check '[[ ${RC} == 1 && "${OUTPUT}" == *"last scheduled run failed"* ]]' "status '${status}' still fails"
done

# --- Skipped runs: staleness counts from the last run that completed ---------
DAY=86400
ago() { date -u -r "$(($(date +%s) - $1))" +%Y-%m-%dT%H:%M:%SZ; }
last_run_lines() { printf '%s\n' "$@" >"${D}/state/last-run"; }
NOW="$(ago 0)"
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=$(ago $((5 * DAY)))" "skipped_since=$(ago $((4 * DAY)))"
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"no scheduled run has completed for 5 days; run: brewau run"* ]]' \
  "a Mac that only skips fails after 48 hours: ${OUTPUT}"
echo 'UPGRADE_MODE="weekly"' >>"${D}/brewau.conf"
doctor 501 ""
check '[[ ${RC} == 0 ]]' "five days are fine on a weekly schedule"
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=$(ago $((9 * DAY)))" "skipped_since=${NOW}"
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"completed for 9 days"* ]]' "nine days are not"
echo 'ALLOWED_TAPS="kastruppro/tap"' >"${D}/brewau.conf"
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=$(ago "${DAY}")" "skipped_since=${NOW}"
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"last scheduled run was skipped"* ]]' "one skipped night is a note"
last_run_lines "finished=${NOW}" status=skipped upgraded= "skipped_since=${NOW}"
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"last scheduled run was skipped"* ]]' "a skipped first run is a note"
last_run_lines "finished=${NOW}" status=skipped upgraded= "skipped_since=$(ago $((3 * DAY)))"
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"completed for 3 days"* ]]' "and a failure once the skipping lasts"
last_run_lines "finished=${NOW}" status=blocked upgraded= "completed=$(ago $((5 * DAY)))" "skipped_since=${NOW}"
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"last scheduled run was skipped"*"completed for 5 days"* && "${OUTPUT}" != *"run finished"* ]]' \
  "a skipped run with a standing block is still a skipped run"
last_run_lines "finished=${NOW}" status=ok upgraded= "completed=${NOW}"
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"last scheduled run succeeded"* ]]' "a completed run passes"
for value in '' yesterday "${NOW} junk" 2999-01-01T00:00:00Z; do
  last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=${value}" "skipped_since=${NOW}"
  doctor 501 ""
  check '[[ ${RC} == 1 && "${OUTPUT}" == *"last-run is unreadable"* ]]' "completed '${value}' is not trusted"
done

# --- Why it was skipped: only a result of the same run may say ---------------
result() { printf '{"finished":"%s","job":"upgrade","status":"skipped","reason":"%s"}' "$1" "$2" >"${D}/state/last-result.json"; }
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=${NOW}" "skipped_since=${NOW}"
result "${NOW}" update-interrupted
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"brew update was interrupted"*"Git lock"* && "${OUTPUT}" != *"offline or stopped"* ]]' \
  "an interrupted update fails, also while Git runs: ${OUTPUT}"
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=$(ago $((5 * DAY)))" "skipped_since=$(ago $((4 * DAY)))"
doctor 501 ""
check '[[ ${RC} == 1 && "${OUTPUT}" == *"brew update was interrupted"*"completed for 5 days"* && "${OUTPUT}" != *offline* ]]' \
  "days of interrupted updates are not blamed on being offline"
last_run_lines "finished=${NOW}" status=skipped upgraded= "completed=${NOW}" "skipped_since=${NOW}"
result "${NOW}" offline
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"was skipped: the Mac was offline"* ]]' "offline is named"
result "${NOW}" cancelled
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"was skipped: it was stopped"* ]]' "stopped is named"
result 2026-01-01T04:00:00Z update-interrupted
doctor 501 ""
check '[[ ${RC} == 0 && "${OUTPUT}" == *"was skipped (offline or stopped)"* ]]' "another run's reason is not used"
rm "${D}/state/last-result.json"

# --- The hint names the times that apply -------------------------------------
last_run_lines "finished=$(ago $((3 * DAY)))" status=ok upgraded= "completed=$(ago $((3 * DAY)))"
stale() { printf 'ALLOWED_TAPS="kastruppro/tap"\n%s\n' "$1" >"${D}/brewau.conf"; doctor 501 ""; }
stale 'UPGRADE_HOUR="5"'
check '[[ ${RC} == 1 && "${OUTPUT}" == *"no scheduled run for 3 days (the Mac is off at 05:00?)"* ]]' "UPGRADE_HOUR without UPGRADE_TIMES"
stale 'UPGRADE_TIMES="180 905"'
check '[[ ${RC} == 1 && "${OUTPUT}" == *"(the Mac is off at 03:00, 15:05?)"* && "${OUTPUT}" != *04:00* ]]' "UPGRADE_TIMES when it is set"
stale 'UPGRADE_MODE="interval"'
check '[[ ${RC} == 1 && "${OUTPUT}" == *"no scheduled run for 3 days; run: brewau run"* ]]' "no time in interval mode"

# Exercise the actual generated sudoers through the installed parser without installing it.
sed "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" "${PAYLOAD}/libexec/brewau-setup" >"${WORK}/setup"
BREWAU_SETUP_TEST=1
# shellcheck source=/dev/null
source "${WORK}/setup"
set +e
BREWAU_SUDOERS="${WORK}/generated"
install() { /bin/cp "$7" "$8"; }
write_sudoers >"${WORK}/validation" 2>&1
check '[[ $? == 0 ]]' "installed visudo accepts generated sudoers"
check 'grep -qx "Defaults:${BREWAU_USER} log_allowed" "${BREWAU_SUDOERS}"' "allowed root commands are logged"
check 'grep -qx "${BREWAU_USER} ALL=(root) NOPASSWD: ALL" "${BREWAU_SUDOERS}"' "required root rule remains"

# Existing accounts are repaired without changing passwords or their identity.
dscl() { printf '%s\n' "$*" >>"${WORK}/dscl"; return 0; }
ensure_service_account
ensure_service_account
check '[[ "$(grep -c "UserShell /usr/bin/false$" "${WORK}/dscl")" == 2 ]]' "existing account shell is enforced idempotently"
check '[[ "$(grep -c "IsHidden 1$" "${WORK}/dscl")" == 2 ]]' "existing account stays hidden"
check '! grep -q "Password\|UniqueID" "${WORK}/dscl"' "existing credentials and identity are preserved"
echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} == 0 ]]
