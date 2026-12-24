#!/bin/bash
# Unit tests for brew-policy's allow/deny decisions. Runs without installing.

set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=../payload/opt/brewau/libexec/brew-policy
source "${HERE}/../payload/opt/brewau/libexec/brew-policy"

ALLOWED_TAPS="acme/tools"
PASS=0
FAIL=0

expect() {
  local want="$1"
  shift
  local got
  DENY_REASON=""
  if check_command "$@"; then got=allow; else got=deny; fi
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: expected %s, got %s: brew %s %s\n' "${want}" "${got}" "$*" "${DENY_REASON:+(${DENY_REASON})}"
  fi
}

# Everyday usage.
expect allow
expect allow --version
expect allow list
expect allow info wget
expect allow install wget
expect allow install --cask firefox google-chrome
expect allow install node@22
expect allow install libxml++3
expect allow upgrade
expect allow upgrade --greedy --cask
expect allow uninstall --zap --cask firefox
expect allow cleanup --prune=all
expect allow search "/^py.*/"
expect allow outdated --json=v2
expect allow tap
expect allow tap homebrew/cask-fonts
expect allow tap acme/tools
expect allow install acme/tools/thing
expect allow install homebrew/cask/firefox
expect allow analytics off
expect allow doctor

# Every allowlist entry passes, including the last word on each line.
expect allow --config
expect allow missing
expect allow update-reset
expect allow update-reset -q
# Its arguments are repository paths, relative to where brew runs.
expect deny update-reset tmp
expect deny update-reset Library/Taps/acme/homebrew-tools
expect allow install --help wget
expect allow install -s wget
expect allow list --pinned
expect allow deps --include-test wget
expect allow upgrade --greedy-auto-updates
expect allow install --skip-cask-deps --cask firefox
expect allow completions --bash
EXTRA_ALLOWED_OPTIONS="--no-binaries
  --ignore-pinned"
expect allow install --no-binaries wget
expect allow upgrade --ignore-pinned
EXTRA_ALLOWED_OPTIONS=""
expect deny install "--force --zap" wget

# Help takes the name of one built-in command, not a path or free text.
expect allow help
expect allow help install
expect allow help services
expect allow help search
expect allow help rm
expect allow help -v install
expect allow --help install
expect allow -v help install
expect deny help firefox
expect deny help --cask firefox
# A name the policy does not know must not reach Homebrew's external-command lookup.
expect deny help not-a-command arg
expect deny help not-a-command install x
expect deny --help not-a-command arg
expect deny -h not-a-command arg
expect deny -v help not-a-command arg
expect deny help install wget
expect deny commands somename
expect deny commands install
expect allow -h
expect allow commands
expect allow commands --quiet
for cmd in help --help -h commands; do
  expect deny "${cmd}" ../install
  expect deny "${cmd}" /tmp/thing.rb
  expect deny "${cmd}" "install wget"
done
expect allow search "/^py.*/" "two words"
expect allow -S ../thing

# Arbitrary code execution as _brewau.
expect deny sh
expect deny ruby -e 'puts 1'
expect deny irb
expect deny edit wget
expect deny extract wget acme/tools
expect deny bundle
expect deny services start postgresql
expect deny tap-new evil/tap
expect deny developer on
expect deny command ls
expect deny install ./evil.rb
expect deny install /tmp/evil.rb
expect deny install https://example.com/evil.rb
expect deny install file:///tmp/evil.rb
expect deny info ../evil
expect deny install wget --cc=/tmp/evil
expect deny install --interactive wget
expect deny install -i wget
expect deny install --debug wget
expect deny install --appdir=/Library/LaunchDaemons --cask firefox
expect deny install -- wget
expect deny install --no-quarantine --cask firefox
# --adopt registers an app the user owns, whose code cask steps then run.
expect deny install --adopt --cask orbstack

# brew.sh moves a leading -v to the end, so the policy must see the real command.
expect allow -v
expect allow -v install wget
expect allow -v -v
expect deny -v sh
expect deny -v ruby
expect deny -v irb
expect deny -v edit wget
expect deny -v developer on
expect deny -v services start postgresql
expect deny -v x wget

