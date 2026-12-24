# shellcheck shell=bash
# Shared definitions for brewau. Sourced by brew-policy, brewau-upgrade and
# the installer scripts. Must stay compatible with /bin/bash 3.2.

BREWAU_ROOT="/opt/brewau"
BREWAU_USER="_brewau"
BREWAU_GROUP="_brewau"
BREWAU_USERS_GROUP="brewau_users"
BREWAU_LABEL="com.kastruppro.brewau.upgrade"
BREWAU_PLIST="/Library/LaunchDaemons/${BREWAU_LABEL}.plist"
BREWAU_SUDOERS="/etc/sudoers.d/brewau"
BREWAU_PATHS_D="/etc/paths.d/10-brewau"
BREWAU_CONF="${BREWAU_ROOT}/etc/brewau.conf"
BREWAU_VAR="${BREWAU_ROOT}/var"
BREWAU_HOME="${BREWAU_VAR}/home"
BREWAU_ROOT_HOME="/var/root"
BREWAU_ROOT_CACHE="${BREWAU_VAR}/root-cache"
BREWAU_TMP="${BREWAU_VAR}/tmp"
# Where root stages copies of apps: only root can change anything there, unlike
# /Applications, where admins can rename what root is working on.
BREWAU_STAGING_DIR="${BREWAU_VAR}"
BREWAU_LOG_DIR="${BREWAU_VAR}/log"
BREWAU_STATE_DIR="${BREWAU_VAR}/state"
# What brewau knows about each cask app's code signature (see brewau_app_trusted).
BREWAU_APP_STATE_DIR="${BREWAU_STATE_DIR}/apps"
BREWAU_AUDIT_LOG="${BREWAU_LOG_DIR}/audit.log"

# Homebrew's system-wide environment file and the block brewau manages in it.
BREWAU_BREW_ENV="/etc/homebrew/brew.env"
BREWAU_BREW_ENV_BEGIN="# BEGIN brewau (managed; regenerate with: sudo brewau reload)"
BREWAU_BREW_ENV_END="# END brewau"

HOMEBREW_PREFIX_PATH="/opt/homebrew"
# Where casks put apps. Overridden only by tests.
BREWAU_APPDIR="${BREWAU_APPDIR:-/Applications}"
HOMEBREW_BIN="${HOMEBREW_PREFIX_PATH}/bin/brew"
# Homebrew's default is ~/Library/Fonts, which here is BREWAU_USER's.
BREWAU_CASK_OPTS="--fontdir=/Library/Fonts"

# Taps that are always trusted. Everything else must be listed in
# ALLOWED_TAPS in brewau.conf.
BREWAU_OFFICIAL_TAP_RE='^homebrew/[a-z0-9][a-z0-9._-]*$'

# brewau's own tap, whose cask brewau updates itself from. It is trusted like
# any tap: only while it is in ALLOWED_TAPS.
BREWAU_TAP="kastruppro/tap"
BREWAU_CASK="${BREWAU_TAP}/brewau"
# Written (root-only) while `brewau-agent self-update` holds the operation
# lock, so the package scripts know no scan or upgrade can be running.
BREWAU_SELF_UPDATE_MARKER="${BREWAU_ROOT}/etc/self-update.pid"

# Settings the organisation's MDM pushes for this computer: a custom settings
# payload for com.kastruppro.brewau. Only root (the MDM client) can write it.
BREWAU_MANAGED_PREFS="/Library/Managed Preferences/com.kastruppro.brewau.plist"
BREWAU_MANAGED_OWNER=0

# Config defaults; overridden by brewau_load_config.
ALLOWED_TAPS=""
FORBIDDEN_FORMULAE=""
FORBIDDEN_CASKS=""
EXTRA_ALLOWED_OPTIONS=""
AUTO_UPGRADE="1"
CLEANUP_PRUNE_DAYS="1"
UPGRADE_GREEDY="1"
UPGRADE_EXCLUDE=""
ALLOWED_SERVICES=""
UPGRADE_HOUR="4"
UPGRADE_MINUTE="0"
SCAN_MINUTES="60"
UPGRADE_MODE="daily"
UPGRADE_INTERVAL_HOURS="1"
UPGRADE_WEEKDAY="2"
UPGRADE_TIMES=""
UPDATE_HOMEBREW="1"

# 1 makes every problem in brewau.conf fatal (`brewau config` sets it while an
# administrator edits). Otherwise problems that cannot weaken the policy only
# warn, so a stale value never locks everyone out of brew.
BREWAU_CONFIG_STRICT=0

# 1 while brewau first takes over: apps as they are then become the record,
# since whoever owned them before is trusted (see brewau_protect_apps).
BREWAU_APPS_BASELINE=0

# Set once by brewau_cache_forbidden_taps for jobs that run brew many times.
BREWAU_FORBIDDEN_TAPS_CACHE=""
BREWAU_FORBIDDEN_TAPS_CACHED=0

# NAME=value pairs brewau_exec_brew passes on (set by the policy).
BREWAU_PASSTHROUGH_ENV=""
BREWAU_OPERATION=""

# The legacy ACL entry brewau removes from cask apps (see brewau_unpin_app),
# and how `ls -le` shows it.
BREWAU_APP_ACL="everyone deny delete"
BREWAU_APP_ACL_SHOWN="group:everyone deny delete"

brewau_die() {
  echo "brewau: $*" >&2
  exit 1
}

brewau_lower() {
  echo "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# True if $1 is one of the whitespace-separated words in $2.
brewau_in_words() {
  [[ -n "$1" && "$1" != *[[:space:]]* ]] || return 1
  case " ${2//[[:space:]]/ } " in *" $1 "*) return 0 ;; esac
  return 1
}

# True if the computer's MDM profile sets boolean $1 (true, 1 or yes). A file
# that is not root-owned, or that others can write, does not count.
brewau_managed() {
  local file="${BREWAU_MANAGED_PREFS}" value
  [[ -f "${file}" && ! -L "${file}" ]] || return 1
  [[ "$(stat -f '%u' "${file}")" == "${BREWAU_MANAGED_OWNER}" ]] || return 1
  (((8#$(stat -f '%Lp' "${file}") & 8#022) == 0)) || return 1
  value="$(plutil -extract "$1" raw -o - "${file}" 2>/dev/null)" || return 1
  case "$(brewau_lower "${value}")" in true | 1 | yes) return 0 ;; esac
  return 1
}

# True if dotted version $1 is newer than $2 (numbers only, e.g. 0.6.10 > 0.6.9).
brewau_version_newer() {
  local IFS=. i x y a=() b=()
  read -ra a <<<"$1"
  read -ra b <<<"$2"
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ && "$2" =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
  for ((i = 0; i < ${#a[@]} || i < ${#b[@]}; i++)); do
    x="${a[i]:-0}"
    y="${b[i]:-0}"
    ((10#${x} > 10#${y})) && return 0
    ((10#${x} < 10#${y})) && return 1
  done
  return 1
}

# Only setup updates this marker. PackageKit copies VERSION before setup runs.
brewau_setup_complete() {
  local marker="${BREWAU_ROOT}/share/VERSION.complete"
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ && -f "${marker}" && ! -L "${marker}" &&
    "$(cat "${marker}")" == "$1" ]]
}

# Match the package version used by brewau's updater and diagnostics.
brewau_cask_is_current() {
  local numeric='^[0-9]+(\.[0-9]+)*$'
  [[ "$1" =~ ${numeric} && "$2" =~ ${numeric} ]] && ! brewau_version_newer "$2" "$1"
}

brewau_self_cask_row() {
  local catalog="$1" count i
  count="$(plutil -extract casks raw -expect array -o - - <<<"${catalog}" 2>/dev/null)" || return 1
  for ((i = 0; i < count; i++)); do
    if [[ "$(plutil -extract "casks.${i}.full_token" raw -o - - <<<"${catalog}" 2>/dev/null)" == "${BREWAU_CASK}" ]]; then
      printf '%s\n' "${i}"
      return 0
    fi
  done
  return 1
}

# True while `brewau-agent self-update` runs: it holds the operation lock, so
# no scan or upgrade can be busy, and it must not be stopped itself.
brewau_self_update_running() {
  local pid
  pid="$(cat "${BREWAU_SELF_UPDATE_MARKER}" 2>/dev/null)" || return 1
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  [[ "$(ps -o comm= -p "${pid}" 2>/dev/null)" == *brewau-agent ]]
}

# Writes KEY="value" into config file $1, replacing the key's lines or
# appending one. The value must be one line the parser accepts.
brewau_config_write() {
  local file="$1" key="$2" value="$3"
  [[ "${key}" =~ ^[A-Z_]+$ ]] || brewau_die "'${key}' is not a setting name"
  [[ "${value}" == *,* ]] && brewau_die "separate the entries of ${key} with spaces, not commas"
  # No quotes or newlines: nothing that could start another line.
  [[ "${value}" =~ ^[A-Za-z0-9@/._+=\ -]*$ ]] || brewau_die "invalid value for ${key}: ${value}"
  case "${key}" in FORBIDDEN_FORMULAE | FORBIDDEN_CASKS) brewau_forbidden_notes "$@" ;; esac
  brewau_rewrite_file "${file}" awk -v key="${key}" -v line="${key}=\"${value}\"" '
    $0 ~ "^[[:space:]]*" key "=" { if (!done) print line; done = 1; next }
    { print }
    END { if (!done) print line }' || brewau_die "could not write ${key}"
}

# Says so when setting forbidden list $2 in brewau.conf copy $1 to $3 leaves a
# ban in force that its caller may think is gone: another entry, or a line in
# brew.env, still covers an entry that was removed.
brewau_forbidden_notes() {
  local file="$1" key="$2" value="$3" old word name entry admin
  old="$(brewau_load_config "${file}" 2>/dev/null && printf '%s' "${!key}")" || return 0
  admin="$(brewau_brew_env_admin "HOMEBREW_${key}")"
  for word in ${old}; do
    brewau_in_words "${word}" "${value}" && continue
    # Homebrew also compares the name without its tap.
    for name in $(brewau_forbidden_names "${word} ${word##*/}"); do
      for entry in ${value}; do
        brewau_in_words "${name}" "$(brewau_forbidden_names "${entry}")" || continue
        echo "brewau: WARNING: ${word} is still forbidden, by ${entry}" >&2
        continue 3
      done
      brewau_in_words "${name}" "${admin}" || continue
      echo "brewau: WARNING: ${word} is still forbidden, by ${name} in ${BREWAU_BREW_ENV}" >&2
      continue 2
    done
  done
}

brewau_daemon_loaded() {
  launchctl print "system/${BREWAU_LABEL}" >/dev/null 2>&1
}

# Reports a problem in brewau.conf that cannot weaken the policy: fatal with
# BREWAU_CONFIG_STRICT=1, otherwise a warning. $2 says what happens instead.
brewau_config_problem() {
  [[ "${BREWAU_CONFIG_STRICT}" == "1" ]] && brewau_die "$1"
  echo "brewau: warning: $1${2:+; $2}" >&2
}

# Parse brewau.conf as KEY="value" lines. The file is never sourced, so a
# tampered config cannot execute code; only known keys are accepted. A line
# that does not parse and an unknown key are always fatal: either could be a
# misspelt restriction (no key has ever been retired).
brewau_load_config() {
  local file="${1:-${BREWAU_CONF}}" line key value n=0
  [[ -r "${file}" ]] || return 0
  while IFS= read -r line || [[ -n "${line}" ]]; do
    n=$((n + 1))
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "${line}" =~ ^[[:space:]]*([A-Z_]+)=(.*)$ ]] ||
      brewau_die "${file} line ${n}: expected KEY=\"value\" (upper-case key, no spaces around =)"
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    value="${value%\"}"
    value="${value#\"}"
    [[ "${value}" == *,* ]] &&
      brewau_die "${file} line ${n}: separate the entries of ${key} with spaces, not commas"
    [[ "${value}" =~ ^[A-Za-z0-9@/._+=[:space:]-]*$ ]] || brewau_die "${file} line ${n}: invalid value for ${key}"
    case "${key}" in
      ALLOWED_TAPS | FORBIDDEN_FORMULAE | FORBIDDEN_CASKS | EXTRA_ALLOWED_OPTIONS | \
        CLEANUP_PRUNE_DAYS | AUTO_UPGRADE | UPGRADE_GREEDY | UPGRADE_EXCLUDE | UPGRADE_HOUR | UPGRADE_MINUTE | ALLOWED_SERVICES | \
        SCAN_MINUTES | UPGRADE_MODE | UPGRADE_INTERVAL_HOURS | UPGRADE_WEEKDAY | UPGRADE_TIMES | UPDATE_HOMEBREW)
        printf -v "${key}" '%s' "${value}"
        ;;
      *) brewau_die "${file} line ${n}: unknown key ${key}" ;;
    esac
  done <"${file}"
  ALLOWED_TAPS="$(brewau_lower "${ALLOWED_TAPS}")"
  brewau_check_config "${file}"
}

# Prints the package names in $1, each followed by the name Homebrew compares
# with if that differs: lower case, and without an official tap's prefix. The
# spelling given stays, since a tap may have a formula with capitals.
brewau_forbidden_names() {
  local word name out=""
  for word in $1; do
    name="$(brewau_lower "${word}")"
    name="${name#homebrew/core/}"
    name="${name#homebrew/cask/}"
    out="${out} ${word}"
    [[ "${name}" == "${word}" ]] || out="${out} ${name}"
  done
  echo "${out# }"
}

# Normalises the boolean setting named $1 to 0 or 1; $2 is its default.
brewau_config_bool() {
  local key="$1" default="$2" file="$3"
  case "$(brewau_lower "${!key}")" in
    1 | yes | true | on) printf -v "${key}" 1 ;;
    0 | no | false | off) printf -v "${key}" 0 ;;
    *)
      brewau_config_problem "${key} must be 0 or 1 in ${file}" "using ${default}"
      printf -v "${key}" '%s' "${default}"
      ;;
  esac
}

