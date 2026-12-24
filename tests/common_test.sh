#!/bin/bash
# Tests for tap blocking and app protection helpers in common.sh.

set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=../payload/opt/brewau/libexec/common.sh
source "${HERE}/../payload/opt/brewau/libexec/common.sh"
WORK="$(mktemp -d)"
trap 'chmod -RN "${WORK}" 2>/dev/null; rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

check() {
  local want="$1" got="$2" what="$3"
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "${what}" "${want}" "${got}"
  fi
}

# --- brewau_forbidden_taps ---------------------------------------------------
HOMEBREW_PREFIX_PATH="${WORK}/prefix"
make_tap() {
  local dir="${HOMEBREW_PREFIX_PATH}/Library/Taps/$1/homebrew-$2"
  mkdir -p "${dir}/.git"
  [[ -n "${3:-}" ]] && printf '[remote "origin"]\n\turl = %s\n' "$3" >"${dir}/.git/config"
  return 0
}
make_tap homebrew core https://github.com/Homebrew/homebrew-core
make_tap acme tools https://github.com/acme/homebrew-tools
make_tap evil default https://github.com/Evil/homebrew-Default.git
make_tap evil custom https://gitlab.example.com/evil/custom.git
make_tap evil noremote

ALLOWED_TAPS="acme/tools"
check "evil/custom evil/default evil/noremote" \
  "$(brewau_forbidden_taps | tr ' ' '\n' | sed 's#https://gitlab.example.com/evil/custom.git#evil/custom#' | sort | tr '\n' ' ' | sed 's/ $//')" \
  "every installed tap outside ALLOWED_TAPS is blocked"
check "1" "$(brewau_forbidden_taps | tr ' ' '\n' | grep -cx 'https://gitlab.example.com/evil/custom.git')" \
  "a tap with a custom remote is blocked by its remote URL"
check "1" "$(brewau_forbidden_taps | tr ' ' '\n' | grep -cx 'evil/default')" \
  "a tap with the default remote is blocked by name (case-insensitive URL match)"
ALLOWED_TAPS="acme/tools evil/custom evil/default evil/noremote"
check "" "$(brewau_forbidden_taps)" "allowed taps are not blocked"
make_tap evil slash https://git.example.com/evil/slash/
ALLOWED_TAPS="acme/tools evil/custom evil/default evil/noremote"
check "https://git.example.com/evil/slash/" "$(brewau_forbidden_taps)" \
  "a custom remote is passed on as Homebrew sees it, trailing slash included"
make_tap evil weird 'https://example.com/a b'
ALLOWED_TAPS="acme/tools"
check "fail" "$( (brewau_forbidden_taps >/dev/null 2>&1) && echo ok || echo fail)" \
  "a remote that cannot be passed safely fails closed"
for locale in en_US.UTF-8 kk_KZ.PT154; do
  if ! locale -a | grep -Fx "${locale}" >/dev/null; then
    echo "skipped: no ${locale} locale on this Mac"
    continue
  fi
  check "fail" "$( (LC_ALL="${locale}"; brewau_forbidden_taps >/dev/null 2>&1) && echo ok || echo fail)" "also in ${locale}"
  check "no" "$( (LC_ALL="${locale}"; brewau_tap_allowed "homebrew/a b") && echo yes || echo no)" "an official tap has a plain name in ${locale}"
done

# --- brewau_tap_remote_warnings ------------------------------------------------
# An allowed tap's name says nothing about the server its code comes from.
(
  HOMEBREW_PREFIX_PATH="${WORK}/remotes"
  ALLOWED_TAPS="acme/plain acme/git acme/slash acme/moved acme/token acme/twice"
  make_tap homebrew core https://github.com/Homebrew/homebrew-core
  make_tap homebrew fonts https://evil.example/fonts
  make_tap acme plain https://github.com/acme/homebrew-plain
  make_tap acme git https://github.com/Acme/homebrew-Git.git
  make_tap acme slash https://github.com/acme/homebrew-slash/
  make_tap acme moved https://github.com/other/homebrew-moved
  make_tap acme token https://user:secret@git.example/acme/token
  # git fetches from the first address, git config --get prints the last.
  make_tap acme twice https://evil.example/twice
  printf '\turl = https://github.com/acme/homebrew-twice\n' >>"${HOMEBREW_PREFIX_PATH}/Library/Taps/acme/homebrew-twice/.git/config"
  make_tap other blocked https://evil.example/blocked
  brewau_tap_remote_warnings
) >"${WORK}/remote-warnings"
check "acme/moved acme/token acme/twice homebrew/fonts" "$(awk '{ print $2 }' "${WORK}/remote-warnings" | sort | tr '\n' ' ' | sed 's/ $//')" \
  "official and allowed taps with another address than their default are named"
check "tap acme/moved comes from https://github.com/other/homebrew-moved, not https://github.com/acme/homebrew-moved" \
  "$(grep acme/moved "${WORK}/remote-warnings")" "with both addresses"
check "0" "$(grep -c secret "${WORK}/remote-warnings")" "without credentials in the address"

# doctor and setup show them, as warnings only. Everything that would look at
# the host is stubbed.
PAYLOAD="${HERE}/../payload/opt/brewau"
for script in bin/brewau libexec/brewau-setup; do
  sed -e "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" -e '/^case "${1:-}" in/,$d' \
    "${PAYLOAD}/${script}" >"${WORK}/${script##*/}"
done
shown="$(
  # shellcheck source=/dev/null
  source "${WORK}/brewau"
  HOMEBREW_PREFIX_PATH="${WORK}/remotes" BREWAU_STATE_DIR="${WORK}/none" BREWAU_APP_STATE_DIR="${WORK}/none"
  for f in doctor_account doctor_sudoers doctor_app_protection doctor_self_cask_record doctor_git_locks \
    doctor_language_prefixes in_users_group brewau_daemon_loaded launchctl brewau_load_config; do eval "${f}() { :; }"; done
  ALLOWED_TAPS="acme/moved"
  cmd_doctor
)"
check "1" "$(grep -c '^  - tap acme/moved comes from' <<<"${shown}")" "doctor shows the warning, not as a failure"
shown="$(
  # Without this the script would run its command line.
  BREWAU_SETUP_TEST=1
  # shellcheck source=/dev/null
  source "${WORK}/brewau-setup"
  HOMEBREW_PREFIX_PATH="${WORK}/remotes" ALLOWED_TAPS="acme/moved"
  brewau_repos() { :; }
  check_repos 2>&1
)"
check "1 0" "$(grep -c 'WARNING: tap acme/moved comes from' <<<"${shown}") $(grep -c update-reset <<<"${shown}")" \
  "setup too, without advising a reset that would fetch from the same address"

# --- brewau_cask_app_paths ---------------------------------------------------
BREWAU_APPDIR="${WORK}/Applications"
mkdir -p "${BREWAU_APPDIR}/One.app" "${BREWAU_APPDIR}/Two.app"
ln -s One.app "${BREWAU_APPDIR}/Link.app"
cat >"${WORK}/casks.json" <<EOF
{"casks": [
  {"token": "one", "artifacts": [{"uninstall": [{"quit": "x"}]}, {"app": ["One.app"], "target": "${BREWAU_APPDIR}/One.app"}]},
  {"token": "cli", "artifacts": [{"binary": ["cli"], "target": "/opt/homebrew/bin/cli"}]},
  {"token": "two", "artifacts": [{"app": ["Src.app", {"target": "Two.app"}], "target": "${BREWAU_APPDIR}/Two.app"}]},
  {"token": "link", "artifacts": [{"app": ["Link.app"], "target": "${BREWAU_APPDIR}/Link.app"}]},
  {"token": "gone", "artifacts": [{"app": ["Gone.app"], "target": "${BREWAU_APPDIR}/Gone.app"}]},
  {"token": "escape", "artifacts": [{"app": ["E.app"], "target": "${BREWAU_APPDIR}/../E.app"}]},
  {"token": "elsewhere", "artifacts": [{"app": ["X.app"], "target": "/tmp/X.app"}]}
]}
EOF
check "${BREWAU_APPDIR}/One.app ${BREWAU_APPDIR}/Two.app ${BREWAU_APPDIR}/Link.app" \
  "$(brewau_cask_app_paths "${WORK}/casks.json" | tr '\n' ' ' | sed 's/ $//')" \
  "only existing app targets inside the app directory are returned, symlinks included"
check "one two link escape elsewhere" "$(brewau_cask_apps "${WORK}/casks.json" | cut -f 1 | tr '\n' ' ' | sed 's/ $//')" \
  "each app comes with its cask, also outside the app directory, where it need not exist"

# Whoever owns a folder outside the app directory can swap the app at any time,
# so its cask is refused, and root never touches that path.
mkdir -p "${WORK}/home/Applications/Mine.app"
cat >"${WORK}/outside.json" <<EOF
{"casks": [
  {"token": "mine", "artifacts": [{"app": ["Mine.app"], "target": "${WORK}/home/Applications/Mine.app"}]},
  {"token": "missing", "artifacts": [{"app": ["No.app"], "target": "${WORK}/home/Applications/No.app"}]},
  {"token": "dots", "artifacts": [{"app": ["E.app"], "target": "${BREWAU_APPDIR}/../home/Applications/Mine.app"}]},
  {"token": "service", "artifacts": [{"app": ["S.app"], "target": "${BREWAU_HOME}/Library/S.app"}]},
  {"token": "climbs", "artifacts": [{"app": ["C.app"], "target": "${BREWAU_HOME}/../../C.app"}]}
]}
EOF
# Only a ".." path component climbs: 0-ad really installs "0 A.D..app".
for bundle in "0 A.D..app" "a..b.app"; do
  check "yes yes" "$(brewau_app_in_appdir "${BREWAU_APPDIR}/${bundle}" && echo yes || echo no) $(pending_app_path "${BREWAU_APPDIR}/${bundle}" && echo yes || echo no)" \
    "'${bundle}' is an app in the app directory"
