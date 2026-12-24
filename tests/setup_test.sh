#!/bin/bash
# Tests for the parts of brewau-setup that run without root.

set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
PAYLOAD="${HERE}/../payload/opt/brewau"
WORK="$(mktemp -d)"
WORK="$(cd "${WORK}" && pwd -P)"
trap 'chmod -RN "${WORK}" 2>/dev/null; rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

sed "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" "${PAYLOAD}/libexec/brewau-setup" >"${WORK}/brewau-setup"
BREWAU_SETUP_TEST=1
# shellcheck source=/dev/null
source "${WORK}/brewau-setup"
set +e

check() {
  local want="$1" got="$2" what="$3"
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "${what}" "${want}" "${got}"
  fi
}

# --- return_prefix ----------------------------------------------------
HOMEBREW_PREFIX_PATH="${WORK}/prefix"
ORIGINAL_MODES_FILE="${WORK}/original-modes"
UNINSTALL_PROGRESS="${WORK}/uninstall-progress"
mkdir -p "${HOMEBREW_PREFIX_PATH}/var/with  spaces " "${WORK}/outside"
touch "${HOMEBREW_PREFIX_PATH}/file" "${WORK}/outside/target"
chmod 755 "${HOMEBREW_PREFIX_PATH}/var/with  spaces "
chmod 644 "${HOMEBREW_PREFIX_PATH}/file" "${WORK}/outside/target"
ln -s "${WORK}/outside/target" "${HOMEBREW_PREFIX_PATH}/link"
ln -s "${WORK}/outside" "${HOMEBREW_PREFIX_PATH}/linked-dir"
cat >"${ORIGINAL_MODES_FILE}" <<MODES
775 ${HOMEBREW_PREFIX_PATH}/var/with  spaces 
664 ${HOMEBREW_PREFIX_PATH}/file
777 ${HOMEBREW_PREFIX_PATH}/link
777 ${HOMEBREW_PREFIX_PATH}/linked-dir/target
777 ${WORK}/outside/target
777 ${HOMEBREW_PREFIX_PATH}/../outside/target
700 ${HOMEBREW_PREFIX_PATH}/..
700 ${HOMEBREW_PREFIX_PATH}/var/.
MODES
chmod 755 "${WORK}"
BREWAU_USER="$(id -un)"
return_prefix "$(id -u)" "$(id -g)"
check "775" "$(stat -f '%Lp' "${HOMEBREW_PREFIX_PATH}/var/with  spaces ")" "a path with spaces gets its mode back"
check "664" "$(stat -f '%Lp' "${HOMEBREW_PREFIX_PATH}/file")" "a file gets its mode back"
check "644" "$(stat -f '%Lp' "${WORK}/outside/target")" "symlinks and paths outside the prefix are left alone"
check "755 755" "$(stat -f '%Lp' "${WORK}" "${HOMEBREW_PREFIX_PATH}/var" | tr '\n' ' ' | sed 's/ $//')" \
  "paths ending in /. or /.. are refused"

rm -f "${UNINSTALL_PROGRESS}"
chmod 755 "${HOMEBREW_PREFIX_PATH}/var/with  spaces "
ln "${WORK}/outside/target" "${HOMEBREW_PREFIX_PATH}/shared"
printf '666 %s\n' "${HOMEBREW_PREFIX_PATH}/shared" >>"${ORIGINAL_MODES_FILE}"
got="$(return_prefix "$(id -u)" "$(id -g)" 2>&1)"
check "1" "$?" "uninstall refuses to restore modes through a hard link"
check "yes" "$([[ "${got}" == *"multiply linked entry: ${HOMEBREW_PREFIX_PATH}/shared"* ]] && echo yes || echo "${got}")" \
  "uninstall identifies the shared inode"
check "644 755" "$(stat -f '%Lp' "${WORK}/outside/target" "${HOMEBREW_PREFIX_PATH}/var/with  spaces " | tr '\n' ' ' | sed 's/ $//')" \
  "hard-link preflight leaves file modes unchanged"
BREWAU_STAGING_DIR="${WORK}"
got="$(prefix_unlink_shared "$(id -u)" 2>&1 && return_prefix "$(id -u)" "$(id -g)" 2>&1)"
check "0 " "$? ${got}" "uninstall continues after the shared entry got a copy of its own"
check "644 666 775" "$(stat -f '%Lp' "${WORK}/outside/target" "${HOMEBREW_PREFIX_PATH}/shared" "${HOMEBREW_PREFIX_PATH}/var/with  spaces " | paste -sd ' ' -)" \
  "and restores the recorded modes without touching the outside file"

# --- trust-app ---------------------------------------------------------------
require_root() { :; }
BREWAU_USER="$(id -un)"
BREWAU_APPDIR="${WORK}/Applications"
BREWAU_APP_STATE_DIR="${WORK}/state/apps"
BREWAU_STAGING_DIR="${WORK}"
mkdir -p "${BREWAU_APPDIR}/Odd.app/Contents"
chmod 777 "${BREWAU_APPDIR}/Odd.app/Contents"
STATE="$(brewau_app_state "${BREWAU_APPDIR}/Odd.app")"
brewau_write_state "${STATE}.untrusted" "${BREWAU_APPDIR}/Odd.app"
cmd_trust_app "${BREWAU_APPDIR}/Odd.app" >/dev/null
check "no -" "$([[ -e "${STATE}.untrusted" ]] && echo yes || echo no) $(cut -f 2 "${STATE}.team")" \
  "trusting an app clears the mark and records it afresh"
check "755" "$(stat -f '%Lp' "${BREWAU_APPDIR}/Odd.app/Contents")" "and locks it"
check "" "$(brewau_acl "${BREWAU_APPDIR}/Odd.app")" "and leaves it without a pin ACL"
mkdir -p "${BREWAU_APPDIR}/0 A.D..app/Contents"
check "ok" "$( (cmd_trust_app "${BREWAU_APPDIR}/0 A.D..app") >/dev/null 2>&1 && echo ok || echo fail)" "two dots in an app's name are not a path to the parent"
rm -rf "${BREWAU_APPDIR}/0 A.D..app"
check "fail" "$( (cmd_trust_app "${BREWAU_APPDIR}/../Applications/Odd.app") 2>/dev/null && echo ok || echo fail)" "a .. path component is refused"
check "fail" "$( (cmd_trust_app "${WORK}/elsewhere.app") 2>/dev/null && echo ok || echo fail)" "apps outside the app directory are refused"

# --- apps left in staging by an interrupted lock -----------------------------
STAGED="${WORK}/staged"
staged_app() {
  /bin/chmod -RN "${STAGED}" "${BREWAU_APPDIR}/Lost.app" 2>/dev/null
  rm -rf "${STAGED}" "${BREWAU_APPDIR}/Lost.app" "${BREWAU_APP_STATE_DIR}"
  mkdir -p "${STAGED}" "${BREWAU_APPDIR}/Lost.app/Contents"
  echo original >"${BREWAU_APPDIR}/Lost.app/Contents/run"
  chmod 777 "${BREWAU_APPDIR}/Lost.app/Contents"
}
# Kills the shell that locks the app when it reaches command $1 (ditto or a later mv).
interrupted_lock() (
  BREWAU_STAGING_DIR="${STAGED}"
  local at="$1"
  ditto() {
    if [[ "${at}" == ditto ]]; then mkdir -p "$2/Contents"; /bin/sh -c 'kill -KILL $PPID'; fi
    /usr/bin/ditto "$@"
  }
  mv() {
    /bin/mv "$@"
    if [[ "${at}" == placed && "$2" == */new/* ]]; then /bin/sh -c 'kill -KILL $PPID'; fi
  }
  # Halfway through deleting the original, whichever command does that.
  rm() {
    local arg original
    for arg in "$@"; do
      for original in "${arg}" "${arg}/done/Lost.app"; do
        [[ "${at}" == cleanup && "${original}" == */done/Lost.app && -d "${original}" ]] || continue
        /bin/rm -f "${original}/Contents/run"
        /bin/sh -c 'kill -KILL $PPID'
      done
    done
    /bin/rm "$@"
  }
  brewau_lock_app "${LOST:-${BREWAU_APPDIR}/Lost.app}"
)
restore_fixture() (
  BREWAU_STAGING_DIR="${STAGED}"
  brewau_app_team() { [[ -n "${MOCK_TEAM:-}" ]] && echo "${MOCK_TEAM}"; }
  BREWAU_APPS_BASELINE="${1:-0}"
  restore_apps
)
lost_state() {
  printf '%s %s %s' "$(cat "${BREWAU_APPDIR}/Lost.app/Contents/run" 2>/dev/null || echo gone)" \
    "$(brewau_app_untrusted "${BREWAU_APPDIR}/Lost.app" && echo untrusted || echo unmarked)" "$(ls -A "${STAGED}" | wc -l | tr -d ' ')"
}
staged_app
interrupted_lock ditto 2>/dev/null
check "gone unmarked 1" "$(lost_state)" "a killed lock leaves the app in staging only"
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "restoring puts it back and cleans up"
check "755" "$(stat -f %Lp "${BREWAU_APPDIR}/Lost.app/Contents")" "locked, like the interrupted run would have"
staged_app
interrupted_lock ditto 2>/dev/null
restore_fixture >/dev/null 2>&1
check "original untrusted 0" "$(lost_state)" "a restored app without the recorded signature is not trusted"
staged_app
interrupted_lock ditto 2>/dev/null
restore_fixture 1 >/dev/null 2>&1
check "original unmarked 0" "$(lost_state)" "a first install takes it as it is"
staged_app
interrupted_lock ditto 2>/dev/null
( ditto() { return 1; }; restore_fixture ) >/dev/null 2>&1
check "original untrusted 0" "$(lost_state)" "an app that was locked but not copied afresh comes back untrusted"

# Killed after the copy was placed: the leftover is only the old original.
staged_app
interrupted_lock placed 2>/dev/null
check "original unmarked 1" "$(lost_state)" "a lock killed after placing the copy leaves the old one in staging"
rm -rf "${BREWAU_APPDIR}/Lost.app"
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "the old one is only deleted while the app is in place, otherwise it goes back"
staged_app
interrupted_lock placed 2>/dev/null
restore_fixture >/dev/null 2>&1
check "original untrusted 0" "$(lost_state)" "an app killed before its signature check is checked by the restore"
staged_app
interrupted_lock cleanup 2>/dev/null
check "original unmarked 1" "$(lost_state)" "a lock killed while it deletes the original leaves staging behind"
restore_fixture >/dev/null 2>&1
check "original untrusted 0" "$(lost_state)" "and the restore still checks the app's signature"
staged_app
mkdir -p "${STAGED}/no-done" "${STAGED}/empty-done/done"
touch "${STAGED}/no-done/app" "${STAGED}/empty-done/app"
check "0 0 0" "$(brewau_drop_staging "${STAGED}/no-done"; echo "$?") $(brewau_drop_staging "${STAGED}/empty-done"; echo "$?") $(ls -A "${STAGED}" | wc -l | tr -d ' ')" \
  "staging without an original, or with an empty done/, is deleted too"
staged_app
interrupted_lock placed 2>/dev/null
restore_fixture 1 >/dev/null 2>&1
check "original unmarked 0" "$(lost_state)" "except on a first install"

# Something else took its place: neither is overwritten or deleted.
staged_app
interrupted_lock ditto 2>/dev/null
mkdir -p "${BREWAU_APPDIR}/Lost.app/Contents"
echo other >"${BREWAU_APPDIR}/Lost.app/Contents/run"
got="$(restore_fixture 2>&1)"
check "1 other unmarked 1 yes" "$? $(lost_state) $([[ "${got}" == *"${STAGED}/app-copy."*"/old/Lost.app"* ]] && echo yes || echo "${got}")" \
  "with an app in both places the staged one is kept and named"
# Even a dangling symlink occupies the place.
rm -rf "${BREWAU_APPDIR}/Lost.app"
ln -s "${WORK}/nowhere" "${BREWAU_APPDIR}/Lost.app"
restore_fixture >/dev/null 2>&1
check "1 1 ${WORK}/nowhere" "$? $(ls -A "${STAGED}" | wc -l | tr -d ' ') $(readlink "${BREWAU_APPDIR}/Lost.app")" "a symlink there is not replaced"