# Keeps only the entries of list setting $1 that match regex $2.
brewau_config_list() {
  local key="$1" re="$2" what="$3" file="$4" word kept=""
  for word in ${!key}; do
    if [[ "${word}" =~ ${re} ]]; then
      kept="${kept:+${kept} }${word}"
    else
      brewau_config_problem "${key}: '${word}' is not ${what} in ${file}" "ignoring it"
    fi
  done
  printf -v "${key}" '%s' "${kept}"
}

# Checks the values that the policy, the job and the LaunchDaemon depend on.
# Invalid entries can only ever narrow what is allowed, so they are dropped
# (or reset to the default) with a warning rather than blocking brew.
brewau_check_config() {
  local file="$1"
  if ! [[ "${CLEANUP_PRUNE_DAYS}" =~ ^([0-9]+|all)$ ]]; then
    brewau_config_problem "CLEANUP_PRUNE_DAYS must be a number of days or all in ${file}" "using 1"
    CLEANUP_PRUNE_DAYS=1
  fi
  brewau_config_bool AUTO_UPGRADE 1 "${file}"
  brewau_config_bool UPGRADE_GREEDY 1 "${file}"
  brewau_config_bool UPDATE_HOMEBREW 1 "${file}"
  case "${SCAN_MINUTES}" in
    15 | 30 | 60 | 360 | 720 | 1440) ;;
    *) brewau_config_problem "SCAN_MINUTES must be 15, 30, 60, 360, 720 or 1440 in ${file}" "using 60"; SCAN_MINUTES=60 ;;
  esac
  case "${UPGRADE_MODE}" in
    daily | weekly | interval) ;;
    *) brewau_config_problem "UPGRADE_MODE must be daily, weekly or interval in ${file}" "disabling upgrades"; AUTO_UPGRADE=0; UPGRADE_MODE=daily ;;
  esac
  case "${UPGRADE_INTERVAL_HOURS}" in
    1 | 2 | 4 | 6 | 12 | 24) ;;
    *) brewau_config_problem "UPGRADE_INTERVAL_HOURS must be 1, 2, 4, 6, 12 or 24 in ${file}" "using 24"; UPGRADE_INTERVAL_HOURS=24 ;;
  esac
  if ! [[ "${UPGRADE_WEEKDAY}" =~ ^[1-7]$ ]]; then
    brewau_config_problem "UPGRADE_WEEKDAY must be 1-7 (Sunday=1) in ${file}" "using Monday"
    UPGRADE_WEEKDAY=2
  fi
  local time times="" count=0
  for time in ${UPGRADE_TIMES}; do
    if [[ "${time}" =~ ^[0-9]{1,4}$ ]] && ((10#${time} < 1440)) && [[ ${count} -lt 24 ]] && ! brewau_in_words "$((10#${time}))" "${times}"; then
      times="${times:+${times} }$((10#${time}))"
      count=$((count + 1))
    else
      brewau_config_problem "UPGRADE_TIMES must contain at most 24 distinct minutes of the day (0-1439) in ${file}" "disabling upgrades"
      AUTO_UPGRADE=0
    fi
  done
  UPGRADE_TIMES="${times}"
  if ! [[ "${UPGRADE_HOUR}" =~ ^[0-9]{1,2}$ ]] || ((10#${UPGRADE_HOUR} > 23)); then
    brewau_config_problem "UPGRADE_HOUR must be 0-23 in ${file}" "using 4"
    UPGRADE_HOUR=4
  fi
  if ! [[ "${UPGRADE_MINUTE}" =~ ^[0-9]{1,2}$ ]] || ((10#${UPGRADE_MINUTE} > 59)); then
    brewau_config_problem "UPGRADE_MINUTE must be 0-59 in ${file}" "using 0"
    UPGRADE_MINUTE=0
  fi
  brewau_config_list ALLOWED_TAPS '^[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*$' "a user/repo tap" "${file}"
  brewau_config_list ALLOWED_SERVICES '^[A-Za-z0-9][A-Za-z0-9@._+-]*$' "a formula name" "${file}"
  return 0
}

brewau_tap_allowed() {
  local tap LC_ALL=C
  tap="$(brewau_lower "$1")"
  [[ "${tap}" =~ ${BREWAU_OFFICIAL_TAP_RE} ]] && return 0
  brewau_in_words "${tap}" "${ALLOWED_TAPS}"
}

# launchd job names Homebrew uses for formula $1: sh.brew.<formula>, and
# homebrew.mxcl.<formula> for services started by older versions.
brewau_service_labels() {
  echo "sh.brew.$1"
  echo "homebrew.mxcl.$1"
}

# Prints the plist in directory $1 named after one of formula $2's labels.
brewau_service_plist() {
  local label
  while IFS= read -r label; do
    [[ -f "$1/${label}.plist" ]] && { echo "$1/${label}.plist"; return 0; }
  done < <(brewau_service_labels "$2")
  return 1
}

# True if a job of formula $2 is loaded in launchd domain $1 (gui/<uid>, system).
brewau_service_loaded() {
  local label
  while IFS= read -r label; do
    launchctl print "$1/${label}" >/dev/null 2>&1 && return 0
  done < <(brewau_service_labels "$2")
  return 1
}

# True if $1 is a plain formula name, whatever the caller's locale makes of [A-Za-z].
brewau_plain_formula() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9@._+-]*$ ]]
}

# Prints the formula that Homebrew service plist $1 belongs to, by its name.
brewau_service_formula() {
  local name="${1##*/}"
  name="${name%.plist}"
  case "${name}" in
    sh.brew.?*) name="${name#sh.brew.}" ;;
    homebrew.mxcl.?*) name="${name#homebrew.mxcl.}" ;;
    *) return 1 ;;
  esac
  brewau_plain_formula "${name}" && echo "${name}"
}

# Prints, relative to the prefix's var directory, the data directories that
# formula $1's service uses according to its keg, which only BREWAU_USER can
# change: paths in its plist, and in config files that plist passes it,
# except the var directory itself and its logs.
brewau_service_var_dirs() {
  local var="${HOMEBREW_PREFIX_PATH}/var" plist path rel seen=$'\n'
  plist="$(brewau_service_plist "${HOMEBREW_PREFIX_PATH}/opt/$1" "$1")" || return 1
  while IFS= read -r path; do
    path="${path#*=}"
    if [[ "${path}" == "${HOMEBREW_PREFIX_PATH}/etc/"* && -f "${path}" ]]; then
      # Not in comments; a config without any is fine (pipefail). It need not be UTF-8.
      LC_ALL=C sed '/^[[:space:]]*[#;]/d' "${path}" 2>/dev/null | LC_ALL=C grep -oE "${var//./\\.}/[^[:space:]\"';,]+" || true
    else
      echo "${path}"
    fi
  done < <(brewau_plist_strings "${plist}") |
    while IFS= read -r path; do
      [[ "${path}" == "${var}"/* ]] || continue
      rel="${path#"${var}"}"
      rel="${rel%/}"
      [[ -n "${rel}" && "${rel}" != /log && "${rel}" != /log/* && "${rel}/" != */./* && "${rel}/" != */../* ]] || continue
      [[ "${seen}" == *$'\n'"${rel}"$'\n'* ]] && continue
      seen="${seen}${rel}"$'\n'
      echo "${rel}"
    done
}

# Prints the `brew services` action that $1 means, resolving Homebrew's
# aliases (`s` is start, `ls` is list, ...).
brewau_service_action() {
  case "$1" in
    ls) echo list ;;
    i) echo info ;;
    launch | load | s | l) echo start ;;
    unload | terminate | term | t | u) echo stop ;;
    relaunch | reload | r) echo restart ;;
    k) echo kill ;;
    clean | cl | rm) echo cleanup ;;
    *) echo "$1" ;;
  esac
}

# True if formula $1 may run its service as a root system daemon.
brewau_service_allowed() {
  brewau_in_words "$1" "${ALLOWED_SERVICES}"
}

# Taps that are installed but not allowed. Unqualified names and dependencies
# can resolve to any installed tap, so these are passed to Homebrew as
# HOMEBREW_FORBIDDEN_TAPS and enforced by brew itself. Homebrew matches a
# user/repo entry only against taps with the default GitHub remote, so taps
# with a custom remote are listed by their remote URL.
brewau_forbidden_taps() {
  # The caller's locale must not decide which remotes are safe to pass on.
  local dir user repo tap remote stripped ref out="" LC_ALL=C
  for dir in "${HOMEBREW_PREFIX_PATH}"/Library/Taps/*/homebrew-*; do
    [[ -d "${dir}" ]] || continue
    user="$(basename "$(dirname "${dir}")")"
    repo="$(basename "${dir}")"
    repo="${repo#homebrew-}"
    tap="${user}/${repo}"
    brewau_tap_allowed "${tap}" && continue
    ref="${tap}"
    # Read the config file directly: `git -C` refuses repositories owned by
    # someone else, and this also runs as the user in `brewau doctor`.
    remote="$(git config --file "${dir}/.git/config" --get remote.origin.url 2>/dev/null || true)"
    # Homebrew ignores a trailing slash and .git only for some hosts, so pass
    # the remote on unchanged and strip them only to spot the default remote.
    stripped="${remote%/}"
    case "$(brewau_lower "${stripped%.git}")" in
      "" | "https://github.com/$(brewau_lower "${user}/homebrew-${repo}")") ;;
      *) ref="${remote}" ;;
    esac
    # A reference Homebrew could misparse would leave the tap unblocked, so
    # refuse to run at all rather than pass it on.
    [[ "${ref}" =~ ^[A-Za-z0-9@:/._+~%=-]+$ ]] || brewau_die "cannot block tap ${tap}: unexpected remote ${remote}"
    out="${out:+${out} }${ref}"
  done
  echo "${out}"
}

