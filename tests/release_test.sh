#!/bin/bash
# `make tap` and `make notarize`. Signing and notarization tools are stubbed, and `make tap`
# only runs for real once a dry run shows that it cannot build or sign.

set -u

# Values from the caller's environment would override the Makefile defaults tested here.
unset NOTARIZE NOTARY_PROFILE TAP_DIR RELEASE_URL INSTALLER_IDENTITY APPLICATION_IDENTITY \
  CODESIGN_IDENTITY CODESIGN_TIMESTAMP MAKEFLAGS MFLAGS

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="${HERE}/.."
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
PASS=0
FAIL=0

check() {
  if "$@"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL (line ${BASH_LINENO[0]}): $1 ... ${!#}"
  fi
}

refute() { ! "$@"; }
no_step() { ! has "${dry}" "$1"; }
has() { [[ "$1" == *"$2"* ]]; }

finish() {
  echo "release_test: ${PASS} passed, ${FAIL} failed"
  [ "${FAIL}" -eq 0 ]
  exit
}

version="$(cat "${ROOT}/VERSION")"
pkg="${WORK}/build/brewau-${version}.pkg"
run_make() {
  make --no-print-directory -C "${ROOT}" BUILD="${WORK}/build" TAP_DIR="${WORK}/tap" "$@" 2>&1
}

notarize="$(run_make -n notarize NOTARIZE=/shared/notarize.sh NOTARY_PROFILE=other)"
check has "${notarize}" "\"/shared/notarize.sh\" --profile \"other\" \"${pkg}\""
check refute has "${notarize}" "notarytool"
check refute has "${notarize}" "stapler"
check refute has "${notarize}" "spctl"
check has "$(run_make -n notarize HOME=/home/x)" '"/home/x/CODE/_scripts/notarize.sh" --profile'

# The tap checksum must be that of the uploaded package, so tap may not rebuild it.
dry="$(run_make -n tap)"
safe=1
for step in swiftc codesign pkgbuild productbuild productsign notarytool notarize.sh "stapler staple"; do
  if has "${dry}" "${step}"; then safe=0; fi
  check no_step "${step}"
done
[ "${safe}" -eq 1 ] || finish

mkdir -p "${WORK}/bin" "${WORK}/build" "${WORK}/tap/Casks"
for tool in swiftc codesign pkgbuild productbuild productsign spctl; do
  printf '#!/bin/sh\nexit 97\n' >"${WORK}/bin/${tool}"
done
cat >"${WORK}/bin/pkgutil" <<'EOF'
#!/bin/sh
case "${SIGNATURE}" in
  developer-id) echo "   1. Developer ID Installer: Someone (TEAMID)" ;;
  invalid) echo "   1. Developer ID Installer: Someone (TEAMID)"; exit 1 ;;
  other) echo "   1. Mac Developer: Someone (TEAMID)" ;;
  *) echo "   Status: no signature"; exit 1 ;;
esac
EOF
cat >"${WORK}/bin/xcrun" <<'EOF'
#!/bin/sh
[ "$1 $2" = "stapler validate" ] && [ "${STAPLED}" = yes ]
EOF
cat >"${WORK}/bin/curl" <<'EOF'
#!/bin/sh
# The release download; never touches the network.
[ "$1 $2" = "-fsSL -o" ] || exit 97
echo "$4" >"${CURL_LOG}"
[ -f "${ASSET}" ] || exit 22
cat "${ASSET}" >"$3"
EOF
chmod +x "${WORK}/bin/"*
export ASSET="${WORK}/asset" CURL_LOG="${WORK}/url"
printf '  version "0"\n  sha256 "0"\n' >"${WORK}/cask.orig"

tap() { # <signature> <stapled> [make arguments]
  local signature="$1" stapled="$2"
  shift 2
  cp "${WORK}/cask.orig" "${WORK}/tap/Casks/brewau.rb"
  SIGNATURE="${signature}" STAPLED="${stapled}" PATH="${WORK}/bin:${PATH}" run_make tap "$@" >"${WORK}/out"
}
no_download_left() { ! compgen -G "${WORK}/build/release-asset.*" >/dev/null; }
untouched() { cmp -s "${WORK}/cask.orig" "${WORK}/tap/Casks/brewau.rb"; }

check refute tap developer-id yes
check grep -q "is missing" "${WORK}/out"
check untouched

echo package >"${pkg}"
check refute tap none yes
check grep -q "not signed" "${WORK}/out"
check untouched
check refute tap other yes
check untouched
check refute tap invalid yes
check untouched
check refute tap developer-id no
check grep -q "not stapled" "${WORK}/out"
check untouched

# The cask must get the checksum of the package that was uploaded.
check refute tap developer-id yes
check grep -q "upload it first" "${WORK}/out"
check untouched
check no_download_left

echo rebuilt >"${ASSET}"
check refute tap developer-id yes
check grep -q "not the uploaded" "${WORK}/out"
check untouched
check no_download_left

cp "${pkg}" "${ASSET}"
check tap developer-id yes
check no_download_left
check grep -qxF "https://github.com/kastruppro/brewau/releases/download/v${version}/brewau-${version}.pkg" "${CURL_LOG}"
check grep -qF "sha256 \"$(shasum -a 256 "${pkg}" | cut -d ' ' -f 1)\"" "${WORK}/tap/Casks/brewau.rb"

check tap developer-id yes RELEASE_URL=https://fork.invalid/download
check grep -qxF "https://fork.invalid/download/v${version}/brewau-${version}.pkg" "${CURL_LOG}"

finish
