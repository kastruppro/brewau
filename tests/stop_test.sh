#!/bin/bash
# Test invocation-bound requests and stopping a private brew group.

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
OP='41211.2026-12-04T11:32:51Z'
NEXT='41211.2026-12-04T11:33:51Z'
CALLS="${WORK}/calls"

# Run the production code with fixtures owned by the account running the tests.
eval "$(declare -f brewau_brew_worker | sed 's/\$st\[4\] == 0/$st[4] == $>/')"
id() { echo "${MOCK_UID:-0}"; }
brewau_self_update_running() { [[ "${MOCK_SELF_UPDATE:-0}" == 1 ]]; }
launchctl() { echo "unexpected launchctl" >>"${CALLS}"; return 1; }
ps() {
  [[ "${MOCK_PROTECT:-0}" == 0 ]] || echo "0 ${BREWAU_LIBEXEC}/brewau-agent protect"
}
state() {
  printf '{"kind":"%s","processID":41211,"started":"%s"%s}\n' "$1" "${2:-${OP#*.}}" "${3:-}" >"${WORK}/operation.json"
}
refuses() {
  local error
  if error="$(cmd_stop 2>&1)"; then
    echo "Expected stop to refuse: $1" >&2
    exit 1
  fi
  [[ "${error}" == *"$1"* && ! -s "${CALLS}" ]]
}

# The CLI waits on the real operation flock and never signals a launchd job.
/usr/bin/perl -MFcntl=:flock -e '
  open(my $lock, ">", "$ARGV[0]/operation.lock") or die $!;
  flock($lock, LOCK_EX) or die $!;
  open(my $ready, ">", "$ARGV[0]/lock-ready") or die $!;
  close($ready);
  for (1..200) { exit 0 if -f "$ARGV[0]/stop.$ARGV[1]"; select(undef,undef,undef,0.02); }
  die "stop request never arrived";
' "${WORK}" "${OP}" &
holder=$!
for ((i = 0; i < 50; i++)); do
  [[ ! -e "${WORK}/lock-ready" ]] || break
  /bin/sleep 0.02
done
[[ -e "${WORK}/lock-ready" ]]
state scan
output="$(cmd_stop)"
wait "${holder}"
[[ "${output}" == *"scan ended and released the operation lock."* ]]
[[ "${output}" == *"brew reinstall --cask <name>"* ]]
[[ ! -e "${WORK}/stop.${OP}" && ! -s "${CALLS}" ]]
[[ "$(cmd_stop)" == "No brewau job is running." ]]

# A cooperative request remains pending if a worker cannot stop yet.
stop_lock_free() { return 75; }
sleep() { :; }
refuses "the operation lock is still held"
[[ "$(cat "${WORK}/stop.${OP}")" == "${OP}" ]]
state scan "${NEXT#*.}"
[[ "$(brewau_running_operation)" == "scan ${NEXT}" ]]
(BREWAU_OPERATION="${NEXT}"; ! brewau_stop_requested)
mv "${WORK}/stop.${OP}" "${WORK}/stop.${NEXT}"
(BREWAU_OPERATION="${NEXT}"; ! brewau_stop_requested)
rm "${WORK}/stop.${NEXT}"

state protect
refuses "protect must finish"
state self-update
refuses "self-update must finish"
state scan
MOCK_PROTECT=1 refuses "protect must finish"
MOCK_SELF_UPDATE=1 refuses "self-update must finish"
MOCK_UID=501 refuses "run with sudo"
state scan "${OP#*.}" ',"finished":"2026-12-04T11:34:51Z"'
refuses "no running scan or upgrade was found"

# The same watchdog that starts brew records its group and sends TERM only
# while that group is active. It clears the record before the shell continues.
brewau_brew_worker 0 "${WORK}" "${OP}" /usr/bin/perl -e '
  $SIG{TERM} = sub { open(my $file, ">", "$ARGV[0]/term") or die $!; exit 0; };
  open(my $ready, ">", "$ARGV[0]/brew-ready") or die $!;
  close($ready);
  sleep 5;
' "${WORK}" &
worker=$!
for ((i = 0; i < 50; i++)); do
  [[ ! -e "${WORK}/brew-ready" || ! -s "${WORK}/brew-group.${OP}" ]] || break
  /bin/sleep 0.02
done
[[ -e "${WORK}/brew-ready" && -s "${WORK}/brew-group.${OP}" ]]
stop_request "${OP}"
rc=0
wait "${worker}" || rc=$?
[[ ${rc} == 130 && -e "${WORK}/term" && ! -e "${WORK}/brew-group.${OP}" ]]
touch "${WORK}/brew-group.${NEXT}"
rc=0
brewau_brew_worker 0 "${WORK}" "${NEXT}" /usr/bin/touch "${WORK}/unregistered-start" || rc=$?
[[ ${rc} == 1 && ! -e "${WORK}/unregistered-start" ]]
echo "stop tests passed"