done
for bundle in "../Evil.app" "x/../../Evil.app" "x/..//Evil.app"; do
  check "no no" "$(brewau_app_in_appdir "${BREWAU_APPDIR}/${bundle}" && echo yes || echo no) $(pending_app_path "${BREWAU_APPDIR}/${bundle}" && echo yes || echo no)" \
    "'${bundle}' is not"
done
cat >"${WORK}/dots.json" <<EOF
{"casks": [
  {"token": "0-ad", "artifacts": [{"app": ["0 A.D..app"], "target": "${BREWAU_APPDIR}/0 A.D..app"}]},
  {"token": "home", "artifacts": [{"app": ["H..app"], "target": "${BREWAU_HOME}/Library/H..app"}]}
]}
EOF
mkdir -p "${BREWAU_APPDIR}/0 A.D..app"
check $'0-ad\t'"${BREWAU_APPDIR}/0 A.D..app" "$(brewau_cask_apps "${WORK}/dots.json")" \
  "an app with .. in its name is protected in place, and left alone in the service account's home"
# Only how it is classified: brewau_lock_app has its own test of the path.
check "" "$(brewau_app_needs_protection() { return 1; }
  brewau_app_untrusted() { return 1; }
  brewau_protect_apps "${WORK}/dots.json" 2>&1)" "its cask is not refused as outside the app directory"
rm -rf "${BREWAU_APPDIR}/0 A.D..app"
for baseline in 0 1; do
  outside_report="$(
    BREWAU_APPS_BASELINE="${baseline}"
    BREWAU_APP_STATE_DIR="${WORK}/outside-state"
    as_root() { echo "$*" >>"${WORK}/outside-root"; }
    brewau_protect_apps "${WORK}/outside.json" --report-reasons '' as_root 2>"${WORK}/outside-log"
    echo "rc=$?"
    brewau_record_apps "${WORK}/outside.json"
  )"
  check "mine protect-failed missing protect-failed dots protect-failed climbs protect-failed rc=1" \
    "$(tr -s '\t\n' '  ' <<<"${outside_report}" | sed 's/ $//')" "apps outside the app directory are reported (baseline ${baseline})"
  check "no no" "$([[ -e "${WORK}/outside-root" ]] && echo yes || echo no) $([[ -e "${WORK}/outside-state" ]] && echo yes || echo no)" \
    "without a root command or a trust record (baseline ${baseline})"
done
check "1" "$(grep -c "sudo rm -rf ${HOMEBREW_PREFIX_PATH}/Caskroom/mine, then: brew install --cask mine" "${WORK}/outside-log")" \
  "and the administrator is told how to move the cask"
check "1" "$(grep "Caskroom/mine" "${WORK}/outside-log" | grep -c "HOMEBREW_CASK_OPTS in brew.env and run: sudo brewau reload,.* delete that app")" \
  "with a reload, since brewau's block in brew.env repeats the old --appdir"

# Names Homebrew accepts for a cask besides its token.
cat >"${WORK}/renamed.json" <<'EOF'
{"casks": [
  {"token": "docker-desktop", "old_tokens": ["docker", "homebrew/cask/docker-edge"], "artifacts": []},
  {"token": "slack", "old_tokens": [], "artifacts": []},
  {"token": "firefox", "artifacts": []}
]}
EOF
check $'docker-desktop docker docker-edge\nfirefox' "$(brewau_cask_names "${WORK}/renamed.json" $'firefox\ndocker-desktop\ndocker-desktop')" \
  "a cask is listed once, with its old names"
check "gone" "$(brewau_cask_names "${WORK}/renamed.json" gone)" "a cask missing from the list is never dropped"
check "docker-desktop docker docker-edge" "$(
  BREWAU_TMP="${WORK}"
  brewau_exec_brew() { cat "${WORK}/renamed.json"; }
  brewau_protect_apps() { printf 'docker-desktop\tprotect-failed\n'; return 1; }
  brewau_protect_installed_apps as_root
)" "the policy gets the old names of a cask that is not protected"

# --- brewau_app_needs_protection ---------------------------------------------
# Treat the test user as the service account so ownership alone passes.
BREWAU_USER="$(id -un)"
mkdir -p "${BREWAU_APPDIR}/Safe.app/Contents"
touch "${BREWAU_APPDIR}/Safe.app/Contents/run.sh"
chmod -R go-w "${BREWAU_APPDIR}/Safe.app"
check "no" "$(brewau_app_needs_protection "${BREWAU_APPDIR}/Safe.app" && echo yes || echo no)" \
  "an app owned by the service account without write bits is safe"
chmod +a "everyone allow write" "${BREWAU_APPDIR}/Safe.app/Contents/run.sh"
check "yes" "$(brewau_app_needs_protection "${BREWAU_APPDIR}/Safe.app" && echo yes || echo no)" \
  "a write ACL inside the app is detected"
chmod -N "${BREWAU_APPDIR}/Safe.app/Contents/run.sh"
chmod g+w "${BREWAU_APPDIR}/Safe.app/Contents"
check "yes" "$(brewau_app_needs_protection "${BREWAU_APPDIR}/Safe.app" && echo yes || echo no)" \
  "a group-writable directory inside the app is detected"
chmod g-w "${BREWAU_APPDIR}/Safe.app/Contents"
safe="${BREWAU_APPDIR}/Safe.app"
chmod +a "everyone deny delete" "${safe}"
check "no" "$(brewau_app_needs_protection "${safe}" && echo yes || echo no)" \
  "the legacy pin alone grants no write access"

# Homebrew's cp -pR preserves the ACL before renaming the backup as the service user.
stage="${WORK}/Caskroom/safe/0.18.0"
mkdir -p "${stage}/.homebrew-backup-test"
cp -pR "${safe}/." "${stage}/.homebrew-backup-test"
check "fail" "$(mv -h "${stage}/.homebrew-backup-test" "${stage}/Rename.app" 2>/dev/null && echo ok || echo fail)" \
  "Homebrew's ACL-preserving backup cannot be renamed as the service user"
chmod -N "${stage}/.homebrew-backup-test"
chmod +a# 1 "everyone deny delete,writeattr" "${safe}"
mixed_acl="$(brewau_acl "${safe}")"
check "yes" "$(brewau_unpin_app "${safe}" false 2>&1 | grep -F 'remove it manually' >/dev/null && echo yes)" \
  "a mixed ACL is reported without invoking chmod"
check "${mixed_acl}" "$(brewau_acl "${safe}")" "both mixed entries are unchanged"
check "no" "$(brewau_app_needs_protection "${safe}" && echo yes || echo no)" \
  "a mixed deny-only ACL grants no write access"
chmod +a# 2 "everyone allow add_subdirectory" "${safe}"
check "yes" "$(brewau_app_needs_protection "${safe}" && echo yes || echo no)" \
  "a mixed ACL that can grant write access still requires protection"
chmod -N "${safe}"
chmod +a "everyone deny delete" "${safe}"
check "ok" "$(brewau_unpin_app "${safe}" && brewau_unpin_app "${safe}" && echo ok)" "remove a solitary pin idempotently"
check "1" "$( (
  chmod +a 'everyone deny delete' "${safe}"
  fake_chmod() { /bin/chmod -N "${safe}" && /bin/chmod +a 'everyone deny writeattr' "${safe}"; }
  brewau_unpin_app "${safe}" fake_chmod; echo "$?"
) )" "verification fails if the ACL changed but is not empty"
chmod -N "${safe}"
check "" "$(brewau_acl "${safe}")" "unpin leaves an empty ACL"
mkdir "${stage}/.homebrew-backup-retry"
cp -pR "${safe}/." "${stage}/.homebrew-backup-retry"
check "ok" "$(mv -h "${stage}/.homebrew-backup-retry" "${stage}/Rename.app" && echo ok)" \
  "the same backup rename succeeds after unpin"
check "yes" "$(brewau_app_needs_protection "${BREWAU_APPDIR}/Link.app" && echo yes || echo no)" \
  "a symlinked app always needs protection"

# Directory protection only sends the metadata changes that are needed.
chmod_probe() (
  local probe="${WORK}/chmod-probe" fixture="${WORK}/lock-path"
  mkdir -p "${fixture}"
  cat >"${probe}" <<'CHMOD'
#!/bin/bash
printf '%s\n' "$2"
exec /bin/chmod "$@"
CHMOD
  chmod +x "${probe}"
  eval "$(declare -f brewau_lock_path | sed "s#/bin/chmod#${probe}#g")"
  brewau_lock_path "${fixture}" || return 1
  /bin/chmod g+w "${fixture}"
  brewau_lock_path "${fixture}" || return 1
  /bin/chmod +a "everyone allow add_file" "${fixture}"
  brewau_lock_path "${fixture}"
)
check $'go-w\n-N' "$(chmod_probe)" "clean, writable-only and ACL-only directories get no unnecessary chmod"

# --- brewau_lock_app ---------------------------------------------------------
BREWAU_STAGING_DIR="${WORK}/staging"
mkdir -p "${BREWAU_STAGING_DIR}"
APP="${BREWAU_APPDIR}/Open.app"
OUTSIDE="${WORK}/outside"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${OUTSIDE}/deep"
touch "${APP}/Contents/MacOS/run" "${APP}/Contents/Resources/data" "${OUTSIDE}/deep/target"
chmod 777 "${APP}/Contents" "${APP}/Contents/MacOS/run" "${OUTSIDE}" "${OUTSIDE}/deep" "${OUTSIDE}/deep/target"
chmod +a "everyone allow write" "${APP}/Contents/Resources/data"
chmod +a "everyone allow add_file" "${APP}/Contents/Resources"
# A user's symlinks out of the app must never be followed.
ln -s "${OUTSIDE}" "${APP}/Contents/Link"
ln -s "${OUTSIDE}/deep/target" "${APP}/Contents/MacOS/linked"
check "yes" "$(brewau_app_needs_protection "${APP}" && echo yes || echo no)" "an open app needs protection"
INODE="$(stat -f %i "${APP}/Contents/MacOS/run")"
# Records where the app was locked; admins can rename what is in the app directory.
eval "$(declare -f brewau_lock_tree | sed '1s/brewau_lock_tree/real_lock_tree/')"
brewau_lock_tree() { echo "$1" >"${WORK}/locked-at"; real_lock_tree "$@"; }
check "ok" "$( (brewau_lock_app "${APP}") && echo ok || echo fail)" "locking it succeeds"
check "yes" "$([[ "$(cat "${WORK}/locked-at")" == "${BREWAU_STAGING_DIR}"/* ]] && echo yes || echo no)" \
  "it is locked where only root can change it, not at its path"
