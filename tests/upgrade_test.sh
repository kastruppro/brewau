#!/bin/bash
# Tests for the scheduled upgrade job with a mocked brew.

set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
PAYLOAD="${HERE}/../payload/opt/brewau"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

sed "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" "${PAYLOAD}/libexec/brewau-upgrade" >"${WORK}/brewau-upgrade"
BREWAU_UPGRADE_TEST=1
# shellcheck source=/dev/null
source "${WORK}/brewau-upgrade"

BREWAU_STATE_DIR="${WORK}/state"
LAST_RUN="${BREWAU_STATE_DIR}/last-run"
EXCLUDE_PINS="${BREWAU_STATE_DIR}/exclude-pins"
SELF_UPDATE_DUE="${BREWAU_STATE_DIR}/self-update-due"
CALLS="${WORK}/calls"

# Prints `brew outdated --json=v2` entries for names $2...; names in
# MOCK_OUTDATED_PINNED are pinned.
json_entries() {
  local kind="$1" name sep=""
  shift
  printf '"%s": [' "${kind}"
  for name in "$@"; do
    printf '%s{"name": "%s", "installed_versions": ["1"], "current_version": "2", "pinned": %s, "pinned_version": null}' \
      "${sep}" "${name}" "$(brewau_in_words "${name}" "${MOCK_OUTDATED_PINNED:-}" && echo true || echo false)"
    sep=", "
  done
  printf ']'
}

brewau_stop_requested() { [[ -n "${BREWAU_OPERATION}" && -e "${BREWAU_STATE_DIR}/cancel" ]]; }
# Mocked brew: answers from MOCK_* variables and records every call.
brew_run() {
  echo "$*" >>"${CALLS}"
  case "$*" in
    update) return "${MOCK_UPDATE_RC:-0}" ;;
    cleanup*) return "${MOCK_CLEANUP_RC:-0}" ;;
    "list --formula -1") printf '%s\n' ${MOCK_INSTALLED:-}; return "${MOCK_LIST_RC:-0}" ;;
    "list --pinned --formula") printf '%s\n' ${MOCK_PINNED:-}; return "${MOCK_PINNED_RC:-0}" ;;
    "outdated --json=v2"*)
      [[ "${MOCK_OUTDATED_RC:-0}" -eq 0 ]] || return "${MOCK_OUTDATED_RC}"
      printf '{%s, %s}\n' "$(json_entries formulae ${MOCK_OUTDATED_FORMULAE:-})" "$(json_entries casks ${MOCK_OUTDATED_CASKS:-})"
      ;;
    "info --json=v2 --installed --cask") printf '%s\n' "${MOCK_CATALOG}" ;;
    "upgrade --cask"*)
      if [[ "$*" == "upgrade --cask ${MOCK_CANCEL_CASK:-never}" ]]; then touch "${BREWAU_STATE_DIR}/cancel"; fi
      if [[ "$*" == *"${MOCK_CASK_FAIL:-never}" ]]; then echo "${MOCK_CASK_ERROR:-failure}"; return 1; fi
      ;;
    "upgrade --formula"*) return "${MOCK_UPGRADE_RC:-0}" ;;
  esac
  return 0
}
eval "$(declare -f brewau_protect_installed_apps | sed '1s/brewau_protect_installed_apps/real_protect_installed_apps/')"
eval "$(declare -f brewau_protect_apps | sed '1s/brewau_protect_apps/real_protect_apps/')"
eval "$(declare -f protect_pending | sed '1s/protect_pending/real_protect_pending/; s#/usr/bin/sudo#fixture_sudo#g')"
brewau_protect_installed_apps() {
  echo "protect" >>"${CALLS}"
  if [[ "${MOCK_CANCEL_PROTECT:-0}" == 1 ]]; then
    [[ -z "${BREWAU_OPERATION}" ]] || return 1
    touch "${BREWAU_STATE_DIR}/cancel"
    echo "protection finished" >>"${CALLS}"
  fi
  local token
  if [[ -n "${MOCK_POST_PROTECT_REPORT:-}" && "$(grep -c '^protect$' "${CALLS}")" -gt 1 ]]; then
    printf '%s\n' "${MOCK_POST_PROTECT_REPORT}"
    return 1
  fi
  if [[ -n "${MOCK_PROTECT_REPORT:-}" ]]; then printf '%s\n' "${MOCK_PROTECT_REPORT}"; return 1; fi
  for token in ${MOCK_UNPROTECTED:-}; do
    printf '%s\t%s\t%s\tunpin\n' "${token}" "${MOCK_PROTECT_REASON:-protect-failed}" "${BREWAU_APPDIR}/Paseo.app"
  done
  return "${MOCK_PROTECT_RC:-0}"
}
# Exercise the production network classification without network access.
eval "$(declare -f clean_tmp | sed 's/clean_tmp/real_clean_tmp/')"
eval "$(declare -f network_available | sed 's/network_available/real_network_available/; s#/usr/bin/curl#mock_curl#')"
mock_curl() { return "${MOCK_CURL_RC}"; }
clean_tmp() { :; }
network_available() { [[ "${MOCK_OFFLINE:-0}" == 0 ]]; }
# Mocked root brew and launchd: tailscale's and db's system daemons are loaded.
brewau_exec_brew_as_root() {
  local name="$2"
  [[ "$1" == restart && "$#" == 5 ]] || return 1
  shift 2
  echo "root $*" >>"${CALLS}"
  echo "release ${name}" >>"${CALLS}"
  [[ "$*" != *"${MOCK_RESTART_FAILS:-none}"* ]]
}
launchctl() { [[ "$*" == "print system/homebrew.mxcl.tailscale" || "$*" == "print system/homebrew.mxcl.db" ]]; }

# scenario <name>: resets state; set MOCK_* and config before calling run.
scenario() {
  NAME="$1"
  [[ "${BREWAU_STATE_DIR}" == "${WORK}/state" ]] || { echo "unsafe fixture state directory" >&2; exit 1; }
  rm -rf "${BREWAU_STATE_DIR}" "${CALLS}"
  mkdir -p "${BREWAU_STATE_DIR}"
  touch "${CALLS}"
  unset MOCK_POST_PROTECT_REPORT MOCK_PROTECT_REPORT MOCK_INSTALLED MOCK_PINNED MOCK_LIST_RC MOCK_PINNED_RC MOCK_OUTDATED_FORMULAE \
    MOCK_OUTDATED_CASKS MOCK_OUTDATED_RC MOCK_OUTDATED_PINNED MOCK_UPGRADE_RC MOCK_RESTART_FAILS \
    MOCK_CATALOG MOCK_CATALOG MOCK_PROTECT_REASON MOCK_UNPROTECTED MOCK_PROTECT_RC MOCK_OFFLINE MOCK_CASK_ERROR MOCK_CASK_FAIL MOCK_UPDATE_RC MOCK_CLEANUP_RC
  MOCK_CATALOG='{"casks": []}'
  UPGRADE_EXCLUDE=""
  UPGRADE_GREEDY="0"
}
run() {
  OUTPUT="$(run_upgrade 2>&1)"
  RC=$?
  STATUS="$(sed -n 's/^status=//p' "${LAST_RUN}" 2>/dev/null)"
}
check() {
  if eval "$1"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL [${NAME}]: $2"
  fi
}
called() { grep -qx "$1" "${CALLS}"; }

scenario "outdated fails"
MOCK_OUTDATED_RC=1
run
check '[[ ${RC} -ne 0 ]]' "job exits non-zero"
check '[[ "${STATUS}" == "outdated-failed" ]]' "status is outdated-failed (got ${STATUS})"
check '[[ "${OUTPUT}" != *"everything is up to date"* ]]' "does not claim everything is up to date"
check '! grep -q "^upgrade" "${CALLS}"' "upgrades nothing"

scenario "all good"
MOCK_OUTDATED_FORMULAE="wget"
MOCK_OUTDATED_CASKS="firefox"
run
check '[[ ${RC} -eq 0 && "${STATUS}" == "ok" ]]' "status ok"
check 'called "upgrade --formula wget"' "upgrades outdated formulae"
check 'called "upgrade --cask firefox"' "upgrades outdated casks"
check '[[ "$(grep -c "^protect$" "${CALLS}")" -eq 2 ]]' "protects apps before and after the cask upgrade"