# macOS refuses to put it back, then allows it: the mark brewau set itself goes.
refused_restore() (
  mv() { [[ "$1" != -h ]] || { echo "mv: $3: Operation not permitted" >&2; return 1; }; /bin/mv "$@"; }
  restore_fixture
)
staged_app
interrupted_lock ditto 2>/dev/null
MOCK_TEAM=TEAM1 refused_restore >/dev/null 2>&1
check "1 gone unmarked 1" "$? $(lost_state)" "an app that could not go back is not left marked untrusted"
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "and a signed one is trusted once it does"
staged_app
interrupted_lock ditto 2>/dev/null
brewau_write_state "$(brewau_app_state "${BREWAU_APPDIR}/Lost.app").untrusted" earlier
MOCK_TEAM=TEAM1 refused_restore >/dev/null 2>&1
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "original untrusted 0" "$(lost_state)" "a mark from before stays"

# The app goes back to the folder it came from, unless that now leads elsewhere.
staged_app
mkdir -p "${BREWAU_APPDIR}/Sub" "${WORK}/elsewhere"
/bin/mv "${BREWAU_APPDIR}/Lost.app" "${BREWAU_APPDIR}/Sub/0 A.D..app"
LOST="${BREWAU_APPDIR}/Sub/0 A.D..app" interrupted_lock ditto 2>/dev/null
check "${BREWAU_APPDIR}/Sub/0 A.D..app" "$(cat "${STAGED}"/app-copy.*/app)" "staging records the app's path"
check "700" "$(stat -f %Lp "${STAGED}"/app-copy.*)" "where only root can read it"
rmdir "${BREWAU_APPDIR}/Sub"
ln -s "${WORK}/elsewhere" "${BREWAU_APPDIR}/Sub"
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "1 " "$? $(ls -A "${WORK}/elsewhere")" "an app is not restored through a symlinked folder"
/bin/rm "${BREWAU_APPDIR}/Sub"
mkdir "${BREWAU_APPDIR}/Sub"
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original no" "$? $(cat "${BREWAU_APPDIR}/Sub/0 A.D..app/Contents/run") $([[ -e "${BREWAU_APPDIR}/0 A.D..app" ]] && echo yes || echo no)" \
  "an app in a subfolder is restored there, also with two dots in its name"
rm -rf "${BREWAU_APPDIR}/Sub" "${WORK}/elsewhere"
for bad_path in "${WORK}/outside/Lost.app" "${BREWAU_APPDIR}/../Lost.app" "${BREWAU_APPDIR}/Other.app" ""; do
  staged_app
  interrupted_lock ditto 2>/dev/null
  printf '%s' "${bad_path}" >"$(echo "${STAGED}"/app-copy.*)/app"
  restore_fixture >/dev/null 2>&1
  check "1 gone unmarked 1" "$? $(lost_state)" "a recorded path that is not this app's is refused: '${bad_path##*/}'"
done
staged_app
interrupted_lock ditto 2>/dev/null
/bin/rm -f "${STAGED}"/app-copy.*/app
got="$(MOCK_TEAM=TEAM1 restore_fixture 2>&1)"
check "original unmarked 0 yes" "$(lost_state) $([[ "${got}" == *"did not record"* ]] && echo yes || echo "${got}")" \
  "a leftover of an older version goes to the app directory, and says so"

# Kill it before every single command: the whole app is always in its place or in old/.
kill_at() (
  local kill_step=0 kill_at="$1" main
  shift
  BREWAU_STAGING_DIR="${STAGED}"
  brewau_lock_tree() { /bin/chmod 755 "$1/Contents"; }
  brewau_app_needs_protection() { [[ "$(stat -f %Lp "$1/Contents")" == 777 ]]; }
  brewau_app_team() { [[ -n "${MOCK_TEAM:-}" ]] && echo "${MOCK_TEAM}"; }
  pgrep() { return 1; }
  ditto() {
    [[ -z "${MOCK_DITTO_FAILS:-}" ]] || return 1
    mkdir -p "$2/Contents" && /bin/cp "$1/Contents/run" "$2/Contents/" && /bin/cp "$1/Contents/two" "$2/Contents/"
  }
  # Deletes in separate steps, as an interrupted rm -rf would.
  rm() {
    local arg entry
    for arg in "$@"; do
      [[ "${arg}" != -* ]] || continue
      if [[ -d "${arg}" ]]; then for entry in "${arg}"/*; do /bin/rm -rf "${entry}"; done; fi
      /bin/rm -rf "${arg}"
    done
  }
  main="$(exec /bin/sh -c 'echo $PPID')"
  # Between two commands that change nothing a kill makes no difference.
  local changes='^(/bin/)?(mv|rm|cp|mkdir|rmdir|touch|chmod|mktemp|ditto|exec|printf .*>)'
  next_step() {
    [[ "${BASH_COMMAND}" =~ ${changes} ]] || return 0
    kill_step=$((kill_step + 1))
    [[ ${kill_step} -ne ${kill_at} ]] || /bin/sh -c "kill -KILL ${main} \$PPID"
  }
  /bin/rm -f "${WORK}/completed"
  set -T
  trap next_step DEBUG
  "$@"
  trap - DEBUG
  touch "${WORK}/completed"
)
whole_app() {
  local app
  for app in "${BREWAU_APPDIR}/Lost.app" "${STAGED}"/app-copy.*/old/Lost.app; do
    [[ "$(cat "${app}/Contents/run" "${app}/Contents/two" 2>/dev/null)" == $'original\ntwo' ]] && return 0
  done
  return 1
}
kill_fixture() { staged_app; echo two >"${BREWAU_APPDIR}/Lost.app/Contents/two"; }
# $1 names the sweep, $2 is the state it starts from. After each kill a normal
# restore follows. Prints the steps that broke a rule.
kill_sweep() {
  local n broken="" got start="$2"
  for ((n = 1; n < 60; n++)); do
    kill_fixture
    case "${start}" in
      lock) kill_at "${n}" brewau_lock_app "${BREWAU_APPDIR}/Lost.app" >/dev/null 2>&1 ;;
      *)
        kill_at 0 true
        /bin/mkdir -p "${STAGED}/app-copy.AAAAAA/new/Lost.app/Contents" "${STAGED}/app-copy.AAAAAA/old"
        /bin/chmod 700 "${STAGED}/app-copy.AAAAAA"
        /bin/mv "${BREWAU_APPDIR}/Lost.app" "${STAGED}/app-copy.AAAAAA/old/"
        printf '%s' "${BREWAU_APPDIR}/Lost.app" >"${STAGED}/app-copy.AAAAAA/app"
        [[ "${start}" != copied ]] || touch "${STAGED}/app-copy.AAAAAA/copied"
        MOCK_DITTO_FAILS="${sweep_ditto_fails:-}" kill_at "${n}" restore_apps >/dev/null 2>&1
        ;;
    esac
    [[ ! -e "${WORK}/completed" ]] || break
    whole_app || broken+=" lost:${n}"
    local leftover="" locked=""
    [[ -z "$(ls -A "${STAGED}")" || ! -s "$(echo "${STAGED}"/app-copy.*)/app" ]] || leftover=1
    kill_at 0 restore_apps >/dev/null 2>&1
    got="$(lost_state)"
    [[ "$(stat -f %Lp "${BREWAU_APPDIR}/Lost.app/Contents")" == 777 ]] || locked=1
    case "${got}" in
      # Unmarked is right for a signed app, one that still gets the normal check, and
      # one whose own run was only cleaning up.
      "original unmarked 0") [[ -n "${MOCK_TEAM}" || -z "${locked}" || -z "${leftover}" ]] || broken+=" trusted:${n}" ;;
      "original untrusted 0") [[ -z "${MOCK_TEAM}" || -n "${sweep_ditto_fails:-}" ]] || broken+=" untrusted:${n}" ;;
      *) broken+=" ${n}:${got// /-}" ;;
    esac
    whole_app || broken+=" gone:${n}"
  done
  [[ ${n} -gt 8 && ${n} -lt 60 ]] || broken+=" steps:${n}"
  echo "$1:${broken}"
}
check "lock signed:" "$(MOCK_TEAM=TEAM1 kill_sweep "lock signed" lock 2>/dev/null)" "a lock killed at any step loses nothing and stays trusted"
check "lock changed:" "$(MOCK_TEAM="" kill_sweep "lock changed" lock 2>/dev/null)" "nor does it make a changed app trusted"
check "restore:" "$(MOCK_TEAM=TEAM1 kill_sweep restore partial 2>/dev/null)" "a restore killed at any step loses nothing"
check "restore copied:" "$(MOCK_TEAM=TEAM1 kill_sweep "restore copied" copied 2>/dev/null)" "also when the first run had finished its copy"
check "restore changed:" "$(MOCK_TEAM="" kill_sweep "restore changed" partial 2>/dev/null)" "and never makes a changed app trusted"
check "restore failing:" "$(sweep_ditto_fails=1; MOCK_TEAM=TEAM1 kill_sweep "restore failing" partial 2>/dev/null)" "nor does one whose copy fails lose it"

# An app only in new/ is an unfinished copy; the original is not in staging.
staged_app
mkdir -p "${STAGED}/app-copy.AAAAAA/old" "${STAGED}/app-copy.AAAAAA/new/Lost.app/Contents"
rm -rf "${BREWAU_APPDIR}/Lost.app"
restore_fixture >/dev/null 2>&1
check "0 gone unmarked 0" "$? $(lost_state)" "an unfinished copy alone is discarded, not installed"

# Names and links in staging are not trusted.
staged_app
rm -rf "${BREWAU_APPDIR}/Lost.app"
mkdir -p "${STAGED}/app-copy.BBBBBB/old" "${STAGED}/app-copy.CCCCCC/old/Lost.app" "${STAGED}/app-copy.DDDDDD/old/tool" \
  "${WORK}/planted/old/Lost.app/Contents"
ln -s "${WORK}/planted/old/Lost.app" "${STAGED}/app-copy.BBBBBB/old/Lost.app"
chmod 777 "${STAGED}/app-copy.CCCCCC"
ln -s "${WORK}/planted" "${STAGED}/app-copy.EEEEEE"
restore_fixture >/dev/null 2>&1
check "1 gone unmarked 4 yes" "$? $(lost_state) $([[ -d "${WORK}/planted/old/Lost.app/Contents" ]] && echo yes)" \
  "symlinks, writable staging directories and other names are left alone"
rm -rf "${WORK}/planted"

# A lock step that lives on after its shell was killed, here as a child without the staging path in
# its arguments: nothing shows in a process list that it still works there, as between two tools.
orphaned() (
  BREWAU_STAGING_DIR="${STAGED}"
  brewau_app_team() { return 1; }
  ditto() {
    /usr/bin/perl -e 'kill "KILL", getppid; open(my $f, ">", $ARGV[0]); print $f $$; close $f; sleep 60' "${WORK}/survivor"
  }
  "$@"
)
survivor() {
  local i
  for ((i = 0; i < 200; i++)); do [[ -s "${WORK}/survivor" ]] && break; sleep 0.05; done
  survivor_pid="$(cat "${WORK}/survivor")"
  /bin/rm -f "${WORK}/survivor"
  kill -0 "${survivor_pid}"
}
# It is not this shell's child, so wait cannot be used.
end_survivor() {
  local i
  kill "${survivor_pid}"
  for ((i = 0; i < 200; i++)); do kill -0 "${survivor_pid}" 2>/dev/null || return 0; sleep 0.05; done
}
staged_app
orphaned brewau_lock_app "${BREWAU_APPDIR}/Lost.app" >/dev/null 2>&1
survivor
check "0 gone unmarked 1" "$? $(lost_state)" "the shell that locks an app is dead, what it started is not"
got="$(MOCK_TEAM=TEAM1 restore_fixture 2>&1)"
check "1 gone unmarked 1 yes" "$? $(lost_state) $([[ "${got}" == *"another process still uses ${STAGED}/app-copy."* ]] && echo yes || echo "${got}")" \
  "an app is left alone while anything that a killed lock step started still lives"
