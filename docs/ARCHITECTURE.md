# How BloomBar works

The [Mac app](../Sources/DarkbloomControl) presents the menu and window. [DarkbloomKit](../Sources/DarkbloomKit) handles provider commands, status and earnings calculations. Both interfaces use the same stores, so a change in provider status reaches both through the same code.

## Reading provider status

[AppModel](../Sources/DarkbloomControl/State/AppModel.swift) connects the stores to a [ProviderService](../Sources/DarkbloomKit/Provider). The running app uses `WrapperProviderService` to call [bin/darkbloom-provider](../bin/darkbloom-provider). Tests, snapshots and the scripted tour use `FixtureProviderService` to return predictable responses.

`ProviderStore` polls every 10 seconds while the menu or window is visible and every 20 seconds otherwise. If the last read is still running, the store skips the next poll. After three consecutive failures, `ProviderHealth.evaluate` reports “Can't read provider” so an earlier “Serving” result won’t linger.

At launch, BloomBar installs the menu item first and loads metrics on a background queue. A click during startup opens the menu when loading finishes. Opening another view within two seconds of a successful read reuses that result. Waking the Mac invalidates an unfinished read and requests fresh status. When connectivity returns, BloomBar retries failed catalog and pricing requests if automatic checks are enabled.

Each poll reads the live counters and provider state. The app reuses the most recent capacity log entry for up to a minute and reads the log again after a successful provider change. If a command finishes while a poll is running, the store discards that poll’s result. Downloads and account linking use a separate process runner so cancellation leaves status reads alone.

The health check considers setup, reachability and the current operation when choosing the title, detail, color and suggested action. For example, a missing provider installation changes which action the user can take.

## Running commands

The wrapper service passes arguments directly to `ProcessRunner`. It checks model IDs against the signed catalog before passing them to the controller. `OperationCenter` allows one operation at a time and distinguishes cancellation from failure.

`ProcessRunner` uses `posix_spawn` with `POSIX_SPAWN_SETPGROUP` so a timeout can signal the wrapper and its children together. The runner resets inherited signal dispositions. On cancellation it gives the group time to exit before sending `SIGKILL`. Tests check that grandchildren exit and the result records `wasCancelled`.

Keep `POSIX_SPAWN_CLOEXEC_DEFAULT` on spawned processes and `O_CLOEXEC` on the single-instance lock. A child that inherits the lock can keep it alive after BloomBar quits. That once prevented users from reopening BloomBar during a long download.

## Models and maintenance

[ModelsStore](../Sources/DarkbloomControl/State/ModelsStore.swift) combines the signed catalog, local files and loaded models. After each provider poll, BloomBar checks whether the catalog is at least 15 minutes old. While Models is visible, the catalog is eligible for refresh after one minute. Automatic checks skip busy periods and wait at least a minute between attempts. If a request fails, the app keeps the last catalog visible and retries on the next eligible check.

The app passes the selected catalog ID to `select-model`. The controller checks the current signed catalog and local inventory before it stops the provider. It changes the model arrays in the selected backend configuration, preserving the schedule. A second model needs a combined capacity check. Legacy profile names remain available for older CLI clients.

The provider can report zero progress while files are arriving. BloomBar measures bytes in the model’s cache folder and uses a 30-second window to estimate speed and time remaining.

`MaintenanceStore` handles provider updates, memory checks, tuning, trust reports and the optional MLX.fast benchmark. The provider’s status poll supplies the current App Attest result.

## Request earnings

[EarningsLedger](../Sources/DarkbloomKit/Earnings/EarningsLedger.swift) records changes in token counters. It applies current public prices when the app reads the ledger, so a late price can fill in an earlier estimate. Missing prices yield `nil`. If a provider restart resets a counter, the ledger starts a new segment.

A poll after sleep can include hours of activity. The token changes still count toward totals, but the ledger excludes gaps longer than two minutes from hourly rates. [UsageTracker](../Sources/DarkbloomKit/Earnings/UsageTracker.swift) assigns ordinary intervals to the previous poll’s state and skips long gaps when calculating tracked time and revenue per hour.

### Estimator