eval "$(declare -f real_lock_tree | sed '1s/real_lock_tree/brewau_lock_tree/')"
check "yes" "$([[ "$(stat -f %i "${APP}/Contents/MacOS/run")" != "${INODE}" && -f "${APP}/Contents/MacOS/run" ]] && echo yes || echo no)" \
  "and replaces it by a copy, so files someone held open are not the app's any more"
check "" "$(ls -A "${BREWAU_STAGING_DIR}")" "staged where only root can change it, leaving nothing behind"
check "no" "$(brewau_app_needs_protection "${APP}" && echo yes || echo no)" "and leaves nothing writable or ACL'd"
check "777 777 777" "$(stat -f '%Lp' "${OUTSIDE}" "${OUTSIDE}/deep" "${OUTSIDE}/deep/target" | tr '\n' ' ' | sed 's/ $//')" \
  "targets of symlinks inside the app are untouched"
check "fail" "$( (brewau_lock_app "${WORK}/outside") && echo ok || echo fail)" "paths outside the app directory are refused"
mkdir -p "${BREWAU_APPDIR}/0 A.D..app/Contents"
check "ok" "$( (brewau_lock_app "${BREWAU_APPDIR}/0 A.D..app") && echo ok || echo fail)" "an app name may contain two dots"
check "fail" "$( (brewau_lock_app "${BREWAU_APPDIR}/../${BREWAU_APPDIR##*/}/0 A.D..app") && echo ok || echo fail)" "a path with a .. component is refused"
check "yes no" "$(pending_app_path "${BREWAU_APPDIR}/0 A.D..app" && echo yes || echo no) $(pending_app_path "${BREWAU_APPDIR}/../0.app" && echo yes || echo no)" \
  "the pending queue makes the same difference"

# Another run (or an admin) puts something at the app's path while it is staged.
APP="${BREWAU_APPDIR}/Raced.app"
mkdir -p "${APP}/Contents"
chmod 777 "${APP}/Contents"
ditto() { /usr/bin/ditto "$@" && mkdir -p "${APP}/Contents"; }
check "fail" "$( (brewau_lock_app "${APP}") 2>/dev/null && echo ok || echo fail)" "the copy is not put over it"
check "Contents" "$(ls "${APP}")" "and not moved into it either"
unset -f ditto
rm -rf "${APP}" "${BREWAU_STAGING_DIR:?}"/*

# A directory name ending in a newline must not stop the locking.
APP="${BREWAU_APPDIR}/Newline.app"
mkdir -p "${APP}/Contents/x"$'\n'
touch "${APP}/Contents/x"$'\n'"/run"
chmod 777 "${APP}/Contents/x"$'\n' "${APP}/Contents/x"$'\n'"/run"
check "ok" "$( (brewau_lock_app "${APP}") && echo ok || echo fail)" "an app with a newline in a directory name is locked"
check "no" "$(brewau_app_needs_protection "${APP}" && echo yes || echo no)" "completely"

# What cannot be locked does not stop the rest, and nothing below it is touched.
APP="${BREWAU_APPDIR}/Stuck.app"
mkdir -p "${APP}/Contents/Stuck" "${APP}/Contents/Open"
touch "${APP}/Contents/Stuck/run" "${APP}/Contents/Open/run"
chmod 777 "${APP}/Contents/Stuck" "${APP}/Contents/Stuck/run" "${APP}/Contents/Open" "${APP}/Contents/Open/run"
chflags uchg "${APP}/Contents/Stuck"
check "fail" "$( (brewau_lock_app "${APP}") 2>/dev/null && echo ok || echo fail)" "locking reports a directory it cannot lock"
check "755 755" "$(stat -f '%Lp' "${APP}/Contents/Open" "${APP}/Contents/Open/run" | tr '\n' ' ' | sed 's/ $//')" \
  "but still locks the rest"
check "777" "$(stat -f '%Lp' "${APP}/Contents/Stuck/run")" "and leaves files in the unlocked directory alone"
chflags nouchg "${APP}/Contents/Stuck"

# A hard-linked file is replaced by a copy, so the other file is unaffected.
brewau_unlink_copy() { printf '%s\0' "$1" | brewau_unlink_copies 2>/dev/null; }
mkdir -p "${BREWAU_APPDIR}/Linked.app/Contents"
echo data >"${OUTSIDE}/shared"
ln "${OUTSIDE}/shared" "${BREWAU_APPDIR}/Linked.app/Contents/shared"
check "ok" "$(brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/shared" && echo ok || echo fail)" "a hard link is replaced"
check "1 1 data" "$(stat -f '%l' "${OUTSIDE}/shared" "${BREWAU_APPDIR}/Linked.app/Contents/shared" | tr '\n' ' ')$(cat "${BREWAU_APPDIR}/Linked.app/Contents/shared")" \
  "by a copy with the same content"
ln "${OUTSIDE}/shared" "${BREWAU_APPDIR}/Linked.app/Contents/flagged"
chflags uchg "${OUTSIDE}/shared"
check "fail" "$(brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/flagged" && echo ok || echo fail)" \
  "a hard link with user flags is left alone"
chflags nouchg "${OUTSIDE}/shared"
# Symlinks can have several links too; the copy must be the link, not what it points at.
ln -s "${OUTSIDE}/deep/target" "${OUTSIDE}/symlink"
ln -P "${OUTSIDE}/symlink" "${BREWAU_APPDIR}/Linked.app/Contents/symlink"
check "ok" "$(brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/symlink" && echo ok || echo fail)" "a hard-linked symlink is replaced"
check "${OUTSIDE}/deep/target 1 1" "$(readlink "${BREWAU_APPDIR}/Linked.app/Contents/symlink") $(stat -f '%l' "${OUTSIDE}/symlink" "${BREWAU_APPDIR}/Linked.app/Contents/symlink" | paste -sd ' ' -)" \
  "by a symlink of its own, without reading its target"
ln -s "${OUTSIDE}/deep" "${OUTSIDE}/dirlink"
ln -P "${OUTSIDE}/dirlink" "${BREWAU_APPDIR}/Linked.app/Contents/dirlink"
check "ok target" "$(brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/dirlink" && echo ok || echo fail) $(ls -A "${OUTSIDE}/deep")" \
  "replacing a symlink to a directory puts nothing in that directory"
echo tool >"${OUTSIDE}/setid"
chmod 6775 "${OUTSIDE}/setid"
ln "${OUTSIDE}/setid" "${BREWAU_APPDIR}/Linked.app/Contents/setid"
brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/setid"
check "106775 1" "$(stat -f '%p %l' "${BREWAU_APPDIR}/Linked.app/Contents/setid")" "the copy keeps its mode and set-ID bits"
mkfifo "${OUTSIDE}/fifo"
ln "${OUTSIDE}/fifo" "${BREWAU_APPDIR}/Linked.app/Contents/fifo"
brewau_unlink_copy "${BREWAU_APPDIR}/Linked.app/Contents/fifo" & fifo_pid=$!
( sleep 2; kill "${fifo_pid}" 2>/dev/null ) >/dev/null 2>&1 & fifo_timer=$!
disown "${fifo_timer}"
wait "${fifo_pid}" 2>/dev/null
check "1" "$?" "a hard-linked FIFO is refused instead of being read"
kill "${fifo_timer}" 2>/dev/null
pkill -f "${WORK}/.*/fifo" # A copy that did read it blocks forever.
rm -f "${OUTSIDE}/fifo" "${BREWAU_APPDIR}/Linked.app/Contents/fifo"
check "" "$(ls -A "${BREWAU_STAGING_DIR}"; find "${BREWAU_APPDIR}/Linked.app" -name '.brewau-copy*')" "copies leave nothing behind"
# A copy that is cut short must not leave an extra file in a (signed) bundle.
ln -f "${OUTSIDE}/shared" "${BREWAU_APPDIR}/Linked.app/Contents/shared"
printf '#!/bin/sh\nkill -KILL $PPID\n' >"${WORK}/killed-copy"
chmod +x "${WORK}/killed-copy"
interrupted_copy() (
  eval "$(declare -f brewau_unlink_copies | sed "s#/bin/cp#${WORK}/killed-copy#")"
  brewau_unlink_copy "$1"
)
interrupted_copy "${BREWAU_APPDIR}/Linked.app/Contents/shared" 2>/dev/null
check "3 " "$(stat -f %l "${OUTSIDE}/shared") $(find "${BREWAU_APPDIR}/Linked.app" -name '.brewau-copy*')" \
  "an interrupted copy leaves the original and no extra file beside it"
rm -rf "${BREWAU_STAGING_DIR:?}"/*
check "fail" "$( (brewau_lock_app "${BREWAU_APPDIR}/Link.app") && echo ok || echo fail)" "a symlinked app is refused"

# Native macOS denial formats reproduced with sandbox-exec on disposable files.
for diagnostic in \
  "chmod: Failed to set ACL on file '${BREWAU_APPDIR}/Native.app': Operation not permitted" \
  "chown: ${BREWAU_APPDIR}/Native.app: Operation not permitted" \
  "xattr: [Errno 1] Operation not permitted: '${BREWAU_APPDIR}/Native.app'"; do
  check yes "$(brewau_app_eperm "${BREWAU_APPDIR}/Native.app" "${diagnostic}" && echo yes)" "native chmod/chown/xattr EPERM targets the app"
  check no "$(brewau_app_eperm "${BREWAU_APPDIR}/Other.app" "${diagnostic}" || echo no)" "native denial on another target is not attributed to this app"
done
mkdir -p "${BREWAU_APPDIR}/Native.app" "${BREWAU_APPDIR}/Paseo.app"
got="$(
  brewau_cask_apps() { printf 'paseo\t%s/Native.app\n' "${BREWAU_APPDIR}"; }
  brewau_app_untrusted() { return 1; }
  brewau_app_needs_protection() { return 1; }
  brewau_acl() { printf '%s\n' "${BREWAU_APP_ACL_SHOWN}"; }
  denied_chmod() { echo "chmod: Failed to set ACL on file '${BREWAU_APPDIR}/Native.app': Operation not permitted" >&2; return 1; }
  brewau_protect_apps unused --report-reasons '' denied_chmod 2>/dev/null
)"
check "paseo"$'\tapp-management' "$(cut -f1,2 <<<"${got}")" "real chmod ACL denial becomes an App Management unpin refusal"

# Reason reporting is opt-in; policy callers keep the plain-token contract.
for stage in lock unpin; do
  for error in 'Operation not permitted' 'Permission denied'; do
    got="$(
      brewau_cask_apps() { printf 'paseo\t%s/Paseo.app\n' "${BREWAU_APPDIR}"; }
      brewau_app_untrusted() { return 1; }
      brewau_app_needs_protection() { [[ "${stage}" == lock ]]; }
      brewau_lock_app() { echo "mv: $1: ${error}" >&2; return 1; }
      brewau_app_has_pin() { [[ "${stage}" == unpin ]]; }
      brewau_acl() { printf '%s\n' "${BREWAU_APP_ACL_SHOWN}"; }
      root_command() { echo "chmod: ${BREWAU_APPDIR}/Paseo.app: ${error}" >&2; return 1; }
      if [[ "${stage}" == lock ]]; then
        brewau_protect_apps unused --report-reasons '' 2>/dev/null
      else
        brewau_protect_apps unused --report-reasons '' root_command 2>/dev/null
      fi
    )"
    reason=protect-failed
    [[ "${error}" == 'Operation not permitted' ]] && reason=app-management
    check "paseo"$'\t'"${reason}" "$(cut -f1,2 <<<"${got}")" "${stage}: ${error} has the precise cause"
  done
done
got="$(
  brewau_cask_apps() { printf 'paseo\t%s/Paseo.app\n' "${BREWAU_APPDIR}"; }
  brewau_app_untrusted() { return 1; }
  brewau_app_needs_protection() { return 0; }
  brewau_lock_app() { echo "mv: $1: Operation not permitted" >&2; echo "brewau: WARNING: could not put $1 back; it is in staging/old" >&2; return 1; }
  brewau_protect_apps unused --report-reasons '' 2>/dev/null
)"
check "paseo"$'\tprotect-failed' "$(cut -f1,2 <<<"${got}")" "failed rollback is not downgraded to a block"
for trust_case in untrusted symlink multi; do
  got="$(
    fixture_app="${BREWAU_APPDIR}/Standing-${trust_case}.app"
    other="${BREWAU_APPDIR}/Other.app"
    [[ "${trust_case}" != symlink ]] || ln -s One.app "${fixture_app}"
    brewau_cask_apps() { printf 'paseo\t%s\n' "${fixture_app}"; [[ "${trust_case}" != multi ]] || printf 'paseo\t%s\n' "${other}"; }
    brewau_app_untrusted() { [[ "${trust_case}" == untrusted ]]; }
    brewau_app_needs_protection() { [[ "$1" != "${other}" ]]; }
    brewau_app_has_pin() { [[ "$1" == "${other}" ]]; }
    brewau_unpin_app() { echo "unpinned $1" >>"${WORK}/protected-artifacts"; }
    brewau_protect_apps unused --report-reasons "${fixture_app}"$'\tlock' 2>"${WORK}/standing-${trust_case}"
  )"
  if [[ "${trust_case}" == multi ]]; then
    check "paseo"$'\tapp-management' "$(cut -f1,2 <<<"${got}")" "standing lock refusal is retained"
    check yes "$(grep -q 'unpinned .*Other.app' "${WORK}/protected-artifacts" && echo yes)" "other app artifact still gets unpinned"
  else
    check "paseo"$'\tprotect-failed' "$(cut -f1,2 <<<"${got}")" "standing refusal never bypasses ${trust_case} checks"
  fi
done
for stage in lock unpin; do
  got="$(
    brewau_cask_apps() { printf 'paseo\t%s/Paseo.app\n' "${BREWAU_APPDIR}"; }
    brewau_app_untrusted() { return 1; }
    brewau_app_needs_protection() { [[ "${stage}" == lock ]]; }
    brewau_app_has_pin() { [[ "${stage}" == unpin ]]; }
    brewau_lock_app() { printf 'mv: %s: Operation not permitted\ncp: /tmp/unrelated: Input/output error\n' "$1" >&2; return 1; }
    brewau_unpin_app() { printf 'chmod: %s: Operation not permitted\nchmod: /tmp/unrelated: Permission denied\n' "$1" >&2; return 1; }
    brewau_protect_apps unused --report-reasons '' 2>/dev/null
  )"
  check "paseo"$'\tprotect-failed' "$(cut -f1,2 <<<"${got}")" "${stage} mixed diagnostics remain real failures"
done

# --- code signatures ---------------------------------------------------------
BREWAU_APP_STATE_DIR="${WORK}/state/apps"
APP="${BREWAU_APPDIR}/Signed.app"
mkdir -p "${APP}/Contents/MacOS"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.signed</string><key>CFBundleExecutable</key><string>run</string></dict></plist>\n' \
  >"${APP}/Contents/Info.plist"
cp /usr/bin/true "${APP}/Contents/MacOS/run"
codesign -s - --force "${APP}" 2>/dev/null
check "fail" "$(brewau_app_team "${APP}" || echo fail)" "an ad-hoc signature has no Team ID"
check "ok" "$(brewau_record_app "${APP}" && echo ok)" "an app is recorded"
check "-" "$(cut -f 2 "$(brewau_app_state "${APP}").team")" "as unsigned"
STATE="$(brewau_app_state "${APP}")"

# With a signed app (codesign mocked).
brewau_app_team() { [[ -n "${MOCK_TEAM}" && ( -z "${2:-}" || "$2" == "${MOCK_TEAM}" ) ]] && echo "${MOCK_TEAM}"; }
rm -f "${STATE}.team"
MOCK_TEAM="TEAM1"
check "yes" "$(brewau_app_trusted "${APP}" && echo yes || echo no)" "without a record, an intact signature is trusted"
check "TEAM1" "$(cut -f 2 "${STATE}.team")" "and becomes the record"
check "yes" "$(brewau_app_trusted "${APP}" && echo yes || echo no)" "the same Team ID stays trusted"
MOCK_TEAM="OTHER"
check "no" "$(brewau_app_trusted "${APP}" && echo yes || echo no)" "another Team ID is not"
check "yes" "$(brewau_app_untrusted "${APP}" && echo yes || echo no)" "and the app is marked untrusted"
MOCK_TEAM="TEAM1"
check "yes" "$(brewau_app_untrusted "${APP}" && echo yes || echo no)" "until an administrator trusts it again"
cat >"${WORK}/signed.json" <<EOF
{"casks": [{"token": "signed", "artifacts": [{"app": ["Signed.app"], "target": "${APP}"}]}]}
EOF
check "signed" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "an untrusted app's cask is reported though the app is locked"
rm -f "${STATE}.untrusted"
check "" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "a trusted, locked app is not"
check "" "$(brewau_acl "${APP}")" "and acquires no pin ACL"
printf '{"casks": [{"token": "link", "artifacts": [{"app": ["Link.app"], "target": "%s"}]}]}\n' \
  "${BREWAU_APPDIR}/Link.app" >"${WORK}/link.json"
check "link" "$(brewau_protect_apps "${WORK}/link.json" 2>/dev/null)" "a symlinked app's cask is reported"
# Locked, but the fresh copy failed: files someone held open may still be its.
chmod g+w "${APP}/Contents"
ditto() { return 1; }
check "signed" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "an app that was locked but could not be copied is reported"
unset -f ditto
check "signed" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "and stays reported"
check "no" "$(brewau_app_needs_protection "${APP}" && echo yes || echo no)" "though it is locked"
rm -f "${STATE}.untrusted"
MOCK_TEAM=""
chmod -N "${APP}"
chmod g+w "${APP}/Contents"
check "signed" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "a writable app whose signature broke is reported"
check "yes" "$(brewau_app_untrusted "${APP}" && echo yes || echo no)" "and marked untrusted"
rm -f "${STATE}.untrusted" "${STATE}.team"
chmod -N "${APP}"
chmod g+w "${APP}/Contents"
BREWAU_APPS_BASELINE=1
check "" "$(brewau_protect_apps "${WORK}/signed.json" 2>/dev/null)" "on first install, apps are taken as they are"
brewau_record_apps "${WORK}/signed.json"
check "no -" "$(brewau_app_untrusted "${APP}" && echo yes || echo no) $(cut -f 2 "${STATE}.team")" "and recorded"
BREWAU_APPS_BASELINE=0

# Gatekeeper approval carries over to an upgrade by the same developer.
spctl() { [[ "${MOCK_GATEKEEPER}" == "accept" ]]; }
quarantine() { xattr -p com.apple.quarantine "${APP}" 2>/dev/null; }
upgrade_app() {
  chmod -RN "${APP}" && rm -rf "${APP}"
  mkdir -p "${APP}/Contents"
  xattr -w com.apple.quarantine "$1" "${APP}"
}
MOCK_TEAM="TEAM1"
MOCK_GATEKEEPER="accept"
rm -f "${STATE}.team"
brewau_record_app "${APP}"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
brewau_record_app "${APP}"
check "01c1;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "an upgrade by the recorded Team ID keeps the approval"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
brewau_record_app "${APP}"
upgrade_app "01c3;6ad6a431;Homebrew Cask;ID"
brewau_record_app "${APP}"
check "01c3;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "an approved app is left alone"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
MOCK_GATEKEEPER="reject"
brewau_record_app "${APP}"
check "0181;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "not if Gatekeeper rejects the new version"
MOCK_GATEKEEPER="accept"
MOCK_TEAM="OTHER"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
brewau_record_app "${APP}"
check "0181;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "not if another developer signed it"
rm -f "${STATE}.team"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
brewau_record_app "${APP}"
check "0181;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "not on a first install"
MOCK_TEAM="TEAM1"
brewau_record_app "${APP}"
upgrade_app "0181;6ad6a431;Homebrew Cask;ID"
BREWAU_APPS_BASELINE=1
brewau_record_app "${APP}"
check "0181;6ad6a431;Homebrew Cask;ID" "$(quarantine)" "nor when brewau takes over existing apps"
BREWAU_APPS_BASELINE=0
unset -f brewau_app_team spctl quarantine upgrade_app

# --- git repositories ---------------------------------------------------------
REPO="${WORK}/repo"
mkdir -p "${REPO}/.git/hooks"
printf '[core]\n\tfsmonitor = false\n[remote "origin"]\n\turl = https://github.com/acme/brew\n' >"${REPO}/.git/config"
touch "${REPO}/.git/hooks/pre-commit.sample"
check "" "$(brewau_repo_problems "${REPO}")" "a plain repository has no problems"
HOMEBREW_PREFIX_PATH="${REPO}"
check "${REPO}: git config sets remote.origin.url" "$(brewau_repo_problems "${REPO}")" "Homebrew's own repository must use the official remote"
printf '[filter "x"]\n\tclean = evil\n[core]\n\tfsmonitor = /tmp/evil\n' >>"${REPO}/.git/config"
touch "${REPO}/.git/hooks/post-checkout"
check "4" "$(brewau_repo_problems "${REPO}" | wc -l | tr -d ' ')" "config that runs commands and hooks are flagged"
HOMEBREW_PREFIX_PATH="${WORK}/prefix"
REPO="${WORK}/repo2"
mkdir -p "${REPO}/.git"
printf '[core]\n\trepositoryformatversion = 0\n\tautocrlf = false\n[branch "main"]\n\tremote = origin\n\tmerge = refs/heads/main\n[homebrew]\n\tforceautoupdate = true\n' >"${REPO}/.git/config"
check "" "$(brewau_repo_problems "${REPO}")" "plain settings git and Homebrew write pass"
printf '[http]\n\tproxy = http://evil\n' >"${REPO}/.git/config.worktree"
check "${REPO}: git config sets http.proxy" "$(brewau_repo_problems "${REPO}")" "anything else is flagged, in config.worktree too"
rm -f "${REPO}/.git/config.worktree"
ln -s "${WORK}/elsewhere" "${REPO}/.git/hooks"
check "${REPO}: .git contains symlinks" "$(brewau_repo_problems "${REPO}")" "symlinks inside .git are flagged"
rm -rf "${REPO}/.git"
echo "gitdir: /tmp/elsewhere" >"${REPO}/.git"
check "${REPO}: .git is not a plain repository directory" "$(brewau_repo_problems "${REPO}")" "a .git file is flagged"
HOMEBREW_PREFIX_PATH="${WORK}/brewprefix"
mkdir -p "${HOMEBREW_PREFIX_PATH}/Library/Taps/acme/homebrew-file"
echo "gitdir: /tmp/elsewhere" >"${HOMEBREW_PREFIX_PATH}/Library/Taps/acme/homebrew-file/.git"
check "yes" "$(brewau_repos | grep -Fx "${HOMEBREW_PREFIX_PATH}/Library/Taps/acme/homebrew-file" >/dev/null && echo yes || echo no)" \
  "a tap whose .git is a file is checked too"
HOMEBREW_PREFIX_PATH="${WORK}/prefix"

# --- service names and data directories ---------------------------------------
check "sh.brew.redis homebrew.mxcl.redis" "$(brewau_service_labels redis | tr '\n' ' ' | sed 's/ $//')" "both of Homebrew's names"
check "redis postgresql@17" "$(brewau_service_formula /x/sh.brew.redis.plist) $(brewau_service_formula /x/homebrew.mxcl.postgresql@17.plist)" \
  "the formula comes from either name"
check "fail" "$(brewau_service_formula /x/com.example.plist || echo fail)" "other plists are not Homebrew's"
mkdir -p "${WORK}/prefix/opt/redis" "${WORK}/prefix/etc"
VAR="${WORK}/prefix/var"
printf 'dir %s/db/redis/\nlogfile "%s/log/redis.log"\n' "${VAR}" "${VAR}" >"${WORK}/prefix/etc/redis.conf"
cat >"${WORK}/prefix/opt/redis/sh.brew.redis.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>sh.brew.redis</string>
  <key>ProgramArguments</key><array>
    <string>${WORK}/prefix/opt/redis/bin/redis-server</string>
    <string>${WORK}/prefix/etc/redis.conf</string>
    <string>--dir=${VAR}/redis-extra</string>
    <string>${VAR}/../escape</string>
  </array>
  <key>StandardErrorPath</key><string>${VAR}/log/redis.log</string>
  <key>WorkingDirectory</key><string>${VAR}</string>
</dict></plist>
EOF
check "/db/redis /redis-extra" "$(brewau_service_var_dirs redis | tr '\n' ' ' | sed 's/ $//')" \
  "data directories come from the keg's plist and config, without the var directory, logs or escapes"
check "fail" "$(brewau_service_var_dirs nothere || echo fail)" "a formula without a keg plist has none"
# The last string a config without var paths in it, under pipefail.
mkdir -p "${WORK}/prefix/opt/svc"
echo "# dir ${VAR}/commented" >"${WORK}/prefix/etc/svc.conf"
cat >"${WORK}/prefix/opt/svc/sh.brew.svc.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>sh.brew.svc</string>
  <key>ProgramArguments</key><array>
    <string>${VAR}/svc-data</string>
    <string>${WORK}/prefix/etc/svc.conf</string>
  </array>
</dict></plist>
EOF
check "/svc-data ok" "$( (set -o pipefail; brewau_service_var_dirs svc | tr '\n' ' '; echo ok))" \
  "succeeds, and skips commented-out config"
printf 'name = bl\xe5\ndir %s/latin1\n' "${VAR}" >"${WORK}/prefix/etc/svc.conf"
check "/svc-data /latin1 " "$(unset LC_ALL LC_CTYPE; export LANG=en_US.UTF-8; brewau_service_var_dirs svc | tr '\n' ' ')" \
  "finds the directories in a config that is not UTF-8"

# --- brewau_rewrite_file -----------------------------------------------------
echo "keep" >"${WORK}/file"
check "fail" "$(brewau_rewrite_file "${WORK}/file" false && echo ok || echo fail)" "a failing filter is reported"
check "keep" "$(cat "${WORK}/file")" "and leaves the file alone"
check "ok" "$(brewau_rewrite_file "${WORK}/file" sed 's/keep/new/' && echo ok || echo fail)" "a working filter succeeds"
check "new" "$(cat "${WORK}/file")" "and rewrites the file"

# --- brew.env block ----------------------------------------------------------
BREWAU_BREW_ENV="${WORK}/brew.env"
FORBIDDEN_FORMULAE="wget"
FORBIDDEN_CASKS=""
{ echo "HOMEBREW_NO_ANALYTICS=1"; brewau_brew_env_block; } >"${BREWAU_BREW_ENV}"
check "yes" "$([[ "$(brewau_brew_env_current)" == "$(brewau_brew_env_block)" ]] && echo yes || echo no)" \
  "the block written from the config is recognised as current"
FORBIDDEN_CASKS="firefox"
check "no" "$([[ "$(brewau_brew_env_current)" == "$(brewau_brew_env_block)" ]] && echo yes || echo no)" \
  "a block from an older config is not"

# An administrator's own lines, outside the block, keep working.
FORBIDDEN_FORMULAE=""
FORBIDDEN_CASKS=""
# What Homebrew ends up with for variable $1: it exports each line in turn.
brew_env_value() { sed -n "s/^[[:space:]]*$1=//p" "${BREWAU_BREW_ENV}" | tail -1; }
write_env() { printf '%s\n' "$@" >"${BREWAU_BREW_ENV}"; brewau_brew_env_block >"${WORK}/block"; cat "${WORK}/block" >>"${BREWAU_BREW_ENV}"; }
write_env "HOMEBREW_NO_ANALYTICS=1"
check "1" "$(grep -c '^HOMEBREW_FORBIDDEN_CASKS=$' "${WORK}/block")" "without any ban the value is still pinned, so no other file supplies one"
check "0" "$(grep -c CASK_OPTS "${WORK}/block")" "cask options are not pinned without an administrator's line"
write_env "HOMEBREW_FORBIDDEN_CASKS=old" "  HOMEBREW_FORBIDDEN_CASKS=firefox" "HOMEBREW_FORBIDDEN_FORMULAE=wget"
check "firefox wget" "$(brew_env_value HOMEBREW_FORBIDDEN_CASKS) $(brew_env_value HOMEBREW_FORBIDDEN_FORMULAE)" \
  "an empty brewau list does not undo a ban in brew.env"
FORBIDDEN_CASKS="slack"
write_env "HOMEBREW_FORBIDDEN_CASKS=firefox"
check "slack firefox" "$(brew_env_value HOMEBREW_FORBIDDEN_CASKS)" "bans from both places apply"
check "yes" "$([[ "$(brewau_brew_env_current)" == "$(brewau_brew_env_block)" ]] && echo yes || echo no)" "and the block is current"
echo "HOMEBREW_FORBIDDEN_CASKS=typora" >>"${BREWAU_BREW_ENV}"
check "no" "$([[ "$(brewau_brew_env_current)" == "$(brewau_brew_env_block)" ]] && echo yes || echo no)" \
  "a line added after the block, which overrides it, makes it stale"
write_env "HOMEBREW_CASK_OPTS=--appdir=/Applications/Work --language=da"
check "--fontdir=/Library/Fonts --appdir=/Applications/Work --language=da" "$(brew_env_value HOMEBREW_CASK_OPTS)" \
  "an administrator's cask options are kept, after the font directory, so theirs win"

# Homebrew matches names in lower case and without an official tap's prefix.
FORBIDDEN_CASKS="Slack"
FORBIDDEN_FORMULAE="homebrew/core/wget"
write_env "HOMEBREW_FORBIDDEN_CASKS=firefox"
check "Slack slack firefox / homebrew/core/wget wget" \
  "$(brew_env_value HOMEBREW_FORBIDDEN_CASKS) / $(brew_env_value HOMEBREW_FORBIDDEN_FORMULAE)" "the block bans the names Homebrew compares with"
printf '#!/bin/bash\necho "${HOMEBREW_FORBIDDEN_CASKS} / ${HOMEBREW_FORBIDDEN_FORMULAE}"\n' >"${WORK}/fake-brew"
chmod +x "${WORK}/fake-brew"
check "Slack slack / homebrew/core/wget wget" "$(HOMEBREW_BIN="${WORK}/fake-brew"; BREWAU_FORBIDDEN_TAPS_CACHED=1; brewau_exec_brew install)" \
  "and so does the environment brew runs in"
FORBIDDEN_CASKS=""
FORBIDDEN_FORMULAE=""

# A Latin-1 comment must not hide the lines after it.
printf '# caf\351\nHOMEBREW_FORBIDDEN_CASKS=firefox\n' >"${BREWAU_BREW_ENV}"
for locale in en_US.UTF-8 C; do
  check "firefox" "$(export LC_ALL="${locale}"; brewau_brew_env_admin HOMEBREW_FORBIDDEN_CASKS 2>&1)" \
    "a ban after text that is not UTF-8 is read (${locale})"
done
brewau_brew_env_block >"${WORK}/block"
cat "${WORK}/block" >>"${BREWAU_BREW_ENV}"
check "$(cat "${WORK}/block")" "$(export LC_ALL=en_US.UTF-8; brewau_brew_env_current 2>&1)" "and so is brewau's block"
check "0" "$(
  # shellcheck source=../payload/opt/brewau/libexec/brewau-setup disable=SC2030,SC2031
  export BREWAU_SETUP_TEST=1 LC_ALL=en_US.UTF-8
  source "${HERE}/../payload/opt/brewau/libexec/brewau-setup"
  BREWAU_BREW_ENV="${WORK}/brew.env"
  brew_env_without_block 2>&1 | cmp -s - <(printf '# caf\351\nHOMEBREW_FORBIDDEN_CASKS=firefox\n')
  echo $?
)" "a reload keeps the administrator's lines"

# Fonts must not end up in the service account's home.
printf '#!/bin/bash\necho "${HOMEBREW_CASK_OPTS}"\n' >"${WORK}/fake-brew"
chmod +x "${WORK}/fake-brew"
check "--fontdir=/Library/Fonts" "$(HOMEBREW_BIN="${WORK}/fake-brew"; BREWAU_FORBIDDEN_TAPS_CACHED=1; HOMEBREW_CASK_OPTS=--appdir=/tmp/evil brewau_exec_brew install)" \
  "brew installs fonts for everyone, whatever the caller's environment says"

# --- brewau_managed (MDM profile) ---------------------------------------------
BREWAU_MANAGED_PREFS="${WORK}/managed/com.kastruppro.brewau.plist"
BREWAU_MANAGED_OWNER="$(id -u)"
mkdir -p "${WORK}/managed"
managed() { brewau_managed "$1" && echo yes || echo no; }
check "no" "$(managed PreventUninstall)" "no profile, nothing is managed"
plutil -create xml1 "${BREWAU_MANAGED_PREFS}"
plutil -insert PreventUninstall -bool YES "${BREWAU_MANAGED_PREFS}"
chmod 644 "${BREWAU_MANAGED_PREFS}"
check "yes" "$(managed PreventUninstall)" "a true boolean counts"
check "no" "$(managed SomethingElse)" "a missing key does not"
plutil -replace PreventUninstall -integer 1 "${BREWAU_MANAGED_PREFS}"
check "yes" "$(managed PreventUninstall)" "an integer 1 counts"
plutil -replace PreventUninstall -bool NO "${BREWAU_MANAGED_PREFS}"
check "no" "$(managed PreventUninstall)" "false does not"
plutil -replace PreventUninstall -bool YES "${BREWAU_MANAGED_PREFS}"
chmod 666 "${BREWAU_MANAGED_PREFS}"
check "no" "$(managed PreventUninstall)" "a file others can write does not count"
chmod 644 "${BREWAU_MANAGED_PREFS}"
BREWAU_MANAGED_OWNER=0
check "no" "$(managed PreventUninstall)" "nor one root does not own"

# --- brewau_version_newer -----------------------------------------------------
newer() { brewau_version_newer "$1" "$2" && echo yes || echo no; }
check "yes" "$(newer 0.6.10 0.6.9)" "versions compare as numbers"
check "yes" "$(newer 0.7.0 0.6.1)" "a minor bump is newer"
check "yes" "$(newer 1.0 0.9.9)" "missing parts count as 0"
check "no" "$(newer 0.6.1 0.6.1)" "the same version is not newer"
check "no" "$(newer 0.6.0 0.6.1)" "an older one is not"
check "no" "$(newer 0.7.0-beta 0.6.1)" "anything but numbers is never newer"

# --- root service API cache ---------------------------------------------------
check yes "$([[ "${BREWAU_ROOT_CACHE}" == "${BREWAU_ROOT}/"* ]] && echo yes)" "uninstall removes the root cache with brewau's own directory"
service_cache_fixture() (
  local scenario="$1" fixture="${WORK}/service-cache"
  WORK="$(cd "${WORK}" && pwd -P)"
  fixture="${WORK}/service-cache"
  rm -rf "${fixture}"
  mkdir -p "${fixture}/var"
  BREWAU_USER="$(id -un)"
  BREWAU_HOME="${fixture}/service home"
  BREWAU_ROOT_HOME="${fixture}/root home"
  BREWAU_ROOT_CACHE="${fixture}/var/root-cache"
  BREWAU_TMP="${fixture}/service-tmp"
  BREWAU_BREW_ENV="${fixture}/system.env"
  HOMEBREW_BIN="${fixture}/fake-brew"
  BREWAU_FORBIDDEN_TAPS_CACHED=1
  BREWAU_OPERATION=""
  local owner_cache="${BREWAU_HOME}/Library/Caches/Homebrew"
  local signed="packages.arm64_golden_gate.jws.json"
  mkdir -p "${owner_cache}/api/internal" "${BREWAU_HOME}/.homebrew" "${BREWAU_ROOT_HOME}/.homebrew" "${BREWAU_TMP}"
  printf 'HOMEBREW_CACHE=%s\nHOMEBREW_NO_AUTO_UPDATE=1\n' "${fixture}/wrong-cache" >"${BREWAU_HOME}/.homebrew/brew.env"
  printf '%s\n' '{"trustedtaps":["vendor/tap"]}' >"${BREWAU_HOME}/.homebrew/trust.json"
  printf '%s\n' 'owner-only derived data' >"${owner_cache}/api/internal/executables.txt"
  : >"${WORK}/cache-calls"
  cat >"${fixture}/fake-sudo" <<'SUDO'
#!/bin/bash
[[ "$1" == -n ]] || exit 1
shift
exec "$@"
SUDO
  cat >"${HOMEBREW_BIN}" <<'BREW'
#!/bin/bash
set -eu
work="${0%/*}"
log="${work%/*}/cache-calls"
owner_home="${work}/service home"
owner_cache="${owner_home}/Library/Caches/Homebrew"
cache="${HOMEBREW_CACHE}"
api="${cache}/api/internal/packages.arm64_golden_gate.jws.json"
[[ "${HOMEBREW_NO_AUTO_UPDATE}" == 1 ]] || exit 11
case "$*" in
  info | "info --json=v2 --formula tailscale")
    [[ "${USER}" == "$(id -un)" && "${HOME}" == "${owner_home}" && "${cache}" == "${owner_cache}" ]] || exit 12
    settings="${XDG_CONFIG_HOME}/homebrew"
    [[ "$(LC_ALL=C grep -v '^#' "${settings}/brew.env")" == HOMEBREW_NO_AUTO_UPDATE=1 ]] || exit 12
    cmp -s "${settings}/trust.json" "${owner_home}/.homebrew/trust.json" || exit 12
    echo "$*" >>"${log}"
    if [[ -e "${work}/failed-cache-preflight" ]]; then exit 13; fi
    if [[ -e "${work}/hanging-cache-preflight" ]]; then
      [[ ! -e "${work}/resist-int" ]] || trap '' INT
      sleep 60 &
      echo "$$ $!" >"${work%/*}/hanging-pids"
      wait
      sleep 60
    fi
    if [[ ! -s "${api}" ]]; then
      printf '%s\n' 'populated API as owner' >>"${log}"
      printf '%s\n' 'cached API' >"${api}"
    fi
    ;;
  "services start tailscale" | "services list")
    [[ "${USER}" == root && "${HOME}" == "${work}/root home" && "${TMPDIR}" == /private/tmp &&
       "${cache}" == "${work}/var/root-cache" && "$(umask)" == 0022 ]] || exit 14
    cmp -s "${owner_cache}/api/internal/${api##*/}" "${api}" || exit 14
    [[ -e "${cache}/bootsnap" || ! -e "${cache}/api/internal/executables.txt" ]] || exit 14
    mkdir -p "${cache}/bootsnap/key" "${cache}/tool-selection"
    printf '%s\n' 'derived by root' >"${cache}/api/internal/executables.txt"
    echo "root $*" >>"${log}"
    if [[ -e "${work}/failed-root-service" ]]; then exit 19; fi
    ;;
  *) exit 15 ;;
