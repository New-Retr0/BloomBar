#!/bin/zsh
# Requires dmgbuild 2, a local Developer ID Application signing identity,
# and a notarytool Keychain profile. Does not publish anything.
set -euo pipefail
cd "${0:A:h:h}"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY to your Developer ID Application certificate name}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to your notarytool Keychain profile}"
[[ "$SIGN_IDENTITY" == "Developer ID Application: "* ]] || exit 1
command -v dmgbuild >/dev/null
[[ "$(uname -m)" == arm64 ]]
./build-menu-bar.sh --distribution
app="build/BloomBar for Darkbloom.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
dmg="build/BloomBar-${version}-arm64.dmg"
[[ ! -e "$dmg" ]] || { echo "Move the previous $dmg before rebuilding."; exit 1; }
codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$app"
codesign --verify --strict --deep "$app"
dmgbuild -s scripts/dmg-settings.py BloomBar "$dmg"
codesign --timestamp --sign "$SIGN_IDENTITY" "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
hdiutil verify "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
cd build
shasum -a 256 "${dmg:t}" > "${dmg:t}.sha256"