end_survivor
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "and restored once that has ended"
# The same for a restore that was killed, also in a directory of an older version, without a lock file.
older_staging() { staged_app; interrupted_lock ditto 2>/dev/null; /bin/rm -f "${STAGED}"/app-copy.*/lock; }
older_staging
orphaned restore_apps >/dev/null 2>&1
survivor
restore_fixture >/dev/null 2>&1
check "1 gone untrusted 1" "$? $(lost_state)" "a restore leaves alone what a killed restore still works on"
end_survivor
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "and finishes its work once that has ended"
staged_app
interrupted_lock ditto 2>/dev/null
/bin/rm -f "${STAGED}"/app-copy.*/lock
mkdir "$(echo "${STAGED}"/app-copy.*)/lock"
got="$(restore_fixture 2>&1)"
check "1 gone unmarked 1 yes" "$? $(lost_state) $([[ "${got}" == *"could not lock ${STAGED}/app-copy."* ]] && echo yes || echo "${got}")" \
  "an app is left alone if its staging directory cannot be locked"

# A lock step that cannot take the lock changes nothing, also not what whoever holds it works with.
staged_app
chflags uchg "${BREWAU_APPDIR}/Lost.app"
(BREWAU_STAGING_DIR="${STAGED}"; brewau_lock_staging() { : >"$1/lock"; return 75; }; brewau_lock_app "${BREWAU_APPDIR}/Lost.app") >/dev/null 2>&1
check "1 original unmarked 1 lock uchg" \
  "$? $(lost_state) $(ls -A "${STAGED}"/app-copy.*) $(stat -f %Sf "${BREWAU_APPDIR}/Lost.app")" \
  "without the lock, an app keeps its flags and the staging directory stays"
chflags nouchg "${BREWAU_APPDIR}/Lost.app"
restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "a restore removes that directory"
mkdir -m 700 "${STAGED}/app-copy.AAAAAA"
restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "and one without anything in it"

# Older versions do not take the lock. A process with the path in its arguments means it is not a leftover.
older_staging
/usr/bin/perl -e 'sleep 30' "$(echo "${STAGED}"/app-copy.*)/old/Lost.app" & staging_pid=$!
sleep 0.3
restore_fixture >/dev/null 2>&1
check "1 gone unmarked 1" "$? $(lost_state)" "an app another process still works on is left alone"
# As a restore leaves it that was killed before it changed anything.
: >"$(echo "${STAGED}"/app-copy.*)/lock"
restore_fixture >/dev/null 2>&1
check "1 gone unmarked 1" "$? $(lost_state)" "also if there is a lock file, which that process does not hold"
kill "${staging_pid}" 2>/dev/null
wait "${staging_pid}" 2>/dev/null
# One process whose arguments are not valid UTF-8 makes pgrep -f give up in a UTF-8 locale.
bad_argv() { exec /usr/bin/perl -e 'sleep 30' "$(printf '\xff\xfe')"; }
in_utf8() ( unset LC_ALL LC_CTYPE; export LANG=en_US.UTF-8; "$@" )
# Waits until background process $1 runs a command line with $2 in it.
running() {
  local i
  for ((i = 0; i < 200; i++)); do
    [[ "$(ps -ww -o command= -p "$1")" == *"$2"* ]] && return
    sleep 0.05
  done
}
older_staging
bad_argv & bad_argv_pid=$!
/usr/bin/perl -e 'sleep 30' "$(echo "${STAGED}"/app-copy.*)/old/Lost.app" & staging_pid=$!
running "${bad_argv_pid}" "perl -e sleep 30"
running "${staging_pid}" /old/Lost.app
in_utf8 restore_fixture >/dev/null 2>&1
check "1 gone unmarked 1" "$? $(lost_state)" "also while another process has arguments that are not UTF-8"
kill "${staging_pid}" 2>/dev/null
wait "${staging_pid}" 2>/dev/null
# Without the C locale the search would fail, and nobody could restore anything.
MOCK_TEAM=TEAM1 in_utf8 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "such a process alone does not keep an app from being restored"
check "yes" "$(kill -0 "${bad_argv_pid}" 2>/dev/null && echo yes)" "while it was running"
kill "${bad_argv_pid}" 2>/dev/null
wait "${bad_argv_pid}" 2>/dev/null
# Only exit status 1 means that no process was found.
older_staging
got="$(pgrep() { return 3; }; restore_fixture 2>&1)"
check "1 gone unmarked 1" "$? $(lost_state)" "an app is left alone if the processes cannot be checked"
check "yes" "$([[ "${got}" == *"could not check whether a process still uses ${STAGED}/app-copy."*"(pgrep exit 3)"* ]] && echo yes || echo "${got}")" \
  "and the log says so"
# Any user can put that path in a command line, also in that of a set-uid root program such as top.
(exec -a "$(echo "${STAGED}"/app-copy.*)/" /usr/bin/top -l 0 -s 100) >/dev/null 2>&1 & staging_pid=$!
running "${staging_pid}" "/app-copy."
check "0" "$(ps -o uid= -p "${staging_pid}" | tr -d ' ')" "top runs as root for this user"
got="$(
  # Searches as root would: for user 0 instead of this one.
  pgrep() { /usr/bin/pgrep "${@/#$(id -u)/0}"; }
  MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
  lost_state
)"
check "original unmarked 0" "${got}" "another user's process cannot block a restore, not even a set-uid one"
kill "${staging_pid}" 2>/dev/null
wait "${staging_pid}" 2>/dev/null
# Without the mock, top has the real user that is searched for, but not the effective one.
older_staging
(exec -a "$(echo "${STAGED}"/app-copy.*)/" /usr/bin/top -l 0 -s 100) >/dev/null 2>&1 & staging_pid=$!
running "${staging_pid}" "/app-copy."
MOCK_TEAM=TEAM1 restore_fixture >/dev/null 2>&1
check "0 original unmarked 0" "$? $(lost_state)" "nor can one that only has the right real user"
kill "${staging_pid}" 2>/dev/null
wait "${staging_pid}" 2>/dev/null
plain_staged="${STAGED}"
STAGED="${WORK}/sta+ged(1)"
older_staging
/usr/bin/perl -e 'sleep 30' "$(echo "${STAGED}"/app-copy.*)/old/Lost.app" & staging_pid=$!
sleep 0.3
restore_fixture >/dev/null 2>&1
check "1 gone unmarked 1" "$? $(lost_state)" "the path is matched literally"
kill "${staging_pid}" 2>/dev/null
wait "${staging_pid}" 2>/dev/null
rm -rf "${STAGED}"
STAGED="${plain_staged}"

# Restoring needs the operation lock, which every other staging run holds.
restore_locked() (
  BREWAU_STAGING_DIR="${STAGED}"
  BREWAU_STATE_DIR="${WORK}/lock-state"
  BREWAU_GROUP="$(id -gn)"
  mkdir -p "${BREWAU_STATE_DIR}"
  restore_apps() { echo "restored"; }
  with_setup_lock() {
    echo "${SETUP_LOCK##*/} ${SETUP_LOCK_OWNER} $1 $(stat -f '%Lp' "${SETUP_LOCK}") ${*: -1}"
    [[ "${MOCK_BUSY:-}" != 1 ]]
  }
  BREWAU_APPS_BASELINE=1
  restore_staged_apps
)
mkdir -p "${STAGED}/app-copy.AAAAAA"
check "operation.lock $(id -u) 10 600 1" "$(restore_locked)" "apps are restored under the operation lock"
check "1" "$(MOCK_BUSY=1; restore_locked >/dev/null; echo "$?")" "a busy lock restores nothing and is reported"
check "restored" "$(BREWAU_FINISH_SELF_UPDATE=1; restore_locked)" "deferred setup already holds that lock"
rm -rf "${STAGED:?}"/*
check "" "$(MOCK_BUSY=1; restore_locked)" "without leftovers the lock is not needed"
dispatch="$(sed -n '/^if \[\[ -z "${BREWAU_SETUP_TEST/,$p' "${PAYLOAD}/libexec/brewau-setup")"
check "yes" "$(grep -Eq '^ *install \|.*\| trust-app\b.*\)$' <<<"${dispatch}" && echo yes)" \
  "trust-app, which stages apps too, holds the setup lock"
check "0" "$( (BREWAU_STAGING_DIR="${WORK}/deleted"; restore_staged_apps); echo "$?")" "an uninstall that already deleted the staging directory can be resumed"

# Uninstall puts the app back before it hands apps over and deletes the staging directory.
uninstall_staged() (
  BREWAU_ROOT="${WORK}/uninstall-root"
  BREWAU_STAGING_DIR="${BREWAU_ROOT}/var"
  UNINSTALL_PROGRESS="${BREWAU_ROOT}/etc/uninstall-progress"
  ORIGINAL_OWNER_FILE="${BREWAU_ROOT}/etc/original-owner"
  HOMEBREW_PREFIX_PATH="${WORK}/uninstall-prefix"
  BREWAU_SUDOERS="${WORK}/uninstall-sudoers" BREWAU_PLIST="${WORK}/none" FINISH_PLIST="${WORK}/none"
  BREWAU_PATHS_D="${WORK}/none" NEWSYSLOG_CONF="${WORK}/none"
  mkdir -p "${BREWAU_ROOT}/etc" "${HOMEBREW_PREFIX_PATH}"
  /bin/mv "${STAGED}" "${BREWAU_STAGING_DIR}" || return 1
  # The root services' cache is next to the staged apps.
  mkdir -m 700 "${BREWAU_STAGING_DIR}/root-cache" || return 1
  id -un >"${ORIGINAL_OWNER_FILE}"
  # Never touch anything outside the test directory.
  rm() { local arg; for arg in "$@"; do [[ "${arg}" != "${WORK}"/* ]] || /bin/rm -rf "${arg}"; done; }
  id() { if [[ "$1" == -G ]]; then echo 80; else /usr/bin/id "$@"; fi; }
  brewau_managed() { return 1; }
  launchctl() { [[ "$*" == "print system" ]]; }
  prefix_unlink_shared() { echo "unlinked for $1" >"${WORK}/unlinked"; }
  [[ -z "${MOCK_PROGRESS:-}" ]] || printf "${MOCK_PROGRESS}" "$(stat -f '%d:%i' "${HOMEBREW_PREFIX_PATH}")" >"${UNINSTALL_PROGRESS}"
  for f in dscl dseditgroup pkgutil dscacheutil stop_service_processes restore_users remove_brew_env \
    prefix_check_locked prefix_check_parent return_prefix; do eval "${f}() { :; }"; done
  return_cask_apps() { [[ -d "${BREWAU_APPDIR}/Lost.app" ]] && echo "returned"; }
  restore_staged_apps() { restore_fixture; }
  restore_fixture() { brewau_app_team() { return 1; }; restore_apps; }
  cmd_uninstall
)
staged_app
interrupted_lock ditto 2>/dev/null
got="$(uninstall_staged 2>&1)"
check "0 original yes no" "$? $(cat "${BREWAU_APPDIR}/Lost.app/Contents/run" 2>/dev/null) $(grep -qx returned <<<"${got}" && echo yes || echo "${got}") $([[ -e "${WORK}/uninstall-root" ]] && echo yes || echo no)" \
  "uninstall restores a staged app before it deletes the staging directory"
staged_app
interrupted_lock ditto 2>/dev/null
mkdir -p "${BREWAU_APPDIR}/Lost.app"
got="$(uninstall_staged 2>&1)"
check "1 1" "$? $(find "${WORK}/uninstall-root/var" -path '*/old/Lost.app' | wc -l | tr -d ' ')" \
  "uninstall stops rather than delete an app it could not put back"
rm -rf "${WORK}/uninstall-root" "${BREWAU_APPDIR}/Lost.app"
# An uninstall that earlier stopped at a hard link has written only the header.
mkdir -p "${STAGED}"
check "unlinked for $(id -u)" "$(MOCK_PROGRESS='prefix\t%s\t501\t80\n' uninstall_staged >/dev/null 2>&1; cat "${WORK}/unlinked")" \
  "uninstall separates hard links before it returns any directory, also on a retry"
rm -f "${WORK}/unlinked"
mkdir -p "${STAGED}"
check "vanilla" "$(MOCK_PROGRESS='prefix\t%s\t501\t80\nready\t1:1\tx\n' uninstall_staged 2>&1 | grep -o vanilla; cat "${WORK}/unlinked" 2>/dev/null)" \
  "but not once a directory may belong to the owner again"
rm -rf "${WORK}/uninstall-prefix" "${STAGED}"