scenario "apps are protected even when no cask is outdated"
run
check '[[ "$(grep -c "^protect$" "${CALLS}")" -eq 1 ]]' "protects apps every run"

scenario "a cask whose app could not be protected"
MOCK_OUTDATED_CASKS="firefox slack"
MOCK_UNPROTECTED="slack"
MOCK_PROTECT_RC=1
run
check 'called "upgrade --cask firefox"' "the others are upgraded"
check '[[ ${RC} -ne 0 && "${STATUS}" == "protect-failed" ]]' "status is protect-failed (got ${STATUS})"

scenario "casks cannot be listed for protection"
MOCK_OUTDATED_FORMULAE="wget"
MOCK_OUTDATED_CASKS="firefox"
MOCK_PROTECT_RC=2
run
check '! grep -q "^upgrade --cask" "${CALLS}"' "no cask is upgraded"
check 'called "upgrade --formula wget"' "formulae still are"

scenario "pinned packages are left to Homebrew"
MOCK_OUTDATED_FORMULAE="wget acme/tools/thing"
MOCK_OUTDATED_CASKS="firefox slack"
MOCK_OUTDATED_PINNED="acme/tools/thing slack"
run
check 'called "upgrade --formula wget"' "upgrades unpinned formulae only"
check 'called "upgrade --cask firefox"' "upgrades unpinned casks only"
check '[[ ${RC} -eq 0 && "${STATUS}" == "ok" ]]' "a pin does not fail the run (got ${STATUS})"

scenario "tap formulae match UPGRADE_EXCLUDE by name"
UPGRADE_EXCLUDE="thing acme/tools/other"
MOCK_INSTALLED="thing other wget"
MOCK_OUTDATED_FORMULAE="acme/tools/thing acme/tools/other wget"
run
check 'called "pin thing" && called "pin other"' "pins both, with or without the tap"
check 'called "upgrade --formula wget"' "upgrades only the rest"
check '[[ "$(cat "${EXCLUDE_PINS}")" == "thing other" ]]' "owns the pins by plain name"

scenario "upgraded system services are restarted"
ALLOWED_SERVICES="tailscale redis"
MOCK_OUTDATED_FORMULAE="tailscale redis wget"
run
check 'called "root services restart tailscale"' "restarts a loaded system service after its upgrade"
check '! called "root services restart redis"' "leaves allowed services that are not loaded alone"
check '! grep -q "root services restart wget" "${CALLS}"' "never touches services outside ALLOWED_SERVICES"
check 'called "release tailscale"' "hands the keg back to _brewau"
check '[[ "${STATUS}" == "ok" ]]' "status ok (got ${STATUS})"

scenario "a tap formula's system service is restarted"
ALLOWED_SERVICES="db"
MOCK_OUTDATED_FORMULAE="acme/tools/db"
run
check 'called "root services restart db"' "restarts it by its plain name"

scenario "a failed restart fails the run"
ALLOWED_SERVICES="tailscale"
MOCK_OUTDATED_FORMULAE="tailscale"
MOCK_RESTART_FAILS="tailscale"
run
check '[[ ${RC} -ne 0 && "${STATUS}" == "restart-failed" ]]' "status is restart-failed (got ${STATUS})"
ALLOWED_SERVICES=""

scenario "lost pin is restored"
UPGRADE_EXCLUDE="node"
MOCK_INSTALLED="node wget"
echo "node" >"${EXCLUDE_PINS}"
run
check 'called "pin node"' "re-pins a formula whose pin disappeared"
check '[[ "$(cat "${EXCLUDE_PINS}")" == "node" ]]' "keeps owning the pin"

scenario "excluded formula is pinned and skipped"
UPGRADE_EXCLUDE="node"
MOCK_INSTALLED="node wget"
MOCK_OUTDATED_FORMULAE="node wget"
run
check 'called "pin node"' "pins the excluded formula"
check 'called "upgrade --formula wget"' "upgrades the rest"
check '! grep -q "upgrade --formula.*node" "${CALLS}"' "does not upgrade the excluded formula"

scenario "own pin is removed when no longer excluded"
MOCK_INSTALLED="node"
MOCK_PINNED="node"
echo "node" >"${EXCLUDE_PINS}"
run
check 'called "unpin node"' "unpins its own pin"
check '[[ -z "$(cat "${EXCLUDE_PINS}")" ]]' "forgets the pin"

scenario "a user's pin is left alone"
UPGRADE_EXCLUDE="python"
MOCK_INSTALLED="python"
MOCK_PINNED="python"
run
check '! called "pin python" && ! called "unpin python"' "neither pins nor unpins"
check '[[ -z "$(cat "${EXCLUDE_PINS}")" ]]' "does not take over the pin"
UPGRADE_EXCLUDE=""
run
check '! called "unpin python"' "does not unpin it after removal from UPGRADE_EXCLUDE"

scenario "pins cannot be verified"
UPGRADE_EXCLUDE="node"
MOCK_INSTALLED="node"
MOCK_PINNED_RC=1
MOCK_OUTDATED_FORMULAE="node"
run
check '[[ "${STATUS}" == "pin-failed" ]]' "status is pin-failed (got ${STATUS})"
check '! grep -q "^upgrade --formula" "${CALLS}"' "skips formula upgrades rather than risk excluded ones"
check '[[ "$(sed -n "s/^upgraded=//p" "${LAST_RUN}")" == "" ]]' "records nothing as upgraded"

scenario "upgrade continues after an update timeout"
MOCK_UPDATE_RC=124
MOCK_OUTDATED_FORMULAE=wget
run
check '[[ ${RC} -eq 0 && "${STATUS}" == "ok" ]]' "timeout is nonfatal"
check '[[ "${OUTPUT}" == *"[upgrade] brew update timed out; continuing with the current tap data"* ]]' "logs the timeout"
check 'called "upgrade --formula wget"' "upgrades with the current tap data"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "leaves the error list empty"

scenario "scan continues after an update timeout"
MOCK_UPDATE_RC=124
UPDATE_HOMEBREW=1
SCAN_OUTPUT="$(run_scan 2>&1)"
check '[[ $? -eq 0 ]]' "timeout is nonfatal for a scan"
check '[[ "${SCAN_OUTPUT}" == *"[scan] brew update timed out; continuing with the current tap data"* ]]' "logs the scan timeout"
check '[[ -s "${BREWAU_STATE_DIR}/updates.json" ]]' "publishes the snapshot using the current tap data"

scenario "forced update with Git locks"
locked_prefix="${WORK}/locked-prefix"
locked_git="${locked_prefix}/Library/Taps/owner/homebrew-test/.git"
ref_lock="${locked_git}/refs/remotes/origin/objects/feature.lock"
mkdir -p "${ref_lock%/*}" "${locked_git}/objects"
touch "${ref_lock}" "${locked_git}/objects/ignored.lock"
MOCK_UPDATE_RC=125
MOCK_OUTDATED_FORMULAE=wget
HOMEBREW_PREFIX_PATH="${locked_prefix}" run
check '[[ ${RC} == 0 && "${STATUS}" == skipped ]]' "interrupted update is nonfatal"
check '! called "upgrade --formula wget"' "a ref lock under a directory named objects prevents upgrading"
check '[[ "$(plutil -extract reason raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == update-interrupted ]]' "records the interrupt without an error"
HOMEBREW_PREFIX_PATH="${locked_prefix}" run_scan >/dev/null 2>&1
check '[[ $? == 0 && "$(plutil -extract reason raw -o - "${BREWAU_STATE_DIR}/last-scan-result.json")" == update-interrupted ]]' "scans also skip the interrupted refresh"
rm "${ref_lock}"
HOMEBREW_PREFIX_PATH="${locked_prefix}" run
check '[[ ${RC} == 0 && "${STATUS}" == ok ]] && called "upgrade --formula wget"' "the object store is ignored after the ref lock is removed"

