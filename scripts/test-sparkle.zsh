#!/bin/zsh
# Uses a synthetic public key. Never opens Keychain or starts BloomBar.
set -euo pipefail
cd "${0:A:h:h}"
app="build/BloomBar for Darkbloom.app"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/BloomBar"
for bad in '' invalid 'YWJjZA=='; do
    if BLOOMBAR_SPARKLE_PUBLIC_KEY="$bad" ./scripts/sparkle.zsh build >/dev/null 2>&1; then
        print -u2 'Accepted invalid public key'
        exit 1
    fi
done
export BLOOMBAR_SPARKLE_PUBLIC_KEY=$(printf %s 12345678901234567890123456789012 | /usr/bin/base64)
./build-menu-bar.sh --distribution
codesign --verify --strict --deep "$app"
[[ -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]]
[[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$BLOOMBAR_SPARKLE_PUBLIC_KEY" ]]
[[ "$(plutil -extract SUFeedURL raw "$plist")" == https://github.com/New-Retr0/BloomBar/releases/latest/download/appcast.xml ]]
for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    [[ "$(plutil -extract "$key" raw "$plist")" == true ]]
done
[[ "$(plutil -extract SUSignedFeedFailureExpirationInterval raw "$plist")" == 0 ]]
[[ "$(plutil -extract SUEnableAutomaticChecks raw "$plist")" == false ]]
otool -L "$binary" | grep -F '@rpath/Sparkle.framework/'
otool -l "$binary" | grep -F '@executable_path/../Frameworks'
unset BLOOMBAR_SPARKLE_PUBLIC_KEY
./build-menu-bar.sh --distribution
[[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ]]
if plutil -extract SUPublicEDKey raw "$plist" >/dev/null 2>&1 || otool -L "$binary" | grep -F Sparkle; then
    print -u2 'Sparkle leaked into an unconfigured build'
    exit 1
fi
./scripts/sparkle.zsh sign "$app"
./scripts/sparkle.zsh appcast unused "$app"
print 'PASS Sparkle distribution build and offline fallback'
