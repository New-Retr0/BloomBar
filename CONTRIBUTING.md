# Help build BloomBar

If you run Darkbloom on a Mac, you can help even without writing Swift. A reliable reproduction, a clearer label, or a screenshot showing a clipped control makes a useful first contribution.

[Report a bug](https://github.com/New-Retr0/BloomBar/issues/new/choose) · [Discuss a feature](https://github.com/New-Retr0/BloomBar/issues) · [AI-assisted work](docs/AI-CONTRIBUTIONS.md) · [Report a security issue privately](SECURITY.md)

## Choose one change

Search existing issues and pull requests first. For a small fix, go straight to a branch. For a new service, permission, dependency or change to provider behavior, start an issue. Tell us what a provider owner needs to do, what gets in the way and how you’d know the change works.

For example, “When a download finishes, I want the model to appear under On this Mac without reopening the menu” gives reviewers a behavior to test.

## Try the app with sample data

Use an Apple silicon Mac with the macOS 26 SDK or newer. Fork the repository on GitHub, then run the commands below with your own username.

```sh
git clone https://github.com/YOUR-USERNAME/BloomBar.git
cd BloomBar
git remote add upstream https://github.com/New-Retr0/BloomBar.git
git switch -c fix/model-refresh
cp -n config/provider.example.toml config/provider.toml
./build-menu-bar.sh
"build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar" --demo serving
```

Demo mode runs with fixtures. It needs no provider account, model weights or wallet key. Try `--demo stopped`, `--demo starting` and `--demo error` for other states. Quit the demo before starting the scripted tour. Avoid `--install` and the login scripts while testing a patch.

## Find the right place

| Change | Start here | What to preserve |
| --- | --- | --- |
| Provider state or earnings | [DarkbloomKit](Sources/DarkbloomKit) | One interpretation across the menu and window. Unknown values stay distinct from zero. |
| Menu, windows or settings | [DarkbloomControl](Sources/DarkbloomControl) | Keyboard access, stable layout, Braille progress indicators and native appearance. |
| GPU or holiday effects | [Design system](Sources/DarkbloomControl/DesignSystem) | Respect Reduce Motion and stop rendering when hidden or disabled. |
| Provider commands | [Controller](bin/darkbloom-provider) | Preserve admission checks and active requests. Test with fake commands and temporary files. |

Read the [architecture notes](docs/ARCHITECTURE.md) for the paths between these layers. Keep reusable decisions out of views. Check the second caller when changing shared code.

## Show what you checked

For documentation, preview the Markdown, open changed links and run `git diff --check`. For a fix, add a test that catches the original failure and a case that should keep working.

```sh
swift test
./build-menu-bar.sh
DBLOOM_SKIP_GUI=1 ./scripts/test-contracts.sh
./scripts/test-memory-start.sh
git diff --check
```

For interface changes, also run the tour in a graphical session. It briefly brings windows to the front.

```sh
"build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar" --demo serving --exercise
```

Check both appearances and the smallest window. Try keyboard focus, long values and a refresh while a row is selected. Include a cropped demo capture for visible changes. For hardware behavior, give the chip, memory, macOS version and what you observed. Say which checks used fixtures and which used a real Mac.

## Send a pull request

1. Review `git diff --staged` for unrelated edits and private data. Remove account details, paths, provider IDs, tokens and real wallet values from examples and screenshots.
2. Push your branch to your fork and open a PR against `New-Retr0/BloomBar:main`. Use a short title such as `fix(models): refresh local files after download`.
3. Describe the old behavior, the result and any remaining gaps. Use `Refs #123` for related reports so a maintainer can follow up when a build ships. Open a draft if you still need help verifying something.

Reviewers may ask for smaller changes or more evidence. The maintainer handles merges, version changes, signing and publication. Contributions to BloomBar are accepted under [MIT](LICENSE). Submit only work you have rights to share. Third-party marks retain their own terms.

Thanks to [Vorssaint](https://github.com/vorssaint/vorssaint-utils/blob/main/CONTRIBUTING.md) for inspiring the review process.
