![BloomBar for macOS. The menu bar shows provider status, requests, GPU usage and a wallet balance.](docs/images/bloombar.jpg)

<p align="center">
  <a href="https://github.com/New-Retr0/BloomBar/releases/latest">Download for Mac</a> &nbsp; · &nbsp;
  <a href="#install-bloombar">Installation</a> &nbsp; · &nbsp;
  <a href="#settings">Settings</a> &nbsp; · &nbsp;
  <a href="#schedule">Schedule</a> &nbsp; · &nbsp;
  <a href="#earnings-and-wallet">Earnings</a> &nbsp; · &nbsp;
  <a href="#build-from-source">Build from source</a> &nbsp; · &nbsp;
  <a href="CONTRIBUTING.md">Contribute</a> &nbsp; · &nbsp;
  <a href="https://x.com/darkbloomai">Darkbloom on X</a>
</p>

BloomBar puts your [Darkbloom](https://www.darkbloom.dev) provider in the Mac menu bar. Click the flower to see which model is loaded, how many requests are running and your estimated request earnings over the past day. You can also choose a model and set the hours when your Mac is available to the network.

BloomBar is an open-source community project independent of Eigen Labs.

## Install BloomBar

[Download BloomBar 1.0 for Apple silicon](https://github.com/New-Retr0/BloomBar/releases/download/v1.0/BloomBar-1.0-arm64.dmg) · [Release notes and checksum](https://github.com/New-Retr0/BloomBar/releases/tag/v1.0)

BloomBar runs on Apple silicon Macs with macOS 13 or later. The app and disk image are signed with Developer ID and notarized by Apple.

1. Open the disk image, drag **BloomBar for Darkbloom** into **Applications**, then eject the disk image.
2. Open BloomBar from Applications. A flower will appear in the menu bar.
3. If you haven’t installed the [Darkbloom provider](https://www.darkbloom.dev) yet, check its system requirements and install it separately.
4. Click the flower and choose **Open BloomBar → Overview**. From there you can link your account and check how much memory your model needs before you start serving requests.

If you’re switching from a source build, quit the old copy of BloomBar first. To keep your existing configuration, open **Settings → This Mac → Choose Folder** and select the folder containing `bin/darkbloom-provider`. Click **Quit to Apply** and reopen BloomBar from Applications.

## Settings

Click the BloomBar icon, choose **Open BloomBar**, then select **Settings** in the sidebar.

![Settings with the Darkbloom icon selected, the menu bar set to Icon only and the menu card set to Automatic](docs/images/settings.png)

### Menu bar

**Icon** lets you choose Bloom, Darkbloom or Bolt. The small badge on the icon shows the provider’s status.

**Menu bar display** controls what’s visible while the menu is closed. By default, you’ll see just the icon. You can add the past day’s estimated request earnings, your wallet balance or GPU utilization. The GPU reading covers all apps on your Mac. To show a balance, [connect your wallet](#earnings-and-wallet) first.

**Menu card** controls the figure next to **Wallet** when you click the icon. Both options cover the previous 24 hours. You can keep GPU usage in the menu bar and still see earnings when you open the menu.

| Request estimate | Tokens |
| :---: | :---: |
| <img src="docs/images/estimate.png" width="340" alt="Menu card showing $0.36 in estimated request earnings"> | <img src="docs/images/tokens.png" width="340" alt="Menu card showing 1.9 million output tokens"> |
| What your requests were worth at public rates | How many output tokens your Mac generated |

With **Automatic**, BloomBar shows the estimate whenever it can calculate one. If rates are missing, it shows tokens instead. An estimate of $0.00 still counts as an estimate.

### Appearance

**Holiday animations** follows your Mac’s local date. Turn it on once and leave it on. The menu bar icon stays still.

| Dates | In the menu and window |
| --- | --- |
| October 1–31 | A spider hangs from a cobweb above a glowing pumpkin. In the window, two little ghosts take turns floating up from the headstones. |
| December 1–31 | Snow falls along the edges. A snowman, candy canes and presents appear above the status in the sidebar. |
| January 1–3 | Gold sparks appear once a day in the first view you open. |
| All other dates | No decorations. |

The GPU ring smooths changes automatically. It shows new readings immediately when Reduce Motion or Low Power Mode is on, or when your Mac gets hot.

### General

| Setting | What it does |
| --- | --- |
| Open BloomBar when I log in | Restores the menu bar icon when you sign in. The provider starts separately. If a LaunchAgent already opens BloomBar, you’ll see a note here instead. |
| Alert me to provider issues | Sends a notification if the provider stops, needs attention or runs into trouble as scheduled hours begin. |
| Refresh public rates automatically | Checks rates at launch and when you reopen the menu or window if the last update was over an hour ago. You can also refresh them in **Earnings**. |
| Download model files in parallel | Downloads several files at once. The provider verifies the files afterward. Turn this off to use the provider’s own downloader. |
| Keep daily totals for 90 days | Saves 90 days of your Mac’s hours online and estimated earnings. For comparisons, BloomBar also keeps up to 120 daily snapshots of public network activity. Turning this off stops new saves. |
| Delete saved history… | Erases the daily totals and saved network comparisons after you confirm. Leave daily totals on to start a fresh history. |

### This Mac

If BloomBar can’t find your provider, check **Darkbloom install** for the app location and **Provider config** for the configuration file it’s using. **App data** shows where BloomBar saves local metrics. **Choose Folder…** changes the control folder the next time you open BloomBar.

Under **Privacy**, you can review what BloomBar keeps on your Mac. **About** shows the installed version and links to GitHub and Darkbloom on X.

## Models

![BloomBar’s Models window shows which models are downloaded and which fit in memory.](docs/images/models.jpg)

A downloaded model is available on disk. It can still need more memory than your Mac has free. **Models** shows which model is serving requests, which others are on disk and which you can download. Hover over a model to see the memory estimate. The switch confirmation estimates the combined load if you keep your primary model. The provider makes the final memory check after unloading the old model.

BloomBar checks the catalog at launch and about every 15 minutes while the app is running. While you’re browsing **Models**, BloomBar checks for changes about once a minute. If Darkbloom is unavailable, you’ll see the last saved list until the next successful check. Click **Refresh** to check immediately.

Choose **Download** to save a model. BloomBar checks the files on disk as soon as the download finishes. When it appears under **On this Mac**, choose **Make primary…** to switch. BloomBar verifies the selection against Darkbloom’s signed catalog and your local files, then checks memory with the previous model unloaded. If the new model can’t start, BloomBar attempts to restore the previous configuration and tells you whether the provider is ready again. The menu beside **Make primary…** lets you try a second model.

With parallel downloads enabled, BloomBar checks saved partial files before resuming and checks available space for the remaining data. If verification fails, refresh **Models** before trying again.

Expand **Unavailable on this Mac** to see models that need more memory or a different chip. The catalog minimum is a starting point. The provider checks whether the selected models can actually load together.

## Schedule

To serve overnight, turn on **Use schedule**, select the days each window starts and set the hours. In the example below, Friday’s window ends at 7 AM on Saturday. BloomBar uses your Mac’s local time. Matching start and end times cover a full day.

<img src="docs/images/schedule.png" width="740" alt="Weekday schedule from 9 PM to 7 AM the following day, with sleep prevention enabled">

Click **Save schedule**. If the provider is already running, you can restart it now or wait until its next start for the new hours to apply. At the end of each window, the provider finishes requests it has already accepted.

**Prevent sleep during scheduled hours** keeps an awake Mac from going to sleep while it’s idle. Your Mac needs to be awake when the window begins. On a MacBook, leave the lid open.

## Earnings and wallet

<img src="docs/images/earnings.png" width="360" alt="Earnings showing the wallet balance, withdrawable amount, recent requests and hourly estimates">

The **24h request estimate** uses public rates and the prompt, cached and output tokens your Mac processed over the past 24 hours. It excludes the base reward. A small amount can round to $0.00 even when your Mac has served requests. Hover over the amount to see the full figure. A dash means the figure is unavailable.

The **Estimator** helps you compare models on your chip. Its projections can include historical rewards for keeping a Mac available to the network. Actual payouts may differ.

To see your **Wallet** balance, open **Earnings** and connect a dedicated [inference key](https://console.darkbloom.dev/api-console#api-keys) for your Darkbloom account. This is optional. BloomBar stores the key in your Mac’s Keychain and uses it only to read your balance. Keep it private because anyone with the key can incur charges.

**Disconnect → Remove** deletes the key from your Mac. To revoke the key, remove it in the Darkbloom console as well.

**Balance** shows your account total. **Withdrawable** shows how much Darkbloom currently makes available for withdrawal. Both figures come from your account. BloomBar keeps local usage samples and errors for 24 hours.

## Trust and maintenance

If your Mac is online but hasn’t received requests, open **Trust** to check the connection to the coordinator, the App Attest result and whether the provider is eligible to receive requests. **Refresh trust** reads the latest local status. App Attest requires macOS 27 or later. An unknown result means the provider hasn’t reported one yet.

**Maintenance** lets you check for provider updates, review available memory and adjust how many requests can run at once. Leave the limit on **Automatic** to let the provider choose. Tuning takes the provider offline for about 5–10 minutes, so pick a time when you can pause serving.

## Build from source

Building BloomBar requires the macOS 26 SDK or newer. The `cp -n` command leaves an existing `provider.toml` in place.

```sh
git clone https://github.com/New-Retr0/BloomBar.git
cd BloomBar
./build-menu-bar.sh
cp -n config/provider.example.toml config/provider.toml
open "build/BloomBar for Darkbloom.app"
```

This build reads its controller and profiles from the checkout. If you want to move the app elsewhere, run `./build-menu-bar.sh --distribution` to include those files in the app. The build script uses an ad hoc signature.

## Contributing

Pull requests are welcome. See the [contribution guide](CONTRIBUTING.md), [architecture notes](docs/ARCHITECTURE.md) and [guidelines for AI-assisted contributions](docs/AI-CONTRIBUTIONS.md).

When you [report a bug](https://github.com/New-Retr0/BloomBar/issues/new/choose), include the steps to reproduce it. Leave out keys, logs, personal configuration and screenshots of your wallet. Please [report security issues privately](SECURITY.md).

## License

BloomBar’s code is available under the [MIT license](LICENSE). The Darkbloom name and logo belong to their respective owners. The logo appears alongside the Darkbloom link for attribution and is excluded from the MIT license. See [third-party notices](NOTICE.md).
