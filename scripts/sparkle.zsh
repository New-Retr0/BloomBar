#!/bin/zsh
# Optional distribution dependency. Local builds and tests never need the SDK.
set -euo pipefail
cd "${0:A:h:h}"
version=2.11.1
sha=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
account=dev.darkbloom.control
releases=https://github.com/New-Retr0/BloomBar/releases
feed="$releases/latest/download/appcast.xml"
sdk="$PWD/build/Sparkle-$version"
archive="$sdk.tar.xz"
fail() { print -ru2 -- "$*"; exit 1; }

prepare() {
    mkdir -p build
    if [[ ! -f "$archive" ]]; then
        /usr/bin/curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 \
            "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.tmp"
        mv "$archive.tmp" "$archive"
    fi
    [[ "$(/usr/bin/shasum -a 256 < "$archive" | /usr/bin/awk '{print $1}')" == "$sha" ]] ||
        fail "Unexpected Sparkle archive. Remove $archive and verify the upstream release."
    # Re-extract from verified bytes before using any signing tool.
    rm -rf "$sdk"
    mkdir "$sdk"
    /usr/bin/tar -xf "$archive" -C "$sdk" Sparkle.framework bin LICENSE
    /usr/bin/codesign --verify --strict --deep "$sdk/Sparkle.framework"
}

check_key() {
    local key="${BLOOMBAR_SPARKLE_PUBLIC_KEY:-}"
    local pattern='^[A-Za-z0-9+/]{43}=$'
    [[ "$key" =~ $pattern && "$(print -rn -- "$key" | /usr/bin/base64 -D | /usr/bin/base64)" == "$key" ]] ||
        fail 'Expected the public EdDSA key from Sparkle generate_keys.'
}

check_bundle() {
    local bundle="$1/Contents" plist="$1/Contents/Info.plist"
    if [[ ! -d "$bundle/Frameworks/Sparkle.framework" ]]; then
        [[ -z "${BLOOMBAR_SPARKLE_PUBLIC_KEY:-}" ]] || fail "Missing Sparkle framework"
        exit 0
    fi
    check_key
    [[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$BLOOMBAR_SPARKLE_PUBLIC_KEY" &&
       "$(plutil -extract SUFeedURL raw "$plist")" == "$feed" ]] || fail "Unexpected Sparkle configuration"
}

case "${1:-}" in
    prepare)
        prepare
        print -r -- "$sdk" ;;
    build)
        check_key
        prepare
        print -r -- "$sdk" ;;
    embed)
        check_key
        contents="$2/Contents"
        mkdir -p "$contents/Frameworks"
        /usr/bin/ditto "$sdk/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
        install -m 644 "$sdk/LICENSE" "$contents/Resources/Sparkle-LICENSE.txt"
        plist="$contents/Info.plist"
        plutil -insert SUFeedURL -string "$feed" "$plist"
        plutil -insert SUPublicEDKey -string "$BLOOMBAR_SPARKLE_PUBLIC_KEY" "$plist"
        for setting in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
            plutil -insert "$setting" -bool YES "$plist"
        done
        for setting in SUAllowsPackageUpdates SUAllowsAutomaticUpdates SUEnableAutomaticChecks SUAutomaticallyUpdate SUEnableSystemProfiling; do
            plutil -insert "$setting" -bool NO "$plist"
        done
        plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist" ;;
    sign)
        check_bundle "$2"
        [[ "${SIGN_IDENTITY:-}" == 'Developer ID Application: '* ]] || fail 'Missing Developer ID Application identity.'
        prepare
        [[ "$("$sdk/bin/generate_keys" --account "$account" -p)" == "$BLOOMBAR_SPARKLE_PUBLIC_KEY" ]] ||
            fail 'The release key does not match the embedded public key.'
        framework="$2/Contents/Frameworks/Sparkle.framework"
        nested="$framework/Versions/B"
        sign=(/usr/bin/codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY")
        "${sign[@]}" "$nested/XPCServices/Installer.xpc"
        "${sign[@]}" --preserve-metadata=entitlements "$nested/XPCServices/Downloader.xpc"
        "${sign[@]}" "$nested/Autoupdate"
        "${sign[@]}" "$nested/Updater.app"
        "${sign[@]}" "$framework"
        /usr/bin/codesign --verify --strict --deep "$framework" ;;
    appcast)
        check_bundle "$3"
        prepare
        [[ "$("$sdk/bin/generate_keys" --account "$account" -p)" == "$BLOOMBAR_SPARKLE_PUBLIC_KEY" ]] ||
            fail 'Missing matching update key.'
        release=$(plutil -extract CFBundleShortVersionString raw "$3/Contents/Info.plist")
        build=$(plutil -extract CFBundleVersion raw "$3/Contents/Info.plist")
        stage=$(mktemp -d "$PWD/build/appcast.XXXXXX")
        trap 'rm -rf "$stage"' EXIT
        cp "$2" "$stage/"
        prefix="$releases/download/v$release/"
        "$sdk/bin/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$prefix" "$stage"
        xml="$stage/appcast.xml"
        "$sdk/bin/sign_update" --account "$account" --verify "$xml"
        value() { /usr/bin/xmllint --xpath "string($1)" "$xml"; }
        [[ "$(value '/rss/channel/*[local-name()="bundleIdentifier"]')" == "$account" &&
           "$(value '/rss/channel/item/*[local-name()="version"]')" == "$build" &&
           "$(value '/rss/channel/item/enclosure/@url')" == "$prefix${2:t}" ]] || fail 'Unexpected appcast.'
        signature=$(value '/rss/channel/item/enclosure/@*[local-name()="edSignature"]')
        "$sdk/bin/sign_update" --account "$account" --verify "$2" "$signature"
        mv "$xml" build/appcast.xml ;;
    *) fail 'Usage: sparkle.zsh prepare | build | embed APP | sign APP | appcast DMG APP' ;;
esac
