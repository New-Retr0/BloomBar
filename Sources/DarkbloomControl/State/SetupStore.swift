import Foundation
import DarkbloomKit

/// First-run setup: the checklist that takes a Mac from "nothing" to "serving", and the
/// actions behind each step. Every action is explicit; the final one asks first.
@MainActor
final class SetupStore: ObservableObject {
    @Published var mode: ServeMode = .networkOnly

    private let service: ProviderService
    private let operations: OperationCenter
    private let provider: ProviderStore
    private let models: ModelsStore
    private let maintenance: MaintenanceStore

    init(service: ProviderService, operations: OperationCenter, provider: ProviderStore,
         models: ModelsStore, maintenance: MaintenanceStore) {
        self.service = service
        self.operations = operations
        self.provider = provider
        self.models = models
        self.maintenance = maintenance
    }

    var targetModelID: String { provider.snapshot.primaryModelID ?? ModelKey.gemma.modelID }
    var targetModel: ModelCatalogEntry? { models.entries.first { $0.id == targetModelID } }
    var targetName: String { Fmt.model(targetModelID) }

    /// What the provider's capacity check means for *the model that will be served*. A result about any other
    /// model (the provider tests whatever it finds when the configured one isn't on disk) is never a pass.
    var capacityOutcome: CapacityOutcome {
        CapacityPlanner.outcome(report: maintenance.capacity, target: targetModel, targetIsLocal: targetModel?.isLocal ?? false)
    }

    /// nil = not checked yet; true/false once a check about the target model has run.
    private var capacityPassed: Bool? {
        switch capacityOutcome {
        case .passed: return true
        case .failed: return false
        case .notRun, .needsModelDownloaded, .aboutAnotherModel, .notJudged: return nil
        }
    }

    var steps: [SetupStep] {
        SetupChecklist.steps(facts: provider.facts, modelName: targetName,
                             modelSize: targetModel?.diskBytes.map { Fmt.bytes($0) },
                             modelDownloaded: targetModel?.isLocal ?? false, capacityPassed: capacityPassed)
    }

    var needsSetup: Bool { provider.reachability != .missing && !SetupChecklist.isComplete(steps) }
    var currentStep: SetupStep? { steps.first { $0.state == .current } }

    /// The vendor's published minimum RAM is a hard floor; never offer a download that can't run.
    var modelBelowMinimum: Bool {
        guard let minimum = targetModel?.minRAMGB else { return false }
        return Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 + 0.5 < minimum
    }

    // MARK: Actions

    func linkAccount() async {
        _ = await operations.perform(.linkAccount, title: "Linking your account",
                                     detail: "Opening your browser to sign in at Darkbloom…", cancellable: true,
                                     work: {
            try await self.service.linkAccount { [weak operations = self.operations] line in
                Task { @MainActor in operations?.report(detail: line) }
            }
        }, summary: { _ in "Account linked." })
        provider.refreshSetup()
    }

    func downloadModel() async {
        guard let entry = targetModel else { return }
        await models.download(entry)
        provider.refreshSetup()
    }

    /// Runs the provider's check — but only when it can be about the target model. Before the model is on
    /// disk it would test something unrelated, so say so instead of running it.
    func checkCapacity() async {
        guard targetModel?.isLocal == true else {
            operations.notify("Download \(targetName) first. The provider's capacity check needs the model on disk; without it, it tests an unrelated model.")
            return
        }
        await maintenance.runCapacityCheck()
    }

    func installAndStart() async {
        let name = targetName
        if let snapshot = await operations.perform(.installService, title: "Installing the provider service",
                                                   detail: "Installing the service and watchdog, then starting \(name)…",
                                                   work: { try await self.service.installAndStart(modelID: self.targetModelID, mode: self.mode) },
                                                   summary: { _ in "Provider service installed and started." }) {
            provider.apply(snapshot)
        } else {
            await provider.refresh()
        }
        provider.refreshSetup()
    }
}