scenario "scan does not install"
MOCK_OUTDATED_CASKS="postman"
UPDATE_HOMEBREW=1
SCAN_OUTPUT="$(run_scan 2>&1)"
check '[[ $? -eq 0 ]]' "scan succeeds"
check '[[ "${SCAN_OUTPUT}" == *"[scan] done (ok)"* ]]' "scan records its job and result"
check 'called "update"' "refreshes Homebrew"
check '! grep -q "^upgrade" "${CALLS}"' "installs nothing"
check '[[ -s "${BREWAU_STATE_DIR}/updates.json" && -s "${BREWAU_STATE_DIR}/catalog.json" ]]' "publishes both snapshots"
cp "${BREWAU_STATE_DIR}/updates.json" "${WORK}/last-good.json"
MOCK_OUTDATED_RC=1
run_scan >/dev/null 2>&1
check '[[ $? -ne 0 ]]' "failed scan is reported"
check 'cmp -s "${WORK}/last-good.json" "${BREWAU_STATE_DIR}/updates.json"' "failed scan preserves last good snapshot"

scenario "scan without Homebrew refresh"
UPDATE_HOMEBREW=0
run_scan >/dev/null 2>&1
check '! called "update"' "optional Homebrew refresh is respected"

scenario "scan uses the package version for brewau"
BREWAU_ROOT="${WORK}/self-cask-root"
mkdir -p "${BREWAU_ROOT}/share"
printf '2\n' >"${BREWAU_ROOT}/share/VERSION"
MOCK_OUTDATED_CASKS="brewau vendor/tap/brewau postman"
MOCK_CATALOG='{"casks":[{"token":"brewau","full_token":"kastruppro/tap/brewau","version":"2","installed":"1"}]}'
UPDATE_HOMEBREW=0
run_scan >/dev/null 2>&1
snapshot="${BREWAU_STATE_DIR}/updates.json"
check '[[ "$(plutil -extract casks raw -o - "${snapshot}")" == 3 ]]' "unfinished package setup keeps its cask visible"
cp "${BREWAU_ROOT}/share/VERSION" "${BREWAU_ROOT}/share/VERSION.complete"
run_scan >/dev/null 2>&1
check '[[ "$(plutil -extract casks raw -o - "${snapshot}")" == 2 &&
  "$(plutil -extract casks.0.name raw -o - "${snapshot}")" == vendor/tap/brewau ]]' \
  "a stale own cask is hidden, while a different tap and other updates remain visible"
MOCK_OUTDATED_CASKS="kastruppro/tap/brewau"
printf '1\n' >"${BREWAU_ROOT}/share/VERSION"
run_scan >/dev/null 2>&1
check '[[ "$(plutil -extract casks.0.name raw -o - "${snapshot}")" == kastruppro/tap/brewau ]]' \
  "a newer release remains visible"

scenario "brewau itself is left to the self-update job"
MOCK_OUTDATED_CASKS="firefox kastruppro/tap/brewau"
run
check 'called "upgrade --cask firefox"' "other casks are upgraded"
check '! grep -q "brewau" "${CALLS}"' "brewau is not upgraded by this job"
check '[[ -e "${BREWAU_STATE_DIR}/self-update-due" ]]' "and asks for a self-update after the run"

scenario "stop requested during protection"
MOCK_OUTDATED_CASKS="firefox"
MOCK_CANCEL_PROTECT=1 BREWAU_OPERATION=fixture run
check '[[ ${RC} == 0 && "${STATUS}" == skipped ]] && called "protection finished"' "protection finishes before cancellation"
check '! called "upgrade --cask firefox"' "cancel stops before touching casks"
check '[[ "$(plutil -extract reason raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == cancelled ]]' "records a cooperative stop"

scenario "stop requested between casks"
MOCK_OUTDATED_CASKS="firefox postman"
MOCK_CANCEL_CASK=firefox BREWAU_OPERATION=fixture run
check '[[ ${RC} == 0 && "${STATUS}" == skipped ]] && called "upgrade --cask firefox"' "finishes the current upgrade"
check '! called "upgrade --cask postman" && [[ "$(grep -c "^protect$" "${CALLS}")" == 2 ]]' "skips the next cask and completes post-upgrade protection"
check '[[ "$(plutil -extract upgraded.0.name raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == firefox ]]' "keeps successful work in the result"

scenario "one cask fails but the other succeeds"
MOCK_OUTDATED_CASKS="parallels firefox"
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="Cannot change ownership because your terminal does not have App Management permissions."
run
check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "new block is not a job failure"
check '[[ "${OUTPUT}" == *"Homebrew upgrade blocked by macOS App Management"* ]]' "cask block identifies the failed Homebrew upgrade"
check '[[ "$(sed -n "s/^upgraded=//p" "${LAST_RUN}")" == firefox ]]' "only successful cask is upgraded"
check '[[ "$(plutil -extract blocked.0.name raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == parallels ]]' "JSON attributes block to cask"
: >"${CALLS}"
run
check '! called "upgrade --cask parallels"' "same blocked version is skipped"
check 'called "upgrade --cask firefox"' "other casks continue"
check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "existing block is not another failure"
touch "${BREWAU_STATE_DIR}/clear-blocked"
run
check 'called "upgrade --cask parallels"' "explicit clear retries the cask"

for target in /Applications/Paseo.app "${WORK}/Custom Apps/Paseo.app"; do
  scenario "artifact EPERM at ${target}"
  BREWAU_APPDIR="${target%/*}"
  BREWAU_TMP="${WORK}/tmp"
  mkdir -p "${BREWAU_TMP}"
  MOCK_CATALOG="{\"casks\":[{\"token\":\"paseo\",\"version\":\"2\",\"installed\":\"1\",\"artifacts\":[{\"app\":[\"Paseo.app\"],\"target\":\"${target}\"}]}]}"
  MOCK_OUTDATED_CASKS=paseo
  MOCK_CASK_FAIL=paseo
  for MOCK_CASK_ERROR in \
    "cp: /opt/homebrew/Caskroom/paseo/2/Paseo.app/file: could not copy extended attributes to ${target}/file: Operation not permitted" \
    "cp: utimensat: ${target}/Contents: Operation not permitted" \
    "cp: \"${target}/Contents\": Operation not permitted" \
    "mv: rename ${target} to ${BREWAU_STAGING_DIR}/old: Operation not permitted"; do
    rm -f "${BREWAU_STATE_DIR}/blocked-casks.json"
    run
    check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "artifact EPERM is a block"
    check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "artifact block has no job errors"
  done
  for MOCK_CASK_ERROR in \
    'cp: /tmp/download: Operation not permitted' \
    'cp: /Applications/Other.app/file: Operation not permitted' \
    "cp: ${target}.backup/file: Operation not permitted" \
    "cp: /tmp/nested${target}/file: Operation not permitted" \
    "cp: /tmp/nested${target}/file: could not copy extended attributes to ${target}.backup/file: Operation not permitted" \
    "cp: ${target}/file: Permission denied" \
    "Error: script at ${target}/script: Operation not permitted" \
    "cp: ${target}/file: could not copy ACL: Bad file descriptor"; do
    rm -f "${BREWAU_STATE_DIR}/blocked-casks.json"
    run
    check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "unrelated or non-EPERM error stays a real failure"
    check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "unrelated failure is not blocked"
  done
done
BREWAU_APPDIR=/Applications

for error in \
  $'cp: /Applications/Paseo.app/file: Operation not permitted\nWarning: Rolling back the failed upgrade of paseo also failed: RuntimeError: restore failed' \
  $'App Management permissions\nWarning: Rolling back the failed upgrade of paseo also failed: restore failed' \
  $'cp: /Applications/Paseo.app/file: Operation not permitted\ncp: /private/tmp/unrelated: Input/output error' \
  $'App Management permissions\ncp: /private/tmp/unrelated: Input/output error' \
  'cp: /Applications/Paseo.app/Contents/data: could not copy extended attributes to /private/tmp/backup/data: Operation not permitted' \
  'mv: rename /Applications/Paseo.app to /private/tmp/backup: Operation not permitted'; do
  scenario "independent failure is not hidden by EPERM"
  MOCK_CATALOG='{"casks":[{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"/Applications/Paseo.app"}]}]}'
  MOCK_OUTDATED_CASKS=paseo
  MOCK_CASK_FAIL=paseo
  MOCK_CASK_ERROR="${error}"
  run
  check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "mixed diagnostics or unrelated destination stay failures"
  check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "failure does not persist a block"