# brew services runs as root, so only ALLOWED_SERVICES and safe actions pass.
ALLOWED_SERVICES="tailscale"
# A denial that brewau.conf can lift names the exact command, if it is safe.
fix() {
  local want="$1"
  shift
  DENY_FIX=""
  check_command "$@" >/dev/null 2>&1
  if [[ "${DENY_FIX}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: brew %s: expected fix "%s", got "%s"\n' "$*" "${want}" "${DENY_FIX}"
  fi
}
fix "sudo brewau config add ALLOWED_TAPS evil/tap" install evil/tap/thing
fix "sudo brewau config add ALLOWED_TAPS evil/tap" tap evil/tap
fix "sudo brewau config add ALLOWED_SERVICES postgresql" services start postgresql
fix "sudo brewau config add EXTRA_ALLOWED_OPTIONS --no-binaries" install --no-binaries wget
fix "" install --adopt --cask firefox
fix "" install '--x;id' wget
fix "" install ./local.rb
fix "" install wget

# brewau itself is removed with `sudo brewau uninstall`, never through brew.
expect deny uninstall --cask brewau
expect deny uninstall kastruppro/tap/brewau
expect deny rm --zap --cask BrewAU
expect deny remove wget brewau
expect deny upgrade --cask kastruppro/tap/brewau
ALLOWED_TAPS="acme/tools kastruppro/tap"
expect allow upgrade --cask kastruppro/tap/brewau
ALLOWED_TAPS="acme/tools"
expect allow reinstall --cask brewau
expect allow uninstall --cask brewau-other

# brewau trusts ALLOWED_TAPS itself; users may only list what is trusted.
expect allow trust
expect allow untrust
expect deny trust openai/tools
expect deny trust --tap acme/tools
expect deny untrust --tap acme/tools

expect allow services
expect allow services list
expect allow services list --json
expect allow services start tailscale
expect allow services restart tailscale
expect allow services stop tailscale
expect allow services info tailscale --json
expect allow -v services start tailscale
expect deny services start redis
expect deny services start tailscale redis
expect deny services start
expect deny services list tailscale
expect deny services start tailscale --file=/tmp/evil.plist
expect deny services start --file=/tmp/evil.plist tailscale
expect deny services start tailscale --sudo-service-user=root
expect deny services start tailscale --json
expect deny services cleanup
expect deny services start ../tailscale
expect deny services start acme/tools/tailscale
expect allow -v services
expect allow services --json
expect allow services --json list
expect allow services -v start tailscale
expect deny services start --json tailscale
expect deny services run tailscale
expect deny services tailscale
# Homebrew's aliases mean the same actions.
expect allow services s tailscale
expect allow services relaunch tailscale
expect allow services ls
expect deny services rm
expect deny services cl tailscale
ALLOWED_SERVICES=""

# check_services records what main() acts on.
ALLOWED_SERVICES="tailscale"
check_command -v services restart tailscale
if [[ "${SERVICE_ACTION} ${SERVICE_NAME}" == "restart tailscale" ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: check_services recorded '${SERVICE_ACTION} ${SERVICE_NAME}'"
fi
ALLOWED_SERVICES=""

# Commands after which cask apps are locked.
cask_lock() {
  local want="$1"
  shift
  local got=no
  cask_command "${CASK_INSTALL_COMMANDS}" "$@" && got=yes
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: cask install command $* is ${got}, expected ${want}"
  fi
}
cask_lock yes install install --cask firefox
cask_lock yes install install wget
cask_lock yes upgrade upgrade
cask_lock yes reinstall reinstall firefox
cask_lock yes upgrade -v upgrade
cask_lock no install install --formula wget
cask_lock no upgrade upgrade --formulae
cask_lock no uninstall uninstall --cask firefox
cask_lock no list list --cask

# Commands that can run code from cask apps, and the refusal when an app
# could not be protected.
code_from_apps() {
  local want="$1"
  shift
  local got=no
  cask_command "${CASK_UNINSTALL_COMMANDS}" "$@" && got=yes
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: cask uninstall command $* is ${got}, expected ${want}"
  fi
}
code_from_apps yes uninstall --cask firefox
code_from_apps yes upgrade
code_from_apps yes reinstall firefox
code_from_apps yes install --force firefox
# Installing an outdated cask upgrades it.
code_from_apps yes install firefox
code_from_apps no install --formula wget
code_from_apps no uninstall --formula wget
code_from_apps no list

brewau_protect_installed_apps() { [[ -z "${MOCK_UNPROTECTED}" ]] || { echo "${MOCK_UNPROTECTED}"; return 1; }; }
protected() {
  local want="$1"
  shift
  local got=deny
  DENY_REASON=""
  cask_apps_protected "$@" && got=allow
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: with ${MOCK_UNPROTECTED:-no} unprotected, $* was ${got}, expected ${want}"
  fi
}
# Homebrew's answers to `brew info`. docker-edge was renamed twice, so
# docker-desktop does not list it; "both" is a formula and a cask.
brewau_exec_brew() {
  local name="${4##*/}"
  echo "$*${BREWAU_PASSTHROUGH_ENV:+ [${BREWAU_PASSTHROUGH_ENV# }]}" >>"${INFO_CALLS}"
  name="$(brewau_lower "${name}")"
  case "$3:${name}" in
    --cask:docker-edge | --cask:docker | --cask:docker-desktop)
      echo '{"formulae": [], "casks": [{"token": "docker-desktop", "old_tokens": ["docker"]}]}' ;;
    --cask:firefox | --cask:both) echo "{\"formulae\": [], \"casks\": [{\"token\": \"${name}\", \"old_tokens\": []}]}" ;;
    --cask:new-name) echo '{"formulae": [], "casks": [{"token": "new-name", "old_tokens": ["slack"]}]}' ;;
    --cask:empty) echo '{"formulae": [], "casks": []}' ;;
    --cask:flaky) echo "Error: Failed to download the API data" >&2; return 1 ;;
    --cask:*) echo "Error: Cask '${name}' is unavailable: No Cask with this name exists." >&2; return 1 ;;
    # In an allowed tap that has to be added before Homebrew can look it up.
    --formula:thing) [[ -n "${TAPPED:-}" ]] || { echo "Error: No available formula" >&2; return 1; } ;;
    --formula:wget | --formula:both | --formula:flaky) echo '{"formulae": [{}], "casks": []}' ;;
    *) echo "Error: No available formula with the name \"${name}\"." >&2; return 1 ;;
  esac
}
INFO_CALLS="$(mktemp)"
BREWAU_TMP="$(mktemp -d)"
trap 'rm -rf "${INFO_CALLS}" "${BREWAU_TMP}"' EXIT
same() {
  if [[ "$1" == "$2" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "$3" "$1" "$2"
  fi
}
MOCK_UNPROTECTED=""
protected allow --cask firefox
protected allow no-such-name
same "" "$(cat "${INFO_CALLS}")" "no name is looked up while every app is protected"
MOCK_UNPROTECTED="slack"
protected allow --cask firefox
protected deny --cask slack
protected deny homebrew/cask/slack
protected deny --greedy
# Homebrew lower-cases names and accepts the names a cask had before.
protected deny --cask Slack
protected deny Homebrew/Cask/SLACK
MOCK_UNPROTECTED=$'docker-desktop docker\nslack'
protected deny --cask docker
protected deny homebrew/cask/Docker
protected deny docker-desktop
protected deny slack
protected allow --cask firefox
protected deny
if [[ "${DENY_REASON}" == "the apps of docker-desktop slack could not"* ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the refusal must name casks by their current names: ${DENY_REASON}"
fi
# Names that only Homebrew can connect to the cask (docker-edge became docker,
# then docker-desktop) are looked up. What is not found is refused.
MOCK_UNPROTECTED="docker-desktop docker"
protected deny docker-edge
same "the app of docker-desktop could not be protected or verified, so its code cannot be trusted; if you mean a formula, add --formula" "${DENY_REASON}" \
  "the refusal names the cask the name stands for"
protected deny --cask docker-edge
same "the app of docker-desktop could not be protected or verified, so its code cannot be trusted" "${DENY_REASON}" \
  "without the advice about formulae after --cask"
# The advice in a refusal has to be true: following it gets the command through.
protected deny docker
same "the app of docker could not be protected or verified, so its code cannot be trusted; if you mean a formula, add --formula" "${DENY_REASON}" \
  "a formula with the name of an unprotected cask"
code_from_apps no install --formula docker
protected deny docker --cask
same "the app of docker could not be protected or verified, so its code cannot be trusted" "${DENY_REASON}" "wherever --cask is"
protected deny gone
same "'gone' could not be looked up, and the app of another cask is not protected; if you mean a formula, add --formula; otherwise check the name, or run: brew update" \
  "${DENY_REASON}" "an installed formula that has left Homebrew"
code_from_apps no uninstall --formula gone
protected deny acme/tools/thing
same "'acme/tools/thing' could not be looked up, and the app of another cask is not protected; if you mean a formula, add --formula; if its tap is new here, first run: brew tap acme/tools; otherwise check the name, or run: brew update" \
  "${DENY_REASON}" "a formula in a tap that is not there yet"
expect allow tap acme/tools
code_from_apps no tap acme/tools
code_from_apps no install --formula acme/tools/thing
TAPPED=1
protected allow acme/tools/thing
TAPPED=""
protected deny homebrew/core/gone
same "0" "$(grep -c "brew tap" <<<"${DENY_REASON}")" "an official tap never needs adding"
protected deny --cask gone
same "'gone' could not be looked up, and the app of another cask is not protected; check the name, or run: brew update" "${DENY_REASON}" "a cask that is not found"
protected deny homebrew/cask/Docker-Edge
protected deny firefox docker-edge
protected deny wget docker-edge
protected allow wget
protected allow homebrew/core/wget
protected allow wget firefox
protected deny --cask wget
protected deny --casks wget
protected deny no-such-name
protected deny wget no-such-name
protected deny empty
# Not proof that there is no such cask, so the formula does not count.
protected deny flaky
MOCK_UNPROTECTED="both"
protected deny both
MOCK_UNPROTECTED="slack"
protected allow both
protected deny new-name
: >"${INFO_CALLS}"
BREWAU_PASSTHROUGH_ENV=""
protected allow wget
same $'info --json=v2 --cask wget [HOMEBREW_NO_AUTO_UPDATE=1]\ninfo --json=v2 --formula wget [HOMEBREW_NO_AUTO_UPDATE=1]' \
  "$(cat "${INFO_CALLS}")" "a lookup does not update Homebrew"
same " HOMEBREW_NO_AUTO_UPDATE=1" "${BREWAU_PASSTHROUGH_ENV}" "nor does the command after it, which could change what the name means"
BREWAU_PASSTHROUGH_ENV=""
same "" "$(ls "${BREWAU_TMP}")" "no temporary file is left"
# A failure that names no cask is not a pass.
if ! (brewau_protect_installed_apps() { return 1; }; cask_apps_protected --cask firefox); then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a protection failure without a cask name must be refused"
fi

# Help and dry runs must reach Homebrew without running either protection pass.
readonly_calls="$(
  brewau_load_config() { :; }
  audit() { :; }
  cask_apps_protected() { echo "preflight"; }
  brewau_protect_installed_apps() { echo "postflight" >&2; }
  brewau_refresh_completions() { echo "completions"; }
  brewau_exec_brew() {
    if brewau_in_words HOMEBREW_NO_AUTO_UPDATE=1 "${BREWAU_PASSTHROUGH_ENV}"; then printf 'read-only '; fi
    printf 'brew %s\n' "$*"
  }
  (run_policy upgrade --cask --dry-run firefox)
  (run_policy -v upgrade --cask -n firefox)
  (run_policy reinstall --help firefox)
  (run_policy upgrade --cask -h firefox)
  (run_policy upgrade --cask firefox) 2>&1
)"
if [[ "${readonly_calls}" == $'read-only brew upgrade --cask --dry-run firefox\nread-only brew -v upgrade --cask -n firefox\nread-only brew reinstall --help firefox\nread-only brew upgrade --cask -h firefox\npreflight\nbrew upgrade --cask firefox\npostflight\ncompletions' ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  printf 'FAIL: help and dry runs must skip app protection and completion writes, got:\n%s\n' "${readonly_calls}"
fi

# Taps outside the allowlist.
expect deny tap evil/tap
expect deny tap acme/tools https://evil.example/tools.git
expect deny tap --custom-remote acme/tools
expect deny install evil/tap/thing
expect deny upgrade evil/tap/thing
expect deny analytics on extra

# Option injection disguised as names.
expect deny install '-'
expect deny install 'wget;id'
expect deny install 'wget$(id)'
expect deny install $'wget\nid'

# Drift checks against the installed Homebrew, whose brew.sh rewrites argv
# before dispatch. The policy must agree with every rewrite.
BREW_SH="/opt/homebrew/Library/Homebrew/brew.sh"
if [[ -r "${BREW_SH}" ]]; then
  # Only the known `-v` rotation may reorder arguments.
  if [[ "$(grep -c 'set -- "\$@"' "${BREW_SH}")" -eq 1 ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: ${BREW_SH} reorders argv in a new way; review check_command"
  fi
  # An allowed alias must map to an allowed command.
  while read -r alias target; do
    DENY_REASON=""
    check_command "${alias}" || continue
    if check_command "${target}"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      echo "FAIL: allowed alias '${alias}' maps to denied command '${target}'"
    fi
  done < <(sed -n 's/^ *\([^ )]*\)) HOMEBREW_COMMAND="\([^"]*\)" ;;.*/\1 \2/p' "${BREW_SH}")
else
  echo "skipping Homebrew drift checks: ${BREW_SH} not found"
fi

# A separate flock holder uses the same operation.lock as the Swift agent.
BREWAU_STATE_DIR="$(mktemp -d)"
/usr/bin/perl -MFcntl=:flock -e '
  open(my $lock, ">>", $ARGV[0]) or die $!;
  flock($lock, LOCK_EX) or die $!;
  open(my $ready, ">", $ARGV[1]) or die $!;
  close($ready);
  sleep(5);
' "${BREWAU_STATE_DIR}/operation.lock" "${BREWAU_STATE_DIR}/ready" &
lock_pid=$!
for ((i=0; i<50; i++)); do
  [[ -e "${BREWAU_STATE_DIR}/ready" ]] && break
  sleep 0.02
done
lock_output="$(with_operation_lock 0 /usr/bin/touch "${BREWAU_STATE_DIR}/ran" 2>&1)"
lock_status=$?
kill "${lock_pid}" 2>/dev/null
wait "${lock_pid}" 2>/dev/null
if [[ "${lock_status}" == 75 && "${lock_output}" == *"another operation is running"* &&
  ! -e "${BREWAU_STATE_DIR}/ran" ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: an existing flock must time out before the cask command runs"
fi
PERL5OPT=-Z with_operation_lock 0 /bin/bash -c 'exit 7'
if [[ $? == 7 ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a released lock should let the command run in a clean environment and return its status"
fi

rm -f "${BREWAU_STATE_DIR}/operation.lock"
ln -s "${BREWAU_STATE_DIR}/target" "${BREWAU_STATE_DIR}/operation.lock"
if ! with_operation_lock 0 /usr/bin/touch "${BREWAU_STATE_DIR}/ran" 2>/dev/null &&
  [[ ! -e "${BREWAU_STATE_DIR}/target" && ! -e "${BREWAU_STATE_DIR}/ran" ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a symlink lock must be rejected without running the cask command"
fi
rm -rf "${BREWAU_STATE_DIR}"

lock_paths="$(
  BREWAU_USER="$(id -un)"
  with_operation_lock() { printf 'locked %s\n' "${*:8}"; }
  run_policy() { printf 'direct %s\n' "$*"; }
  main -v reinstall --cask firefox
  main uninstall firefox
  main install --formula wget
  main migrate --cask firefox
  main update
  main update-reset
  main -v update-reset -q
  main cleanup
  main services start tailscale
  main outdated
  main tap acme/tools
  main list
)"
if [[ "${lock_paths}" == $'locked -v reinstall --cask firefox\nlocked uninstall firefox\nlocked install --formula wget\nlocked migrate --cask firefox\nlocked update\nlocked update-reset\nlocked -v update-reset -q\nlocked cleanup\nlocked services start tailscale\nlocked outdated\nlocked tap acme/tools\ndirect list' ]]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  printf 'FAIL: cache and cask operations must use the operation lock, got:\n%s\n' "${lock_paths}"
fi

# The audit log quotes arguments so free text cannot forge entries.
BREWAU_LOG_DIR="$(mktemp -d)"
BREWAU_AUDIT_LOG="${BREWAU_LOG_DIR}/audit.log"
SUDO_USER=tester
audit allow search $'x\n2026-01-01T00:00:00Z user=root decision=allow argv=sh'
audit allow
if [[ "$(wc -l <"${BREWAU_AUDIT_LOG}" | tr -d ' ')" -eq 2 ]] &&
  grep -q "user=tester decision=allow argv=search \\$'x\\\\n" "${BREWAU_AUDIT_LOG}"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: audit log entries are not one quoted line each:"
  cat "${BREWAU_AUDIT_LOG}"
fi
rm -rf "${BREWAU_LOG_DIR}"

# sudo passes on the caller's locale, which decides what [A-Za-z] matches.
in_locale() {
  local locale="$1"
  shift
  # shellcheck disable=SC2016
  /usr/bin/env -i PATH="${PATH}" "LANG=${locale}" "$@" /bin/bash -p -c '
    source "$1" || exit 1
    ALLOWED_TAPS="acme/tools"
    shift
    if [[ $# == 0 ]]; then passthrough_env
    elif check_command "$@"; then echo allow
    else echo deny
    fi' policy "${HERE}/../payload/opt/brewau/libexec/brew-policy" ${LOCALE_ARGS[@]+"${LOCALE_ARGS[@]}"}
}
expect_locale() {
  local want="$1" got
  shift
  got="$(in_locale "$@")"
  if [[ "${got}" == "${want}" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: expected %q, got %q: %q (%q)\n' "${want}" "${got}" "$*" "${LOCALE_ARGS[*]-}"
  fi
}
LOCALE_ARGS=()
expect_locale " TERM=xterm-256color COLUMNS=120 LINES=40 LANG=da_DK.UTF-8 LC_ALL=en_US.UTF-8 NO_COLOR=1" \
  da_DK.UTF-8 TERM=xterm-256color COLUMNS=120 LINES=40 LC_ALL=en_US.UTF-8 NO_COLOR=1
expect_locale " LANG=en_US.UTF-8" en_US.UTF-8 TERM="xterm red"
expect_locale " LANG=en_US.UTF-8" en_US.UTF-8 TERM=$'xterm\nred'
if locale -a | grep -Fx kk_KZ.PT154 >/dev/null; then
  for value in "xterm red" $'xterm\tred' $'xterm\nred' 'xterm;red' 'xterm*'; do
    expect_locale " LANG=kk_KZ.PT154" kk_KZ.PT154 TERM="${value}"
    expect_locale " LANG=en_US.UTF-8 LC_ALL=kk_KZ.PT154" en_US.UTF-8 LC_ALL=kk_KZ.PT154 TERM="${value}"
  done
  expect_locale " TERM=xterm-256color LANG=kk_KZ.PT154" kk_KZ.PT154 TERM=xterm-256color
  LOCALE_ARGS=(install wget)
  expect_locale allow kk_KZ.PT154
  LOCALE_ARGS=(install acme/tools/thing)
  expect_locale allow kk_KZ.PT154
  for value in ./thing.rb /tmp/thing.rb "wget curl" https://example.com/thing.rb; do
    LOCALE_ARGS=(install "${value}")
    expect_locale deny kk_KZ.PT154
  done
  LOCALE_ARGS=(tap-info "acme/tools other")
  expect_locale deny kk_KZ.PT154
else
  echo "skipped: no kk_KZ.PT154 locale on this Mac"
fi
if locale -a | grep -Fx zh_HK.Big5HKSCS >/dev/null; then
  LOCALE_ARGS=(uninstall BREWAU)
  expect_locale deny zh_HK.Big5HKSCS
  LOCALE_ARGS=(tap ACME/tools)
  expect_locale allow zh_HK.Big5HKSCS
  # The configured names are lower-cased before check_command runs.
  if [[ "$(LC_ALL=zh_HK.Big5HKSCS brewau_lower ABC)" == abc ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: brewau_lower follows the caller's locale"; fi
else
  echo "skipped: no zh_HK.Big5HKSCS locale on this Mac"
fi

echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
