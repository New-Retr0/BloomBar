import Foundation
import DarkbloomKit

/// How this process was started. `--demo` and `--snapshot` never touch the real
/// provider, support directory, preferences or single-instance lock.
struct LaunchOptions {
    enum Mode { case normal, demo(DemoScenario), snapshot(URL), probeDownload(String), runDownload(String), probeMemory }
    var mode: Mode = .normal
    /// Demo only: drive the real shell through a scripted tour, assert, and exit.
    var exercise = false
    /// `--run-download` only: skip the CDN stage and use the provider's own downloader alone.
    var noFast = false

    init(arguments: [String] = CommandLine.arguments) {
        var i = 1
        while i < arguments.count {
            switch arguments[i] {
            case "--demo":
                let name = i + 1 < arguments.count ? arguments[i + 1] : "serving"
                mode = .demo(DemoScenario(rawValue: name) ?? .serving)
                i += 1
            case "--exercise": exercise = true
            case "--probe-download":
                mode = .probeDownload(i + 1 < arguments.count ? arguments[i + 1] : "")
                i += 1
            case "--run-download":
                // A REAL download of a catalog model, run headless (no menu-bar UI, no single-instance lock) so it can
                // be tested without restarting the live app. Never used by tests or the contract script.
                mode = .runDownload(i + 1 < arguments.count ? arguments[i + 1] : "")
                i += 1
            case "--probe-memory": mode = .probeMemory      // read-only: prints the biggest memory holders, then exits
            case "--no-fast": noFast = true
            case "--snapshot":
                let path = i + 1 < arguments.count ? arguments[i + 1] : NSTemporaryDirectory() + "darkbloom-snapshots"
                mode = .snapshot(URL(fileURLWithPath: path, isDirectory: true))
                i += 1
            default: break
            }
            i += 1
        }
    }
}

/// Every state the UI must handle, reproducible with no hardware.
enum DemoScenario: String, CaseIterable {
    case stopped, starting, ready, serving, partial, trust, stale, error, twoModels
    case setup, vendorMissing = "vendor-missing", agentsMissing = "agents-missing", setupFlow = "setup-flow", linkAccount = "link-account", setupReady = "setup-ready", estimatorEmpty = "estimator-empty", unreachable, update
    case confirmStop = "confirm-stop", download, capacityShort = "capacity-short"

    var fixture: FixtureScenario {
        switch self {
        case .setup, .vendorMissing, .agentsMissing, .setupFlow, .linkAccount, .setupReady, .estimatorEmpty, .update: return .stopped
        case .unreachable, .confirmStop, .download: return .ready
        case .capacityShort: return .stopped
        default: return FixtureScenario(rawValue: rawValue) ?? .serving
        }
    }
}