done

for independent in \
  'rm: /private/tmp/unrelated: Operation not permitted' \
  'rm: /private/tmp/unrelated: Permission denied' \
  'mkdir: /private/tmp/unrelated: Permission denied' \
  'rmdir: /private/tmp/unrelated: Permission denied' \
  "xattr: [Errno 1] Operation not permitted: '/private/tmp/unrelated'" \
  'unknown-tool: independent failure'; do
  for signal in 'cp: /Applications/Paseo.app/file: Operation not permitted' 'App Management permissions'; do
    scenario "independent utility diagnostics remain failures"
    MOCK_CATALOG='{"casks":[{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"/Applications/Paseo.app"}]}]}'
    MOCK_OUTDATED_CASKS=paseo
    MOCK_CASK_FAIL=paseo
    MOCK_CASK_ERROR="${signal}"$'\n'"${independent}"
    run
    check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "explicit or artifact EPERM does not hide utility diagnostics"
    check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "independent error never creates a block"
  done
done
for command in '/usr/bin/sudo -E -- /bin/cp source /Applications/Paseo.app' '/bin/cp source "/Applications/Paseo.app"' '/bin/rm /private/tmp/unrelated' '/bin/bash script.sh' '/bin/cp /private/tmp/a /private/tmp/b'; do
  scenario "failed-command wrapper must describe the artifact operation"
  MOCK_CATALOG='{"casks":[{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"/Applications/Paseo.app"}]}]}'
  MOCK_OUTDATED_CASKS=paseo
  MOCK_CASK_FAIL=paseo
  MOCK_CASK_ERROR="Error: paseo: Failure while executing; \`${command}\` exited with 1. Here's the output:"$'\ncp: /Applications/Paseo.app/file: Operation not permitted'
  run
  if [[ "${command}" == *'/bin/cp source '* ]]; then
    check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "matching native cp wrapper permits the artifact block"
  else
    check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "unrelated failed wrapper remains a failure"
  fi
done
for target in '/Applications/Parallels Desktop.app' "/Applications/Owner's App.app" '/Applications/Tool "Beta".app' '/Applications/Tool (Beta).app' '/Applications/Æble Ø.app' '/Applications/Tool\Data.app' '/Applications/Tool`data`.app'; do
  scenario "Ruby Shellwords wrapper for ${target}"
  MOCK_CATALOG='{"casks":[{"token":"paseo","artifacts":[{"app":["Source.app"],"target":""}]}]}'
  MOCK_CATALOG="$(plutil -replace casks.0.artifacts.0.target -string "${target}" -o - - <<<"${MOCK_CATALOG}")"
  MOCK_OUTDATED_CASKS=paseo
  MOCK_CASK_FAIL=paseo
  command="$(/usr/bin/ruby -rshellwords -e 'puts ARGV.shelljoin' -- /usr/bin/sudo -E -- /bin/cp -pR source "${target}")"
  check 'shellwords_has_app "${command}" "${target}"' "real Ruby shelljoin preserves app argument exactly"
  MOCK_CASK_ERROR="Error: paseo: Failure while executing; \`${command}\` exited with 1. Here's the output:"$'\n'"cp: source: could not copy extended attributes to ${target}/file: Operation not permitted"
  run
  check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "Homebrew shelljoin wrapper yields app-management"
  command="$(/usr/bin/ruby -rshellwords -e 'puts ARGV.shelljoin' -- /bin/cp source "${target}.backup")"
  check '! shellwords_has_app "${command}" "${target}"' "escaped backup path is not the app argument"
  MOCK_CASK_ERROR="Error: paseo: Failure while executing; \`${command}\` exited with 1. Here's the output:"$'\n'"cp: ${target}/file: Operation not permitted"
  rm -f "${BREWAU_STATE_DIR}/blocked-casks.json"
  run
  check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "wrapper boundary mismatch stays a real failure"
done
scenario "Shellwords data is never evaluated or joined across arguments"
command="$(/usr/bin/ruby -rshellwords -e 'puts ARGV.shelljoin' -- /bin/cp source '/Applications/Parallels' 'Desktop.app')"
check '! shellwords_has_app "${command}" "/Applications/Parallels Desktop.app"' "distinct arguments cannot form one app path"
command="$(/usr/bin/ruby -rshellwords -e 'puts ARGV.shelljoin' -- /bin/cp "\$(touch ${WORK}/must-not-exist)" '/Applications/Parallels Desktop.app')"
check 'shellwords_has_app "${command}" "/Applications/Parallels Desktop.app" && [[ ! -e "${WORK}/must-not-exist" ]]' "command-substitution text remains inert data"
check '! shellwords_has_app "/bin/cp source \"/Applications/Parallels Desktop.app" "/Applications/Parallels Desktop.app"' "unterminated quote cannot establish a target"

scenario "every failed wrapper must be explained"
MOCK_CATALOG='{"casks":[{"token":"paseo","artifacts":[{"app":["Paseo.app"],"target":"/Applications/Paseo.app"}]}]}'
MOCK_OUTDATED_CASKS=paseo
MOCK_CASK_FAIL=paseo
MOCK_CASK_ERROR=$'Error: Failure while executing; `/bin/rm /private/tmp/unrelated` exited with 1.\nError: Failure while executing; `/bin/cp source /Applications/Paseo.app` exited with 1.\ncp: /Applications/Paseo.app/file: Operation not permitted'
run
check '[[ ${RC} != 0 && "${STATUS}" == upgrade-failed ]]' "later matching wrapper cannot hide an earlier independent command failure"

for token in tool+ tool.; do
  scenario "mixed report matches punctuation literally"
  MOCK_OUTDATED_CASKS="${token}"
  MOCK_PROTECT_REPORT="${token}"$'\tapp-management\t/Applications/A.app\tunpin\n'"${token}"$'\tprotect-failed\t/Applications/B.app\tlock'
  run
  check '[[ ${RC} != 0 && "${STATUS}" == protect-failed ]]' "literal punctuation token retains its independent protection failure"
  check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "same-token mixed failure is never blocked"
done
scenario "dot token does not match a different token"
MOCK_OUTDATED_CASKS='tool. toolx'
MOCK_PROTECT_REPORT=$'tool.\tapp-management\t/Applications/A.app\tunpin\ntoolx\tprotect-failed\t/Applications/B.app\tlock'
run
check '[[ "$(plutil -extract unprotected.0.name raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == tool. ]]' "dot token retains pending protection beside another token failure"
check '[[ ${RC} != 0 && "${STATUS}" == protect-failed ]]' "other token independent failure is retained"

scenario "pre-upgrade EPERM defers a cask and keeps a single pending item"
MOCK_OUTDATED_CASKS='paseo firefox'
MOCK_PROTECT_REPORT=$'paseo\tapp-management\t/Applications/Paseo.app\tlock'
MOCK_CATALOG='{"casks":[{"token":"paseo","version":"2","installed":"1","artifacts":[]}]}'
PENDING="${BREWAU_STATE_DIR}/pending-protection.json"
RESULT_FILE="${BREWAU_STATE_DIR}/last-result.json"
LEGACY_BLOCK='{"name":"paseo","kind":"cask","version":"2","reason":"app-management","installed":"[\"1\"]","protection":"/Applications/Paseo.app\tpin"}'
printf '{"blocked":[%s],"failed":[]}\n' "${LEGACY_BLOCK}" >"${BREWAU_STATE_DIR}/blocked-casks.json"
run
check '[[ ${RC} == 0 && "${STATUS}" == ok && "$(plutil -extract reason raw -o - "${RESULT_FILE}")" == unprotected ]]' "deferral is not a job failure"
check '! called "upgrade --cask paseo" && called "upgrade --cask firefox"' "only the cask awaiting protection is deferred"
check '[[ "$(plutil -extract unprotected.0.deferred raw -o - "${RESULT_FILE}")" == true &&
  "$(plutil -extract unprotected.0.protection raw -o - "${RESULT_FILE}")" == "$(printf "/Applications/Paseo.app\tlock")" ]]' "result records the deferred lock"
