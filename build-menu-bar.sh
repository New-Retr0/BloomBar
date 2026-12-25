#!/bin/zsh
# Build BloomBar.
#
#   ./build-menu-bar.sh             build a signed .app into ./build/   (touches nothing else)
#   ./build-menu-bar.sh --distribution  include the standalone controller and default profiles
#   ./build-menu-bar.sh --install   also replace "./app/BloomBar for Darkbloom.app" (the live bundle)
#   ./build-menu-bar.sh --staging   build only a signed binary for the source watcher
#
# Requires the Swift toolchain (Xcode or Command Line Tools). No absolute paths:
# everything is relative to this script, so any checkout, any user.
set -euo pipefail

ROOT="${0:A:h}"
MODE="${1:-bundle}"
APP_NAME="BloomBar for Darkbloom.app"   # the file name is what Spotlight matches: "bloombar" and "dark" both find it
EXEC_NAME="BloomBar"   # the bundle's executable; the SwiftPM product stays DarkbloomControl
BUILD_DIR="${ROOT}/build"
STAGING_ROOT="${ROOT}/runtime/build-staging"

cd "${ROOT}"
# Swift Build can stamp the deployment target into both Mach-O version fields.
# Link against the selected SDK so AppKit enables its current native controls.
SDK_VERSION="$(/usr/bin/xcrun --sdk macosx --show-sdk-version)"
# Source builds remain offline and never load a third-party framework.
update_flags=()
if [[ "$MODE" == "--distribution" && -n "${BLOOMBAR_SPARKLE_PUBLIC_KEY+x}" ]]; then
    sdk="$(./scripts/sparkle.zsh build)"
    update_flags=(-Xswiftc -DBLOOMBAR_SPARKLE -Xswiftc -F -Xswiftc "$sdk"
        -Xlinker -F -Xlinker "$sdk" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
fi
if ! /usr/bin/swift build -c release --product DarkbloomControl "${update_flags[@]}" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "${SDK_VERSION}" >&2; then
	/usr/bin/printf '%s\n' "Controller build failed; nothing was changed" >&2
	exit 1
fi
BIN="$(/usr/bin/swift build -c release --show-bin-path)/DarkbloomControl"

if [[ "${MODE}" == "--staging" ]]; then
	/bin/mkdir -p "${STAGING_ROOT}"
	# Prune interrupted builds so a watcher can never pick up a stale executable.
	/usr/bin/find "${STAGING_ROOT}" -maxdepth 1 -type f -name 'DarkbloomControl.*' -mmin +10 -delete
	STAGED="${STAGING_ROOT}/DarkbloomControl.$$"
	/usr/bin/install -m 755 "${BIN}" "${STAGED}"
	/usr/bin/codesign --force --sign - "${STAGED}" >/dev/null
	/usr/bin/printf '%s\n' "Built staged controller ${STAGED}"
	exit 0
fi

# Assemble the bundle in ./build (a fresh directory; never the live app).
APP="${BUILD_DIR}/${APP_NAME}"
/bin/rm -rf "${APP}"
/bin/mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
# Keep build output out of Spotlight: a second copy in search results is just noise.
/usr/bin/touch "${BUILD_DIR}/.metadata_never_index"
/usr/bin/install -m 755 "${BIN}" "${APP}/Contents/MacOS/${EXEC_NAME}"
/usr/bin/install -m 644 "${ROOT}/app/Info.plist" "${APP}/Contents/Info.plist"
# The vendor mark is optional. Without it the app draws a neutral bloom, so a public
# build can omit the file (Darkbloom's licence grants no logo rights).
if [[ -f "${ROOT}/app/DarkbloomMark.svg" ]]; then
	/usr/bin/install -m 644 "${ROOT}/app/DarkbloomMark.svg" "${APP}/Contents/Resources/DarkbloomMark.svg"
fi
# The app icon: generated from BloomBar’s own bloom and kept in app/.
if [[ ! -f "${ROOT}/app/AppIcon.icns" ]]; then
	/usr/bin/swift "${ROOT}/scripts/make-icon.swift" "${ROOT}/app/AppIcon.icns" >&2
fi
/usr/bin/install -m 644 "${ROOT}/app/AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"
if [[ "${MODE}" == "--distribution" ]]; then
    RES="${APP}/Contents/Resources"
    mkdir -p "$RES/Control"/{bin,config,profiles}
    install -m 755 bin/darkbloom-provider "$RES/Control/bin/"
    install -m 644 config/provider.example.toml "$RES/Control/config/provider.toml"
    install -m 644 profiles/{gemma,oss,qwen}-session.toml "$RES/Control/profiles/"
    install -m 644 LICENSE NOTICE.md "$RES/"
fi
if (( ${#update_flags} )); then
    ./scripts/sparkle.zsh embed "$APP"
fi
/usr/bin/codesign --force --sign - "${APP}" >/dev/null
/usr/bin/printf '%s\n' "Built ${APP}"

if [[ "${MODE}" == "--install" ]]; then
	LIVE="${ROOT}/app/${APP_NAME}"
	/bin/mkdir -p "${LIVE}/Contents/MacOS" "${LIVE}/Contents/Resources"
	/usr/bin/install -m 644 "${APP}/Contents/Info.plist" "${LIVE}/Contents/Info.plist"
	[[ -f "${APP}/Contents/Resources/DarkbloomMark.svg" ]] && /usr/bin/install -m 644 "${APP}/Contents/Resources/DarkbloomMark.svg" "${LIVE}/Contents/Resources/DarkbloomMark.svg"
	/usr/bin/install -m 644 "${APP}/Contents/Resources/AppIcon.icns" "${LIVE}/Contents/Resources/AppIcon.icns"
	# Atomic swap so a running launchd job never sees a half-written executable.
	/usr/bin/install -m 755 "${BIN}" "${LIVE}/Contents/MacOS/${EXEC_NAME}.new.$$"
	/bin/mv -f "${LIVE}/Contents/MacOS/${EXEC_NAME}.new.$$" "${LIVE}/Contents/MacOS/${EXEC_NAME}"
	/usr/bin/codesign --force --deep --sign - "${LIVE}" >/dev/null
	# The ./build copy is now a byte-identical duplicate; remove it so there is only one app to find.
	/bin/rm -rf "${APP}"
	/usr/bin/printf '%s\n' "Installed into ${LIVE} (restart the controller to use it)"
fi
