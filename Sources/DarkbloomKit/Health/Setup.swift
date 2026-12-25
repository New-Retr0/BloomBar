import Foundation

/// What can be established about this Mac's setup by looking at the filesystem —
/// no commands run, and no credential is ever opened (the account check is
/// "does the file exist", nothing more).
public struct SetupFacts: Equatable, Sendable {
    public var controllerFound: Bool
    public var vendorInstalled: Bool
    public var accountLinked: Bool
    /// Both the provider and watchdog LaunchAgents exist.
    public var serviceInstalled: Bool

    public init(controllerFound: Bool = true, vendorInstalled: Bool = true,
                accountLinked: Bool = true, serviceInstalled: Bool = true) {
        self.controllerFound = controllerFound
        self.vendorInstalled = vendorInstalled
        self.accountLinked = accountLinked
        self.serviceInstalled = serviceInstalled
    }

    public static func detect(paths: AppPaths, fileManager fm: FileManager = .default) -> SetupFacts {
        let agents = paths.home.appendingPathComponent("Library/LaunchAgents")
        let service = ["io.darkbloom.provider", "io.darkbloom.watchdog"].allSatisfy {
            fm.fileExists(atPath: agents.appendingPathComponent("\($0).plist").path)
        }
        return SetupFacts(
            controllerFound: paths.controller != nil,
            vendorInstalled: paths.vendorBinary != nil,
            // Existence only. The token file is never opened or read.
            accountLinked: fm.fileExists(atPath: paths.home.appendingPathComponent(".darkbloom/auth_token").path),
            serviceInstalled: service)
    }
}

/// How a first start should serve. The vendor's own default is network *plus* this Mac's
/// local API, so the choice is the owner's — it is shown and confirmed, never assumed.
public enum ServeMode: String, CaseIterable, Identifiable, Sendable {
    case networkOnly, networkAndLocal
    public var id: String { rawValue }
    public var flag: String { self == .networkOnly ? "--network" : "--local-endpoint" }
    public var title: String { self == .networkOnly ? "Darkbloom network only" : "Network and this Mac's local API" }
    public var summary: String {
        self == .networkOnly
            ? "Serves the Darkbloom network and nothing else. No local API is opened."
            : "Also opens a local, key-protected OpenAI-compatible API on this Mac. Darkbloom pauses while you use it."
    }
}

public struct SetupStep: Identifiable, Equatable, Sendable {
    public enum ID: String, Sendable { case installed, account, model, capacity, service }
    public enum State: Sendable { case done, current, pending }
    public var id: ID
    public var title: String
    public var detail: String
    public var state: State
}

/// The ordered checklist for taking a Mac from "nothing" to "serving". It only
/// *describes* progress; each action lives in the app and asks first.
public enum SetupChecklist {
    public static func steps(facts: SetupFacts, modelName: String, modelSize: String?, modelDownloaded: Bool,
                             capacityPassed: Bool?) -> [SetupStep] {
        // Once the provider service exists, the earlier steps are necessarily behind us.
        let past = facts.serviceInstalled
        let done: [SetupStep.ID: Bool] = [
            .installed: facts.vendorInstalled,
            .account: facts.accountLinked,
            .model: past || modelDownloaded,
            .capacity: past || capacityPassed == true,
            .service: facts.serviceInstalled,
        ]
        func detail(_ id: SetupStep.ID, _ isDone: Bool) -> String {
            switch id {
            case .installed: return isDone ? "Found on this Mac." : "The signed Darkbloom provider isn't installed."
            case .account: return isDone ? "This Mac is linked to a Darkbloom account." :
                "Sign in through your browser to receive earnings."
            case .model: return isDone ? "\(modelName) is downloaded." :
                "\(modelName) isn't downloaded yet\(modelSize.map { " (\($0))" } ?? ""). Downloading leaves the model inactive."
            case .capacity: return isDone ? "This Mac can cold-load the model." :
                (capacityPassed == false ? "The capacity check didn't pass. Review Maintenance." :
                 "A read-only check that this Mac has the memory to load the model.")
            case .service: return isDone ? "The provider service is installed." :
                "Installs the provider service and its crash-recovery watchdog, then starts serving."
            }
        }
        let order: [SetupStep.ID] = [.installed, .account, .model, .capacity, .service]
        let titles: [SetupStep.ID: String] = [.installed: "Darkbloom installed", .account: "Link your account",
                                              .model: "Download the model", .capacity: "Check capacity", .service: "Install and start"]
        var foundCurrent = false
        return order.map { id in
            let isDone = done[id] ?? false
            let state: SetupStep.State = isDone ? .done : (foundCurrent ? .pending : .current)
            if !isDone { foundCurrent = true }
            return SetupStep(id: id, title: titles[id] ?? "", detail: detail(id, isDone), state: state)
        }
    }

    public static func isComplete(_ steps: [SetupStep]) -> Bool { steps.allSatisfy { $0.state == .done } }
}