check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/blocked-casks.json")" == 0 ]]' "legacy protection-only block is reevaluated and becomes pending, not a standing block"
check '[[ "$(plutil -extract items.0.version raw -o - "${PENDING}")" == 2 &&
  "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == lock &&
  "$(stat -f %Lp "${PENDING}")" == 644 ]]' "pending state matches the deferred target version and keeps state file permissions"
plutil -replace items.0.since -string 2026-11-25T09:00:00Z "${PENDING}"
touch "${BREWAU_STATE_DIR}/clear-blocked"
run
check '[[ "$(plutil -extract items raw -o - "${PENDING}")" == 1 &&
  "$(plutil -extract items.0.since raw -o - "${PENDING}")" == 2026-11-25T09:00:00Z ]]' "clear-blocked preserves the pending operation and repeat failures keep its first timestamp"
MOCK_PROTECT_REPORT=''
run
check 'called "upgrade --cask paseo" && [[ "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]]' "the next run upgrades after rechecking protection"

scenario "legacy Paseo pin block at the installed version"
MOCK_CATALOG='{"casks":[{"token":"paseo","version":"0.17.4","installed":"0.17.4","artifacts":[]}]}'
MOCK_PROTECT_REPORT=$'paseo\tapp-management\t/Applications/Paseo.app\tunpin'
printf '%s\n' '{"blocked":[{"reason":"app-management","kind":"cask","protection":"/Applications/Paseo.app\tpin","version":"0.17.4","installed":"[\"0.17.4\"]","name":"paseo"}]}' \
  >"${BREWAU_STATE_DIR}/blocked-casks.json"
run
check '[[ ${RC} == 0 && "${STATUS}" == ok && "$(plutil -extract reason raw -o - "${RESULT_FILE}")" == unprotected &&
  "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/blocked-casks.json")" == 0 ]]' "drops the legacy block when no upgrade is available"
check 'called protect && ! called "upgrade --cask paseo" &&
  [[ "$(plutil -extract items.0.version raw -o - "${PENDING}")" == 0.17.4 &&
    "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == unpin ]]' "attempts unpinning and queues the refused operation"

scenario "legacy Homebrew refusal outranks pending protection"
MOCK_OUTDATED_CASKS=paseo
printf '{"blocked":[%s],"failed":[{"name":"paseo","version":"2","reason":"app-management"}]}\n' \
  "${LEGACY_BLOCK}" >"${BREWAU_STATE_DIR}/blocked-casks.json"
MOCK_CASK_FAIL=never
MOCK_UNPROTECTED=paseo
MOCK_PROTECT_RC=1
MOCK_PROTECT_REASON="app-management"
run
check '[[ "${STATUS}" == blocked && "$(plutil -extract unprotected.0.name raw -o - "${RESULT_FILE}")" == paseo ]] &&
  ! called "upgrade --cask paseo"' "explicit legacy Homebrew refusal is preserved alongside pending protection"
MOCK_PROTECT_REPORT=$'paseo\tprotect-failed\t/Applications/Paseo.app\tlock'
run
check '[[ ${RC} != 0 && "${STATUS}" == protect-failed ]]' "new trust failure stays visible beside saved brew block"

scenario "mixed protection causes for one cask stay a real failure"
MOCK_OUTDATED_CASKS=paseo
MOCK_PROTECT_REPORT=$'paseo\tapp-management\npaseo\tprotect-failed'
run
check '[[ ${RC} != 0 && "${STATUS}" == protect-failed ]]' "ordinary protection error wins over EPERM for another app"
check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "mixed failure is not hidden by a future block"

scenario "post-upgrade protection EPERM uses the installed version"
MOCK_OUTDATED_CASKS=paseo
MOCK_POST_PROTECT_REPORT=$'paseo\tapp-management\t/Applications/Paseo.app\tlock'
MOCK_CATALOG='{"casks":[{"token":"paseo","version":"2","installed":"2","artifacts":[]}]}'
run
check 'called "upgrade --cask paseo" && [[ ${RC} == 0 && "${STATUS}" == ok &&
  "$(plutil -extract reason raw -o - "${RESULT_FILE}")" == unprotected ]]' "post-upgrade EPERM retains the successful upgrade"
check '[[ "$(plutil -extract unprotected.0.installed raw -o - "${RESULT_FILE}")" == "[\"2\"]" &&
  "$(plutil -extract unprotected.0.deferred raw -o - "${RESULT_FILE}")" == false &&
  "$(plutil -extract items.0.version raw -o - "${PENDING}")" == 2 ]]' "pending protection records the upgraded installation"

scenario "qualified cask protection defers the matching token"
MOCK_OUTDATED_CASKS=vendor/tap/paseo
MOCK_UNPROTECTED=paseo
MOCK_PROTECT_RC=1
MOCK_PROTECT_REASON="app-management"
run
check '! called "upgrade --cask vendor/tap/paseo" && [[ "${STATUS}" == ok &&
  "$(plutil -extract unprotected.0.version raw -o - "${RESULT_FILE}")" == 2 ]]' "qualified name supplies the target version and defers the upgrade"

scenario "up-to-date installed app is queued"
MOCK_CATALOG='{"casks":[{"token":"paseo","version":"1","installed":"1","artifacts":[]}]}'
MOCK_UNPROTECTED=paseo
MOCK_PROTECT_RC=1
MOCK_PROTECT_REASON="app-management"
run
check '[[ ${RC} == 0 && "${STATUS}" == ok &&
  "$(plutil -extract items.0.token raw -o - "${PENDING}")" == paseo ]]' "installed metadata supplies protection for a cask with no update"

scenario "offline skips upgrade"
MOCK_OFFLINE=1
run
check '[[ ${RC} == 0 && "${STATUS}" == skipped ]]' "offline is not a failure"
check '! called update' "does not call brew update offline"
check '[[ "$(plutil -extract reason raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == offline ]]' "offline reason is machine readable"

scenario "curl network classification"
for MOCK_CURL_RC in 6 7 28; do
  check '! real_network_available' "curl ${MOCK_CURL_RC} means offline"
done
for MOCK_CURL_RC in 0 22 60; do
  check 'real_network_available' "curl ${MOCK_CURL_RC} is not offline"
done

scenario "new cask version clears old block"
MOCK_OUTDATED_CASKS="parallels"
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="App Management permissions"
run
plutil -replace blocked.0.version -string old "${BREWAU_STATE_DIR}/blocked-casks.json"
: >"${CALLS}"
run
check 'called "upgrade --cask parallels"' "a newer version is tried"

scenario "manual upgrade clears old block"
MOCK_OUTDATED_CASKS="parallels"
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="App Management permissions"
run
MOCK_OUTDATED_CASKS=""
run
check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/blocked-casks.json")" == 0 ]]' "no longer outdated drops block"

scenario "offline scan reports a skip without erasing the last upgrade"
MOCK_OFFLINE=1
UPDATE_HOMEBREW=1
echo previous >"${LAST_RUN}"
run_scan >/dev/null 2>&1
check '[[ $? == 0 ]]' "offline scan succeeds"
check '[[ "$(cat "${LAST_RUN}")" == previous ]]' "scan preserves last upgrade state"
check '[[ "$(plutil -extract reason raw -o - "${BREWAU_STATE_DIR}/last-scan-result.json")" == offline ]]' "scan records offline reason"
check '! called update' "offline scan does not update"

scenario "ordinary cask failure is not blocked"
MOCK_OUTDATED_CASKS="firefox"
MOCK_CASK_FAIL=firefox
MOCK_CASK_ERROR="download failed"
run
check '[[ "$(plutil -extract failed.0.reason raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == brew-error ]]' "ordinary failure retains brew-error"
check '[[ "$(plutil -extract blocked raw -o - "${BREWAU_STATE_DIR}/blocked-casks.json")" == 0 ]]' "ordinary error is retried next time"