# --- prefix ownership: repair only mismatched entries ------------------------
mkdir -p "${WORK}/tools" "${WORK}/protected-prefix/Cellar/tart/Tart.app/Contents" "${WORK}/external"
PROTECTED="${WORK}/protected-prefix/Cellar/tart/Tart.app"
touch "${PROTECTED}/Contents/CodeResources" "${WORK}/external/marker"
ln -s "${WORK}/external" "${WORK}/protected-prefix/link"
cat >"${WORK}/tools/chown" <<'CHOWN'
#!/bin/bash
printf '%s\n' "$@" >>"${0%/*}/chown.calls"
for path in "$@"; do
  case "$path" in
    */CodeResources)
      if [[ "$(stat -f %Lp "${path%/*}")" != 755 ]] || /usr/bin/find -P "${path%/*}" -maxdepth 0 -acl -print | grep -q .; then
        echo "chown reached a file before its parent was secured" >&2
        exit 1
      fi
      echo "chown: $path: Operation not permitted" >&2
      exit 1
      ;;
  esac
done
CHOWN
chmod +x "${WORK}/tools/chown"
prefix_repair() (
  PATH="${WORK}/tools:${PATH}"
  HOMEBREW_PREFIX_PATH="${WORK}/protected-prefix"
  BREWAU_USER="$(id -un)"
  ORIGINAL_MODES_FILE="${WORK}/prefix-modes"
  # Use the test user's group as the expected group, or wheel to simulate a mismatch.
  find() {
    local expected_group="${group}" arg args=()
    [[ " $* " == *" -links 1 "* ]] || expected_group="$(id -gn)"
    for arg in "$@"; do
      [[ "${arg}" != admin ]] || arg="${expected_group}"
      args+=("${arg}")
    done
    /usr/bin/find "${args[@]}"
  }
  install() { :; }
  chown() { :; }
  local group="$1"
  take_over_prefix
)
prefix_shared_scan() (
  HOMEBREW_PREFIX_PATH="${WORK}/protected-prefix"
  prefix_unlink_shared "" ! -group "${group}"
)
got="$(prefix_repair "$(id -gn)" 2>&1)"
check "0" "$?" "repair succeeds when already-correct app files would reject a chown"
check "yes" "$([[ ! -e "${WORK}/tools/chown.calls" ]] && echo yes || echo no)" "chown never sees the correctly owned protected bundle"
chmod g+w "${PROTECTED}/Contents"
chmod +a "everyone allow add_file" "${PROTECTED}/Contents"
got="$(prefix_repair wheel 2>&1)"
check "1" "$?" "repair stops when a required group change is denied"
check "yes" "$([[ "${got}" == *"${PROTECTED}/Contents/CodeResources"*"Operation not permitted"*"macOS App Management"* ]] && echo yes || echo "${got}")" \
  "repair identifies the protected file and possible App Management denial"
check "yes" "$(grep -qxF -- '-h' "${WORK}/tools/chown.calls" && ! grep -qF 'link/marker' "${WORK}/tools/chown.calls" && echo yes)" \
  "ownership changes never follow the prefix symlink"

# A shared inode is never changed: the prefix gets a copy of its own.
rm -rf "${WORK}/protected-prefix/Cellar/tart"
rm -f "${WORK}/tools/chown.calls"
KEG="${WORK}/protected-prefix/Cellar/postgresql"
LINKS="${WORK}/protected-prefix/Cellar/postgresql/tz"
mkdir -p "${LINKS}"
echo marker >"${WORK}/external/marker"
chmod 664 "${WORK}/external/marker"
ln "${WORK}/external/marker" "${WORK}/protected-prefix/shared"
echo zone >"${LINKS}/Poland"
chmod 664 "${LINKS}/Poland"
ln "${LINKS}/Poland" "${LINKS}/Warsaw"
ln "${LINKS}/Poland" "${KEG}/with"$'\n'"newline"
ln -s "${WORK}/external/marker" "${WORK}/external/symlink"
ln -P "${WORK}/external/symlink" "${LINKS}/symlink"
: >"${WORK}/prefix-modes"
external_inode="$(stat -f '%i' "${WORK}/external/marker")"
got="$(prefix_repair "$(id -gn)" 2>&1)"
check "0 " "$? ${got}" "takeover succeeds with hard links inside and outside the prefix"
check "664 1 ${external_inode} marker" "$(stat -f '%Lp %l %i' "${WORK}/external/marker") $(cat "${WORK}/external/marker")" \
  "takeover leaves the external inode alone"
check "644 1 marker" "$(stat -f '%Lp %l' "${WORK}/protected-prefix/shared") $(cat "${WORK}/protected-prefix/shared")" \
  "and the prefix has a locked copy of it"
check "644 1 zone 644 1 zone" "$(stat -f '%Lp %l' "${LINKS}/Poland") $(cat "${LINKS}/Poland") $(stat -f '%Lp %l' "${LINKS}/Warsaw") $(cat "${LINKS}/Warsaw")" \
  "links within the prefix are separated and locked"
check "644 1" "$(stat -f '%Lp %l' "${KEG}/with"$'\n'"newline")" "also with a newline in the name"
check "664 ${LINKS}/Poland|664 ${LINKS}/Warsaw|664 ${WORK}/protected-prefix/shared" \
  "$(grep -F '664 ' "${WORK}/prefix-modes" | sort | paste -sd '|' -)" "the original mode of every copy is recorded for uninstall"
check "" "$(find "${WORK}" -maxdepth 1 \( -name 'prefix-links.*' -o -name 'unlink-copy.*' \))" "nothing is left in the staging directory"
# Repair after brew installed another keg with hard links: only the group differs.
echo two >"${LINKS}/one"
ln "${LINKS}/one" "${LINKS}/two"
got="$(group=wheel prefix_shared_scan 2>&1)"
check "0 1 1" "$? $(stat -f %l "${LINKS}/one" "${LINKS}/two" | paste -sd ' ' -)" "a wrong group alone is enough to separate links"

# Interrupted between two copies: the next run finishes the rest.
ln -f "${LINKS}/one" "${LINKS}/two"
ln -f "${LINKS}/one" "${LINKS}/three"
chmod 664 "${LINKS}/one"
echo flagged >"${LINKS}/zz-flagged"
chmod 664 "${LINKS}/zz-flagged"
ln "${LINKS}/zz-flagged" "${WORK}/external/flagged"
chflags uchg "${WORK}/external/flagged"
got="$(prefix_repair "$(id -gn)" 2>&1)"
check "1 yes" "$? $([[ "${got}" == *"could not replace hard-linked file ${LINKS}/zz-flagged: Operation not permitted"* ]] && echo yes || echo "${got}")" \
  "takeover stops at a hard link it cannot replace"
check "664 2" "$(stat -f '%Lp %l' "${WORK}/external/flagged")" "without changing it"
chflags nouchg "${WORK}/external/flagged"
got="$(prefix_repair "$(id -gn)" 2>&1)"
check "0 644 1 644 1 644 1" "$? $(stat -f '%Lp %l' "${LINKS}/one" "${LINKS}/two" "${LINKS}/three" | paste -sd ' ' -)" \
  "and the next run finishes it"

# A program that writes to a shared file would go on writing to the old inode.
shared_open() { got="$(prefix_repair "$(id -gn)" 2>&1)"; }
open_shared() {
  rm -f "${WORK}/opened"
  /usr/bin/perl -e 'open(my $f, $ARGV[0], $ARGV[1]) or die; open(my $r, ">", $ARGV[2]); close $r; sleep 60' "$1" "$2" "${WORK}/opened" &
  open_pid=$!
  for ((i=0; i<100; i++)); do [[ -e "${WORK}/opened" ]] && break; sleep 0.05; done
}
close_shared() { kill "${open_pid}"; wait "${open_pid}" 2>/dev/null; }
IN_USE="${LINKS}/in use"$'\n'"db"
for open_mode in '>>' '+<' '<'; do
  rm -f "${IN_USE}" "${WORK}/external/db"
  echo data >"${IN_USE}"
  chmod 664 "${IN_USE}"
  ln "${IN_USE}" "${WORK}/external/db"
  open_shared "${open_mode}" "${WORK}/external/db"
  shared_open
  status=$?
  if [[ "${open_mode}" == '<' ]]; then
    check "0 1" "${status} $(stat -f %l "${IN_USE}")" "a shared file that is only read does not block setup"
  else
    check "1 2 yes" "${status} $(stat -f %l "${IN_USE}") $([[ "${got}" == *"in use"*"db is open for writing by perl (pid ${open_pid})"*"Stop that program"* ]] && echo yes || echo "${got}")" \
      "a shared file open with ${open_mode}, by its other name, is not replaced"
  fi
  close_shared
done
rm -f "${IN_USE}" "${WORK}/external/db"
echo 'int sleep(int); int main(void) { return sleep(60); }' >"${WORK}/tool.c"
/usr/bin/cc -w -o "${WORK}/external/tool" "${WORK}/tool.c"
chmod 775 "${WORK}/external/tool"
ln "${WORK}/external/tool" "${LINKS}/tool"
"${LINKS}/tool" & open_pid=$!
shared_open
check "0 1 yes" "$? $(stat -f %l "${LINKS}/tool") $(kill -0 "${open_pid}" 2>/dev/null && echo yes)" "nor does a running program"
close_shared
# A linked symlink is not the file it points at.
echo log >"${WORK}/external/log"
ln -s "${WORK}/external/log" "${WORK}/external/loglink"
ln -P "${WORK}/external/loglink" "${LINKS}/loglink"
chmod -h g+w "${LINKS}/loglink"
open_shared '>>' "${WORK}/external/log"
got="$(printf '%s\0' "${LINKS}/loglink" | prefix_check_unused 2>&1)"
check "0 " "$? ${got}" "an open file behind a linked symlink does not count"
close_shared
rm -f "${LINKS}/loglink"
# Without a working lsof nothing is replaced.
for lsof in "${WORK}/missing" /usr/bin/true /usr/bin/false; do
  chmod 664 "${WORK}/external/log"
  ln -f "${WORK}/external/log" "${LINKS}/log"
  got="$(
    eval "$(declare -f prefix_check_unused | sed "s#/usr/sbin/lsof#${lsof}#")"
    prefix_repair "$(id -gn)" 2>&1
  )"
  check "1 2 yes" "$? $(stat -f %l "${LINKS}/log") $([[ "${got}" == *"could not check"* ]] && echo yes || echo "${got}")" "no replacement if lsof does not work: ${lsof##*/}"
done
rm -f "${LINKS}/log"
# More names than fit in one command line, with the open one last.
got="$(
  i=0
  echo data >"${WORK}/external/many"
  /usr/bin/perl -e 'my ($d, $f, $n) = @ARGV; mkdir $d; for (1..$n) { link($f, sprintf("%s/%s%05d", $d, "x" x 200, $_)) or die }' "${LINKS}/many" "${WORK}/external/many" 6000
  find "${LINKS}/many" -type f -print0 >"${WORK}/many-names"
  open_shared '>>' "${WORK}/external/many"
  prefix_check_unused <"${WORK}/many-names" 2>&1
  echo "rc $?"
  close_shared
  rm -rf "${LINKS}/many"
)"
check "yes" "$([[ "${got}" == *"is open for writing by perl"*"rc 1" ]] && echo yes || echo "${got}")" "thousands of names are checked"

# Someone else's private or set-ID file must not become the prefix owner's.
foreign_link() (
  HOMEBREW_PREFIX_PATH="${WORK}/protected-prefix"
  BREWAU_USER=_nobody_service
  find() {
    local arg args=()
    for arg in "$@"; do [[ "${arg}" != _nobody_service ]] || arg=daemon; args+=("${arg}"); done
    /usr/bin/find "${args[@]}"
  }
  prefix_unlink_shared "$1"
)
for foreign_mode in 600 4755; do
  chmod "${foreign_mode}" "${WORK}/external/marker"
  ln -f "${WORK}/external/marker" "${WORK}/protected-prefix/shared"
  got="$(foreign_link 1 2>&1)"
  check "1 2 yes" "$? $(stat -f %l "${WORK}/external/marker") $([[ "${got}" == *"${WORK}/protected-prefix/shared"* ]] && echo yes || echo "${got}")" \
    "another account's hard-linked file with mode ${foreign_mode} is refused, not copied"
done
got="$(foreign_link "$(id -u)" 2>&1)"
check "0 1 104755" "$? $(stat -f '%l %p' "${WORK}/protected-prefix/shared")" "the original owner's own file is copied with its mode"

# --- prefix directories are locked one level at a time ------------------------
LOCK="${WORK}/lock"
mkdir -p "${LOCK}/bin" "${LOCK}/stub" "${LOCK}/staging" "${LOCK}/outside"
chmod 777 "${LOCK}/outside"
other_group="$(id -G | tr ' ' '\n' | grep -vx "$(id -g)" | head -1)"
# Count each process, and let the test user's own group stand in for admin.
for tool in /usr/bin/find /usr/bin/stat /usr/sbin/chown /bin/chmod /usr/bin/chflags; do
  cat >"${LOCK}/bin/${tool##*/}" <<TOOL
#!/bin/bash
echo "${tool##*/}" >>"${LOCK}/calls"
args=()
for arg in "\$@"; do
  case "\${arg}" in admin|*:admin) arg="\${arg%admin}$(id -gn)" ;; esac
  args+=("\${arg}")
