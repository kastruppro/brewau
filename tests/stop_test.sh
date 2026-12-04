#!/bin/bash
# Tests for sudo brewau stop. The fixture records signals instead of sending them.

set -eu

HERE="$(cd "$(dirname "$0")" && pwd -P)"
PAYLOAD="${HERE}/../payload/opt/brewau"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

sed -e "s#^BREWAU_LIBEXEC=.*#BREWAU_LIBEXEC=\"${PAYLOAD}/libexec\"#" -e '/^case "${1:-}" in/,$d' \
  "${PAYLOAD}/bin/brewau" >"${WORK}/brewau"
# shellcheck source=/dev/null
source "${WORK}/brewau"
BREWAU_STATE_DIR="${WORK}"
CALLS="${WORK}/calls"

# A real nonblocking flock probe sees both an unlocked file and a live holder.
touch "${WORK}/operation.lock"
stop_lock_free
/usr/bin/perl -MFcntl=:flock -e '
  open(my $lock, "+<", $ARGV[0]) or die $!;
  flock($lock, LOCK_EX) or die $!;
  open(my $ready, ">", $ARGV[1]) or die $!;
  close($ready);
  select(undef, undef, undef, 2);
' "${WORK}/operation.lock" "${WORK}/ready" &
lock_pid=$!
for ((i = 0; i < 40; i++)); do
  [[ ! -e "${WORK}/ready" ]] || break
  sleep 0.025
done
[[ -e "${WORK}/ready" ]]
rc=0
stop_lock_free || rc=$?
[[ ${rc} == 75 ]]
wait "${lock_pid}"
stop_lock_free

id() { echo "${MOCK_UID:-0}"; }
brewau_self_update_running() { [[ "${MOCK_SELF_UPDATE:-0}" == 1 ]]; }
stop_lock_free() { [[ -e "${WORK}/stopped" ]] || return 75; }
stop_log() { printf '%s\n' "$1" >"${WORK}/log"; }
sleep() { :; }
launchctl() {
  case "$*" in
    "print ${MOCK_LABEL:-system/com.kastruppro.brewau.scheduler}") echo "pid = 41211" ;;
    "kill TERM "*) echo "$*" >>"${CALLS}" ;;
    *) return 1 ;;
  esac
}
kill() {
  echo "$*" >>"${CALLS}"
  if [[ "$*" == "-KILL -- -41213" ]]; then touch "${WORK}/stopped"; fi
}
ps() {
  case "$*" in
    *uid=,command=*)
      [[ "${MOCK_PROTECT:-0}" == 0 ]] || echo "0 ${BREWAU_LIBEXEC}/brewau-agent protect"
      ;;
    *pgid=,lstart=*)
      if ! grep -q '^kill TERM' "${CALLS}"; then
        echo '41211 1 41211 Fri Dec  4 11:32:51 2026 S'
        echo '41212 41211 41211 Fri Dec  4 11:32:51 2026 S'
      fi
      if [[ ! -e "${WORK}/stopped" ]]; then
        echo '41213 41212 41213 Fri Dec  4 11:32:53 2026 S'
        echo '41214 41213 41213 Fri Dec  4 11:32:54 2026 S'
      fi
      echo '41215 1 41215 Fri Dec  4 11:30:51 2026 S'
      ;;
  esac
}
reset() {
  : >"${CALLS}"
  rm -f "${WORK}/stopped"
  printf '{"kind":"%s","processID":%s}\n' "$1" "${2:-41211}" >"${WORK}/operation.json"
}
refuses() {
  local error
  if error="$(cmd_stop 2>&1)"; then
    echo "Expected stop to refuse: $1" >&2
    exit 1
  fi
  [[ "${error}" == *"$1"* && ! -s "${CALLS}" ]]
}

reset scan
output="$(cmd_stop)"
[[ "${output}" == *"Stopped brewau scan (PID 41211)."* ]]
[[ "${output}" == *"brew reinstall --cask <name>"* ]]
grep -Fq '[stop] Stopped brewau scan' "${WORK}/log"
[[ "$(cat "${CALLS}")" == $'kill TERM system/com.kastruppro.brewau.scheduler\n-TERM -- -41213\n-KILL -- -41213' ]]
[[ "$(cmd_stop)" == "No brewau job is running." ]]

reset upgrade
MOCK_LABEL=system/com.kastruppro.brewau.upgrade cmd_stop >/dev/null
grep -qx 'kill TERM system/com.kastruppro.brewau.upgrade' "${CALLS}"

reset scan 41215
refuses "does not match a running launchd job"
reset protect
refuses "protect must finish"
reset self-update
refuses "self-update must finish"
reset scan
MOCK_SELF_UPDATE=1 refuses "self-update must finish"
MOCK_PROTECT=1 refuses "protect must finish"
MOCK_UID=501 refuses "run with sudo"

echo "stop tests passed"
