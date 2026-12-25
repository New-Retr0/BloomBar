# BloomBar updates

In a release with [Sparkle](https://sparkle-project.org/documentation/) enabled, open **Settings → About → Check for Updates…**. Choose whether to install the update and relaunch BloomBar. Finish any model download or provider change first. Sparkle starts only when you click the button. Background checks, unattended installs and system profiling are off.

Source builds and releases built without an update key show **Releases** instead. Install the first update-enabled version manually from [GitHub Releases](https://github.com/New-Retr0/BloomBar/releases/latest). Older installations, including 3.1.1, cannot update themselves.

## Prepare the release Mac

Only a release maintainer needs a signing key. The script checks the pinned Sparkle archive against its SHA-256 digest and verifies the framework signature before use. The first command downloads the SDK if it is missing. The second creates or reuses the Sparkle signing key in the macOS Keychain.

```zsh
sdk="$(./scripts/sparkle.zsh prepare)"
"$sdk/bin/generate_keys" --account dev.darkbloom.control
```

Keep an encrypted backup of the signing key outside the checkout. Preserve the same account and compare the public key with the last release before each build. BloomBar requires [signed feeds bound to its bundle ID](https://sparkle-project.org/documentation/customization/) and verifies the DMG before extraction. Signature failures never expire. If the signing key is lost, users will need to install a new trusted version manually.

## Build a release

1. Move any previous DMG and `build/appcast.xml` out of the build directory. A release without a public key skips feed generation and leaves any old feed untouched. Increment both version fields in `app/Info.plist`. Sparkle compares `CFBundleVersion`, so each release needs a higher build number.
2. Set the usual `SIGN_IDENTITY` and `NOTARY_PROFILE` for the Developer ID release. In the same shell run the following commands. Only the public key enters the build environment.

```zsh
sdk="$(./scripts/sparkle.zsh prepare)"
public_key="$("$sdk/bin/generate_keys" --account dev.darkbloom.control -p)"
BLOOMBAR_SPARKLE_PUBLIC_KEY="$public_key" ./scripts/release.zsh
```

3. Wait for the script to succeed. It signs the nested components and app, creates and notarizes the disk image, then generates and verifies a signed feed for the final stapled DMG.
4. Attach the DMG, its SHA-256 file and `build/appcast.xml` to the same GitHub release tagged `v<CFBundleShortVersionString>`. Keep the filenames unchanged. The feed references this specific tag. The release must be marked latest for clients to find the [feed](https://github.com/New-Retr0/BloomBar/releases/latest/download/appcast.xml). Include an updated feed in every subsequent stable release. Editing or replacing signed files requires rebuilding the feed.
5. On a test Mac, check for updates from the previous update-enabled build. Confirm the expected version, cancel once, then install and verify the relaunch and saved preferences. Repeat on the latest build to confirm it reports no update.

## Test without credentials

Run `./scripts/test-sparkle.zsh` on an Apple silicon Mac. It rejects malformed keys, builds with a synthetic public key, checks the signature, linkage and security settings, then builds again without Sparkle. It never starts the app, accesses signing keys or publishes files. This packaging check leaves a regular distribution build in `build/`. It does not exercise a real signed upgrade.