scenario "block survives protection failure and recovery"
MOCK_OUTDATED_CASKS="parallels"
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="App Management permissions"
run
MOCK_PROTECT_RC=1
MOCK_UNPROTECTED=parallels
: >"${CALLS}"
run
check '[[ "${STATUS}" == protect-failed ]]' "standing block does not hide a new protection failure"
check '[[ "$(plutil -extract blocked.0.name raw -o - "${BREWAU_STATE_DIR}/blocked-casks.json")" == parallels ]]' "protection failure retains block"
MOCK_PROTECT_RC=0
MOCK_UNPROTECTED=""
: >"${CALLS}"
run
check '! called "upgrade --cask parallels"' "recovered protection does not retry blocked version"
check '[[ "${STATUS}" == blocked ]]' "recovered protection reports existing block"

for clear in no yes; do
  scenario "malformed block file, clear=${clear}"
  echo '{broken' >"${BREWAU_STATE_DIR}/blocked-casks.json"
  [[ "${clear}" == yes ]] && touch "${BREWAU_STATE_DIR}/clear-blocked"
  run
  check '[[ ${RC} == 0 && "${STATUS}" == ok ]]' "malformed block state does not stop upgrade"
  check '[[ ! -e "${BREWAU_STATE_DIR}/clear-blocked" ]]' "clear request is consumed"
  if [[ "${clear}" == no ]]; then
    check '[[ "${OUTPUT}" == *"invalid blocked-casks.json; resetting blocked casks"* ]]' "corruption is logged"
  fi
  echo '{broken' >"${BREWAU_STATE_DIR}/blocked-casks.json"
  [[ "${clear}" == yes ]] && touch "${BREWAU_STATE_DIR}/clear-blocked"
  UPDATE_HOMEBREW=0
  run_scan >/dev/null 2>&1
  check '[[ $? == 0 ]]' "malformed block state does not stop scan"
done

scenario "multiline brew output is tagged"
MOCK_OUTDATED_CASKS="firefox"
MOCK_CASK_FAIL=firefox
MOCK_CASK_ERROR=$'first line\n2026-01-01T00:00:00+0000 [scan] fake result\nlast line'
run
check '[[ "$(printf "%s\n" "${OUTPUT}" | grep -Ec "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+[+-][0-9]{4} \\[upgrade\\] brew: ")" == 3 ]]' "all brew output lines get timestamps and job tags"
check '! printf "%s\n" "${OUTPUT}" | grep -q "^2026-01-01T00:00:00+0000 \\[scan\\]"' "brew output cannot impersonate a job line"

scenario "restart failure and a newly discovered block"
ALLOWED_SERVICES=tailscale
MOCK_OUTDATED_FORMULAE=tailscale
MOCK_RESTART_FAILS=tailscale
MOCK_OUTDATED_CASKS=parallels
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="App Management permissions"
run
check '[[ ${RC} != 0 && "${STATUS}" == restart-failed ]]' "restart failure outranks new block"
check '[[ "$(plutil -extract errors.0.stage raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == restart ]]' "restart error retained"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 1 ]]' "block is not a job error"
check '[[ "$(plutil -extract blocked.0.name raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == parallels ]]' "new block retained alongside restart error"
ALLOWED_SERVICES=""

scenario "pin failure and upgrade failure"
MOCK_PINNED_RC=1
MOCK_OUTDATED_FORMULAE=wget
MOCK_UPGRADE_RC=1
run
check '[[ ${RC} != 0 && "${STATUS}" == pin-failed ]]' "first job error determines summary"
check '[[ "$(plutil -extract errors.0.stage raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == pin ]]' "pin error retained"
check '[[ "$(plutil -extract errors.1.stage raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == upgrade ]]' "upgrade error appended"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 2 ]]' "both independent errors retained"

scenario "enumeration and snapshot failures"
MOCK_OUTDATED_RC=1
run
check '[[ "${STATUS}" == outdated-failed && ${RC} != 0 ]]' "enumeration failure retains precedence"
check '[[ "$(plutil -extract errors.1.stage raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == snapshot ]]' "later snapshot failure is retained"

scenario "block-only and offline results have no job errors"
MOCK_OUTDATED_CASKS=parallels
MOCK_CASK_FAIL=parallels
MOCK_CASK_ERROR="App Management permissions"
run
check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "new block-only result succeeds"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "block-only errors is empty"
MOCK_OFFLINE=1
run
check '[[ ${RC} == 0 && "${STATUS}" == blocked ]]' "standing block outranks offline skip"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "offline does not create errors"
scenario "offline without standing blocks"
MOCK_OFFLINE=1
run
check '[[ ${RC} == 0 && "${STATUS}" == skipped ]]' "offline alone remains skipped"
check '[[ "$(plutil -extract errors raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == 0 ]]' "offline errors is empty"

scenario "cleanup failure is visible"
MOCK_CLEANUP_RC=1
run
check '[[ ${RC} != 0 && "${STATUS}" == cleanup-failed ]]' "cleanup error fails the run"
check '[[ "$(plutil -extract errors.0.stage raw -o - "${BREWAU_STATE_DIR}/last-result.json")" == cleanup ]]' "cleanup error recorded"

scenario "scan failures use the same error schema"
UPDATE_HOMEBREW=1
MOCK_UPDATE_RC=1
run_scan >/dev/null 2>&1
check '[[ $? != 0 ]]' "failed scan update exits nonzero"
check '[[ "$(plutil -extract errors.0.stage raw -o - "${BREWAU_STATE_DIR}/last-scan-result.json")" == update ]]' "scan update error recorded"
MOCK_UPDATE_RC=0
MOCK_OUTDATED_RC=1
run_scan >/dev/null 2>&1
check '[[ $? != 0 ]]' "failed scan snapshot exits nonzero"
check '[[ "$(plutil -extract errors.0.stage raw -o - "${BREWAU_STATE_DIR}/last-scan-result.json")" == snapshot ]]' "scan snapshot error recorded"

scenario "pending protection validates installed artifacts and preserves unresolved items"
BREWAU_APPDIR="${WORK}/Applications"
BREWAU_TMP="${WORK}/tmp"
mkdir -p "${BREWAU_TMP}" "${BREWAU_APPDIR}/Paseo.app" "${BREWAU_APPDIR}/Other.app"
ln -s "${BREWAU_APPDIR}/Other.app" "${BREWAU_APPDIR}/Link.app"
MOCK_CATALOG="$(printf '{"casks":[{"token":"paseo","artifacts":[{"app":[],"target":"%s/Paseo.app"}]},{"token":"other","artifacts":[{"app":[],"target":"%s/Other.app"}]},{"token":"link","artifacts":[{"app":[],"target":"%s/Link.app"}]}]}' \
  "${BREWAU_APPDIR}" "${BREWAU_APPDIR}" "${BREWAU_APPDIR}")"
brewau_cache_forbidden_taps() { :; }
brewau_protect_apps() {
  [[ "$2 $4" == '--report-reasons --only-app' ]] || return 1
  [[ "${*:7}" == '/usr/bin/sudo -n' || "${*:7}" == '--unpin-only /usr/bin/sudo -n' ]] || return 1
  local signal
  for signal in INT TERM HUP QUIT PIPE TSTP; do
    [[ "$(trap -p "${signal}")" == "trap -- '' SIG${signal}" ]] || return 1
  done
  /bin/bash -p -c 'kill -s INT "$$" && kill -s TERM "$$"' || return 1
  echo "protect $5 ${6##*/}" >>"${CALLS}"
  if [[ "$5" == "${MOCK_DENIED_TOKEN:-}" ]]; then
    printf '%s\tapp-management\t%s\tunpin\n' "$5" "$6"
    return 1
  fi
  [[ "$5" != "${MOCK_PROTECT_FAILED_TOKEN:-}" ]]
}
enqueue() {
  local next item count
  [[ -f "${PENDING}" ]] || printf '{"items":[]}' >"${PENDING}"
  next="$(cat "${PENDING}")" || return 1
  count="$(pending_count "${next}")" || return 1
  item="$(pending_item "${next}" "$1" 1 "${BREWAU_APPDIR}/$2" "${3:-unpin}")" || return 1
  plutil -insert "items.${count}" -json "${item}" "${PENDING}"
}
OUTPUT="$(protect_pending)"
check '[[ $? == 0 ]]' "missing pending file is a no-op"
enqueue paseo Paseo.app lock
enqueue other Other.app
MOCK_DENIED_TOKEN=other
OUTPUT="$(protect_pending)"
RC=$?
check '[[ ${RC} == 3 && "${OUTPUT}" == *"[protect] other: still refused by macOS App Management"* &&
  "${OUTPUT}" == *"[protect] paseo: protected"* ]]' "retry survives terminal signals and reports success plus an App Management refusal"
