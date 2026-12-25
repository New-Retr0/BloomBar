#!/bin/zsh
# Rebuilds and relaunches only the menu-bar controller when its Swift sources change.
# It never restarts the provider or the watchdog.
set -euo pipefail

ROOT="${0:A:h:h}"
BUILD="${ROOT}/build-menu-bar.sh"
SOURCE_DIR="${ROOT}/Sources"
APP="${ROOT}/app/BloomBar for Darkbloom.app"
TARGET="${APP}/Contents/MacOS/BloomBar"
UID_VALUE=$(/usr/bin/id -u)
DOMAIN="gui/${UID_VALUE}"
LABEL="io.darkbloom.control"

source_signature() {
	/usr/bin/find "${SOURCE_DIR}" -type f -name '*.swift' -print0 \
		| /usr/bin/xargs -0 /usr/bin/stat -f '%m %z %N' \
		| /usr/bin/sort \
		| /usr/bin/shasum -a 256 \
		| /usr/bin/awk '{ print $1 }'
}

build_once() {
	local build_output="" staged=""
	if ! build_output=$("${BUILD}" --staging); then
		/usr/bin/printf '%s\n' "Controller source changed but the build failed; keeping the current app" >&2
		return 1
	fi
	staged=$(/usr/bin/printf '%s\n' "${build_output}" | /usr/bin/sed -n 's/^Built staged controller //p' | /usr/bin/tail -n 1)
	if [[ -z "${staged}" || ! -x "${staged}" ]]; then
		/usr/bin/printf '%s\n' "No staged controller was produced; keeping the current app" >&2
		return 1
	fi
	local temporary="${TARGET}.new.$$"
	/usr/bin/install -m 755 "${staged}" "${temporary}"
	/usr/bin/codesign --force --sign - "${temporary}" >/dev/null
	/bin/mv -f "${temporary}" "${TARGET}"
	/usr/bin/codesign --force --deep --sign - "${APP}" >/dev/null
	/bin/rm -f "${staged}"
	# Only the controller label restarts; the app's single-instance lock covers the handoff.
	/bin/launchctl kickstart -k "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
}

previous=""
while :; do
	current=$(source_signature)
	if [[ -n "${current}" && "${current}" != "${previous}" ]]; then
		if [[ -n "${previous}" ]]; then build_once || true; fi
		previous="${current}"
	fi
	if [[ "${1:-}" == "--once" ]]; then exit 0; fi
	/bin/sleep 5
done