esac
BREW
  chmod +x "${fixture}/fake-sudo" "${HOMEBREW_BIN}"
  # Exercise the actual filesystem checks with this user's UID and group, and
  # treat the fixture as the trusted root so the test needs no sudo.
  eval "$(declare -f brewau_root_cache brewau_root_cache_parents |
    sed -e "s/-user root/-user $(id -u)/g" -e "s/-group wheel/-group $(id -g)/g" \
      -e 's/ -o root -g wheel / /g' -e 's/"${dir}" != \//"${dir}" != "${fixture}"/')"
  eval "$(declare -f _brewau_exec_brew | sed "s#/usr/bin/sudo#${fixture}/fake-sudo#")"
  brewau_run_root_cache() { brewau_root_cache "$@"; }
  brewau_release_service_keg() { echo "handed back $1" >>"${WORK}/cache-calls"; }
  brewau_root_cache init || return
  case "${scenario}" in
    missing) rm -r "${BREWAU_ROOT_CACHE}" ;;
    missing-api) rm -r "${BREWAU_ROOT_CACHE}/api" ;;
    missing-internal) rm -r "${BREWAU_ROOT_CACHE}/api/internal" ;;
    missing-parent-writable) rm -r "${BREWAU_ROOT_CACHE}"; chmod g+w "${BREWAU_ROOT_CACHE%/*}" ;;
    dangling-link) rm -r "${BREWAU_ROOT_CACHE}"; ln -s "${fixture}/nowhere" "${BREWAU_ROOT_CACHE}" ;;
    init) stat -f '%Lp' "${BREWAU_ROOT_CACHE}" "${BREWAU_ROOT_CACHE}/api" "${BREWAU_ROOT_CACHE}/api/internal"; return ;;
    writable) chmod g+w "${BREWAU_ROOT_CACHE}" ;;
    parent-writable) chmod g+w "${BREWAU_ROOT_CACHE%/*}" ;;
    acl) chmod +a 'everyone allow read' "${BREWAU_ROOT_CACHE}/api" ;;
    link) mv "${BREWAU_ROOT_CACHE}" "${fixture}/target"; ln -s "${fixture}/target" "${BREWAU_ROOT_CACHE}" ;;
    derived-link) ln -s "${fixture}/outside" "${BREWAU_ROOT_CACHE}/api/formula_names.txt" ;;
    source-link) ln -s "${owner_cache}/api/internal/executables.txt" "${owner_cache}/api/unsafe.jws.json" ;;
    source-directory-link)
      mv "${owner_cache}/api/internal" "${owner_cache}/other"
      printf 'cached API\n' >"${owner_cache}/other/${signed}"
      ln -s "${owner_cache}/other" "${owner_cache}/api/internal"
      ;;
    source-fifo) mkfifo "${owner_cache}/api/unsafe.jws.json" ;;
    root-env) printf ' HOMEBREW_CACHE=%s\n' "${fixture}/wrong" >"${BREWAU_ROOT_HOME}/.homebrew/brew.env" ;;
    system-env) printf 'HOMEBREW_CACHE=%s\n' "${fixture}/wrong" >"${BREWAU_BREW_ENV}" ;;
    xdg-root-env)
      mkdir -p "${fixture}/xdg/homebrew"
      printf 'HOMEBREW_XDG_CONFIG_HOME=%s\n' "${fixture}/xdg" >"${BREWAU_BREW_ENV}"
      printf 'HOMEBREW_CACHE=%s\n' "${fixture}/wrong" >"${fixture}/xdg/homebrew/brew.env"
      ;;
    latin1) printf '# caf\351\n' >>"${BREWAU_HOME}/.homebrew/brew.env"; export LC_ALL=en_US.UTF-8 ;;
    nested-writable) mkdir "${BREWAU_ROOT_CACHE}/bootsnap"; chmod 775 "${BREWAU_ROOT_CACHE}/bootsnap" ;;
    readable) chmod 755 "${BREWAU_ROOT_CACHE}/api/internal" ;;
    leftover)
      touch "${BREWAU_ROOT_CACHE}/api/.api-abcdefgh" "${BREWAU_ROOT_CACHE}/api/internal/.api-ABCDEF_1" \
        "${BREWAU_ROOT_CACHE}/api/.api-other"
      mkdir -m 700 "${BREWAU_ROOT_CACHE}/api/.api-folder00"
      ;;
    stopped)
      # brewau stop was requested while the formula was being upgraded.
      BREWAU_STATE_DIR="${fixture}"
      BREWAU_OPERATION=123.456
      printf %s "${BREWAU_OPERATION}" >"${fixture}/stop.${BREWAU_OPERATION}"
      eval "$(declare -f brewau_brew_worker | sed 's/\$st\[4\] == 0/$st[4] == $>/')"
      if brewau_brew_worker 0 "${BREWAU_STATE_DIR}" "${BREWAU_OPERATION}" /usr/bin/true; then return 17; fi
      ;;
    hang | interrupt)
      touch "${fixture}/hanging-cache-preflight"
      [[ "${scenario}" == interrupt ]] || touch "${fixture}/resist-int"
      # The real limit is only recorded; the test cannot wait that long.
      brewau_bound_update() {
        echo "limit $1" >>"${WORK}/cache-calls"
        [[ "${scenario}" == interrupt ]] || set -- 3 "${@:2}"
        brewau_brew_worker "$1" "" "" "${@:2}"
      }
      ;;
    fail) touch "${fixture}/failed-cache-preflight" ;;
    root-fail) touch "${fixture}/failed-root-service" ;;
  esac
  if [[ "${scenario}" == list ]]; then
    brewau_exec_brew_as_root list "" services list || return
  else
    brewau_exec_brew_as_root start tailscale services start tailscale || return
  fi
  [[ "$(cat "${owner_cache}/api/internal/executables.txt")" == 'owner-only derived data' &&
     "$(cat "${BREWAU_ROOT_CACHE}/api/internal/executables.txt")" == 'derived by root' &&
     ! -e "${fixture}/wrong-cache" ]] || return 16
  case "${scenario}" in
    twice)
      brewau_exec_brew_as_root stop tailscale services list && brewau_root_cache init || return
      cd "${BREWAU_ROOT_CACHE}" && stat -f '%Lp %N' . api api/internal bootsnap bootsnap/key tool-selection
      return
      ;;
    missing*) stat -f '%Lp' "${BREWAU_ROOT_CACHE}" "${BREWAU_ROOT_CACHE}/api" "${BREWAU_ROOT_CACHE}/api/internal"; return ;;
    leftover) (cd "${BREWAU_ROOT_CACHE}/api" && find . -name '.api-*' | sort); return ;;
  esac
  cat "${WORK}/cache-calls"
)
check $'700\n700\n700' "$(service_cache_fixture init)" "setup creates private root cache directories"
check $'info --json=v2 --formula tailscale\npopulated API as owner\nroot services start tailscale\nhanded back tailscale' \
  "$(service_cache_fixture cold)" "cold root services use copied signatures and keep derived writes in root's cache"