done
exec ${tool} "\${args[@]}"
TOOL
  chmod +x "${LOCK}/bin/${tool##*/}"
done
lock_dirs() (
  PATH="${LOCK}/bin:${PATH}"
  HOMEBREW_PREFIX_PATH="${LOCK}/prefix"
  BREWAU_STAGING_DIR="${LOCK}/staging"
  ORIGINAL_MODES_FILE="${LOCK}/modes"
  BREWAU_USER="$(id -un)"
  eval "$(declare -f brewau_lock_path | sed -E 's#/usr/s?bin/|/bin/##g')"
  "${@:-prefix_lock_directories}"
)
# Replace one tool for a single run: stub NAME BODY FUNCTION.
lock_stub() {
  printf '#!/bin/bash\n%s\n' "$2" >"${LOCK}/stub/$1"
  chmod +x "${LOCK}/stub/$1"
  PATH="${LOCK}/stub:${PATH}"
  "$3"
}
lock_tree() {
  local p="${LOCK}/prefix"
  rm -rf "${p}" "${LOCK}/modes" "${LOCK}"/stub/*
  mkdir -p "${p}/Cellar/with  space/-dash/deep" "${p}/Cellar/new"$'\n'"line/below" "${p}/locked/open/acl" \
    "${p}/group/only" "${p}/-top" "${p}/gone"
  ln -s "${LOCK}/outside" "${p}/link"
  chmod 775 "${p}" "${p}/Cellar/with  space" "${p}/Cellar/with  space/-dash/deep" "${p}/-top" "${p}/gone"
  chmod 777 "${p}/Cellar" "${p}/Cellar/new"$'\n'"line" "${p}/Cellar/new"$'\n'"line/below" "${p}/locked/open"
  chmod 2775 "${p}/Cellar/with  space/-dash"
  chmod 755 "${p}/locked" "${p}/group" "${p}/group/only" "${p}/locked/open/acl"
  chgrp "${other_group}" "${p}/group" "${p}/group/only" "${p}/Cellar/with  space"
  chmod +a "everyone allow add_file" "${p}/locked/open/acl"
  chmod +a "everyone allow add_file" "${p}/Cellar/with  space"
}
lock_state() {
  find -P "${LOCK}/prefix" "${LOCK}/outside" -exec stat -f '%Sp %Sg %N' {} +
  find -P "${LOCK}/prefix" -acl -print
}
# What uninstall reads: the last line for each path.
lock_modes() { awk '{ m = $1; sub(/^[0-9]+ /, ""); last[$0] = m } END { for (p in last) print last[p], p }' "${LOCK}/modes" | sort; }
# The loop before batches, as the reference for the record and the result.
lock_one_by_one() {
  local dir
  while :; do
    find -P "${HOMEBREW_PREFIX_PATH}" -type d \
      \( ! -user "${BREWAU_USER}" -o ! -group admin -o -perm -g+w -o -perm -o+w -o -acl \) -prune -print0 >"${LOCK}/scan"
    [[ -s "${LOCK}/scan" ]] || return 0
    while IFS= read -r -d '' dir; do
      find -P "${dir}" -maxdepth 0 ! -path $'*\n*' \( -perm -g+w -o -perm -o+w \) \
        -exec stat -f '%Lp %N' {} + >>"${ORIGINAL_MODES_FILE}" || return 1
      prefix_chown "${BREWAU_USER}" "${dir}" -maxdepth 0 || return 1
      prefix_permission_change brewau_lock_path "${dir}" || return 1
    done <"${LOCK}/scan"
  done
}
lock_tree
lock_dirs lock_one_by_one
check "0" "$?" "the reference loop locks the tree"
want_state="$(lock_state)"
want_modes="$(cat "${LOCK}/modes")"
want_last="$(lock_modes)"
lock_tree
got="$(lock_dirs 2>&1)"
check "0 " "$? ${got}" "several levels with mixed groups, modes, ACLs and odd names are locked"
check "${want_state}" "$(lock_state)" "batches leave the same owners, modes and ACLs, and do not follow a symlink"
check "${want_modes}" "$(cat "${LOCK}/modes")" "batches record the same modes in the same order"
check "0 yes" "$(grep -c 'line' "${LOCK}/modes") $(grep -qF "775 ${LOCK}/prefix/-top" "${LOCK}/modes" && echo yes)" \
  "a name with a newline is not recorded"
check "" "$(ls -A "${LOCK}/staging")" "the scan file is removed"

# Each batch asks for three changes (flags, owner, lock), on three levels.
lock_kill_at() {
  local calls=0
  eval "real_$(declare -f prefix_permission_change)"
  prefix_permission_change() {
    calls=$((calls + 1))
    [[ ${calls} -ne ${kill_at} ]] || kill -9 "$(exec /bin/sh -c 'echo $PPID')"
    real_prefix_permission_change "$@"
  }
  prefix_lock_directories
}
for kill_at in 1 2 3 4 5 6 7 8 9; do
  lock_tree
  { lock_dirs lock_kill_at; } >/dev/null 2>&1
  status=$?
  lock_dirs
  check "137 0" "${status} $?" "a run killed at change ${kill_at} can be resumed"
  check "${want_state}" "$(lock_state)" "resuming after change ${kill_at} locks everything"
  check "${want_last}" "$(lock_modes)" "resuming after change ${kill_at} keeps the original modes"
done
# The next run removes what a killed one left, but only its own regular files.
rm -f "${LOCK}"/staging/*
echo keep >"${LOCK}/outside/kept"
touch "${LOCK}/staging/prefix-dirs.aaaaaa" "${LOCK}/staging/prefix-dirs.bbbbbb" "${LOCK}/staging/other"
mkdir "${LOCK}/staging/prefix-dirs.folder"
ln -s "${LOCK}/outside/kept" "${LOCK}/staging/prefix-dirs.linked"
lock_dirs
check "0 other prefix-dirs.folder prefix-dirs.linked keep" \
  "$? $(ls -A "${LOCK}/staging" | paste -sd ' ' -) $(cat "${LOCK}/outside/kept")" "scan files of a killed run are removed"
rm -rf "${LOCK}"/staging/*

# With a user flag set, not even root can change the owner.
lock_files() { prefix_chown "${BREWAU_USER}" "${HOMEBREW_PREFIX_PATH}" ! -type d -links 1; }
lock_tree
echo data >"${LOCK}/prefix/group/file"
echo data >"${LOCK}/prefix/group/append"
echo data >"${LOCK}/outside/shared"
ln "${LOCK}/outside/shared" "${LOCK}/prefix/group/shared"
ln -s "${LOCK}/outside/kept" "${LOCK}/prefix/group/link"
chgrp -h "${other_group}" "${LOCK}/prefix/group/"* "${LOCK}/outside/kept"
chflags uchg "${LOCK}/prefix/group/only" "${LOCK}/prefix/group/file" "${LOCK}/outside/shared" "${LOCK}/outside/kept"
chflags uappnd "${LOCK}/prefix/group/append"
chflags uchg "${LOCK}/prefix/group"
lock_shared_group="$(stat -f %Sg "${LOCK}/outside/shared")"
got="$(lock_dirs 2>&1)"
check "0 - -" "$? $(stat -f %Sf "${LOCK}/prefix/group" "${LOCK}/prefix/group/only" | paste -sd ' ' -)${got}" "directories with a user flag are locked"
got="$(lock_dirs lock_files 2>&1)"
check "0 - -" "$? $(stat -f %Sf "${LOCK}/prefix/group/file" "${LOCK}/prefix/group/append" | paste -sd ' ' -)${got}" "files with a user flag change owner"
check "$(id -gn) $(id -gn)" "$(stat -f %Sg "${LOCK}/prefix/group/only" "${LOCK}/prefix/group/file" | paste -sd ' ' -)" "to the expected owner"
check "uchg uchg" "$(stat -f %Sf "${LOCK}/outside/shared" "${LOCK}/outside/kept" | paste -sd ' ' -)" \
  "a file outside the prefix keeps its flags, whether hard-linked or symlinked"
# Even if a scanned directory is replaced by such a hard link.
lock_replaced() {
  prefix_lock_batch "${LOCK}/prefix/group/shared"
}
lock_dirs lock_replaced >/dev/null 2>&1
check "uchg ${lock_shared_group}" "$(stat -f '%Sf %Sg' "${LOCK}/outside/shared")" "also when it took a directory's place after the scan"
chflags -R nouchg,nouappnd "${LOCK}/prefix" "${LOCK}/outside"
rm -f "${LOCK}/outside/"*

# A directory that disappears after the scan stops the run before that level changes.
lock_vanish() {
  local scans=0
  find() {
    command find "$@" || return
    [[ " $* " != *" -print0 "* ]] || scans=$((scans + 1))
    [[ ${scans} -ne 2 || ! -d "${LOCK}/prefix/gone" ]] || rmdir "${LOCK}/prefix/gone"
  }
  prefix_lock_directories
}
lock_tree
got="$(lock_dirs lock_vanish 2>&1)"
check "1 yes 777" "$? $([[ "${got}" == *"/gone: No such file"* ]] && echo yes || echo "${got}") $(stat -f %Lp "${LOCK}/prefix/Cellar")" \
  "a directory that disappears between scan and change stops the run"
lock_dirs
check "0 755" "$? $(stat -f %Lp "${LOCK}/prefix/Cellar")" "and the next run finishes"

# Any failed step stops before the level below, and still points to App Management.
lock_denied() { lock_stub chmod 'echo "chmod: /x/Foo.app/Contents: Operation not permitted" >&2; exit 1' prefix_lock_directories; }
lock_tree
got="$(lock_dirs lock_denied 2>&1)"
check "1 yes 775 777" "$? $([[ "${got}" == *"macOS App Management"* ]] && echo yes || echo "${got}") $(stat -f %Lp "${LOCK}/prefix" "${LOCK}/prefix/Cellar" | paste -sd ' ' -)" \
  "a denied change stops the run and gives the App Management hint"

# A change that reports success but does nothing must not be tried forever.
lock_stuck() {
  local scans=0
  find() {
    [[ " $* " != *" -print0 "* ]] || scans=$((scans + 1))
    [[ ${scans} -le 20 ]] || exit 99
    command find "$@"
  }
  lock_stub chown 'exit 0' prefix_lock_directories
}
lock_tree
got="$(lock_dirs lock_stuck 2>&1)"
check "1 yes" "$? $([[ "${got}" == *"could not lock ${LOCK}/prefix/"* ]] && echo yes || echo "${got}")" \
  "a directory that stays unlocked stops the run and is named"

# Nor may directories that keep coming back while setup runs.
lock_returning() {
  prefix_unlocked_dirs() { printf '%s\0' "${LOCK}/prefix/again"; }
  prefix_lock_batch() { :; }
  prefix_lock_directories
}
got="$(lock_dirs lock_returning 2>&1)"
check "1 yes" "$? $([[ "${got}" == *"keep appearing, such as ${LOCK}/prefix/again" ]] && echo yes || echo "${got}")" \
  "directories that keep coming back stop the run and one is named"

rm -rf "${LOCK}/prefix"
mkdir -p "${LOCK}/prefix/"{0..19}/{0..99}
chmod -R 775 "${LOCK}/prefix"
rm -f "${LOCK}/calls" "${LOCK}/modes"
lock_dirs
check "0 2021 0" "$? $(wc -l <"${LOCK}/modes" | tr -d ' ') $(find "${LOCK}/prefix" -perm -g+w | wc -l | tr -d ' ')" "2000 directories are recorded and locked"
got="$(wc -l <"${LOCK}/calls" | tr -d ' ')"
check "yes" "$([[ ${got} -lt 100 ]] && echo yes || echo "${got}")" "without starting processes for each directory"
rm -rf "${LOCK}"

# --- uninstall validates the original owner before making any changes -----
got="$( (
  HOMEBREW_PREFIX_PATH="${WORK}/guard-prefix"
  mkdir -p "${HOMEBREW_PREFIX_PATH}"
  ORIGINAL_OWNER_FILE="${WORK}/handoff-owner"
  printf '%s\n' original-user >"${ORIGINAL_OWNER_FILE}"
  brewau_managed() { return 1; }
  id() {
    if [[ "$*" == "-u -- original-user" ]]; then echo 501
    elif [[ "$*" == "-G -- original-user" ]]; then echo "20 998"
    elif [[ "$*" == "-Gn -- original-user" ]]; then echo "staff admin"
    else return 1
    fi
  }
  launchctl() { echo "unexpected launchctl"; return 1; }
  rm() { echo "unexpected rm"; return 1; }
  cmd_uninstall
  ) 2>&1
)"
check "1" "$?" "uninstall refuses to return the prefix to a non-admin"
check "brewau: original Homebrew owner original-user is not a member of the local admin group (GID 80). Uninstall made no changes" \
  "${got}" "uninstall rejects the owner before touching any services or files"

# --- stable original owner identity ----------------------------------------
recorded_owner() (
  ORIGINAL_OWNER_FILE="${WORK}/identity-owner"
  local fixture_guid=A1234567-1234-ABCD-1234-123456789012
  printf 'former-name\n502\n%s\n' "${fixture_guid}" >"${ORIGINAL_OWNER_FILE}"
  dscl() {
    case "$2:$3:$4" in
      -list:/Users:GeneratedUID)
        [[ "$1" == . ]] || return 1
        if [[ "${deleted:-no}" == no ]]; then printf 'renamed-user\t%s\n' "${fixture_guid}"
        else printf 'former-name\t00000000-0000-0000-0000-000000000000\n'
        fi
        ;;
      -read:/Users/renamed-user:GeneratedUID) printf 'GeneratedUID: %s\n' "${fixture_guid}" ;;
      *) return 1 ;;
    esac
  }
  id() {
    if [[ "$*" == "-u -- renamed-user" || "$*" == "-u -- former-name" ]]; then echo 502
    elif [[ "$*" == "-G -- former-name" ]]; then echo "20 80"
    else return 1
    fi
  }
  case "$1" in
    renamed) original_owner ;;
    replaced)
      HOMEBREW_PREFIX_PATH="${WORK}/guard-prefix"
      brewau_managed() { return 1; }
      launchctl() { echo "unexpected launchctl"; return 1; }
      deleted=yes
      cmd_uninstall
      ;;
    legacy) printf 'former-name\n' >"${ORIGINAL_OWNER_FILE}"; original_owner ;;
  esac
)
check $'renamed-user\t502' "$(recorded_owner renamed)" "the recorded UUID resolves a renamed local owner"
got="$(recorded_owner replaced 2>&1)"
check "1" "$?" "uninstall refuses a deleted original account even when the short name was recorded"
check "brewau: the recorded original Homebrew account no longer exists or could not be verified. Uninstall made no changes" \
  "${got}" "uninstall stops before changes if the recorded identity cannot be verified"
check $'former-name\t' "$(recorded_owner legacy)" "name-only records still fall back to the recorded name"

# --- one setup lock for install, reload and uninstall -----------------------
SETUP_LOCK="${WORK}/setup.lock"
/usr/bin/perl -MFcntl=:flock -e '
  open my $lock, ">>", $ARGV[0] or die $!;
  flock($lock, LOCK_EX) or die $!;
  open my $ready, ">", $ARGV[1] or die $!;
  close $ready;
  sleep 10;
' "${SETUP_LOCK}" "${WORK}/setup-lock-ready" &
lock_pid=$!
for ((i=0; i<50; i++)); do
  [[ -e "${WORK}/setup-lock-ready" ]] && break
  sleep 0.02
done
got="$(with_setup_lock 0 /usr/bin/touch "${WORK}/setup-ran" 2>&1)"
check "yes" "$([[ "${got}" == *"setup is busy"* && ! -e "${WORK}/setup-ran" ]] && echo yes || echo "${got}")" \
  "another lifecycle operation holds the lock until it exits"
with_setup_lock 1 /usr/bin/touch "${WORK}/setup-ran" >"${WORK}/setup-wait.log" 2>&1
check "yes" "$(grep -Fq 'setup is busy' "${WORK}/setup-wait.log" && [[ ! -e "${WORK}/setup-ran" ]] && echo yes)" \
  "a deferred setup worker times out if the active operation still holds the lock"
with_setup_lock 5 /usr/bin/touch "${WORK}/setup-ran" &
wait_pid=$!
kill "${lock_pid}" 2>/dev/null
wait "${lock_pid}" 2>/dev/null
wait "${wait_pid}"
check "yes" "$([[ -e "${WORK}/setup-ran" ]] && echo yes)" "deferred setup runs after the lock is released"
rm -f "${WORK}/setup-ran"
with_setup_lock 0 /usr/bin/perl -MFcntl=:flock -e '
  open my $lock, "+<", $ARGV[0] or die $!;
  exit(flock($lock, LOCK_EX | LOCK_NB) ? 1 : 7)
' "${SETUP_LOCK}"
check "7" "$?" "the flock stays held through the worker and its status is returned"
rm -f "${SETUP_LOCK}"
ln -s "${WORK}/setup-target" "${SETUP_LOCK}"
got="$(with_setup_lock 0 /usr/bin/touch "${WORK}/setup-ran" 2>&1)"
check "yes" "$([[ "${got}" == *"could not open the setup lock"* && ! -e "${WORK}/setup-target" && ! -e "${WORK}/setup-ran" ]] && echo yes || echo "${got}")" \
  "a symlink lock is rejected before the setup worker starts"

# --- resume after an App Management refusal -------------------------------
HOMEBREW_PREFIX_PATH="${WORK}/retry-prefix"
ORIGINAL_MODES_FILE="${WORK}/retry-modes"
UNINSTALL_PROGRESS="${WORK}/retry-progress"
mkdir -p "${HOMEBREW_PREFIX_PATH}/already-returned" "${HOMEBREW_PREFIX_PATH}/tart.app"
touch "${HOMEBREW_PREFIX_PATH}/already-returned/file"
chmod 644 "${HOMEBREW_PREFIX_PATH}/already-returned/file"
printf '775 %s\n' "${HOMEBREW_PREFIX_PATH}/already-returned" "${HOMEBREW_PREFIX_PATH}/tart.app" >"${ORIGINAL_MODES_FILE}"
printf '664 %s\n' "${HOMEBREW_PREFIX_PATH}/already-returned/file" >>"${ORIGINAL_MODES_FILE}"
cat >"${WORK}/tools/uninstall-chown" <<'CHOWN'
#!/bin/bash
if [[ "$3" == */tart.app && ! -e "${0%/*}/app-management-granted" ]]; then
  echo "chown: $3: Operation not permitted" >&2
  exit 1