check '[[ "$(plutil -extract items raw -o - "${PENDING}")" == 1 &&
  "$(plutil -extract items.0.token raw -o - "${PENDING}")" == other ]]' "successful item removed while refused item stays"
MOCK_DENIED_TOKEN=''
OUTPUT="$(protect_pending)"
RC=$?
check '[[ ${RC} == 0 && "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]]' "successful retry drains the queue"
: >"${CALLS}"
enqueue paseo Other.app
enqueue ghost Paseo.app
enqueue link Link.app
enqueue other Other.app
MOCK_PROTECT_FAILED_TOKEN=other
OUTPUT="$(protect_pending)"
RC=$?
check '[[ ${RC} == 1 && "${OUTPUT}" == *"paseo: failed"* && "${OUTPUT}" == *"ghost: removed from pending protection (cask uninstalled)"* &&
  "${OUTPUT}" == *"link: failed"* && "${OUTPUT}" == *"other: failed"* ]]' "uninstalled casks are removed and installed items still require safe paths and trust"
check '[[ "$(grep "^protect " "${CALLS}")" == "protect other Other.app" ]]' "only the verified installed artifact reaches protection"
check '[[ "$(plutil -extract items raw -o - "${PENDING}")" == 3 ]]' "failed items remain pending"
MOCK_CATALOG='{"casks":[{}]}'
OUTPUT="$(protect_pending)"
RC=$?
check '[[ ${RC} == 1 && "$(plutil -extract items raw -o - "${PENDING}")" == 3 ]]' "invalid catalog leaves the queue intact"
MOCK_CATALOG='{"casks":[]}'
OUTPUT="$(protect_pending)"
RC=$?
check '[[ ${RC} == 0 && "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]]' "an authoritative empty catalog drains obsolete items"

# Exercise the real ACL and queue, stubbing Homebrew and sudo.
(
FAIL=0
scenario "legacy pin refusal must defer before Homebrew backup"
HOMEBREW_PREFIX_PATH="${WORK}/unpin-homebrew"
BREWAU_APPDIR="${WORK}/unpin-Applications"
BREWAU_APP_STATE_DIR="${WORK}/unpin-app-state"
BREWAU_USER="$(id -un)"
app="${BREWAU_APPDIR}/Paseo.app"
stage="${HOMEBREW_PREFIX_PATH}/Caskroom/paseo/1"
mkdir -p "${app}" "${stage}"
ln -s "${app}" "${stage}/Paseo.app"
chmod +a 'everyone deny delete' "${app}"
MOCK_OUTDATED_CASKS=paseo
MOCK_CATALOG="$(printf '{"casks":[{"token":"paseo","version":"2","installed":"1","artifacts":[{"app":["Paseo.app"],"target":"%s"}]}]}' "${app}")"
PENDING="${BREWAU_STATE_DIR}/pending-protection.json"
brewau_exec_brew() { brew_run "$@"; }
fixture_sudo() {
  if [[ "$2" == /bin/bash ]]; then
    echo "lock ${app}" >>"${CALLS}"
    if [[ "${lock_failure:-0}" == 1 ]]; then echo "lock failed" >&2; return 1; fi
    chmod g-w "${app}"
    return
  fi
  [[ "$*" == "-n /bin/chmod -h -a everyone deny delete ${app}" ]] || return 1
  if [[ "${grant:-0}" == 0 ]]; then
    printf 'chmod: %s: Operation not permitted\n' "${app}" >&2
    return 1
  fi
  shift
  "$@"
}
brewau_protect_installed_apps() { real_protect_installed_apps "$1" "$2" fixture_sudo -n; }
brewau_protect_apps() { real_protect_apps "$@"; }
run
check '[[ ${RC} == 0 && "${STATUS}" == ok ]] && ! called "upgrade --cask paseo"' "daemon defers the pinned cask before invoking brew"
check '[[ "$(plutil -extract unprotected.0.deferred raw -o - "${RESULT_FILE}")" == true &&
  "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == unpin &&
  "$(plutil -extract blocked raw -o - "${RESULT_FILE}")" == 0 && -L "${stage}/Paseo.app" ]]' "daemon queues unpin without blocking or removing the backup link"
rm "${PENDING}"
real_protect_installed_apps fixture_sudo -n >"${WORK}/terminal-protect-output" 2>/dev/null
real_protect_installed_apps fixture_sudo -n >/dev/null 2>&1
check '[[ "$(cat "${WORK}/terminal-protect-output")" == paseo &&
  "$(plutil -extract items raw -o - "${PENDING}")" == 1 &&
  "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == unpin ]]' "terminal refusal queues the same operation once and returns the denied token"
plutil -replace items.0.operation -string pin "${PENDING}"
OUTPUT="$(real_protect_pending)"
RC=$?
check '[[ ${RC} == 3 && "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == unpin ]]' "refused legacy pin is updated to unpin"
chmod +a# 1 'everyone deny delete,writeattr' "${app}"
mixed_acl="$(brewau_acl "${app}")"
OUTPUT="$(real_protect_pending 2>&1)"
RC=$?
check '[[ ${RC} == 0 && "$(plutil -extract items raw -o - "${PENDING}")" == 0 &&
  "$(brewau_acl "${app}")" == "${mixed_acl}" && "${OUTPUT}" == *"remove it manually"* ]]' "mixed ACL is left to the administrator without a pending unpin"
: >"${CALLS}"
MOCK_CASK_FAIL=paseo
MOCK_CASK_ERROR="Permission denied @ rb_file_s_rename"
run
check 'called "upgrade --cask paseo" && [[ ${STATUS} == upgrade-failed && "$(brewau_acl "${app}")" == "${mixed_acl}" &&
  "$(/usr/bin/readlink "${stage}/Paseo.app")" == "${app}" && "${OUTPUT}" == *"remove it manually"* ]]' \
  "mixed deny-only ACL allows a normal attempt and a failed upgrade leaves the staging link present"
check '[[ "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]]' "mixed ACL does not defer a cask"
unset MOCK_CASK_FAIL MOCK_CASK_ERROR
chmod -N "${app}"
enqueue paseo Paseo.app pin
OUTPUT="$(real_protect_pending)"
RC=$?
check '[[ ${RC} == 0 && "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]]' "obsolete pin with no matching ACL disappears"
chmod g+w "${app}"
chmod +a 'everyone deny delete' "${app}"
enqueue paseo Paseo.app lock
brewau_app_trusted() { return 0; }
: >"${CALLS}"
OUTPUT="$(real_protect_pending 2>&1)"
RC=$?
check '[[ ${RC} == 3 && "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == lock+unpin ]] &&
  ! called "lock ${app}"' "an unpin refusal preserves the pending lock"
grant=1
lock_failure=1
OUTPUT="$(real_protect_pending 2>&1)"
RC=$?
check '[[ ${RC} == 1 && "$(plutil -extract items.0.operation raw -o - "${PENDING}")" == lock &&
  -z "$(brewau_acl "${app}")" ]] && called "lock ${app}"' "a successful unpin leaves the failed lock queued"