check $'info --json=v2 --formula tailscale\npopulated API as owner\nroot services start tailscale\nhanded back tailscale' \
  "$(service_cache_fixture latin1 2>&1)" "a comment in brew.env that is not UTF-8 does not stop a root service"
check $'700 .\n700 api\n700 api/internal\n755 bootsnap\n755 bootsnap/key\n755 tool-selection' "$(service_cache_fixture twice 2>&1)" \
  "directories Homebrew creates in the root cache do not stop the next service command or setup"
for scenario in missing missing-api missing-internal; do
  check $'700\n700\n700' "$(service_cache_fixture "${scenario}" 2>&1)" "a service command creates the root cache directory again: ${scenario}"
done
check $'./.api-folder00\n./.api-other' "$(service_cache_fixture leftover 2>&1)" "a copy removes what a killed one left behind"
check $'info --json=v2 --formula tailscale\npopulated API as owner\nroot services start tailscale\nhanded back tailscale' \
  "$(service_cache_fixture stopped 2>&1)" "a stop request after an upgrade does not keep the old daemon running"
check $'info\npopulated API as owner\nroot services list' "$(service_cache_fixture list)" \
  "list warms the API without serializing installed formulae"
check 19 "$(service_cache_fixture root-fail; echo "$?")" "root Homebrew failure survives keg hand-back"
check $'info --json=v2 --formula tailscale\npopulated API as owner\nroot services start tailscale\nhanded back tailscale' \
  "$(cat "${WORK}/cache-calls")" "keg hand-back still runs when root Homebrew fails"
