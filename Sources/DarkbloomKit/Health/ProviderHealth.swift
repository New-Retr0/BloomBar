import Foundation

/// Semantic colour intent. The UI maps these to system colours so light mode,
/// dark mode and increased-contrast all work without hardcoded values.
public enum Tone: Equatable, Sendable { case neutral, positive, info, caution, critical }

/// One honest answer to "is my provider OK?", derived in exactly one place from
/// the status snapshot, the controller's reachability and any running operation.
public struct ProviderHealth: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case setupRequired   // controller / vendor install not found
        case unreachable     // controller found but status could not be read
        case stopped
        case offHours        // between scheduled windows: unloaded and disconnected on purpose
        case working         // an app operation is in flight
        case starting        // provider running, models still loading
        case ready           // warm, trusted, waiting for routed requests
        case serving         // actively handling a routed request
        case degraded        // serving, but a secondary model was not admitted
        case attention       // needs the owner (stale state, trust, capacity)
        case error
    }

    public var kind: Kind
    public var title: String
    public var detail: String
    public var tone: Tone
    /// A short imperative the owner can act on, when there is one.
    public var suggestion: String?

    public var isOnline: Bool { [.ready, .serving, .degraded].contains(kind) }
    public var needsAttention: Bool { [.attention, .error, .unreachable, .setupRequired].contains(kind) }

    /// Spoken/tooltip description for the menu-bar item.
    public var accessibilitySummary: String { "Darkbloom: \(title). \(detail)" }
}

public enum ControllerReachability: Equatable, Sendable {
    case missing                // no controller script found
    case unknown                // no status read yet
    case ok
    case failing(String)        // last status read failed
}

/// Something that must be fixed before Start can possibly work.
public struct SetupIssue: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var suggestion: String
    public init(id: String, title: String, detail: String, suggestion: String) {
        self.id = id; self.title = title; self.detail = detail; self.suggestion = suggestion
    }
}

public extension ProviderHealth {
    /// How long after a scheduled window opens an unloaded model is read as "loading" rather than a fault.
    static let openingGrace: TimeInterval = 10 * 60

    static func evaluate(snapshot: ProviderSnapshot,
                         reachability: ControllerReachability,
                         operation: OperationProgress = OperationProgress(),
                         setup: [SetupIssue] = [],
                         now: Date = Date(), calendar: Calendar = .current) -> ProviderHealth {
        if case .missing = reachability {
            return ProviderHealth(kind: .setupRequired, title: "Setup needed",
                                  detail: "The Darkbloom controller wasn't found.", tone: .caution,
                                  suggestion: "Set the control folder in Settings, or reinstall the control workspace.")
        }
        if operation.isActive {
            return ProviderHealth(kind: .working, title: operation.title,
                                  detail: operation.detail, tone: .info, suggestion: nil)
        }
        // A run of failed reads means the snapshot is history, not truth — never keep
        // reporting "Serving" off a state we can no longer refresh.
        if case .failing(let message) = reachability {
            let last = snapshot.running ? " Last known: \(snapshot.inferenceActive ? "serving" : "online")." : ""
            return ProviderHealth(kind: .unreachable, title: "Can't read provider",
                                  detail: message + last, tone: .critical, suggestion: "Open Maintenance for details.")
        }
        if !snapshot.running, let issue = setup.first {
            // Header names the problem; the card beneath carries the specifics and the fix.
            return ProviderHealth(kind: .setupRequired, title: "Setup needed", detail: issue.title,
                                  tone: .caution, suggestion: "\(issue.detail) \(issue.suggestion)")
        }
        guard snapshot.running else {
            let queued = snapshot.configuredCount > 0
                ? "\(modelName(snapshot.primaryModelID)) selected"
                : "Start the provider to begin serving."
            return ProviderHealth(kind: .stopped, title: "Stopped", detail: queued, tone: .neutral, suggestion: nil)
        }

        // Between scheduled windows the provider has drained, disconnected and unloaded on purpose. Its state report then reads
        // as "no model loaded", which is not a fault, so say what is actually happening instead.
        if snapshot.isInScheduledOffHours(at: now, calendar: calendar) {
            let next = snapshot.schedule.running?.nextTransition(after: now, calendar: calendar)
            let opens = next.map { "Opens \(ScheduleText.when($0.at, now: now, calendar: calendar))." } ?? ""
            return ProviderHealth(kind: .offHours, title: "Off-hours",
                                  detail: "\(opens) Model unloaded.".trimmingCharacters(in: .whitespaces),
                                  tone: .neutral, suggestion: nil)
        }

        // A window that has just opened: the provider starts loading only now, long after its own process started, so its state report
        // says "remaining models not loaded" for the first minutes. That is loading, not a fault.
        if snapshot.isInScheduledWindow(at: now, calendar: calendar), snapshot.warmCount == 0, snapshot.phase != "error",
           snapshot.schedule.running?.openedWithin(ProviderHealth.openingGrace, of: now, calendar: calendar) == true {
            return ProviderHealth(kind: .starting, title: "Loading model", detail: "Loading \(modelName(snapshot.primaryModelID))…",
                                  tone: .info, suggestion: nil)
        }

        let warm = "\(snapshot.warmCount)/\(max(snapshot.configuredCount, 1)) warm"
        switch snapshot.phase {
        case "error":
            return ProviderHealth(kind: .error, title: "Model failed to load",
                                  detail: snapshot.lastModelLoadError ?? snapshot.stateMessage,
                                  tone: .critical, suggestion: "Run a capacity check before retrying.")
        case "stale":
            return ProviderHealth(kind: .attention, title: "Report delayed",
                                  detail: "The provider hasn't reported in recently.", tone: .caution,
                                  suggestion: "Wait before restarting.")
        case "trust" where snapshot.ageSeconds < 180:
            // A fresh start loads the model before the network has finished authorizing it.
            return ProviderHealth(kind: .starting, title: "Connecting", detail: "Waiting for network approval.",
                                  tone: .info, suggestion: nil)
        case "trust":
            return ProviderHealth(kind: .attention, title: "Trust offline",
                                  detail: "The coordinator has not verified this Mac.",
                                  tone: .caution, suggestion: "Keep the model loaded and refresh trust.")
        case "loading":
            if snapshot.ageSeconds >= 600 {
                return ProviderHealth(kind: .attention, title: "Slow to start",
                                      detail: "No model has warmed after 10 minutes (\(warm)).", tone: .caution,
                                      suggestion: "Consider restarting.")
            }
            return ProviderHealth(kind: .starting, title: "Loading model",
                                  detail: snapshot.warmCount == 0 ? "Loading \(modelName(snapshot.primaryModelID))…" : warm,
                                  tone: .info, suggestion: nil)
        case "partial":
            if snapshot.warmCount > 0 && snapshot.trustStatus == "online" {
                return ProviderHealth(kind: .degraded, title: snapshot.inferenceActive ? "Serving (partial)" : "Online (partial)",
                                      detail: "\(warm). Another model wasn't admitted.", tone: .caution, suggestion: nil)
            }
            return ProviderHealth(kind: .attention, title: "Models not loaded",
                                  detail: snapshot.actionMessage.isEmpty ? warm : snapshot.actionMessage,
                                  tone: .caution, suggestion: "Check capacity & readiness.")
        default:
            break
        }

        if snapshot.readyToServe {
            if snapshot.actionNeeded {
                return ProviderHealth(kind: .attention, title: "Needs attention",
                                      detail: snapshot.actionMessage, tone: .caution, suggestion: nil)
            }
            if snapshot.inferenceActive {
                return ProviderHealth(kind: .serving, title: "Serving",
                                      detail: "\(modelName(snapshot.displayModel)) · Active",
                                      tone: .positive, suggestion: nil)
            }
            return ProviderHealth(kind: .ready, title: "Ready",
                                  detail: "\(modelName(snapshot.displayModel)) · Listening",
                                  tone: .positive, suggestion: nil)
        }
        return ProviderHealth(kind: .starting, title: "Preparing", detail: warm, tone: .info, suggestion: nil)
    }