# Names official and allowed taps whose code comes from elsewhere than their
# default GitHub address. Only a warning: an administrator may have set up such
# a tap on purpose, but its name alone does not show it. Checks every address,
# as git fetches from the first one, and leaves out any credentials in it.
brewau_tap_remote_warnings() {
  local dir tap default remote plain
  for dir in "${HOMEBREW_PREFIX_PATH}"/Library/Taps/*/homebrew-*; do
    tap="${dir#"${HOMEBREW_PREFIX_PATH}/Library/Taps/"}"
    default="https://github.com/${tap}"
    tap="${tap/\/homebrew-//}"
    brewau_tap_allowed "${tap}" || continue
    while IFS= read -r remote; do
      plain="${remote%/}"
      [[ "$(brewau_lower "${plain%.git}")" == "$(brewau_lower "${default}")" ]] && continue
      printf 'tap %s comes from %q, not %s\n' "${tap}" "$(sed 's#//[^/]*@#//#' <<<"${remote}")" "${default}"
    done < <(git config --file "${dir}/.git/config" --get-all remote.origin.url 2>/dev/null)
  done
  return 0
}

# Computes the forbidden taps once for the rest of this process, for jobs that
# run brew many times. Taps do not change while such a job runs.
brewau_cache_forbidden_taps() {
  BREWAU_FORBIDDEN_TAPS_CACHE="$(brewau_forbidden_taps)" || return 1
  BREWAU_FORBIDDEN_TAPS_CACHED=1
}

# True if $1 is an app where brewau protects apps: root changes nothing else.
# Only a ".." component leads elsewhere; a name may contain one ("0 A.D..app").
brewau_app_in_appdir() {
  [[ "$1" == "${BREWAU_APPDIR}"/*.app && "$1/" != */../* ]]
}

# Prints "token<TAB>path" for every installed app artifact in the output of
# `brew info --json=v2 --installed --cask`, read from the file $1.
brewau_all_cask_app_targets() {
  local json="$1" casks artifacts i j token target
  casks="$(plutil -extract casks raw -o - "${json}" 2>/dev/null)" || return 0
  [[ "${casks}" =~ ^[0-9]+$ ]] || return 0
  for ((i = 0; i < casks; i++)); do
    token="$(plutil -extract "casks.${i}.token" raw -o - "${json}" 2>/dev/null)" || continue
    artifacts="$(plutil -extract "casks.${i}.artifacts" raw -o - "${json}" 2>/dev/null)" || continue
    [[ "${artifacts}" =~ ^[0-9]+$ ]] || continue
    for ((j = 0; j < artifacts; j++)); do
      plutil -extract "casks.${i}.artifacts.${j}.app" raw -o - "${json}" >/dev/null 2>&1 || continue
      target="$(plutil -extract "casks.${i}.artifacts.${j}.target" raw -o - "${json}" 2>/dev/null)" || continue
      printf '%s\t%s\n' "${token}" "${target}"
    done
  done
}

# Only the targets in BREWAU_APPDIR.
brewau_cask_app_targets() {
  local token target
  while IFS=$'\t' read -r token target; do
    brewau_app_in_appdir "${target}" && printf '%s\t%s\n' "${token}" "${target}"
  done < <(brewau_all_cask_app_targets "$1")
  return 0
}

# Prints the apps in BREWAU_APPDIR that exist. Symlinks too: brew would run the
# cask's steps from wherever one points. Also prints apps elsewhere (a cask
# installed with --appdir), which brewau_protect_apps refuses and nothing may
# change as root, even when they are missing: whoever owns that directory can
# put one there right after the check. Only BREWAU_USER can change its own
# home, where a cask with a target in ~ puts its app.
brewau_cask_apps() {
  local token target
  while IFS=$'\t' read -r token target; do
    if brewau_app_in_appdir "${target}"; then
      [[ -d "${target}" || -L "${target}" ]] || continue
    elif [[ "${target}" == "${BREWAU_HOME}"/* && "${target}/" != */../* ]]; then
      continue
    fi
    printf '%s\t%s\n' "${token}" "${target}"
  done < <(brewau_all_cask_app_targets "$1")
}

# Prints each cask in $2 (tokens, one per line) once, followed on its line by
# the names it had before, which Homebrew still accepts. $1 is the JSON file.
brewau_cask_names() {
  local json="$1" token casks i j name line
  casks="$(plutil -extract casks raw -expect array -o - "${json}" 2>/dev/null)" || casks=0
  sort -u <<<"$2" | while IFS= read -r token; do
    line="${token}"
    for ((i = 0; i < casks; i++)); do
      [[ "$(plutil -extract "casks.${i}.token" raw -o - "${json}" 2>/dev/null)" == "${token}" ]] || continue
      for ((j = 0; ; j++)); do
        name="$(plutil -extract "casks.${i}.old_tokens.${j}" raw -o - "${json}" 2>/dev/null)" || break
        line="${line} ${name##*/}"
      done
    done
    printf '%s\n' "${line}"
  done
}

# Accept only diagnostics fully explained by EPERM at the operation's app target.
brewau_app_eperm() {
  local app="$1" output="$2" line path found=0
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    [[ "${line}" != *"Rolling back"* && "${line}" != *"could not put "* ]] || return 1
    case "${line}" in
      cp:* | mv:* | ditto:* | chmod:* | chown:* | chflags:* | xattr:*)
        case "${line}" in
          "chmod: Failed to set ACL on file "*) path="${line#chmod: Failed to set ACL on file }" ;;
          "xattr: [Errno 1] Operation not permitted: "*) path="${line#"xattr: [Errno 1] Operation not permitted: "}"; path="${path}: Operation not permitted" ;;
          *'could not copy '*' to '*) path="${line##* to }" ;;
          'mv: rename '*' to '*)
            path="${line#mv: rename }"; path="${path%% to *}"
            [[ "${path}" == "${app}" || "${path}" == "${app}/"* ]] || return 1
            path="${line#* to }"
            # Moving an app out is valid only to brewau's staging directory.
            [[ "${path}" == "${BREWAU_STAGING_DIR}/"* ]] && path="${app}: ${line##*: }"
            ;;
          *) path="${line#*: }"; case "${path}" in utimensat:* | chown:* | chmod:* | chflags:*) path="${path#*: }" ;; esac ;;
        esac
        path="${path#\"}"; path="${path#\'}"
        [[ "${path}" == "${app}:"* || "${path}" == "${app}/"* || "${path}" == "${app}\":"* || "${path}" == "${app}':"* ]] || return 1
        case "${line}" in
          'xattr: [Errno 1] Operation not permitted: '* | *': Operation not permitted') found=1 ;;
          *'could not copy ACL '*'Bad file descriptor' | *': No such file or directory') ;;
          *) return 1 ;;
        esac
        ;;
      *) return 1 ;;
    esac
  done <<<"${output}"
  [[ ${found} == 1 ]]
}

brewau_protection_failure() {
  printf '%s' "$1"
  [[ "$3" == 1 ]] && printf '\t%s\t%s\t%s' "$2" "${4:-}" "${5:-}"
  printf '\n'
}

# Prints the path of every installed app in BREWAU_APPDIR (see brewau_cask_apps).
brewau_cask_app_paths() {
  local token app
  while IFS=$'\t' read -r token app; do
    brewau_app_in_appdir "${app}" && printf '%s\n' "${app}"
  done < <(brewau_cask_apps "$1")
  return 0
}

# Explains how to get cask $1, whose app $2 is outside BREWAU_APPDIR, managed
# again. brew remembers the cask's --appdir, so reinstalling it would put the
# app back. Dropping brew's record of the cask runs no code from the app.
brewau_outside_app_guidance() {
  local record token
  printf -v record '%q' "${HOMEBREW_PREFIX_PATH}/Caskroom/$1"
  printf -v token '%q' "$1"
  printf 'brewau: WARNING: the app of %s is outside %s, where others can change it: %q\n' "$1" "${BREWAU_APPDIR}" "$2"
  echo "brewau: an administrator can move the cask: remove any --appdir from HOMEBREW_CASK_OPTS in brew.env and run: sudo brewau reload, then delete that app, run: sudo rm -rf ${record}, then: brew install --cask ${token}"
}