check 13 "$(service_cache_fixture fail; echo "$?")" "cache preparation errors propagate"
check 'info --json=v2 --formula tailscale' "$(cat "${WORK}/cache-calls")" \
  "a failed cache preparation never starts the root service or hands back its keg"
# The whole way a terminal command goes: under the operation lock, in its own process group.
BREWAU_STATE_DIR="${WORK}/lock-state"
mkdir "${BREWAU_STATE_DIR}"
eval "$(sed -n '/^passthrough_env() {/,/^}/p; /^with_operation_lock() {/,/^}/p' "${HERE}/../payload/opt/brewau/libexec/brew-policy")"
hanging_service() {
  rm -f "${WORK}/hanging-pids"
  {
    printf 'source %q\nWORK=%q\n' "${HERE}/../payload/opt/brewau/libexec/common.sh" "${WORK}"
    declare -f service_cache_fixture
    echo "service_cache_fixture $1"
  } >"${WORK}/hanging-service.sh"
}
hanging_left() {
  local pid
  [[ -s "${WORK}/hanging-pids" ]] || echo "never started"
  for pid in $(cat "${WORK}/hanging-pids"); do kill -0 "${pid}" 2>/dev/null && { echo "running"; kill -9 "${pid}"; }; done
  grep -E 'root services|handed back' "${WORK}/cache-calls"
  with_operation_lock 0 /usr/bin/true && echo "lock free"
}
hanging_service hang
output="$(with_operation_lock 1 /bin/bash "${WORK}/hanging-service.sh" 2>&1)"
check 125 "$?" "a cache preparation that hangs is ended"
check yes "$([[ "${output}" == *"did not finish within 5 minutes"*"tailscale"*"was not run"* ]] && echo yes || echo "${output}")" \
  "and the message says what happened"