    private static func modelName(_ id: String?) -> String {
        guard let id else { return "Model" }
        return ModelKey.key(forModelID: id)?.displayName ?? ModelCatalogEntry.friendlyName(for: id)
    }
}

/// The owner-facing readiness checklist: the same four local facts the
/// operations runbook calls "genuinely ready".
public struct ReadinessGate: Identifiable, Equatable, Sendable {
    /// `pending` is work in progress (a provider that just started and is still loading): not a problem, so it never
    /// wears the warning colour. `warn` is reserved for something that needs a look.
    public enum State: Sendable { case pass, pending, warn, fail, unknown }
    public var id: String
    public var title: String
    public var state: State
    public var detail: String

    public static func gates(for snapshot: ProviderSnapshot, now: Date = Date(), calendar: Calendar = .current) -> [ReadinessGate] {
        // Off-hours is a choice, not a failure: nothing here should read as broken while the provider waits for its next window.
        if snapshot.isInScheduledOffHours(at: now, calendar: calendar) {
            return [
                ReadinessGate(id: "job", title: "Provider process", state: .pass, detail: "Running (PID \(snapshot.pid.map(String.init) ?? "?"))"),
                ReadinessGate(id: "state", title: "State report", state: .unknown, detail: "Paused between windows"),
                ReadinessGate(id: "models", title: "Models loaded", state: .unknown, detail: "Unloaded until the next window"),
                ReadinessGate(id: "trust", title: "Coordinator trust", state: .unknown, detail: "Disconnected until the next window"),
            ]
        }
        let configured = max(snapshot.configuredCount, 1)
        // The controller reports phase "loading" while a freshly started provider warms its model and reports in.
        let loading = snapshot.running && snapshot.phase == "loading"
        let reported = snapshot.state.fresh && snapshot.state.pidMatches
        return [
            ReadinessGate(id: "job", title: "Provider process",
                          state: snapshot.running ? .pass : .fail,
                          detail: snapshot.running ? "Running (PID \(snapshot.pid.map(String.init) ?? "?"))" : "Not running"),
            ReadinessGate(id: "state", title: "State report",
                          state: !snapshot.running ? .unknown : (reported ? .pass : (!snapshot.state.pidMatches ? .pending : .warn)),
                          detail: !snapshot.running ? "—" : (reported
                              ? "Updated \(snapshot.stateAgeSeconds)s ago" : "Waiting for the current process to report")),
            ReadinessGate(id: "models", title: "Models loaded",
                          state: !snapshot.running ? .unknown
                              : (snapshot.configuredModelsWarm ? .pass : (loading ? .pending : (snapshot.warmCount > 0 ? .warn : .fail))),
                          detail: "\(snapshot.warmCount) of \(configured) loaded"),
            ReadinessGate(id: "trust", title: "Coordinator trust",
                          state: !snapshot.running ? .unknown : (snapshot.trustStatus == "online" ? .pass : (loading ? .pending : .warn)),
                          detail: snapshot.trustStatus.map { $0.replacingOccurrences(of: "_", with: " ").capitalized } ?? "Not reported"),
        ]
    }
}
