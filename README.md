![BloomBar for macOS. A live Darkbloom provider in the menu bar with requests, GPU usage and a wallet balance.](docs/images/bloombar.jpg)

<p align="center">
  <a href="#try-bloombar">Try the demo</a> &nbsp; · &nbsp;
  <a href="#connect-your-mac">Connect your Mac</a> &nbsp; · &nbsp;
  <a href="CONTRIBUTING.md">Contribute</a> &nbsp; · &nbsp;
  <a href="https://x.com/darkbloomai">Darkbloom on X</a>
</p>

**Is my Mac serving a request right now?** Click BloomBar in the menu bar to see the active model, requests, occupied slots and GPU usage. Open the window to choose a model, plan serving hours or check your wallet.

BloomBar is a community-built, open-source companion for [Darkbloom](https://www.darkbloom.dev). It’s an independent project, unaffiliated with Eigen Labs. The screenshots use simulated data.

## Try BloomBar

Build from source on an Apple silicon Mac with the macOS 26 SDK or newer. The app targets macOS 13 and later. The Darkbloom provider has its own system requirements.

```sh
git clone https://github.com/New-Retr0/BloomBar.git
cd BloomBar
./build-menu-bar.sh
"build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar" --demo serving
```

Click the flower in the menu bar. The demo uses sample data and temporary preferences, so you can explore without a provider, wallet key or model download. Quit the demo before opening your own provider.

## Connect your Mac

1. Install the official [Darkbloom provider](https://www.darkbloom.dev). BloomBar uses its signed executable.
2. From the checkout, create a local configuration and open the app. The copy command preserves an existing configuration.

   ```sh
   cp -n config/provider.example.toml config/provider.toml
   open "build/BloomBar for Darkbloom.app"
   ```

3. Choose **Open BloomBar → Overview**. Follow the setup prompts to link your account, download a model and check available memory. Review the selected model before starting. The example uses Gemma 4 26B with one resident model.
4. Keep the checkout in place. If you move the app, use **Settings → This Mac → Choose Folder** to select the folder containing `bin/darkbloom-provider`.

## Make the menu yours

| In Settings → Menu bar | What changes |
| --- | --- |
| **Menu bar display** | Keep the icon on its own or add your 24h request estimate, wallet balance or Mac-wide GPU use. |
| **Menu card** | Choose output tokens or estimated request earnings for the last 24 hours. Automatic shows tokens if pricing is incomplete. |

Hover over a rounded amount for more precision. A dash means unavailable. Under **Appearance**, turn on **Holiday animations** for Metal snow in the menu and window.

![BloomBar’s Models window separates local models, models available to run and download-only options.](docs/images/models.jpg)

**Models** groups files by what you can run on this Mac. The catalog refreshes at launch, after downloads and about every 15 minutes while visible. **Schedule** uses local time. Saved hours take effect on the next provider start.

## Follow the numbers

- **24h request estimate** applies public rates to observed output, prompt and cached tokens. It excludes the base reward. Small earnings can round to $0.00.
- **Estimator** compares models for your chip and can include historical availability rewards. Projections can differ from actual payouts.
- **Wallet** reads the account balance. In **Earnings**, connect a dedicated [inference key](https://console.darkbloom.dev/api-console#api-keys) for the same account. This optional key can authorize billable usage. BloomBar uses it only to read the balance, then saves it in your local Keychain. **Disconnect → Remove** deletes the local key. Revoke the key separately in the console.

BloomBar keeps local usage samples for 24 hours. Daily totals are optional and expire after 90 days. Keep keys, logs, personal configuration and real wallet screenshots out of public reports.

## Build with us

Found a bug? [Open an issue](https://github.com/New-Retr0/BloomBar/issues/new/choose) with a short reproduction. Pull requests are welcome. Start with the [contribution guide](CONTRIBUTING.md), [AI-assisted workflow](docs/AI-CONTRIBUTIONS.md) or [architecture notes](docs/ARCHITECTURE.md). Please [report vulnerabilities privately](SECURITY.md).

BloomBar code is available under the [MIT license](LICENSE). The Darkbloom name and official mark belong to their respective owners. The mark accompanying the Darkbloom link is for attribution and is excluded from the MIT license. See [third-party notices](NOTICE.md).