# Makes cask-installed apps unwritable by users and removes old pins. Cask
# upgrade and uninstall steps can run code from inside the app (e.g.
# `uninstall script:`) as _brewau, and so as root; an app its user can write
# to would let them plant that code. Apps that update
# themselves as the user lose that ability.
# $1 is the JSON file; the rest is an optional command prefix that gives root
# (e.g. sudo -n). Prints the tokens of casks whose apps are still unprotected
# afterwards or untrusted (and then fails); progress goes to stderr.
# --report-reasons <app/operation rows> reports causes and skips only known operations.
# --only-app <token> <path> applies the same checks to a single catalog entry.
brewau_protect_apps() {
  local json="$1" token app locked output reason operation result=0 report=0 skip=""
  local only_token="" only_app="" matched=0 unpin_only=0
  shift
  if [[ "${1:-}" == --report-reasons ]]; then report=1; skip="$2"; shift 2; fi
  if [[ "${1:-}" == --only-app ]]; then only_token="$2"; only_app="$3"; shift 3; fi
  if [[ "${1:-}" == --unpin-only ]]; then unpin_only=1; shift; fi
  while IFS=$'\t' read -r token app; do
    if [[ -n "${only_token}" && ( "${token}" != "${only_token}" || "${app}" != "${only_app}" ) ]]; then continue; fi
    matched=1
    if ! brewau_app_in_appdir "${app}"; then
      brewau_outside_app_guidance "${token}" "${app}" >&2
      brewau_protection_failure "${token}" protect-failed "${report}"
      result=1
      continue
    fi
    if brewau_app_untrusted "${app}"; then
      echo "brewau: WARNING: ${app} is marked untrusted; an administrator must check it, then run: sudo brewau trust-app '${app}'" >&2
      brewau_protection_failure "${token}" protect-failed "${report}"
      result=1
      continue
    fi
    if [[ -L "${app}" ]]; then
      echo "brewau: WARNING: ${app} is a symlink; an administrator must remove it, then reinstall the cask" >&2
      brewau_protection_failure "${token}" protect-failed "${report}"
      result=1
      continue
    fi
    if brewau_app_has_pin "${app}"; then
      if ! output="$(brewau_unpin_app "${app}" "$@" 2>&1)"; then
        [[ -z "${output}" ]] || printf '%s\n' "${output}" >&2
        echo "brewau: WARNING: could not remove the legacy pin from ${app}" >&2
        reason=protect-failed
        operation=unpin
        if brewau_app_eperm "${app}" "${output}"; then
          reason="app-management"
          if [[ ${unpin_only} == 0 ]] && brewau_app_needs_protection "${app}"; then operation=lock+unpin; fi
        fi
        brewau_protection_failure "${token}" "${reason}" "${report}" "${app}" "${operation}"
        result=1
        continue
      fi
      [[ -z "${output}" ]] || printf '%s\n' "${output}" >&2
    fi
    [[ ${unpin_only} == 0 ]] || continue
    if brewau_app_needs_protection "${app}"; then
      if brewau_app_has_pin "${app}"; then
        echo "brewau: WARNING: ${app} needs protection. Resolve its mixed ACL before upgrading." >&2
        brewau_protection_failure "${token}" protect-failed "${report}" "${app}" lock
        result=1
        continue
      fi
      if grep -Fxq "${app}"$'\tlock' <<<"${skip}"; then
        brewau_protection_failure "${token}" app-management "${report}" "${app}" lock
        result=1
        continue
      fi
      echo "brewau: protecting ${app}" >&2
      locked=1
      if [[ $# -gt 0 ]]; then
        output="$("$@" /bin/bash -p -c 'source /opt/brewau/libexec/common.sh && brewau_lock_app "$1"' brewau "${app}" </dev/null 2>&1)" || locked=0
      else
        output="$(brewau_lock_app "${app}" </dev/null 2>&1)" || locked=0
      fi
      [[ -z "${output}" ]] || printf '%s\n' "${output}" >&2
      # On the first install apps are taken as they are (see BREWAU_APPS_BASELINE).
      [[ "${BREWAU_APPS_BASELINE}" == "1" ]] && { brewau_record_app "${app}" || true; }
      # Locked but not replaced by a fresh copy (see brewau_lock_app): files
      # someone held open may still be its, so keep reporting it.
      if [[ ${locked} -eq 0 ]] && ! brewau_app_needs_protection "${app}"; then
        brewau_write_state "$(brewau_app_state "${app}").untrusted" "${app}" || true
      fi
      if [[ ${locked} -eq 0 ]] || brewau_app_needs_protection "${app}"; then
        echo "brewau: WARNING: could not protect ${app}" >&2
        reason=protect-failed
        brewau_app_eperm "${app}" "${output}" && reason="app-management"
        brewau_protection_failure "${token}" "${reason}" "${report}" "${app}" lock
        result=1
        continue
      elif [[ "${BREWAU_APPS_BASELINE}" != "1" ]] && ! brewau_app_trusted "${app}"; then
        echo "brewau: WARNING: ${app} could be changed by others, and it no longer carries the signature brewau recorded." >&2
        echo "brewau: an administrator must check it, then run: sudo brewau trust-app '${app}'" >&2
        brewau_protection_failure "${token}" protect-failed "${report}"
        result=1
        continue
      fi
    fi
  done < <(brewau_cask_apps "${json}")
  [[ -z "${only_token}" || ${matched} == 1 ]] || return 1
  return "${result}"
}

# Only direct app bundles in /Applications are eligible for the privileged retry.
pending_app_path() {
  [[ "$1" == "${BREWAU_APPDIR}"/*.app && "${1%/*}" == "${BREWAU_APPDIR}" &&
     "$1/" != */../* && "$1" != *[[:cntrl:]]* ]]
}

pending_count() {
  plutil -extract items raw -expect array -o - - <<<"$1"
}

pending_index() {
  local old="$1" token="$2" app="$3" operation="$4" count i
  count="$(pending_count "${old}" 2>/dev/null)" || count=0
  for ((i=0; i<count; i++)); do
    [[ "$(plutil -extract "items.${i}.token" raw -o - - <<<"${old}" 2>/dev/null)" == "${token}" &&
       "$(plutil -extract "items.${i}.app" raw -o - - <<<"${old}" 2>/dev/null)" == "${app}" &&
       "$(plutil -extract "items.${i}.operation" raw -o - - <<<"${old}" 2>/dev/null)" == "${operation}" ]] || continue
    printf '%s\n' "${i}"
    return
  done
  return 1
}

# Keep the first observation of an unresolved token/app/operation.
pending_item() {
  local old="$1" token="$2" version="$3" app="$4" operation="$5" since="" i item
  if i="$(pending_index "${old}" "${token}" "${app}" "${operation}")"; then
    since="$(plutil -extract "items.${i}.since" raw -expect string -o - - <<<"${old}" 2>/dev/null)" || since=""
  fi
  [[ -n "${since}" ]] || since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  item="$(plutil -replace token -string "${token}" -o - - <<<'{"token":""}')" || return 1
  item="$(plutil -insert version -string "${version}" -o - - <<<"${item}")" || return 1
  item="$(plutil -insert app -string "${app}" -o - - <<<"${item}")" || return 1
  item="$(plutil -insert operation -string "${operation}" -o - - <<<"${item}")" || return 1
  item="$(plutil -insert since -string "${since}" -o - - <<<"${item}")" || return 1
  plutil -convert json -o - - <<<"${item}"
}

# The terminal policy holds the same operation lock as the scheduled job.
# Merge its unpin refusals without replacing unrelated queued work.
brewau_queue_unpins() {
  local json="$1" report="$2" file="${BREWAU_STATE_DIR}/pending-protection.json" next='{"items":[]}'
  local token cause app operation count i found version item index changed=0
  [[ ! -L "${file}" && ( ! -e "${file}" || -f "${file}" ) ]] || return 1
  [[ ! -f "${file}" ]] || next="$(cat "${file}")" || return 1
  count="$(plutil -extract casks raw -expect array -o - "${json}")" || return 1
  while IFS=$'\t' read -r token cause app operation; do
    [[ "${cause}" == app-management && ( "${operation}" == unpin || "${operation}" == lock+unpin ) ]] && pending_app_path "${app}" || continue
    for ((i=0; i<count; i++)); do
      found="$(plutil -extract "casks.${i}.token" raw -o - "${json}")" || continue
      [[ "${token}" == "${found}" ]] || continue
      version="$(plutil -extract "casks.${i}.installed" raw -expect string -o - "${json}")" || return 1
      pending_index "${next}" "${token}" "${app}" "${operation}" >/dev/null && break
      if index="$(pending_index "${next}" "${token}" "${app}" pin)"; then
        next="$(plutil -replace "items.${index}.operation" -string "${operation}" -o - - <<<"${next}")" || return 1
      else
        item="$(pending_item "${next}" "${token}" "${version}" "${app}" "${operation}")" || return 1
        index="$(pending_count "${next}")" || return 1
        next="$(plutil -insert "items.${index}" -json "${item}" -o - - <<<"${next}")" || return 1
      fi
      changed=1
      break
    done
  done <<<"${report}"
  [[ ${changed} == 1 ]] || return 0
  next="$(plutil -convert json -o - - <<<"${next}")" || return 1
  brewau_write_state "${file}" "${next}"
}

# Protects every installed cask app (see brewau_protect_apps) and records the
# signatures of those that are protected. Runs as BREWAU_USER; the arguments
# are the command prefix that gives root. Prints the casks whose apps are
# still unprotected or untrusted (see brewau_cask_names) and returns 1, or
# returns 2 if the installed casks could not be listed.
brewau_protect_installed_apps() {
  local json result=0 report skip="" detailed=0
  if [[ "${1:-}" == --report-reasons ]]; then detailed=1; skip="$2"; shift 2; fi
  json="$(mktemp "${BREWAU_TMP}/casks.XXXXXX")" || return 2
  if (brewau_exec_brew info --json=v2 --installed --cask) >"${json}" 2>/dev/null &&
    plutil -extract casks raw -expect array -o /dev/null "${json}" 2>/dev/null; then
    report="$(brewau_protect_apps "${json}" --report-reasons "${skip}" "$@")" || result=1
    if [[ -n "${report}" ]]; then
      if [[ ${detailed} == 1 ]]; then
        printf '%s\n' "${report}"
      else
        if [[ "${report}" == *$'\tunpin'* || "${report}" == *$'\tlock+unpin'* ]] && ! brewau_queue_unpins "${json}" "${report}"; then
          echo "brewau: WARNING: could not queue legacy app pin removal" >&2
        fi
        brewau_cask_names "${json}" "$(cut -f 1 <<<"${report}")"
      fi
    fi
    brewau_record_apps "${json}"
  else
    echo "brewau: WARNING: could not list installed casks to protect their apps" >&2
    result=2
  fi
  rm -f "${json}"
  return "${result}"
}

# Prints the ACL entries of $1 as `ls -le` shows them, without their numbers.
brewau_acl() {
  local listing
  listing="$(ls -lde "$1" 2>/dev/null)" || return 1
  sed -n 's/^ [0-9][0-9]*: //p' <<<"${listing}"
}

# Homebrew copies the app ACL onto its staged backup and renames the backup
# as _brewau. The old deny-delete entry also denies that rename.
brewau_app_has_pin() {
  [[ ! -L "$1" ]] && brewau_acl "$1" | grep -Fxq "${BREWAU_APP_ACL_SHOWN}"
}

# A mixed ACL may belong to another administrator or management profile.
brewau_manual_unpin() {
  echo "brewau: WARNING: ${1} has a legacy pin in a mixed ACL. An administrator must remove it manually." >&2
}

# The rest of the arguments are the optional command prefix that gives root.
brewau_unpin_app() {
  local app="$1" acl
  shift
  [[ "${app%/*}" == "${BREWAU_APPDIR}" && "${app}" == *.app && -d "${app}" && ! -L "${app}" ]] || return 1
  acl="$(brewau_acl "${app}")" || return 1
  if [[ "${acl}" != "${BREWAU_APP_ACL_SHOWN}" ]]; then
    if grep -Fxq "${BREWAU_APP_ACL_SHOWN}" <<<"${acl}"; then brewau_manual_unpin "${app}"; fi
    return 0
  fi
  "$@" /bin/chmod -h -a "${BREWAU_APP_ACL}" "${app}" || return 1
  acl="$(brewau_acl "${app}")" || return 1
  [[ -z "${acl}" ]]
}

# Records the signature of every cask app (see brewau_record_app), after
# brewau itself installed or upgraded casks. $1 is the JSON file.
brewau_record_apps() {
  local token app
  while IFS=$'\t' read -r token app; do
    brewau_app_in_appdir "${app}" || continue
    brewau_app_needs_protection "${app}" || brewau_record_app "${app}" || true
  done < <(brewau_cask_apps "$1")
  return 0
}

# Prints the base name of the state files for app $1.
brewau_app_state() {
  echo "${BREWAU_APP_STATE_DIR}/$(md5 -qs "$1")"
}

brewau_app_untrusted() {
  [[ -e "$(brewau_app_state "$1").untrusted" ]]
}

# Prints the Team ID of app $1 if its signature is intact and by a
# certificate Apple issued (a self-made one can claim any Team ID). With $2,
# the Team ID must be that one.
brewau_app_team() {
  local requirement="anchor apple generic" team
  if [[ -n "${2:-}" ]]; then
    [[ "$2" =~ ^[A-Z0-9]+$ ]] || return 1
    requirement="${requirement} and certificate leaf[subject.OU] = \"$2\""
  fi
  codesign --verify --deep --strict -R="${requirement}" "$1" >/dev/null 2>&1 || return 1
  team="$(codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "${team}" =~ ^[A-Z0-9]+$ && ( -z "${2:-}" || "${team}" == "$2" ) ]] || return 1
  echo "${team}"
}

# Writes $2 to state file $1 atomically.
brewau_write_state() {
  local tmp
  mkdir -p "${1%/*}" 2>/dev/null
  tmp="$(mktemp "${1%/*}/.tmp.XXXXXX")" || return 1
  if printf '%s\n' "$2" >"${tmp}" && chmod 0644 "${tmp}" && mv -f "${tmp}" "$1"; then
    return 0
  fi
  rm -f "${tmp}"
  return 1
}

# Remembers who signed app $1 ("-" if nobody did) as brewau put it in place,
# so a later change can be told apart. Only re-checks an app whose bundle was
# replaced (another inode) since; never one that is marked untrusted. A
# replacement signed by the Team ID recorded before is an upgrade, which keeps
# the user's Gatekeeper approval (see brewau_inherit_approval).
brewau_record_app() {
  local app="$1" state inode team recorded
  state="$(brewau_app_state "${app}")"
  [[ -e "${state}.untrusted" ]] && return 0
  inode="$(stat -f %i "${app}" 2>/dev/null)" || return 1
  [[ "$(cut -f 1 "${state}.team" 2>/dev/null)" == "${inode}" ]] && return 0
  recorded="$(cut -f 2 "${state}.team" 2>/dev/null)"
  team="$(brewau_app_team "${app}")" || team="-"
  if [[ "${BREWAU_APPS_BASELINE}" != "1" && "${team}" != "-" && "${team}" == "${recorded}" ]]; then
    brewau_inherit_approval "${app}" || true
  fi
  brewau_write_state "${state}.team" "${inode}"$'\t'"${team}"$'\t'"${app}"
}

# Gatekeeper asks before a quarantined app opens for the first time and keeps
# the answer in the app's quarantine attribute (flag 0x40). Users cannot write
# to an app BREWAU_USER owns, so their answer is never kept there, and
# Homebrew, which carries an approval over to an upgrade only, asks again
# after every one. Marks app $1, an upgrade by the same developer (checked by
# the caller), as approved, provided Gatekeeper itself accepts it. Runs as
# BREWAU_USER, who owns the app.
brewau_inherit_approval() {
  local app="$1" attr flags re='^([0-9a-fA-F]{4})(;.*)$'
  attr="$(xattr -p com.apple.quarantine "${app}" 2>/dev/null)" || return 0
  [[ "${attr}" =~ ${re} ]] || return 0
  flags=$((16#${BASH_REMATCH[1]}))
  ((flags & 0x40)) && return 0
  spctl --assess --type execute "${app}" >/dev/null 2>&1 || return 1
  xattr -w com.apple.quarantine "$(printf '%04x' $((flags | 0x40)))${BASH_REMATCH[2]}" "${app}"
}

# True if app $1, which others could change until it was just locked, still
# carries an intact signature by the Team ID brewau recorded for it (or, with
# no record yet, by any Team ID). Otherwise anyone's code may be in it, so it
# is marked untrusted, and brew refuses to run its cask's steps, until an
# administrator runs `sudo brewau trust-app`.
brewau_app_trusted() {
  local app="$1" state team recorded
  state="$(brewau_app_state "${app}")"
  recorded="$(cut -f 2 "${state}.team" 2>/dev/null)"
  # An app recorded as unsigned can never be shown to be unchanged.
  if [[ "${recorded}" != "-" ]] && team="$(brewau_app_team "${app}" "${recorded}")"; then
    brewau_write_state "${state}.team" "$(stat -f %i "${app}")"$'\t'"${team}"$'\t'"${app}" && return 0
  fi
  brewau_write_state "${state}.untrusted" "${app}"
  return 1
}

# Locks app bundle $1 in BREWAU_APPDIR (see brewau_lock_tree), then replaces
# it by a fresh copy of itself: whoever could change it before may still hold
# one of its files open for writing, which locking cannot take away. Admins
# can rename anything in BREWAU_APPDIR, so the app is first moved into a
# directory only root can change and locked there; locked in place, its path
# could be pointed elsewhere midway. Moving into the app's directory, rather
# than to its path, fails instead of moving into (or through) whatever was put
# there meanwhile, by an admin or by another brewau run. Runs as root.
brewau_lock_app() {
  local app="$1" tmp result=0
  [[ "${app}" == "${BREWAU_APPDIR}"/*.app && "${app}/" != */../* && -d "${app}" && ! -L "${app}" ]] || return 1
  tmp="$(mktemp -d "${BREWAU_STAGING_DIR}/app-copy.XXXXXX")" || return 1
  # Without the lock, change nothing: whoever holds it, or the next restore, removes the directory.
  brewau_lock_staging "${tmp}" || { exec 9>&-; return 1; }
  # With uchg (which its owner may set), not even root can move it.
  /usr/bin/chflags -h nouchg,nouappnd "${app}" 2>/dev/null
  if mkdir "${tmp}/old" "${tmp}/new" && printf '%s' "${app}" >"${tmp}/app" && mv -h "${app}" "${tmp}/old/"; then
    brewau_finish_lock_app "${tmp}" "${app}" || result=1
  else
    result=1
  fi
  brewau_drop_staging "${tmp}" || result=1
  exec 9>&-
  return "${result}"
}

# Marks staging directory $1 as in use through a lock on descriptor 9. Every
# tool this shell starts inherits it, so it is held until the last of them has
# ended, also if the shell itself is killed. Take it in the shell that does the
# work: sudo closes the descriptor. Returns 75 if someone else holds the lock.
brewau_lock_staging() {
  exec 9>>"$1/lock" || return 1
  /usr/bin/env -i /usr/bin/perl -MFcntl=:flock -e '
    open(my $lock, ">>&=", 9) or exit 1;
    flock($lock, LOCK_EX | LOCK_NB) or exit($!{EWOULDBLOCK} ? 75 : 1);
  '
}

# The rest of brewau_lock_app, once app $2 is in staging directory $1; also
# finishes a run that was killed (see restore_apps in brewau-setup). At every
# step the whole app is in its place or in old/. What is in staging:
#   lock    held while anyone works here (see brewau_lock_staging)
#   app     the app's path
#   old/    the original
#   new/    the fresh copy; complete once "copied" exists
#   done/   what old/ is called once the copy is in the app's place
brewau_finish_lock_app() {
  local tmp="$1" app="$2" dir="${2%/*}" name="${2##*/}"
  if [[ -d "${tmp}/old/${name}" && ! -L "${tmp}/old/${name}" ]] && brewau_lock_tree "${tmp}/old/${name}" &&
    ditto "${tmp}/old/${name}" "${tmp}/new/${name}" && touch "${tmp}/copied" && mv -h "${tmp}/new/${name}" "${dir}/" &&
    [[ -d "${app}" && ! -L "${app}" ]] && mv "${tmp}/old" "${tmp}/done"; then
    return 0
  fi
  mv -h "${tmp}/old/${name}" "${dir}/" ||
    echo "brewau: WARNING: could not put ${app} back; it is in ${tmp}/old" >&2
  return 1
}

# Deletes staging directory $1, unless an original is still in its old/.
brewau_drop_staging() {
  [[ ! -e "$1/old" && ! -L "$1/old" ]] || rmdir "$1/old" 2>/dev/null || return 1
  # The slow part first: until it is gone, app and done/ tell a restore to check the app's signature.
  rm -rf "$1/done/"*.app && rm -f "$1/app" && rm -rf "$1"
}

# Gives everything under directory $1 that root does not own to BREWAU_USER
# and removes group/world write and ACLs. Runs as root over a tree its users
# may still be changing, so it must never follow a symlink they plant: a
# directory is locked only after every directory above it (so no component of
# its path can be swapped any more), files only in locked directories, and
# every change uses -h. Users can also hard-link any file (root's included),
# so a file with more than one link is replaced by a copy before it is taken
# over. Locks what it can; fails if any directory stayed unlocked.
brewau_lock_tree() {
  local root dir parent phys pass locked failed=() f skip
  root="$(cd -P "$1" 2>/dev/null && pwd -P)" || return 1
  for ((pass = 0; pass < 10; pass++)); do
    locked=0
    # find lists parents before their children.
    while IFS= read -r -d '' dir; do
      skip=0
      for f in ${failed[@]+"${failed[@]}"}; do
        [[ "${dir}" == "${f}"/* ]] && skip=1
      done
      [[ ${skip} -eq 0 ]] || continue
      # Skip what became a symlink, or sits below one, before its parent was
      # locked. The x keeps $(...) from eating trailing newlines in a name.
      parent="${dir%/*}"
      phys="$(cd -P "${parent}" 2>/dev/null && pwd -P && echo x)"
      [[ "${phys%$'\n'x}" == "${parent}" && -d "${dir}" && ! -L "${dir}" ]] || continue
      if brewau_lock_path "${dir}"; then
        locked=1
      else
        failed+=("${dir}")
      fi
    done < <(find "${root}" -type d \( ! -user root ! -user "${BREWAU_USER}" -o -perm -g+w -o -perm -o+w -o -acl \) -print0 2>/dev/null)
    # Directories created before their parent was locked show up next pass.
    [[ ${locked} -eq 1 ]] || break
  done

  # Files, outside directories that are still unlocked.
  brewau_locked_files "${root}" -links +1 ! -user root ! -user "${BREWAU_USER}" -print0 |
    brewau_unlink_copies || return 1
  brewau_locked_files "${root}" -links 1 ! -user root ! -user "${BREWAU_USER}" \
    \( -flags +uchg -o -flags +uappnd \) -exec /usr/bin/chflags -h nouchg,nouappnd {} + || return 1
  brewau_locked_files "${root}" -links 1 ! -user root ! -user "${BREWAU_USER}" -exec /usr/sbin/chown -h "${BREWAU_USER}:admin" {} + || return 1
  brewau_locked_files "${root}" ! -type l -links 1 \( -perm -g+w -o -perm -o+w \) \
    -exec /bin/chmod -h go-w {} + || return 1
  # chmod go-w leaves ACL entries alone, and an ACL can grant write too.
  brewau_locked_files "${root}" ! -type l -links 1 -acl -exec /bin/chmod -h -N {} + || return 1
  local remaining
  remaining="$(find "${root}" ! -type l \( ! -user root ! -user "${BREWAU_USER}" -o -perm -g+w -o -perm -o+w -o -acl \) -print)" || return 1
  if [[ -n "${remaining}" ]]; then
    printf 'brewau: could not lock %s\n' "${remaining}" >&2
    return 1
  fi
}

# Runs find over the non-directories under $1 that are not inside a directory
# someone other than root/BREWAU_USER could still change; the rest of the
# arguments are the test and action.
brewau_locked_files() {
  local root="$1"
  shift
  find "${root}" -type d \( ! -user root ! -user "${BREWAU_USER}" -o -perm -g+w -o -perm -o+w -o -acl \) -prune \
    -o ! -type d "$@"
}

# Replaces every hard-linked file or symlink named on stdin (NUL-separated, in
# locked directories) by a copy of its own, so taking it over cannot change the
# same file elsewhere. Names whose other links are gone by then are left as they
# are. Stops at one it cannot replace, such as a file with user flags: clearing
# them would change the other file too. Copies are made in the staging directory,
# so an interrupted run leaves no extra file in a signed app or a keg; on another
# volume, where rename cannot move them, beside the file. One process for the
# whole list, because a package install has limited time.
brewau_unlink_copies() {
  # shellcheck disable=SC2016
  /usr/bin/env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" /usr/bin/perl -e '
    use strict;
    use warnings;
    use Fcntl qw(:mode);
    use File::Temp qw(tempdir);
    my $staging = $ARGV[0];
    my $device = (stat($staging))[0];
    my (%stage, $failed);
    local $/ = "\0";
    while (my $file = <STDIN>) {
      chomp $file;
      my @st = lstat($file) or next;
      next if $st[3] == 1;
      my $error = "not a regular file or symlink";
      if (S_ISREG($st[2]) || S_ISLNK($st[2])) {
        my $dir = $staging;
        ($dir) = $file =~ m{\A(.*)/}s unless defined($device) && $device == $st[0];
        my $copy = ($stage{$dir} ||= tempdir("unlink-copy.XXXXXX", DIR => $dir)) . "/copy";
        # -P: a symlink is copied itself, never what it points at.
        $error = system("/bin/cp", "-RPp", $file, $copy) ? "copy failed" : rename($copy, $file) ? "" : "$!";
        if ($error && lstat($copy)) {
          system("/usr/bin/chflags", "-h", "nouchg,nouappnd", $copy);
          unlink($copy);
        }
      }
      next unless $error;
      print STDERR "brewau: could not replace hard-linked file $file: $error\n";
      $failed = 1;
      last;
    }
    rmdir($_) for values %stage;
    exit($failed ? 1 : 0);
  ' -- "${BREWAU_STAGING_DIR}"
}

# Locks directories whose parents are already locked. Clears the user flags
# first: with uchg set, not even root can change it.
brewau_lock_path() {
  /usr/bin/find -P "$@" -maxdepth 0 -type d ! -user root ! -user "${BREWAU_USER}" \
    \( -flags +uchg -o -flags +uappnd \) -exec /usr/bin/chflags -h nouchg,nouappnd {} + &&
  /usr/bin/find -P "$@" -maxdepth 0 -type d ! -user root ! -user "${BREWAU_USER}" -exec /usr/sbin/chown -h "${BREWAU_USER}:admin" {} + &&
  /usr/bin/find -P "$@" -maxdepth 0 -type d \( -perm -g+w -o -perm -o+w \) -exec /bin/chmod -h go-w {} + &&
  /usr/bin/find -P "$@" -maxdepth 0 -type d -acl -exec /bin/chmod -h -N {} +
}

# True if the app is a symlink, or anything in it is owned by someone other
# than root/_brewau, is group/world-writable, or carries an ACL (which can
# grant write access). Deny-only ACLs alongside the legacy pin grant no write access.
brewau_app_needs_protection() {
  local acl
  [[ -L "$1" ]] && return 0
  [[ -n "$(find "$1" ! -type l \( ! -user root ! -user "${BREWAU_USER}" -o -perm -g+w -o -perm -o+w -o -acl ! -depth 0 \) -print 2>/dev/null | head -1)" ]] && return 0
  acl="$(brewau_acl "$1")"
  [[ -n "${acl}" ]] || return 1
  ! grep -Fxq "${BREWAU_APP_ACL_SHOWN}" <<<"${acl}" ||
    grep -Eqv '^(group|user):[^[:space:]]+ (inherited )?deny [[:alnum:]_,]+$' <<<"${acl}"
}

# Prints every string value in plist $1 (ProgramArguments, environment
# variables, paths), one per line; - reads the plist from stdin.
brewau_plist_strings() {
  plutil -convert xml1 -o - "$1" 2>/dev/null |
    sed -n 's#.*<string>\(.*\)</string>.*#\1#p' |
    sed 's#&amp;#\&#g; s#&lt;#<#g; s#&gt;#>#g'
}

# Runs a filter command over a file and writes the result back in place, so
# symlinked files (stow, chezmoi, ...) stay symlinks and keep their owner.
brewau_rewrite_file() {
  local file="$1" tmp result=0
  shift
  tmp="$(mktemp "${TMPDIR:-/tmp}/brewau-rewrite.XXXXXX")" || return 1
  if "$@" <"${file}" >"${tmp}"; then
    cmp -s "${tmp}" "${file}" || cat "${tmp}" >"${file}" || result=1
  else
    result=1
  fi
  rm -f "${tmp}"
  return "${result}"
}

# Filter for brewau_rewrite_file: replaces every occurrence of $1 with $2,
# literally (no regex or sed escaping involved).
brewau_replace_literal() {
  awk -v from="$1" -v to="$2" '{
    out = ""
    while ((i = index($0, from)) > 0) {
      out = out substr($0, 1, i - 1) to
      $0 = substr($0, i + length(from))
    }
    print out $0
  }'
}

# Run brew as the current (_brewau) user with a fully reset environment.
# Extra NAME=value pairs passed via BREWAU_PASSTHROUGH_ENV are appended.
brewau_exec_brew() {
  _brewau_exec_brew "${BREWAU_USER}" 0 "$@"
}

brewau_exec_brew_update() {
  _brewau_exec_brew "${BREWAU_USER}" 300 update
}

# Keep the watchdog in the job's group and put brew and its children in their
# own. Homebrew handles INT during update and releases its flock on exit.
brewau_bound_update() {
  brewau_brew_worker "$1" "" "" "${@:2}"
}

# The agent writes its identity before it starts the shell worker. Include both
# start time and PID because the recorded timestamp has one-second precision.
brewau_running_operation() {
  /usr/bin/perl -MFcntl=:DEFAULT -MJSON::PP -e '
    sysopen(my $file, $ARGV[0], O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1;
    exit 1 unless -f $file;
    my $length = read($file, my $data, 8193);
    defined($length) && $length <= 8192 or exit 1;
    my $op = eval { decode_json($data) };
    exit 1 unless ref($op) eq "HASH" && !defined($op->{finished});
    my ($kind, $pid, $started) = @$op{qw(kind processID started)};
    exit 1 unless defined($kind) && $kind =~ /\A(?:scan|upgrade|protect|self-update)\z/;
    if ($kind eq "protect" || $kind eq "self-update") { print "$kind\n"; exit 0; }
    exit 1 unless defined($pid) && $pid =~ /\A[1-9][0-9]+\z/ &&
      defined($started) && $started =~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z/;
    print "$kind $pid.$started\n";
  ' -- "${BREWAU_STATE_DIR}/operation.json"
}

brewau_stop_requested() {
  [[ -n "${BREWAU_OPERATION:-}" ]] || return 1
  brewau_brew_worker 0 "${BREWAU_STATE_DIR}" "${BREWAU_OPERATION}"
}

# The worker, not the root CLI, owns the un-reaped group leader and can signal
# the group without trusting a PID read from service-writable state.
brewau_brew_worker() {
  /usr/bin/perl -e '
    use strict;
    use warnings;
    use Fcntl qw(:DEFAULT);
    use POSIX qw(setpgid WNOHANG WIFEXITED WEXITSTATUS WTERMSIG);
    use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC sleep);

    my ($timeout, $state, $op, @command) = @ARGV;
    sub cancelled {
      return 0 unless length($op);
      sysopen(my $file, "$state/stop.$op", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return 0;
      my @st = stat($file);
      return 0 unless @st && -f _ && $st[4] == 0 && !($st[2] & 022) && $st[7] == length($op);
      my $length = read($file, my $value, length($op));
      return defined($length) && $length == length($op) && $value eq $op;
    }
    exit(cancelled() ? 0 : 1) unless @command;
    exit 130 if cancelled();
    my $deadline = clock_gettime(CLOCK_MONOTONIC) + $timeout;
    my ($stop, $signal, $group) = (0);
    # Bash goes on with its next step after a command that catches Ctrl-C and only exits.
    sub end_by_signal {
      return unless $signal;
      unlink $group if defined $group;
      $SIG{$signal} = "DEFAULT";
      kill($signal, $$);
    }
    local $SIG{TERM} = sub { $stop = 143 };
    # Ctrl-C or a closed terminal does not reach brew, which gets its own group below.
    for my $name (qw(INT HUP QUIT)) {
      $SIG{$name} = sub { $stop = 143; $signal = $name } unless ($SIG{$name} || "") eq "IGNORE";
    }
    pipe(my $ready, my $start) or die "brewau: could not prepare brew: $!\n";
    my $pid = fork();
    die "brewau: could not start brew: $!\n" unless defined $pid;
    if (!$pid) {
      $SIG{TERM} = $SIG{INT} = "DEFAULT";
      close($start);
      exit 1 unless read($ready, my $go, 1);
      close($ready);
      exit 130 if cancelled();
      exec { $command[0] } @command or die "brewau: could not execute brew: $!\n";
    }
    close($ready);
    END { unlink $group if defined $group }
    my $registered = defined setpgid($pid, $pid);
    if ($registered && length($op)) {
      my $path = "$state/brew-group.$op";
      if (sysopen(my $file, $path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600)) {
        $group = $path;
        $registered = print($file "$pid\n") && close($file);
      } else {
        $registered = 0;
      }
    }
    # The child has no work to interrupt until the group registration succeeds.
    my $started = $registered && !$stop && print {$start} "1";
    close($start);
    if (!$started) {
      waitpid($pid, 0);
      end_by_signal();
      exit($stop || 1);
    }
    while (!$stop) {
      if (waitpid($pid, WNOHANG) == $pid) {
        my $status = WIFEXITED($?) ? WEXITSTATUS($?) : 128 + WTERMSIG($?);
        exit($timeout && ($status == 124 || $status == 125) ? 1 : $status);
      }
      if (cancelled()) { $stop = 130; last; }
      if ($timeout && clock_gettime(CLOCK_MONOTONIC) >= $deadline) { $stop = 124; last; }
      sleep(0.1);
    }
    # Keep the leader unreaped so another job cannot reuse its group ID.
    kill($stop == 124 ? "INT" : "TERM", -$pid);
    if ($stop == 130) {
      while (1) {
        if (open(my $ps, "-|", "/bin/ps", "-ax", "-o", "pgid=,stat=")) {
          my $live = 0;
          while (<$ps>) { $live = 1 if /\A\s*$pid\s+[^Z\s]/; }
          last if close($ps) && !$live;
        }
        if ($timeout && clock_gettime(CLOCK_MONOTONIC) >= $deadline) { $stop = 124; last; }
        sleep(0.25);
      }
    }
    if ($stop != 130) {
      sleep(2);
      my $forced = kill("KILL", -$pid);
      $stop = 125 if $stop == 124 && $forced;
    }
    for (1..20) {
      if (waitpid($pid, WNOHANG) == $pid) {
        end_by_signal();
        exit($stop);
      }
      sleep(0.1);
    }
    warn "brewau: brew did not exit after KILL\n";
    end_by_signal();
    exit 1;
  ' -- "$@"
}

brewau_refresh_completions() {
  [[ -x "${BREWAU_ROOT}/libexec/brewau-agent" ]] || return 0
  /usr/bin/sudo -n "${BREWAU_ROOT}/libexec/brewau-agent" completions >/dev/null || {
    echo "brewau: could not refresh terminal completions; use the app's terminal repair action" >&2
    return 1
  }
}

# Homebrew loads system and prefix configuration before it chooses the user
# config directory. Mirror that part of its loader without sourcing the files.
brewau_service_cache_env() {
  local file line
  for file in "$@"; do
    [[ -e "${file}" ]] || continue
    [[ -f "${file}" && -r "${file}" ]] || return 1
    while read -r line; do
      case "${line}" in
        HOMEBREW_CACHE=*)
          echo "brewau: remove HOMEBREW_CACHE from ${file} for system services to use the private root cache" >&2
          return 1
          ;;
        HOMEBREW_XDG_CONFIG_HOME=*) brew_xdg="${line#*=}" ;;
      esac
    done <"${file}" || return 1
  done
}

brewau_root_cache_parents() {
  local dir="$1" parent="${1%/*}" unsafe
  if [[ "${dir}" != / ]]; then
    brewau_root_cache_parents "${parent:-/}" || return 1
  fi
  unsafe="$(find -P "${dir}" -maxdepth 0 \( ! -type d -o ! -user root -o -acl -o -perm -020 -o -perm -002 \) -print)" || return 1
  [[ -z "${unsafe}" ]] || {
    echo "brewau: unsafe root Homebrew cache directory ${dir}" >&2
    return 1
  }
}

brewau_root_cache() {
  local step="$1" brew_xdg="" unsafe dir
  if [[ "${step}" != init ]]; then
    cd / || return 1
    brewau_service_cache_env "${BREWAU_BREW_ENV}" "${HOMEBREW_PREFIX_PATH}/etc/homebrew/brew.env" || return 1
    brewau_service_cache_env "${BREWAU_ROOT_HOME}/.homebrew/brew.env" "${brew_xdg:+${brew_xdg}/homebrew/brew.env}" || return 1
    [[ "${step}" != check-env ]] || return 0
  fi
  brewau_root_cache_parents "${BREWAU_ROOT_CACHE%/*}" || return 1
  for dir in "${BREWAU_ROOT_CACHE}" "${BREWAU_ROOT_CACHE}/api" "${BREWAU_ROOT_CACHE}/api/internal"; do
    # The parents are checked, so only root can have removed it.
    if [[ ! -e "${dir}" && ! -L "${dir}" ]]; then
      install -d -o root -g wheel -m 0700 "${dir}" || return 1
    fi
    unsafe="$(find -P "${dir}" -maxdepth 0 \( ! -type d -o ! -user root -o ! -group wheel -o ! -perm 0700 -o -acl \) -print)" || return 1
    [[ -z "${unsafe}" ]] || {
      echo "brewau: unsafe root Homebrew cache directory ${dir}" >&2
      return 1
    }
  done
  # Homebrew makes more directories in here with mode 0755. The three above keep others out.
  unsafe="$(find -P -x "${BREWAU_ROOT_CACHE}" \( ! -user root -o -acl -o -perm -020 -o -perm -002 -o \
    \( -type d ! -group wheel \) -o \
    \( ! -type d \( ! -type f -o ! -links 1 \) \) \) -print -quit)" || return 1
  [[ -z "${unsafe}" ]] || {
    echo "brewau: unsafe root Homebrew cache entry ${unsafe}" >&2
    return 1
  }
  if [[ "${step}" == stage ]]; then
    # Left by a copy that was killed. operation.lock is held, so no other copy is running.
    find -P "${BREWAU_ROOT_CACHE}/api" -maxdepth 2 -type f -user root -name '.api-????????' -exec rm -f {} + || return 1
    brewau_stage_root_api "${BREWAU_HOME}/Library/Caches/Homebrew/api" "${BREWAU_ROOT_CACHE}/api" || return 1
  fi
}

brewau_stage_root_api() {
  # Anchor each open to its directory descriptor so source symlinks are never
  # followed, including if a parent is renamed while the cache is being read.
  /usr/bin/perl -MFcntl=:DEFAULT -MFile::Temp=tempfile -MFile::Copy=copy -MFile::Compare=compare -e '
    my ($source, $dest) = @ARGV;
    sub enter_dir {
      my ($name, $path) = @_;
      sysopen(my $dir, $name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        or die "brewau: cannot open API cache directory $path: $!\n";
      chdir($dir) or die "brewau: cannot enter $path: $!\n";
    }

    chdir("/") or die $!;
    my $path = "";
    for my $part (split(m{/}, substr($source, 1))) {
      $path .= "/$part";
      enter_dir($part, $path);
    }

    for my $subdir ("", "internal") {
      if ($subdir ne "") {
        last unless lstat($subdir) || !$!{ENOENT};
        $source .= "/$subdir";
        $dest .= "/$subdir";
        enter_dir($subdir, $source);
      }
      opendir(my $dir, ".") or die "brewau: cannot list $source: $!\n";
      while (defined(my $name = readdir($dir))) {
        next unless $name =~ /\.jws\.json\z/;
        my $file = "$source/$name";
        lstat($name) && -f _ && (lstat(_))[3] == 1
          or die "brewau: unsafe signed API cache file $file\n";
        sysopen(my $input, $name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
          or die "brewau: cannot open $file: $!\n";
        -f $input && (stat($input))[3] == 1
          or die "brewau: unsafe signed API cache file $file\n";

        my $target = "$dest/$name";
        my ($output, $temp) = tempfile(".api-XXXXXXXX", DIR => $dest, UNLINK => 1);
        copy($input, $output) && close($output)
          or die "brewau: cannot copy $file: $!\n";
        next if -f $target && compare($temp, $target) == 0;
        rename($temp, $target) or die "brewau: cannot publish $target: $!\n";
      }
    }
  ' "$@"
}

brewau_run_root_cache() {
  /usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/bash -p -c '
    source "$1" || exit 1
    brewau_root_cache "$2"
  ' bash "${BREWAU_ROOT}/libexec/common.sh" "$1"
}

brewau_preflight_service_cache() (
  local formula="$1" brew_xdg="" config owner_config rc=0
  local info=(info)
  brewau_service_cache_env "${BREWAU_BREW_ENV}" "${HOMEBREW_PREFIX_PATH}/etc/homebrew/brew.env" || return 1
  owner_config="${BREWAU_HOME}/.homebrew"
  [[ -z "${brew_xdg}" ]] || owner_config="${brew_xdg}/homebrew"
  cd / || return 1

  # brew.env overrides the inherited cache variable. Retain the owner's other
  # settings and trust decisions in an invocation-specific config directory.
  config="$(mktemp -d "${BREWAU_TMP}/service-config.XXXXXX")" || return 1
  trap 'rm -rf -- "${config}"' EXIT
  # Bash 3.2 skips the EXIT trap when one of these ends it directly.
  trap 'exit 1' HUP QUIT
  mkdir "${config}/homebrew" || return 1
  if [[ -f "${owner_config}/brew.env" ]]; then
    # In a UTF-8 locale sed stops at a comment in another encoding.
    LC_ALL=C sed '/^[[:blank:]]*HOMEBREW_CACHE=/d' "${owner_config}/brew.env" >"${config}/homebrew/brew.env" || return 1
  fi
  if [[ -f "${owner_config}/trust.json" ]]; then
    cp "${owner_config}/trust.json" "${config}/homebrew/trust.json" || return 1
  fi
  [[ -z "${formula}" ]] || info+=(--json=v2 --formula "${formula}")
  # Not cancelled by brewau stop: after an upgrade the old daemon must still be restarted.
  local BREWAU_OPERATION=""
  local BREWAU_SERVICE_CONFIG="${config}"
  local BREWAU_SERVICE_CACHE="${BREWAU_HOME}/Library/Caches/Homebrew"
  (_brewau_exec_brew "${BREWAU_USER}" 300 "${info[@]}" >/dev/null) || rc=$?
  if [[ ${rc} == 124 || ${rc} == 125 ]]; then
    echo "brewau: Homebrew did not finish within 5 minutes while loading its package data for ${formula:-the system services}, so it was stopped and the service command was not run. Check the network connection, then try again." >&2
  fi
  return "${rc}"
)

# Both callers hold operation.lock through the preflight, service action and cleanup.
brewau_exec_brew_as_root() {
  local action="$1" formula="$2" rc=0 BREWAU_SERVICE_CACHE="${BREWAU_ROOT_CACHE}"
  local BREWAU_PASSTHROUGH_ENV="${BREWAU_PASSTHROUGH_ENV} HOMEBREW_NO_AUTO_UPDATE=1"
  shift 2
  brewau_run_root_cache check-env || return
  brewau_preflight_service_cache "${formula}" || return
  brewau_run_root_cache stage || return

  (_brewau_exec_brew root 0 "$@") || rc=$?
  case "${action}" in
    start | restart) brewau_release_service_keg "${formula}" >&2 ;;
  esac
  return "${rc}"
}

_brewau_exec_brew() {
  local as="$1" timeout="$2" home="${BREWAU_HOME}" tmp="${BREWAU_TMP}" forbidden_taps="${BREWAU_FORBIDDEN_TAPS_CACHE}"
  local sudo=() cache=() command=(exec) forbidden_formulae forbidden_casks
  shift 2
  cd / || exit 1
  # sudo already never lowers the umask below 022; do not rely on its config.
  umask 022
  if [[ "${BREWAU_FORBIDDEN_TAPS_CACHED}" != "1" ]]; then
    forbidden_taps="$(brewau_forbidden_taps)" || exit 1
  fi
  forbidden_formulae="$(brewau_forbidden_names "${FORBIDDEN_FORMULAE}")" || exit 1
  forbidden_casks="$(brewau_forbidden_names "${FORBIDDEN_CASKS}")" || exit 1
  if [[ "${as}" == "root" ]]; then
    home="${BREWAU_ROOT_HOME}"
    tmp="/private/tmp"
    sudo=(/usr/bin/sudo -n)
  fi
  if [[ -n "${BREWAU_SERVICE_CACHE:-}" ]]; then
    cache=(HOMEBREW_CACHE="${BREWAU_SERVICE_CACHE}")
  fi
  if [[ -n "${BREWAU_SERVICE_CONFIG:-}" ]]; then
    cache+=(XDG_CONFIG_HOME="${BREWAU_SERVICE_CONFIG}")
  fi
  if [[ "${as}" != root && -n "${BREWAU_OPERATION}" ]]; then
    command=(brewau_brew_worker "${timeout}" "${BREWAU_STATE_DIR}" "${BREWAU_OPERATION}")
  elif [[ "${timeout}" != 0 ]]; then
    command=(brewau_bound_update "${timeout}")
  fi
  # shellcheck disable=SC2086
  "${command[@]}" ${sudo[@]+"${sudo[@]}"} /usr/bin/env -i \
    HOME="${home}" \
    USER="${as}" \
    LOGNAME="${as}" \
    SHELL=/bin/bash \
    PATH="${HOMEBREW_PREFIX_PATH}/bin:${HOMEBREW_PREFIX_PATH}/sbin:/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${tmp}" \
    HOMEBREW_TEMP="${tmp}" \
    HOMEBREW_NO_ENV_HINTS=1 \
    HOMEBREW_NO_ASK=1 \
    HOMEBREW_NO_UPGRADE_QUIT_CASKS=1 \
    HOMEBREW_CASK_OPTS="${BREWAU_CASK_OPTS}" \
    HOMEBREW_FORBID_PACKAGES_FROM_PATHS=1 \
    HOMEBREW_FORBIDDEN_FORMULAE="${forbidden_formulae}" \
    HOMEBREW_FORBIDDEN_CASKS="${forbidden_casks}" \
    HOMEBREW_FORBIDDEN_TAPS="${forbidden_taps}" \
    ${BREWAU_PASSTHROUGH_ENV} \
    ${cache[@]+"${cache[@]}"} \
    "${HOMEBREW_BIN}" "$@"
}

# Prints what in git repository $1 (Homebrew or a tap) could make git, and so
# Homebrew as BREWAU_USER, run something other than upstream code: any repo
# config beyond the plain settings git and Homebrew write, hooks, a .git that
# is not a plain directory, or (for Homebrew) another remote. Reads the files
# only, never runs git on them.
brewau_repo_problems() {
  local dir="$1" file key value hook
  [[ -e "${dir}/.git" || -L "${dir}/.git" ]] || return 0
  if [[ ! -d "${dir}/.git" || -L "${dir}/.git" || -e "${dir}/.git/commondir" ]]; then
    echo "${dir}: .git is not a plain repository directory"
    return 0
  fi
  # git follows them, to files someone else may still control.
  if [[ -n "$(find "${dir}/.git" -type l -print 2>/dev/null | head -1)" ]]; then
    echo "${dir}: .git contains symlinks"
    return 0
  fi
  for file in "${dir}/.git/config" "${dir}/.git/config.worktree"; do
    [[ -f "${file}" ]] || continue
    while IFS= read -r key; do
      value="${key#*=}"
      key="$(brewau_lower "${key%%=*}")"
      brewau_git_setting_harmless "${dir}" "${key}" "${value}" || echo "${dir}: git config sets ${key}"
    done < <(git config --file "${file}" --list 2>/dev/null)
  done
  for hook in "${dir}"/.git/hooks/*; do
    [[ -e "${hook}" && "${hook}" != *.sample ]] && echo "${dir}: git hook ${hook##*/}"
  done
  return 0
}

# True for repository settings (key $2, value $3, in repository $1) that
# cannot make git run anything or fetch from elsewhere.
brewau_git_setting_harmless() {
  case "$2" in
    core.repositoryformatversion | core.filemode | core.bare | core.logallrefupdates | core.ignorecase | \
      core.precomposeunicode | core.autocrlf | core.symlinks | core.untrackedcache | core.checkstat | \
      core.trustctime | remote.origin.fetch | remote.origin.tagopt | remote.origin.prune | \
      remote.origin.prunetags | remote.origin.followremotehead | fetch.prune | fetch.prunetags | \
      fetch.writecommitgraph | gc.auto | gc.autodetach | branch.*.remote | branch.*.merge | branch.*.rebase | \
      pull.rebase | pull.ff | homebrew.*) return 0 ;;
    core.fsmonitor) [[ "$3" == "false" ]] ;;
    # Taps are blocked or allowed by their remote elsewhere.
    remote.origin.url)
      [[ "$1" != "${HOMEBREW_PREFIX_PATH}" ]] && return 0
      case "$(brewau_lower "${3%.git}")" in https://github.com/homebrew/brew | https://github.com/homebrew/brew/) return 0 ;; esac
      return 1
      ;;
    *) return 1 ;;
  esac
}