fi
[[ "$1" == -hn && "$2" =~ ^[0-9]+:[0-9]+$ ]] || exit 1
printf '%s\n' "$3" >>"${0%/*}/uninstall-chown.calls"
CHOWN
chmod +x "${WORK}/tools/uninstall-chown"
fixture_handoff() (
  local group=0
  [[ "$(id -g)" == 0 ]] && group=20
  eval "$(declare -f return_prefix | sed "s#/usr/sbin/chown#${WORK}/tools/uninstall-chown#g")"
  return_prefix "$(id -u)" "${group}"
)
got="$(fixture_handoff 2>&1)"
check "1" "$?" "uninstall stops when macOS refuses a required owner change"
check "yes" "$([[ "${got}" == *"${HOMEBREW_PREFIX_PATH}/tart.app"*"Terminal"*"App Management"*"Privacy & Security"*"continue where it stopped"* ]] && echo yes || echo "${got}")" \
  "uninstall identifies the denied path and tells the user how to resume"
check "775 775" "$(stat -f %Lp "${HOMEBREW_PREFIX_PATH}/already-returned" "${HOMEBREW_PREFIX_PATH}/tart.app" | paste -sd ' ' -)" \
  "the first directory was handed back and the pending directory mode changed before chown failed"
# A completed record must match the current inode, even within the same prefix.
mv "${HOMEBREW_PREFIX_PATH}/already-returned" "${WORK}/saved-returned"
mkdir "${HOMEBREW_PREFIX_PATH}/already-returned"
got="$(fixture_handoff 2>&1)"
check "yes" "$([[ "${got}" == *"completed directory has changed: ${HOMEBREW_PREFIX_PATH}/already-returned"* ]] && echo yes || echo "${got}")" \
  "replacement directory cannot be skipped by a completed record"
rmdir "${HOMEBREW_PREFIX_PATH}/already-returned"
mv "${WORK}/saved-returned" "${HOMEBREW_PREFIX_PATH}/already-returned"

# A short append must leave the preceding ready checkpoint usable.
printf 'done\tincomplete' >>"${UNINSTALL_PROGRESS}"
# Check that a retry neither descends into completed directories nor resets their files.
chmod 644 "${HOMEBREW_PREFIX_PATH}/already-returned/file"
touch "${WORK}/tools/app-management-granted"
: >"${WORK}/tools/uninstall-chown.calls"
got="$(fixture_handoff 2>&1)"
check "0" "$?" "uninstall discards the torn append and resumes after the user grants access"
check "644 775" "$(stat -f %Lp "${HOMEBREW_PREFIX_PATH}/already-returned/file" "${HOMEBREW_PREFIX_PATH}/tart.app" | paste -sd ' ' -)" \
  "the retry skips the completed subtree and finishes the refused handoff"
check "yes" "$(grep -Fxq "${HOMEBREW_PREFIX_PATH}/tart.app" "${WORK}/tools/uninstall-chown.calls" &&
  ! grep -Fq "${HOMEBREW_PREFIX_PATH}/already-returned" "${WORK}/tools/uninstall-chown.calls" && echo yes)" \
  "the retry only changes the refused directory and its unfinished ancestors"

mv "${HOMEBREW_PREFIX_PATH}" "${WORK}/previous-prefix"
mkdir -p "${HOMEBREW_PREFIX_PATH}/tart.app" "${HOMEBREW_PREFIX_PATH}/already-returned"
got="$(fixture_handoff 2>&1)"
check "0" "$?" "progress for a replaced prefix is discarded"
check "775 775" "$(stat -f %Lp "${HOMEBREW_PREFIX_PATH}/already-returned" "${HOMEBREW_PREFIX_PATH}/tart.app" | paste -sd ' ' -)" \
  "both directories in the replacement prefix are handed back"

# --- sudoers: only fixed agent verbs for members ------------------------------
sudoers="$(
  visudo() { return 0; }
  install() { cat "${@: -2:1}"; }
  BREWAU_SUDOERS="${WORK}/sudoers"
  write_sudoers
)"
check "%${BREWAU_USERS_GROUP} ALL=(root) NOPASSWD: ${BREWAU_LIBEXEC}/brewau-agent configure, ${BREWAU_LIBEXEC}/brewau-agent completions, ${BREWAU_LIBEXEC}/brewau-agent clear-blocked, ${BREWAU_LIBEXEC}/brewau-agent protect" \
  "$(grep -F "${BREWAU_LIBEXEC}/brewau-agent protect" <<<"${sudoers}")" "sudoers adds only the fixed protect verb"