lock_failure=0
OUTPUT="$(real_protect_pending 2>&1)"
RC=$?
check '[[ ${RC} == 0 && "$(plutil -extract items raw -o - "${PENDING}")" == 0 ]] &&
  ! brewau_app_needs_protection "${app}"' "the retry clears the queue after locking the formerly pinned app"
exit "${FAIL}"
)
check '[[ $? == 0 ]]' "real shell unpin pipeline regression checks"

# --- last-run: a skipped run does not hide that nothing has completed --------
field() { sed -n "s/^$1=//p" "${2:-${LAST_RUN}}"; }
previous() { printf '%s\n' "$@" >"${LAST_RUN}"; }
JAN1=2026-01-01T04:00:00Z JAN2=2026-01-02T04:00:00Z JAN3=2026-01-03T04:00:00Z

scenario "a completed run records its time"
previous "finished=${JAN2}" status=skipped upgraded= "completed=${JAN1}" "skipped_since=${JAN2}"
run
check '[[ "$(field completed)" == "$(field finished)" && "$(field completed)" > "${JAN3}" ]]' "completed is this run"
check '! grep -q "^skipped_since=" "${LAST_RUN}"' "the skipping is over"
MOCK_OUTDATED_RC=1
run
check '[[ "${STATUS}" == outdated-failed && "$(field completed)" == "$(field finished)" ]]' "a failed run was not skipped"

scenario "skipped runs carry the last completed time over"
MOCK_OFFLINE=1
previous "finished=${JAN1}" status=ok upgraded= "completed=${JAN1}"
run
check '[[ "${STATUS}" == skipped && "$(field completed)" == "${JAN1}" ]]' "completed is not refreshed"
check '[[ "$(field finished)" > "${JAN3}" && "$(field skipped_since)" == "$(field finished)" ]]' "skipping began with this run"
previous "finished=${JAN3}" status=skipped upgraded= "completed=${JAN1}" "skipped_since=${JAN2}"
run
check '[[ "$(field completed) $(field skipped_since)" == "${JAN1} ${JAN2}" ]]' "both are carried through a second skip"
MOCK_OFFLINE=0 MOCK_UPDATE_RC=125
mkdir -p "${WORK}/interrupted/Library/Taps/owner/homebrew-test/.git"
touch "${WORK}/interrupted/Library/Taps/owner/homebrew-test/.git/index.lock"
HOMEBREW_PREFIX_PATH="${WORK}/interrupted" run
check '[[ "${STATUS}" == skipped && "$(field completed) $(field skipped_since)" == "${JAN1} ${JAN2}" ]]' "an interrupted update is a skip too"

scenario "a standing block does not turn a skipped run into a completed one"
MOCK_OFFLINE=1
printf '%s' '{"blocked":[{"name":"docker","kind":"cask","version":"2","reason":"app-management","installed":"1"}]}' >"${BREWAU_STATE_DIR}/blocked-casks.json"
previous "finished=${JAN1}" status=ok upgraded= "completed=${JAN1}"
run
check '[[ "${STATUS}" == blocked && "$(field completed)" == "${JAN1}" && -n "$(field skipped_since)" ]]' "blocked and skipped (got ${STATUS})"

scenario "last-run from a version without completed"
MOCK_OFFLINE=1
previous "finished=${JAN1}" status=ok upgraded=
run
check '[[ "$(field completed)" == "${JAN1}" ]]' "a run that was not skipped had completed"
previous "finished=${JAN1}" status=skipped upgraded=
run
check '[[ -z "$(field completed)" && "$(field skipped_since)" == "${JAN1}" ]]' "after a skip only the skipping is known"
rm "${LAST_RUN}"
run
check '[[ -z "$(field completed)" && -n "$(field finished)" && "$(field skipped_since)" == "$(field finished)" ]]' "a first run that is skipped starts the clock"
check '[[ ! -e "${LAST_RUN}.tmp" ]]' "no partial file is left"

scenario "unusable times are not carried over"
MOCK_OFFLINE=1
for value in '' yesterday "${JAN1} junk" 2999-01-01T00:00:00Z "${JAN1}"$'\n'"completed=${JAN2}"; do
  previous "finished=${JAN3}" status=skipped upgraded= "completed=${value}" "skipped_since=${JAN2}"
  run
  check '[[ -z "$(field completed)" && "$(field skipped_since)" == "${JAN2}" ]]' "completed '${value}' is dropped"
done
previous "finished=${JAN3}" status=skipped upgraded= "completed=${JAN1}" "skipped_since=2999-01-01T00:00:00Z"
run
check '[[ "$(field completed)" == "${JAN1}" && "$(field skipped_since)" == "${JAN3}" ]]' "a future start of skipping falls back to the last skip"

scenario "a failed write keeps the previous last-run"
MOCK_OFFLINE=1
previous "finished=${JAN1}" status=ok upgraded= "completed=${JAN1}"
mkdir "${LAST_RUN}.tmp"
run
check '[[ "$(field finished)" == "${JAN1}" && "${STATUS}" == ok ]]' "last-run is replaced as a whole or not at all"

scenario "scans keep their own completed time"
MOCK_OFFLINE=1
previous "finished=${JAN1}" status=ok upgraded= "completed=${JAN1}"
printf 'finished=%s\nstatus=ok\nupgraded=\ncompleted=%s\n' "${JAN2}" "${JAN2}" >"${BREWAU_STATE_DIR}/last-scan"
run_scan >/dev/null 2>&1
check '[[ "$(field completed "${BREWAU_STATE_DIR}/last-scan")" == "${JAN2}" && -n "$(field skipped_since "${BREWAU_STATE_DIR}/last-scan")" ]]' "last-scan carries its own"
check '[[ "$(field completed)" == "${JAN1}" && -z "$(field skipped_since)" ]]' "last-run is untouched"

# Read both jobs through the CLI consumer, including an old result without errors.
sed -e "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" -e '/^case "${1:-}" in/,$d' \
  "${PAYLOAD}/bin/brewau" >"${WORK}/brewau-cli"
# shellcheck source=/dev/null
source "${WORK}/brewau-cli"
BREWAU_STATE_DIR="${WORK}/state"
LAST_RUN="${BREWAU_STATE_DIR}/last-run"
scenario "CLI lists every job error"
printf '%s' '{"errors":[{"stage":"pin","reason":"brew-error"},{"stage":"upgrade","reason":"brew-error"}]}' >"${BREWAU_STATE_DIR}/last-result.json"
printf '%s' '{"errors":[{"stage":"snapshot","reason":"brew-error"}]}' >"${BREWAU_STATE_DIR}/last-scan-result.json"
CLI_ERRORS="$(status_errors)"
check '[[ "${CLI_ERRORS}" == *"Error (upgrade): pin (brew-error)"* && "${CLI_ERRORS}" == *"Error (upgrade): upgrade (brew-error)"* && "${CLI_ERRORS}" == *"Error (scan): snapshot (brew-error)"* ]]' "CLI displays both jobs and all errors"
printf '%s' '{"status":"ok"}' >"${BREWAU_STATE_DIR}/last-result.json"
rm "${BREWAU_STATE_DIR}/last-scan-result.json"
check '[[ -z "$(status_errors)" ]]' "CLI accepts legacy result without errors"

scenario "temp cleanup is restricted to stale owned cask directories"
BREWAU_TMP="${WORK}/tmp"
BREWAU_USER="$(id -un)"
mkdir -p "${BREWAU_TMP}/cask-old" "${BREWAU_TMP}/cask-new" "${BREWAU_TMP}/unrelated" "${WORK}/outside"
ln -s "${WORK}/outside" "${BREWAU_TMP}/cask-link"
touch -t 202001010000 "${BREWAU_TMP}/cask-old" "${BREWAU_TMP}/unrelated"
real_clean_tmp
check '[[ ! -e "${BREWAU_TMP}/cask-old" ]]' "removes stale cask directory"
check '[[ -d "${BREWAU_TMP}/cask-new" && -d "${BREWAU_TMP}/unrelated" ]]' "preserves fresh and unrelated directories"
check '[[ -L "${BREWAU_TMP}/cask-link" && -d "${WORK}/outside" ]]' "does not follow symlinks"

echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