# Homebrew's repository and its taps.
brewau_repos() {
  local dir
  echo "${HOMEBREW_PREFIX_PATH}"
  for dir in "${HOMEBREW_PREFIX_PATH}"/Library/Taps/*/*; do
    [[ -e "${dir}/.git" || -L "${dir}/.git" ]] && echo "${dir}"
  done
  return 0
}

# Git's on-disk write locks are separate from Homebrew's kernel update lock.
brewau_git_locks() {
  local repo
  while IFS= read -r repo; do
    [[ -d "${repo}/.git" && ! -L "${repo}/.git" ]] || continue
    find "${repo}/.git" -path "${repo}/.git/objects" -prune -o -type f -name '*.lock' -print || return 1
  done < <(brewau_repos)
}

# A failed inspection also cannot establish that it is safe to use the taps.
brewau_update_left_locks() {
  local locks
  locks="$(brewau_git_locks)" || return 0
  [[ -n "${locks}" ]]
}


# `brew services start` as root makes the service's keg root-owned (and
# sticky) so users cannot edit what root runs. Here the prefix belongs to
# BREWAU_USER, which users cannot write and which has root anyway, so give the
# keg of formula $1 back; otherwise BREWAU_USER could never upgrade or remove
# it. Runs as BREWAU_USER.
brewau_release_service_keg() {
  local keg="${HOMEBREW_PREFIX_PATH}/Cellar/$1"
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9@._+-]*$ && -d "${keg}" && ! -L "${keg}" ]] || return 0
  [[ -n "$(find "${keg}" -user root -print 2>/dev/null | head -1)" ]] || return 0
  /usr/bin/sudo -n /usr/bin/find "${keg}" -user root -exec /usr/sbin/chown -h "${BREWAU_USER}:admin" {} + &&
    /usr/bin/sudo -n /usr/bin/find "${keg}" -type d -perm -1000 -exec /bin/chmod -h -t {} + &&
    echo "brewau: ${keg} stays owned by ${BREWAU_USER}, so the scheduled upgrade can keep it current"
}

# The settings brewau enforces through /etc/homebrew/brew.env. Homebrew loads
# that file over the environment the policy sets, so it is what applies. The
# block comes last, so it repeats what an administrator set outside it: bans
# add up, and their cask options win over brewau's. Without such options none
# are enforced, because that would discard those in another brew.env.
brewau_brew_env_block() {
  local formulae casks options admin
  admin="$(brewau_brew_env_admin HOMEBREW_FORBIDDEN_FORMULAE)"
  formulae="$(brewau_forbidden_names "${FORBIDDEN_FORMULAE}")" || return 1
  formulae="${formulae}${formulae:+${admin:+ }}${admin}"
  admin="$(brewau_brew_env_admin HOMEBREW_FORBIDDEN_CASKS)"
  casks="$(brewau_forbidden_names "${FORBIDDEN_CASKS}")" || return 1
  casks="${casks}${casks:+${admin:+ }}${admin}"
  options="$(brewau_brew_env_admin HOMEBREW_CASK_OPTS)"
  cat <<EOF
${BREWAU_BREW_ENV_BEGIN}
HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1
HOMEBREW_FORBID_PACKAGES_FROM_PATHS=1
HOMEBREW_FORBIDDEN_FORMULAE=${formulae}
HOMEBREW_FORBIDDEN_CASKS=${casks}
HOMEBREW_NO_ASK=1
HOMEBREW_NO_UPGRADE_QUIT_CASKS=1${options:+
HOMEBREW_CASK_OPTS=${BREWAU_CASK_OPTS} ${options}}
${BREWAU_BREW_ENV_END}
EOF
}

# Prints the value of variable $1 in /etc/homebrew/brew.env outside the brewau
# block, read as Homebrew does: indentation is ignored and the last line wins.
# In the C locale, as awk stops at text that is not valid in a UTF-8 one.
brewau_brew_env_admin() {
  [[ -r "${BREWAU_BREW_ENV}" ]] || return 0
  LC_ALL=C awk -v begin="${BREWAU_BREW_ENV_BEGIN}" -v end="${BREWAU_BREW_ENV_END}" -v key="$1=" '
    $0 == begin { skip = 1; next } $0 == end { skip = 0; next } skip { next }
    { gsub(/^[ \t]+|[ \t]+$/, "") }
    index($0, key) == 1 { value = substr($0, length(key) + 1) }
    END { print value }' "${BREWAU_BREW_ENV}"
}

# Prints the brewau block currently in /etc/homebrew/brew.env.
brewau_brew_env_current() {
  [[ -r "${BREWAU_BREW_ENV}" ]] || return 0
  LC_ALL=C awk -v begin="${BREWAU_BREW_ENV_BEGIN}" -v end="${BREWAU_BREW_ENV_END}" \
    '$0 == begin { keep = 1 } keep { print } $0 == end { keep = 0 }' "${BREWAU_BREW_ENV}"
}