# --- LaunchDaemons: fixed entry points, validation, and safe reload -----------
BREWAU_PLIST="${WORK}/launch/com.kastruppro.brewau.upgrade.plist"
# Not the installed brewau's: it may be updating itself right now.
BREWAU_SELF_UPDATE_MARKER="${WORK}/self-update.pid"
mkdir -p "${WORK}/launch" "${WORK}/loaded"
chown() { :; }
launchctl() {
  local label="${2##*/}"
  label="${label%.plist}"
  case "$1" in
    print)
      [[ -f "${WORK}/loaded/${label}" ]] || return 1
      echo "state = ${MOCK_JOB_STATE:-waiting}"
      ;;
    bootstrap) touch "${WORK}/loaded/$(basename "$3" .plist)"; echo bootstrap >>"${WORK}/launch-calls" ;;
    bootout) rm -f "${WORK}/loaded/${label}"; echo bootout >>"${WORK}/launch-calls" ;;
    *) return 1 ;;
  esac
}
write_launchdaemon
check "60" "$(plutil -extract StartInterval raw -o - "${WORK}/launch/com.kastruppro.brewau.scheduler.plist")" "scheduler checks once a minute"
check "scheduled" "$(plutil -extract ProgramArguments.1 raw -o - "${WORK}/launch/com.kastruppro.brewau.scheduler.plist")" "scheduler has a fixed entry point"
check "scan" "$(plutil -extract ProgramArguments.1 raw -o - "${WORK}/launch/com.kastruppro.brewau.scan.plist")" "manual scan has a fixed entry point"
check "upgrade" "$(plutil -extract ProgramArguments.1 raw -o - "${BREWAU_PLIST}")" "manual upgrade remains available"
cp "${WORK}/launch-calls" "${WORK}/launch-before"
write_launchdaemon
check "yes" "$(cmp -s "${WORK}/launch-before" "${WORK}/launch-calls" && echo yes)" "unchanged jobs are not reloaded"
printf '\n' >>"${BREWAU_PLIST}"
MOCK_JOB_STATE=running
check "fail" "$( (write_launchdaemon) >/dev/null 2>&1 && echo ok || echo fail)" "a running worker is never killed for reload"

# --- sync_tap_trust ------------------------------------------------------------
mkdir -p "${HOMEBREW_PREFIX_PATH}/Library/Homebrew/cmd"
touch "${HOMEBREW_PREFIX_PATH}/Library/Homebrew/cmd/trust.rb"
# A fake trust store: one tap still allowed, one removed, one custom remote.
printf '%s\n' acme/tools old/tap https://example.com/x.git >"${WORK}/trusted"
brew_as_service() {
  case "$1 $2" in
    "trust --tap")
      if [[ "${3:-}" == "--json=v1" ]]; then
        printf '[\n'; sed 's/.*/  "&",/' "${WORK}/trusted"; printf ']\n'
      else
        echo "$3" >>"${WORK}/trusted"
      fi
      ;;
    "untrust --tap") grep -vxF "$3" "${WORK}/trusted" >"${WORK}/t"; mv "${WORK}/t" "${WORK}/trusted" ;;
  esac
}
ALLOWED_TAPS="acme/tools openai/tools"
sync_tap_trust >/dev/null
check "acme/tools https://example.com/x.git openai/tools" "$(sort "${WORK}/trusted" | tr '\n' ' ' | sed 's/ $//')" \
  "allowed taps are trusted, removed ones untrusted, custom remotes left alone"
rm "${HOMEBREW_PREFIX_PATH}/Library/Homebrew/cmd/trust.rb"
ALLOWED_TAPS="new/tap"
sync_tap_trust >/dev/null
check "" "$(grep -x new/tap "${WORK}/trusted")" "Homebrew without brew trust is left alone"
# brewau-setup runs with errexit and pipefail; an empty store prints [].
touch "${HOMEBREW_PREFIX_PATH}/Library/Homebrew/cmd/trust.rb"
: >"${WORK}/trusted"
ALLOWED_TAPS="acme/tools"
check "ok acme/tools" "$( { (set -euo pipefail; sync_tap_trust >/dev/null; echo ok); cat "${WORK}/trusted"; } | tr '\n' ' ' | sed 's/ $//')" \
  "an empty trust store does not abort under set -euo pipefail"
brew_as_service() { return 1; }
check "ok" "$( (set -euo pipefail; sync_tap_trust >/dev/null 2>&1; echo ok) )" "a failing brew only warns"

# --- own tap in the configuration -------------------------------------------------
BREWAU_CONF="${WORK}/etc/brewau.conf"
OWN_TAP_MARKER="${WORK}/etc/own-tap-added"
mkdir -p "${WORK}/etc"
printf 'ALLOWED_TAPS="acme/tools"\n' >"${BREWAU_CONF}"
ALLOWED_TAPS="acme/tools"
add_own_tap_once >/dev/null
check 'ALLOWED_TAPS="acme/tools kastruppro/tap"' "$(grep ALLOWED_TAPS "${BREWAU_CONF}")" "an existing config gets the own tap"
printf 'ALLOWED_TAPS="acme/tools"\n' >"${BREWAU_CONF}"
ALLOWED_TAPS="acme/tools"
add_own_tap_once >/dev/null
check 'ALLOWED_TAPS="acme/tools"' "$(grep ALLOWED_TAPS "${BREWAU_CONF}")" "only once: removing it again sticks"

# --- LaunchDaemons: the root self-update job ---------------------------------------
launchctl() {
  local label="${2##*/}"
  label="${label%.plist}"
  case "$1" in
    print)
      [[ -f "${WORK}/loaded/${label}" ]] || return 1
      [[ " ${MOCK_RUNNING:-} " == *" ${label} "* ]] && echo "state = running" || echo "state = waiting"
      ;;
    bootstrap) touch "${WORK}/loaded/$(basename "$3" .plist)" ;;
    bootout) rm -f "${WORK}/loaded/${label}"; echo "bootout ${label}" >>"${WORK}/launch-calls" ;;
    *) return 1 ;;
  esac
}
SELF="${WORK}/launch/com.kastruppro.brewau.selfupdate.plist"
MOCK_RUNNING=""
write_launchdaemon >/dev/null
check "self-update 300" "$(plutil -extract ProgramArguments.1 raw -o - "${SELF}") $(plutil -extract StartInterval raw -o - "${SELF}")" \
  "the self-update job has a fixed entry point and checks every 5 minutes"
check "no" "$(plutil -extract UserName raw -o - "${SELF}" >/dev/null 2>&1 && echo yes || echo no)" "and runs as root"
: >"${WORK}/launch-calls"
printf '\n' >>"${SELF}"
MOCK_RUNNING="com.kastruppro.brewau.selfupdate"
check "ok" "$( (write_launchdaemon) >/dev/null 2>&1 && echo ok || echo fail)" "a running self-update job does not stop a reload"
check "" "$(grep selfupdate "${WORK}/launch-calls")" "and is never stopped, since it may be the installer"
printf '\n' >>"${WORK}/launch/com.kastruppro.brewau.scheduler.plist"
MOCK_RUNNING="com.kastruppro.brewau.scheduler"
brewau_self_update_running() { return 0; }
check "ok" "$( (write_launchdaemon) >/dev/null 2>&1 && echo ok || echo fail)" \
  "during a self-update (which holds the lock) a running scheduler may be reloaded"
brewau_self_update_running() { return 1; }
printf '\n' >>"${WORK}/launch/com.kastruppro.brewau.scheduler.plist"
check "fail" "$( (write_launchdaemon) >/dev/null 2>&1 && echo ok || echo fail)" "otherwise it may not"
MOCK_RUNNING=""

# A postinstall inside the updater never enters ordinary setup or stops its caller.
FINISH_PLIST="${WORK}/launch/${FINISH_LABEL}.plist"
UNINSTALL_PROGRESS="${WORK}/package-uninstall-progress"
: >"${WORK}/launch-calls"
output="$( (
  brewau_self_update_running() { return 0; }
  cmd_install() { echo "unexpected install work"; return 1; }
  cmd_package_install
) 2>&1)"
package_status=$?
check yes "$([[ ${package_status} == 0 && "${output}" != *"unexpected install work"* ]] && echo yes)" \
  "postinstall returns while the parent Homebrew upgrade is still active"
check 'finish-install --after-self-update' \
  "$(plutil -extract ProgramArguments.1 raw -o - "${FINISH_PLIST}") $(plutil -extract ProgramArguments.2 raw -o - "${FINISH_PLIST}")" \
  "postinstall schedules the same deferred installer with the self-update guard"
check "bootout ${FINISH_LABEL}" "$(cat "${WORK}/launch-calls")" "postinstall never stops the installer job"
check "install called" "$( (cmd_install() { echo 'install called'; }; cmd_package_install) )" \
  "manual package setup still runs synchronously"

mkdir -p "${WORK}/finish-state"
touch "${WORK}/updater-running"
output="$( (
  BREWAU_STATE_DIR="${WORK}/finish-state"
  BREWAU_USER="$(id -un)"
  brewau_self_update_running() { [[ -e "${WORK}/updater-running" ]]; }
  sleep() { echo "waiting outside the installer"; rm -f "${WORK}/updater-running"; }
  with_setup_lock() {
    [[ "${SETUP_LOCK}" == "${BREWAU_STATE_DIR}/operation.lock" && "${SETUP_LOCK_OWNER}" == "$(id -u)" && "$1" == 1800 ]] || return 1
    [[ ! -e "${WORK}/updater-running" ]] || return 1
    echo "setup locked after updater completed"
  }
  cmd_finish_install --after-self-update
) 2>&1)"
check $'waiting outside the installer\nsetup locked after updater completed' "${output}" \
  "the deferred worker only enters setup after self-update relinquishes the operation lock"
check "yes" "$([[ ! -e "${FINISH_PLIST}" ]] && echo yes)" "only successful deferred setup removes its plist"

# Exercise the PackageKit watchdog without a package or the live setup executable.
cat >"${WORK}/postinstall-worker" <<'WORKER'
#!/bin/bash
[[ "$1" == package-install ]] || exit 9
/bin/sleep 30
WORKER
chmod +x "${WORK}/postinstall-worker"
sed -e "s#/opt/brewau/libexec/brewau-setup#${WORK}/postinstall-worker#" \
    -e 's/alarm(240)/alarm(1)/' -e 's/sleep 2/sleep 0/' \
    "${HERE}/../scripts/postinstall" >"${WORK}/postinstall"
output="$(/bin/bash "${WORK}/postinstall" 2>&1)"
check 1 "$?" "a hung package child is bounded"
check yes "$([[ "${output}" == *"starting package setup"*"package setup timed out"*"puts back"* ]] && echo yes)" \
  "postinstall logs its start and reports the deadline"

# The shared install path publishes completion only after setup succeeds.
install_fixture() (
  set -e
  BREWAU_ROOT="${WORK}/completion-root"
  BREWAU_LIBEXEC="${BREWAU_ROOT}/libexec"
  INSTALLED_MARKER="${BREWAU_ROOT}/installed"
  UNINSTALL_PROGRESS="${BREWAU_ROOT}/uninstall-progress"
  HOMEBREW_BIN=/usr/bin/true
  require_root() { :; }
  for setup_step in ensure_service_account ensure_users_group ensure_dirs ensure_config brewau_load_config \
    add_own_tap_once take_over_prefix check_repos write_system_files write_sudoers write_brew_env sync_tap_trust \
    protect_cask_apps setup_users_shells dscacheutil restart_brewau_app; do
    eval "${setup_step}() { :; }"
  done
  local install_outcome="$1"
  write_launchdaemon() { [[ "${install_outcome}" == success ]]; }
  cmd_install "${BREWAU_USER}"
)
mkdir -p "${WORK}/completion-root/share" "${WORK}/completion-root/libexec"
touch "${WORK}/completion-root/installed"
ln -s /usr/bin/true "${WORK}/completion-root/libexec/brewau-agent"
printf '0.6.1\n' >"${WORK}/completion-root/share/VERSION"
printf '0.6.0\n' >"${WORK}/completion-root/share/VERSION.complete"
output="$(install_fixture failed 2>&1)"
check 1 "$?" "setup fails when launchd setup fails"
check 0.6.0 "$(cat "${WORK}/completion-root/share/VERSION.complete")" "failed setup retains the previous completion marker"
# A first install that dies while it checks the apps stays a first install.
first_install_fixture() (
  set -e
  BREWAU_ROOT="${WORK}/first-root"
  BREWAU_LIBEXEC="${BREWAU_ROOT}/libexec"
  INSTALLED_MARKER="${BREWAU_ROOT}/installed"
  ORIGINAL_OWNER_FILE="${BREWAU_ROOT}/original-owner"
  UNINSTALL_PROGRESS="${BREWAU_ROOT}/uninstall-progress"
  BREWAU_SUDOERS="${BREWAU_ROOT}/sudoers"
  HOMEBREW_BIN=/usr/bin/true
  BREWAU_NO_DEFER=1
  for setup_step in ensure_service_account ensure_users_group ensure_dirs ensure_config brewau_load_config \
    add_own_tap_once check_repos write_system_files write_brew_env sync_tap_trust allow_user restore_staged_apps \
    setup_users_shells write_launchdaemon dscacheutil restart_brewau_app; do
    eval "${setup_step}() { :; }"
  done
  take_over_prefix() { echo owner >"${ORIGINAL_OWNER_FILE}"; }
  write_sudoers() { touch "${BREWAU_SUDOERS}"; }
  protect_cask_apps() { echo "baseline ${BREWAU_APPS_BASELINE}"; [[ "${apps_outcome}" == success ]]; }
  local apps_outcome="$1"
  cmd_install owner
)
mkdir -p "${WORK}/first-root/share" "${WORK}/first-root/libexec"
ln -s /usr/bin/true "${WORK}/first-root/libexec/brewau-agent"
printf '1.0\n' >"${WORK}/first-root/share/VERSION"
check "baseline 1" "$(first_install_fixture failed 2>&1)" "a first install takes apps as they are"
check "baseline 1 yes" "$(first_install_fixture success 2>&1 | grep baseline) $([[ -e "${WORK}/first-root/sudoers" ]] && echo yes)" \
  "a retry after it failed there still does, and then grants access"
