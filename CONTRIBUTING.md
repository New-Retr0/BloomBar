# Contributing to BloomBar

[Report a bug](https://github.com/New-Retr0/BloomBar/issues/new/choose) · [Suggest a feature](https://github.com/New-Retr0/BloomBar/issues/new/choose) · [Report a security issue privately](SECURITY.md)

If something goes wrong, tell us what you clicked, what you expected and what happened instead. For example, if a model only appears after you reopen the menu, include the model name and how long you waited after the download finished.

Search [issues](https://github.com/New-Retr0/BloomBar/issues) and [pull requests](https://github.com/New-Retr0/BloomBar/pulls) for related work. Small fixes can go straight to a pull request. Please open an issue first if you want to add a dependency, service or permission, or change how BloomBar controls the provider.

## Running a local build

You’ll need an Apple silicon Mac and the macOS 26 SDK or newer. Fork BloomBar on GitHub and replace `YOUR-USERNAME` with your GitHub username.

```sh
git clone https://github.com/YOUR-USERNAME/BloomBar.git
cd BloomBar
git remote add upstream https://github.com/New-Retr0/BloomBar.git
git switch -c fix/model-refresh
cp -n config/provider.example.toml config/provider.toml
./build-menu-bar.sh
"build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar" --demo serving
```

The last command runs BloomBar with test fixtures. You can try the app without a Darkbloom account, model files or a wallet key. Replace `serving` with `stopped`, `starting` or `error` to see those states. Skip the login scripts and the `--install` option so your installed copy stays in place.

## Where to make a change

| Area | Code | Things to check |
| --- | --- | --- |
| Provider status and earnings | [DarkbloomKit](Sources/DarkbloomKit) | The menu and window agree. Missing prices stay distinct from zero. |
| Menu, windows and settings | [DarkbloomControl](Sources/DarkbloomControl) | Keyboard navigation works and rows stay in place as Braille indicators appear. |
| GPU and holiday animations | [Design system](Sources/DarkbloomControl/DesignSystem) | Animations respect Reduce Motion and stop when hidden or disabled. |
| Provider commands | [Controller](bin/darkbloom-provider) | Memory checks still run and active requests can finish. Use temporary files and stand-in commands for tests. |

The [architecture notes](docs/ARCHITECTURE.md) explain how the app shares provider state between views. If you used an assistant, please read the [guidelines for AI-assisted contributions](docs/AI-CONTRIBUTIONS.md).

## Testing your change

For documentation, preview the Markdown, check the links and run `git diff --check`. For a bug fix, include a test that fails before the fix and a case that already worked.

```sh
swift test
./build-menu-bar.sh
DBLOOM_SKIP_GUI=1 ./scripts/test-contracts.sh
./scripts/test-memory-start.sh
git diff --check
```

For interface changes, quit the test app and run the tour from a graphical session. It briefly brings windows to the front.

```sh
"build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar" --demo serving --exercise
```

Try light and dark mode, the smallest window size, keyboard navigation and long values. Refresh the list with a row selected. Include a screenshot from the test build if the change is visible.

## Opening a pull request

Review `git diff --staged` and any attachments for unrelated changes, personal paths, account details, provider IDs, keys and wallet balances. Push your branch to your fork and open a pull request against `New-Retr0/BloomBar:main`.

A title like “Refresh the model list after a download” tells reviewers what to try. Describe what changed, how you tested it and what you haven’t checked. Distinguish tests with fixtures from observations on a live provider. For hardware issues, include the Mac’s chip, memory and macOS version.

Link related reports with `Refs #123` so the maintainer can follow up when a build ships. Draft pull requests are welcome if you need help testing. The maintainer handles merges, version numbers, signing and releases.

Only submit work you have the right to share under the [MIT license](LICENSE). Third-party marks retain their own terms.

Thanks to [Vorssaint](https://github.com/vorssaint/vorssaint-utils/blob/main/CONTRIBUTING.md) for the contribution guide that inspired ours.