check "limit 300" "$(grep limit "${WORK}/cache-calls")" "after the same time as brew update"
check "lock free" "$(hanging_left)" "with brew's children gone, no root Homebrew and the operation lock free"
# Ctrl-C and a closed terminal reach the whole group, but not brew, which has its own.
{
  printf 'BREWAU_STATE_DIR=%q\n' "${BREWAU_STATE_DIR}"
  declare -f passthrough_env with_operation_lock
  printf 'with_operation_lock 1 /bin/bash %q\n' "${WORK}/hanging-service.sh"
} >"${WORK}/terminal.sh"
for signal in INT HUP QUIT; do
  hanging_service interrupt
  /usr/bin/perl -e 'setpgrp(0, 0); $SIG{$_} = "DEFAULT" for qw(INT HUP QUIT); exec { $ARGV[0] } @ARGV' \
    /bin/bash "${WORK}/terminal.sh" >"${WORK}/terminal.out" 2>&1 &
  hanging=$!
  for ((i = 0; i < 200; i++)); do [[ -s "${WORK}/hanging-pids" ]] && break; sleep 0.05; done
  kill -s "${signal}" -- "-${hanging}"
  wait "${hanging}" 2>/dev/null
  # The lock is held until brew has ended.
  for ((i = 0; i < 100; i++)); do with_operation_lock 0 /usr/bin/true 2>/dev/null && break; sleep 0.05; done
  # A hangup or quit ends bash and so the lock at once; the watchdog then needs up to 2 seconds.
  [[ "${signal}" == INT ]] || for ((i = 0; i < 100; i++)); do
    # shellcheck disable=SC2046
    kill -0 $(cat "${WORK}/hanging-pids") 2>/dev/null || break
    sleep 0.05
  done
  check "lock free" "$(hanging_left)" "${signal} in the terminal also ends brew"
  for ((i = 0; i < 40; i++)); do [[ -n "$(ls "${WORK}/service-cache/service-tmp")" ]] || break; sleep 0.05; done
  check "" "$(ls "${WORK}/service-cache/service-tmp")" "and ${signal} leaves no copy of the owner's Homebrew settings"