check "baseline 0" "$(first_install_fixture success 2>&1 | grep baseline)" "a finished install is a repair from then on"
output="$(install_fixture success 2>&1)"
check 0 "$?" "successful setup finishes"
check 0.6.1 "$(cat "${WORK}/completion-root/share/VERSION.complete")" "successful setup publishes the running package version"
# --- self-update -------------------------------------------------------------------
BREWAU_ROOT="${WORK}/root"
BREWAU_STATE_DIR="${WORK}/state"
mkdir -p "${BREWAU_ROOT}/share" "${BREWAU_STATE_DIR}" "${HOMEBREW_PREFIX_PATH}/Library/Taps/kastruppro/homebrew-tap"
echo "0.6.1" >"${BREWAU_ROOT}/share/VERSION"
cp "${BREWAU_ROOT}/share/VERSION" "${BREWAU_ROOT}/share/VERSION.complete"
brewau_load_config() { :; }
sync_tap_trust() { :; }
UPGRADE_EXCLUDE=""
brew_as_service() {
  echo "$*" >>"${WORK}/brew-calls"
  case "$1" in
    update) return "${MOCK_SELF_UPDATE_RC:-0}" ;;
    info) printf '{"casks":[{"version":"%s"%s}]}\n' "${MOCK_AVAILABLE}" "${MOCK_REGISTERED:+,\"installed\":\"${MOCK_REGISTERED}\"}" ;;
  esac
}
self_update() { : >"${WORK}/brew-calls"; (cmd_self_update "$@") >/dev/null 2>&1; grep -E '^(install|upgrade)' "${WORK}/brew-calls"; }
MOCK_AVAILABLE="0.7.0"
MOCK_REGISTERED=""
ALLOWED_TAPS="kastruppro/tap"
check "" "$(self_update)" "nothing happens unless a scheduled upgrade asked for it"
touch "${BREWAU_STATE_DIR}/self-update-due"
check "install --cask kastruppro/tap/brewau" "$(self_update)" "a package install is registered as the cask"
check "no" "$([[ -e "${BREWAU_STATE_DIR}/self-update-due" ]] && echo yes || echo no)" "the request is used up"
MOCK_REGISTERED="0.6.1"
check "upgrade --cask kastruppro/tap/brewau" "$(self_update --now)" "a registered cask is upgraded"
MOCK_SELF_UPDATE_RC=124
check "upgrade --cask kastruppro/tap/brewau" "$(self_update --now)" "self-update continues after an update timeout"
SELF_UPDATE_OUTPUT="$(cmd_self_update --now)"
check yes "$([[ "${SELF_UPDATE_OUTPUT}" == *"brew update timed out; continuing with the current tap data"* ]] && echo yes)" "logs the self-update timeout"
unset MOCK_SELF_UPDATE_RC
MOCK_AVAILABLE="0.6.1"
check "" "$(self_update --now)" "an up-to-date brewau is left alone"
MOCK_AVAILABLE="0.7.0"
UPGRADE_EXCLUDE="kastruppro/tap/brewau"
check "" "$(self_update --now)" "UPGRADE_EXCLUDE turns self-update off"
UPGRADE_EXCLUDE=""
ALLOWED_TAPS="acme/tools"
check "" "$(self_update --now)" "and so does removing the own tap from ALLOWED_TAPS"

# A manual package update has already installed every pkg artifact.
cask_meta="${HOMEBREW_PREFIX_PATH}/Caskroom/brewau/.metadata"
stamp='20261201133656.123'
mkdir -p "${cask_meta}/0.6.0/${stamp}/Casks"
printf '{"artifacts":[]}\n' >"${cask_meta}/0.6.0/${stamp}/Casks/brewau.json"
printf '{"source":{"tap":"kastruppro/tap"},"uninstall_artifacts":[],"uninstall_flight_blocks":false}\n' \
  >"${cask_meta}/INSTALL_RECEIPT.json"
repair_cask_as_service() { repair_self_cask_record "$@"; }
brew_as_service() {
  echo "$*" >>"${WORK}/brew-calls"
  [[ "$1" != update ]] || return 124
  if [[ "$1" == info ]]; then
    local registered=0.6.0
    [[ ! -d "${cask_meta}/0.6.1" ]] || registered=0.6.1
    printf '{"casks":[{"version":"%s","installed":"%s"}]}\n' "${MOCK_AVAILABLE}" "${registered}"
  fi
}
ALLOWED_TAPS="kastruppro/tap"
MOCK_AVAILABLE="0.6.0"
: >"${WORK}/brew-calls"
printf '0.6.0\n' >"${BREWAU_ROOT}/share/VERSION.complete"
output="$(cmd_self_update --now 2>&1)"
check 1 "$?" "self-update reports an unfinished setup"
check yes "$([[ "${output}" == *"setup did not finish"* && -d "${cask_meta}/0.6.0" ]] && echo yes)" \
  "the stale cask record is preserved until setup finishes"
cp "${BREWAU_ROOT}/share/VERSION" "${BREWAU_ROOT}/share/VERSION.complete"
output="$(cmd_self_update --now 2>&1)"
check 0 "$?" "repair succeeds with a package version ahead of the tap"
check yes "$([[ "${output}" == *"brew update timed out; continuing with the current tap data"* ]] && echo yes)" \
  "record repair continues after a manual refresh times out"
check yes "$([[ "${output}" == *"updated the Homebrew cask record from 0.6.0 to 0.6.1"* ]] && echo yes)" \
  "self-update verifies the repaired version with Homebrew"
check "" "$(grep -E '^(install|upgrade|reinstall)' "${WORK}/brew-calls")" \
  "record repair never runs the cask installer"
check yes "$([[ -f "${cask_meta}/0.6.1/${stamp}/Casks/brewau.json" && ! -e "${cask_meta}/0.6.0" ]] && echo yes)" \
  "the version directory is renamed without rewriting the caskfile"
check yes "$([[ -d "${cask_meta%/*}/0.6.1" ]] && echo yes)" "the installed staging directory exists without a staged installer"
mkdir -p "${cask_meta}/0.6.0"
check 1 "$(repair_self_cask_record 0.6.0 0.6.2; echo "$?")" "unexpected metadata layouts are refused"

# --- uninstall on a computer the MDM manages ------------------------------------------
BREWAU_MANAGED_PREFS="${WORK}/managed.plist"
BREWAU_MANAGED_OWNER="$(id -u)"
plutil -create xml1 "${BREWAU_MANAGED_PREFS}"
plutil -insert PreventUninstall -bool YES "${BREWAU_MANAGED_PREFS}"
chmod 644 "${BREWAU_MANAGED_PREFS}"
BREWAU_SUDOERS="${WORK}/sudoers"
touch "${BREWAU_SUDOERS}"
: >"${WORK}/launch-calls"
# Should the guard fail, nothing real may be touched.
got="$( (
  for f in dscl dseditgroup pkgutil dscacheutil stop_service_processes restore_users return_cask_apps \
    return_prefix remove_brew_env rm; do eval "${f}() { echo '${f}' >>\"\${WORK}/launch-calls\"; }"; done
  cmd_uninstall
) 2>&1)"
check "yes" "$([[ "${got}" == *"blocked by your organisation's MDM profile"* ]] && echo yes || echo "${got}")" \
  "uninstall is refused while the MDM profile sets PreventUninstall"
check "yes " "$([[ -e "${BREWAU_SUDOERS}" ]] && echo yes) $(cat "${WORK}/launch-calls")" "before it changes anything"

# --- first install started by Homebrew ------------------------------------------------
HOMEBREW_PREFIX_PATH="${WORK}/brewprefix"
BREWAU_USER="_brewau"
mkdir -p "${HOMEBREW_PREFIX_PATH}"
# Only this test's own processes: a real brew, or the same test in another checkout, may be running.
pgrep() { /usr/bin/pgrep -P $$ "$@"; }
check "no" "$(homebrew_installing_brewau && echo yes || echo no)" "no Homebrew running, nothing to wait for"
/bin/bash -c 'sleep 30; :' "${HOMEBREW_PREFIX_PATH}/Library/Homebrew/brew.rb" &
FAKE_BREW=$!
sleep 0.3
check "yes" "$(homebrew_installing_brewau && echo yes || echo no)" "Homebrew of the prefix owner is still busy"
bad_argv & bad_argv_pid=$!
sleep 0.3
check "yes" "$(in_utf8 homebrew_installing_brewau && echo yes || echo no)" "also while another process has arguments that are not UTF-8"
kill "${FAKE_BREW}" 2>/dev/null
wait "${FAKE_BREW}" 2>/dev/null
check "no" "$(in_utf8 homebrew_installing_brewau && echo yes || echo no)" "and that process alone is not Homebrew"
kill "${bad_argv_pid}" 2>/dev/null
wait "${bad_argv_pid}" 2>/dev/null
got="$(
  pgrep() { return 3; }
  homebrew_installing_brewau && homebrew_installing_brewau && echo busy
)"
check "1 busy" "$(grep -c "could not check whether Homebrew is running (pgrep exit 3)" <<<"${got}") ${got##*$'\n'}" \
  "Homebrew counts as busy if the processes cannot be checked, which is logged once"
unset -f pgrep

# --- restarting the brewau app after an upgrade ------------------------------------------
: >"${WORK}/app-calls"
ps() { printf '%s\n' "101 501 /Applications/brewau.app/Contents/MacOS/brewau" "102 502 /usr/bin/other" \
  "103 777 /Applications/brewau.app/Contents/MacOS/brewau"; }
id() { case "$2" in 501) echo alice ;; *) return 1 ;; esac; }
kill() { [[ "$1" == "-0" ]] && return 1; echo "kill $*" >>"${WORK}/app-calls"; }
launchctl() { echo "launchctl $*" >>"${WORK}/app-calls"; }
check "kill -TERM 101|launchctl asuser 501 sudo -u alice /usr/bin/open -g /Applications/brewau.app" \
  "$( (set -euo pipefail; restart_brewau_app >/dev/null); paste -sd '|' "${WORK}/app-calls")" \
  "a running brewau app is stopped and opened again in its user's session, other processes are left alone"
launchctl() { return 1; }
check "ok" "$( (set -euo pipefail; restart_brewau_app >/dev/null 2>&1; echo ok) )" "a failed relaunch never fails the install"
unset -f ps id kill launchctl

# --- failure report -------------------------------------------------------------
# A command that fails under errexit is named, so install.log shows the cause.
got="$( (set -euo pipefail; inner() { grep -q nothing /dev/null; }; cmd_reload() { inner; echo after; }; main reload) 2>&1)"
check "yes" "$([[ "${got}" == "brewau-setup: reload failed (exit 1) at line "*": grep -q nothing /dev/null" ]] && echo yes || echo "${got}")" \
  "a failing command inside a function is reported and stops the script"
got="$( (set -euo pipefail; cmd_reload() { x="$(false)" || x=""; false || true; brewau_die "explained"; }; main reload) 2>&1)"
check "brewau: explained" "${got}" "handled failures are not reported, brewau_die speaks for itself"
check "" "$( (set -euo pipefail; cmd_reload() { :; }; main reload) 2>&1)" "success prints nothing"

echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