The controller’s `network` command returns prices and `model_earnings` in one response. `PeerEarnings` reads the latter separately from the `models` price rows. The public feed can encode prices as dollar strings and earnings as micro-USD strings. Keep tests for both units.

`Projector` scales the comparison using the assumed hours for other providers. `commonBaseline()` looks for a repeated nonzero median across chips and models. It ignores cells without samples and very small values that could coincide by chance.

When daily history is enabled, [EarningsStore](../Sources/DarkbloomControl/State/EarningsStore.swift) saves local usage for 90 days and up to 120 daily public network snapshots. Turning the setting off stops writes. Deleting history removes both files and resets the in-memory comparisons.

### Wallet

[WalletStore](../Sources/DarkbloomControl/State/WalletStore.swift) tries to restore the key from Keychain once per session. Subsequent balance checks reuse the key in memory. For a new connection, `WalletKeychain` saves the key as a local generic password after the first successful balance check. Fixture builds run without a credential store. Wallet balances stay out of `MetricsStore`.

## Menu bar and window

The popover measures 360 × 384 points. `AppModel.popoverPage` tracks navigation because the app reuses the hosting controller. `DetailPage` and `InlinePageHost` keep confirmations and progress at the bottom of the scroll area. Status icons and Braille indicators share a fixed frame, and refresh controls reserve space for their labels.

Setup, Maintenance and Settings use the window for longer operations, file pickers and account linking. The window floats while the user needs a one-time code in the browser. The popover activates the app when it opens and monitors outside clicks so it can dismiss reliably.

The menu bar icon draws its colored badge using the current appearance. Keep it static. Resetting the image from an `effectiveAppearance` observer can trigger a redraw loop that occupies a CPU core.

### GPU sampling and animation

`Telemetry` reads IOKit counters about once a second while the GPU ring is visible or the user has selected GPU utilization in the menu bar. The menu bar reading can stay active while the hidden ring stops drawing. Sampling stops when the displays sleep or neither view needs the value. In Low Power Mode or under serious thermal pressure, the interval increases to three seconds.

[AdaptiveMetalView](../Sources/DarkbloomControl/DesignSystem/AdaptiveMetalView.swift) follows the display refresh rate up to 120 Hz. During inference, holiday effects target at most 60 frames per second. The GPU ring keeps its usual target and pauses between changes. The app uses a SwiftUI fallback if it can’t create the Metal pipeline.

[HolidayEffect](../Sources/DarkbloomControl/DesignSystem/HolidayEffect.swift) uses Gregorian dates in the Mac’s local time zone. The overlay listens for calendar, clock, time zone and wake notifications. It creates no Metal surface between seasons. The saved switch retains its original key so existing choices survive upgrades. Only a visible surface can claim the New Year’s burst, and its day is saved across launches.

To measure presented Metal frames during October or December, run a distribution build from Terminal with Holiday animations enabled. Use the same screen and window size for both runs.

```sh
app="build/BloomBar for Darkbloom.app/Contents/MacOS/BloomBar"
BLOOMBAR_FRAME_STATS=1 "$app" --demo ready
BLOOMBAR_FRAME_STATS=1 "$app" --demo serving
```

The log includes the target, presented frames per second, longest interval, dropped frames and skipped ticks. Demo runs exercise the rendering policy without generating inference traffic. For a live measurement, launch the app with the same environment variable and omit the demo argument while the provider serves requests.

## Testing without a provider

See the [build and test commands](../CONTRIBUTING.md#testing-your-change) for the full sequence.

- `swift test` covers calculations and parsing, including [recorded public responses](../Tests/DarkbloomKitTests/Fixtures).
- `--demo serving --exercise` runs the interface tour and checks the state after each step.
- `--snapshot <directory>` renders light and dark appearances for visual review.
- [test-contracts.sh](../scripts/test-contracts.sh) checks the separation between the UI and core library, status icon behavior, pricing units, cancellation, bundle signature and deployment target.


### Release checks

The Apple silicon workflow builds with `--distribution`. It compares cached and uncached work on the same runner with `scripts/test-performance.sh`, mounts a temporary disk image with `scripts/verify-dmg.zsh --smoke` and checks light and dark layouts with `scripts/test-visual.zsh`. The smoke image uses a local signature. See [BloomBar updates](UPDATES.md) for release signing and updater checks.