done

for scenario in writable parent-writable missing-parent-writable dangling-link nested-writable readable acl link derived-link source-link source-directory-link source-fifo root-env system-env xdg-root-env; do
  output="$(service_cache_fixture "${scenario}" 2>&1)"
  check 1 "$?" "cache preparation refuses ${scenario}"
  case "${scenario}" in
    source-directory-link) reason='cannot open API cache directory' ;;
    source-*) reason='unsafe signed API cache file' ;;
    *-env) reason='remove HOMEBREW_CACHE from' ;;
    *) reason='unsafe root Homebrew cache' ;;
  esac
  check yes "$([[ "${output}" == *"${reason}"* ]] && echo yes)" "cache preparation explains ${scenario}"
  check no "$(grep -Eq 'root services|handed back' "${WORK}/cache-calls" && echo yes || echo no)" \
    "cache preparation refuses ${scenario} before root Homebrew or keg hand-back"
done

# --- brewau_bound_update ------------------------------------------------------
check 7 "$(brewau_bound_update 1 /bin/bash -c 'exit 7'; echo "$?")" "preserves a normal brew error"
update_lock="${WORK}/brew-update.lock"
update_interrupt="${WORK}/brew-update.interrupt"
update_status=0
brewau_bound_update 0.5 /usr/bin/perl -MFcntl=:flock -e '
  open(my $lock, ">", $ARGV[0]) or die $!;
  flock($lock, LOCK_EX) or die $!;
  $SIG{INT} = sub {
    open(my $interrupt, ">", $ARGV[1]) or die $!;
    exit 130;
  };
  my $pid = fork();
  die $! unless defined $pid;
  $SIG{INT} = "IGNORE" unless $pid;
  sleep 10;
' "${update_lock}" "${update_interrupt}" || update_status=$?
check 125 "${update_status}" "distinguishes a timeout that needed KILL"
check yes "$([[ -f "${update_interrupt}" ]] && echo yes)" "lets brew run its interrupt handler"
check 0 "$(/usr/bin/perl -MFcntl=:flock -e '
  open(my $lock, "+<", $ARGV[0]) or die $!;
  exit(flock($lock, LOCK_EX | LOCK_NB) ? 0 : 1);
' "${update_lock}"; echo "$?")" "releases the unchanged lock file even with an INT-resistant child"

update_status=0
brewau_bound_update 0.5 /usr/bin/perl -e '$SIG{INT} = sub { exit 130 }; sleep 10' || update_status=$?
check 124 "${update_status}" "a graceful timeout needs no forced termination"

# A signal must end the worker itself: bash goes on after a command that only exits.
signal_worker() {
  local signal="$1" scenario="$2"
  rm -f "${WORK}/signal-started" "${WORK}/brew-group.1.2"
  {
    printf 'source %q\ncd %q || exit\n' "${HERE}/../payload/opt/brewau/libexec/common.sh" "${WORK}"
    # shellcheck disable=SC2016
    case "${scenario}" in
      early) echo "eval \"\$(declare -f brewau_brew_worker | sed 's/my \\\$registered/kill(\"${signal}\", \$\$); &/')\"" ;;
      ignored) echo "trap '' ${signal}" ;;
    esac
    # The parent of brew is the worker.
    printf 'brewau_brew_worker 0 . 1.2 /bin/bash -c %q\n' "touch signal-started; kill -s ${signal} \$PPID; sleep 0.5; exit 7"
    # shellcheck disable=SC2016
    echo 'echo "$? $(ls signal-started brew-group.1.2 2>/dev/null | tr "\n" " ")"'
  } >"${WORK}/signal-worker.sh"
  /usr/bin/perl -e '$SIG{$_} = "DEFAULT" for qw(INT HUP QUIT TERM); exec { $ARGV[0] } @ARGV' /bin/bash "${WORK}/signal-worker.sh" 2>/dev/null
}
for signal in "INT 130" "HUP 129" "QUIT 131" "TERM 143"; do
  check "${signal#* } signal-started " "$(signal_worker "${signal% *}" running)" "${signal% *} ends the worker and removes its group file"
  check "${signal#* } " "$(signal_worker "${signal% *}" early)" "${signal% *} before brew starts ends the worker without starting brew"
done
for signal in INT HUP QUIT; do
  check "7 signal-started " "$(signal_worker "${signal}" ignored)" "an ignored ${signal} stays ignored"
done

# Ctrl-C during the update of a self-update: setup's own function, without its sudo.
printf '#!/bin/bash\ntouch %q\nsleep 60\n' "${WORK}/update-started" >"${WORK}/slow-brew"
chmod +x "${WORK}/slow-brew"
{
  printf 'source %q\n' "${HERE}/../payload/opt/brewau/libexec/common.sh"
  echo 'brewau_load_config() { :; }'
  printf 'BREWAU_FORBIDDEN_TAPS_CACHED=1\nHOMEBREW_BIN=%q\n' "${WORK}/slow-brew"
} >"${WORK}/service-common.sh"
{
  echo 'trap "echo cleaned" EXIT'
  sed -n '/^brew_as_service() {/,/^}/p' "${HERE}/../payload/opt/brewau/libexec/brewau-setup" |
    sed -e 's#/usr/bin/sudo -n -u "${BREWAU_USER}" ##' -e "s#/opt/brewau/libexec/common.sh#${WORK}/service-common.sh#"
  printf 'update_rc=0\nbrew_as_service update >/dev/null || update_rc=$?\necho "went on with ${update_rc}"\n'
} >"${WORK}/update.sh"
check 0 "$(grep -c 'sudo\|/opt/brewau' "${WORK}/update.sh")" "the self-update fixture leaves the installed brewau alone"
/usr/bin/perl -e 'setpgrp(0, 0); $SIG{INT} = "DEFAULT"; exec { $ARGV[0] } @ARGV' /bin/bash "${WORK}/update.sh" >"${WORK}/update.out" 2>&1 &
updating=$!
for ((i = 0; i < 200; i++)); do [[ -e "${WORK}/update-started" ]] && break; sleep 0.05; done
kill -s INT -- "-${updating}"
rc=0
wait "${updating}" 2>/dev/null || rc=$?
check "130 cleaned" "${rc} $(cat "${WORK}/update.out")" "Ctrl-C during brew update ends the script, after its EXIT trap"

# --- brewau_self_update_running -------------------------------------------------
BREWAU_SELF_UPDATE_MARKER="${WORK}/self-update.pid"
running() { brewau_self_update_running && echo yes || echo no; }
check "no" "$(running)" "no marker, no self-update"
echo "$$" >"${BREWAU_SELF_UPDATE_MARKER}"
check "no" "$(running)" "a marker naming another program does not count"
echo "garbage" >"${BREWAU_SELF_UPDATE_MARKER}"
check "no" "$(running)" "nor one that is not a PID"

echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
