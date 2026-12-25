#!/bin/zsh
# --smoke creates an ephemeral image from the local distribution build. No
# credentials, notarization or publishing. The default checks a release DMG.
set -euo pipefail
root="${0:A:h:h}"
appname="BloomBar for Darkbloom.app"
fail() { print -u2 -r -- "DMG check failed: $*"; exit 1; }
[[ $# == 1 ]] || fail "Usage: $0 --smoke | /path/to/BloomBar-VERSION-arm64.dmg"
work=$(mktemp -d "${TMPDIR:-/tmp}/bloombar-check.XXXXXX")
mount="$work/mounted"
attached=0
cleanup() {
    if (( attached )); then
        hdiutil detach "$mount" -quiet || { print -u2 "Detach $mount manually"; return 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir "$mount"
version=$(plutil -extract CFBundleShortVersionString raw "$root/app/Info.plist")
filename="BloomBar-${version}-arm64.dmg"
if [[ "$1" == --smoke ]]; then
    image="$work/$filename"
    mkdir "$work/staged"
    ditto "$root/build/$appname" "$work/staged/$appname"
    ln -s /Applications "$work/staged/Applications"
    hdiutil create -quiet -srcfolder "$work/staged" -volname BloomBar -fs HFS+ -format UDZO "$image"
else
    image="${1:a}"
    [[ -f "$image" && "${image:t}" == "$filename" ]] || fail "Expected $filename"
    codesign --verify --strict "$image"
    xcrun stapler validate "$image"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$image"
fi
hdiutil verify -quiet "$image"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$image"
attached=1
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]] || fail "Missing Applications shortcut"
app="$mount/$appname"
[[ -d "$app" && ! -L "$app" ]] || fail "Missing app"
items=("$mount"/*(N))
(( ${#items} == 2 )) || fail "Unexpected visible files beside the app and Applications"
codesign --verify --deep --strict "$app"
plist="$app/Contents/Info.plist"
for key in CFBundleIdentifier CFBundleExecutable CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    actual=$(plutil -extract "$key" raw "$plist")
    expected=$(plutil -extract "$key" raw "$root/app/Info.plist")
    [[ "$actual" == "$expected" ]] || fail "Unexpected $key"
done
binary="$app/Contents/MacOS/BloomBar"
[[ -x "$binary" ]] || fail "Missing executable"
lipo "$binary" -verify_arch arm64
res="$app/Contents/Resources"
control="$res/Control"
[[ -s "$res/AppIcon.icns" && -x "$control/bin/darkbloom-provider" ]] || fail "Missing icon or controller"
cmp "$root/bin/darkbloom-provider" "$control/bin/darkbloom-provider"
cmp "$root/config/provider.example.toml" "$control/config/provider.toml"
for file in "$root"/profiles/*-session.toml; do
    cmp "$file" "$control/profiles/${file:t}"
done
for file in LICENSE NOTICE.md; do
    cmp "$root/$file" "$res/$file"
done
if [[ "$1" != --smoke ]]; then
    team() { codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
    appteam=$(team "$app")
    [[ -n "$appteam" && "$appteam" != "not set" && "$appteam" == "$(team "$image")" ]] || fail "Signing teams differ"
    spctl --assess --type execute --verbose=2 "$app"
fi
print "PASS $filename, Applications shortcut, signature, version, Apple silicon and bundled resources"
