# Architecture

## Data flow

```
 bin/darkbloom-provider  ──►  WrapperProviderService ─┐
 (lifecycle wrapper)           (ProcessRunner)        │   ProviderService (protocol)
                                                      ├─►  ProviderStore ──► ProviderHealth.evaluate ──► every surface
 FixtureProviderService  ─────────────────────────────┘        │
 (demo, snapshots, tests)                                      ├─► EarningsStore ──► EarningsLedger (+ MetricsStore)
                                                               ├─► ModelsStore
 public pricing feed (no credentials) ─► EarningsStore         └─► MaintenanceStore
```

Views observe `AppModel` and individual stores. Provider commands go through `ProviderService`.
`WalletStore` attempts one automatic restore from `WalletKeychain` and reuses the key in memory during the session. The actor saves a local generic password only after a successful balance read. Demo models have no credential store. Wallet amounts stay out of `MetricsStore`.
`Telemetry` reads optional IOKit counters once per second while a surface is visible. Only GPU views subscribe to those updates.
The Metal renderer stops between changes, with a native SwiftUI fallback when a pipeline is unavailable.

## Parts, and why they work the way they do

### ProviderService (the seam)
One protocol over everything the app needs from a provider. Today: a wrapper-backed implementation and a
deterministic fixture. A backend for the vendor's own local control API can be added
without touching a view. Calls are argument arrays — never a shell — and model IDs are checked against the signed
catalog before they reach a command line.

### ProcessRunner
`posix_spawn` with `POSIX_SPAWN_SETPGROUP`, so every child leads its own process group from its first instruction
and a timeout or cancel signals the *whole* group (the wrapper and anything it launched). Signal dispositions are
reset in the child (an inherited "ignore SIGTERM" would make it immune), and cancel escalates to SIGKILL after a
grace period. A cancelled run reports `wasCancelled`, a neutral outcome. Tests assert on the grandchild process
being gone, not just on elapsed time.

### ProviderHealth (one source of truth)
`evaluate(snapshot, reachability, operation, setup)` returns the kind, title, detail, tone and suggestion every
surface shows. Notable rules: a run of failed status reads becomes "Can't read provider" (never a stale
"Serving"); setup problems (no vendor install, no LaunchAgents) are detected up front, so Start isn't offered when
it can only fail.

### EarningsLedger
Stores **token deltas**, not dollars, and prices them at read time against the current public rates. A price that
arrives late therefore re-prices history with no repair pass. A counter that moves backwards (provider restart)
starts a new segment. Deltas dated by a long gap (relaunch, sleep) count toward totals but are excluded from rates,
so the first poll after a relaunch can't spike "$/hr". Unknown price ⇒ `nil`, never `0`.

### Stores
`ProviderStore` polls without overlap (a slow call is skipped, not queued), runs at 10s while a surface is open
and 20s otherwise, and needs three consecutive failures before declaring the provider unreadable.
`ModelsStore` merges the signed catalog with the local cache and what's warm. `MaintenanceStore` owns updates,
capacity, tuning, trust and the optional MLX.fast probe. `OperationCenter` runs one operation at a time and
records outcomes (success, error, neutral notice).

### Descriptors and long downloads
Spawned children get only stdin/stdout/stderr (`POSIX_SPAWN_CLOEXEC_DEFAULT`), and the single-instance lock is opened
`O_CLOEXEC`. Without both, every child inherited the lock file, and an `flock` lives as long as *any* process holds the
descriptor: a long model download kept the lock after the app quit, and the relaunched app silently refused to start.
Download progress is measured from the model's cache folder (bytes on disk, a 30 s sliding-window speed, an ETA) rather
than from the provider's own progress line, which sat at "0%" while gigabytes arrived.

### Status item and popover
The menu-bar image is drawn (a state badge needs colour, which template images can't have) and resolves its colours
at draw time, so light/dark/tinted bars follow automatically. It is never animated. Do **not** add an
`effectiveAppearance` observer that re-sets the image: it feeds the menu bar's own redraw loop and pins a CPU core.
The popover activates the app on show and keeps a global mouse-down monitor, because an accessory app's `.transient`
popover otherwise doesn't reliably dismiss.

## The Estimator
`PeerEarnings` parses the public `model_earnings` block (the wrapper's `network` command now keeps it instead of
discarding it, so there is no second download). It is parsed leniently — values are micro-USD decimal *strings* — and a
network snapshot's own `models` (price rows) must not shadow it. `Projector` is deliberately linear and takes the peers'
assumed hours as an explicit input. `commonBaseline()` flags an identical nonzero median repeated across several chips and
models (only cells with a real sample and a non-trivial amount, or tiny medians collide by chance). `UsageTracker` turns
status polls into daily aggregates: time is attributed to the *previous* poll's state, and a gap longer than two minutes
(app closed, Mac asleep) is never counted as up, so hours are never inflated; the dollars of such a catch-up are dropped
too, or revenue per hour would be. History is a visible setting, 90 days, deletable.

## Inline pages vs the control window
The popover stays at 360 × 384 points across home, operations, confirmations and all inline pages.
`DetailPage` and `InlinePageHost` pin progress and confirmation cards to the bottom of the scroll area so the first row stays put.
Status icons and Braille loaders share a fixed frame. Refresh controls keep their label size while loading.
Route state (`AppModel.popoverPage`) lives in the model, not the view, because the
popover's hosting controller is created once and would otherwise reopen on the last page. Setup, Maintenance and
Settings stay window-only: they run long operations, open file pickers, or show a one-time code that must stay visible
after the browser takes focus (an accessory app has no Dock icon or Cmd-Tab entry to get back with, so the window floats
while a code is showing).

## Verification without a provider
- `swift test` — pure-logic tests, including payloads captured from the live public feeds (the real feed sends
  prices as dollar *strings*, which a fixture-only suite would have missed).
- `--exercise` — a scripted tour of the real shell, asserting state at each step.
- `--snapshot` — renders every state in light and dark for visual review.
- `scripts/test-contracts.sh` — invariants: no hardcoded user paths, no animation on the status item, semantic
  colours only, only downloads cancellable, UI-free core, no micro-USD-as-USD pricing keys, bundle signature and
  deployment target.
