import Foundation
import DarkbloomKit

/// Rare, deliberate chores: updates, capacity diagnostics, tuning, trust refresh
/// and the optional MLX.fast lab probe.
@MainActor
final class MaintenanceStore: ObservableObject {
    @Published private(set) var release = ProviderRelease()
    @Published private(set) var capacity: CapacityReport?
    @Published private(set) var tuning: [ConcurrencyProfile] = []
    @Published private(set) var mlxfast: MLXFastProbe.Result?
    /// Which apps hold the most memory. Sampled when a capacity check doesn't pass (or on request), never on a timer.
    @Published private(set) var memory: MemoryReport?
    @Published private(set) var isSamplingMemory = false
    @Published var memoryVisible = false
    /// Serving limits saved but not yet in force: remembers which provider run was live at the time, so the page says
    /// "applies on next restart" until that run is replaced.
    @Published private(set) var limitsPending: PendingLimits?

    struct PendingLimits: Codable, Equatable { var providerStartedAt: Double }

    private let service: ProviderService
    private let operations: OperationCenter
    private let provider: ProviderStore
    private let metrics: MetricsStore
    private let paths: AppPaths
    private let memorySampler: () async -> MemoryReport?

    init(service: ProviderService, operations: OperationCenter, provider: ProviderStore, metrics: MetricsStore, paths: AppPaths,
         memorySampler: @escaping () async -> MemoryReport? = { await MemoryUsers.sample() }) {
        self.memorySampler = memorySampler
        self.service = service
        self.operations = operations
        self.provider = provider
        self.metrics = metrics
        self.paths = paths
        tuning = metrics.read([ConcurrencyProfile].self, named: "tuning-profiles.json") ?? []
        limitsPending = metrics.read(PendingLimits.self, named: "serving-limits-pending.json")
    }

    var updateIsStale: Bool { (release.checkedAt.map { Date().timeIntervalSince($0) } ?? .infinity) > 6 * 3600 }

    private var checkingRelease = false

    func checkForUpdate(silent: Bool = false) async {
        guard !checkingRelease else { return }
        checkingRelease = true
        defer { checkingRelease = false }
        if silent {
            if let value = try? await service.checkForUpdate() { release = value }
            return
        }
        if let value = await operations.perform(.updateCheck, title: "Checking for updates",
                                                detail: "Comparing installed and latest signed releases…",
                                                work: { try await self.service.checkForUpdate() },
                                                summary: { _ in "Release status refreshed." }) { release = value }
    }

    func installUpdate() async {
        _ = await operations.perform(.updateInstall, title: "Installing provider update",
                                     detail: "Draining requests, installing the signed release and restarting…",
                                     work: { try await self.service.installUpdate() },
                                     summary: { output in
                                         // The controller's last verdict line: what is installed now, or that nothing needed to be.
                                         output.split(whereSeparator: \.isNewline).map(String.init)
                                             .last { $0.hasPrefix("Updated to") || $0.hasPrefix("Already up to date") } ?? "Update finished; verifying provider state."
                                     })
        await provider.refresh()
        await checkForUpdate(silent: true)
    }

    func runCapacityCheck() async {
        if let report = await operations.perform(.capacityCheck, title: "Checking capacity",
                                                 detail: "Running the read-only cold-admission diagnostic…",
                                                 work: { try await self.service.diagnoseCapacity() },
                                                 summary: { _ in "Capacity check complete." }) { capacity = report }
        // Explain a "no" with what is actually using the memory. A pass needs no explanation.
        // Only a real "no" calls for that; "not judged" (a model is loaded) isn't one.
        if let admission = capacity?.diagnostic?.admission, admission == "fail" || admission == "error" {
            memoryVisible = true
            await refreshMemory()
        }
    }

    /// Saved limits are waiting for the next provider start (the same provider run is still live).
    var limitsPendingRestart: Bool {
        guard let pending = limitsPending, provider.snapshot.running,
              let current = provider.snapshot.startedAt?.timeIntervalSince1970 else { return false }
        return abs(current - pending.providerStartedAt) < 2
    }

    /// Writes the provider's config only: nothing starts, stops or restarts. The values apply the next time the provider starts.
    func saveServingLimits(concurrency: Int?, slots: Int) async {
        let runningSince = provider.snapshot.running ? provider.snapshot.startedAt?.timeIntervalSince1970 : nil
        if let snapshot = await operations.perform(.saveSettings, title: "Saving serving limits",
                                                   detail: "Writing the provider's config. Nothing restarts.",
                                                   work: { try await self.service.setServingLimits(concurrency: concurrency, slots: slots) },
                                                   summary: { _ in "Saved. They apply the next time the provider starts." }) {
            provider.apply(snapshot)
            if let runningSince {
                limitsPending = PendingLimits(providerStartedAt: runningSince)
                metrics.write(limitsPending, named: "serving-limits-pending.json")
            } else {
                limitsPending = nil
                metrics.delete(named: "serving-limits-pending.json")
            }
        }
    }

    func refreshMemory() async {
        guard !isSamplingMemory else { return }
        isSamplingMemory = true
        defer { isSamplingMemory = false }
        if let report = await memorySampler() { memory = report }
    }

    /// Shows the memory list (used by links that jump straight to it), sampling first if nothing has been sampled yet.
    func revealMemory() {
        memoryVisible = true
        if memory == nil { Task { await refreshMemory() } }
    }

    /// The "What's using my memory?" button: show the list (sampling first time), or hide it.
    func toggleMemory() async {
        if memoryVisible { memoryVisible = false; return }
        memoryVisible = true
        await refreshMemory()
    }

    func refreshTrust() async {
        if let value = await operations.perform(.attestation, title: "Refreshing trust",
                                                detail: "Running local verification. Nothing is unenrolled or uploaded…",
                                                work: { try await self.service.refreshAttestation() },
                                                summary: { _ in "Trust state refreshed." }) {
            provider.setAttestation(value)
            await provider.refresh()
        }
    }

    func runTuning(modelID: String) async {
        let profile = await operations.perform(.tuning, title: "Tuning concurrency",
                                               detail: "The provider is offline while this runs: measuring throughput at widths 1, 2, 4, 6 and 8, then restarting…",
                                               work: {
            try await self.service.tune(modelID: modelID, progress: self.operations.progressHandler())
        }, summary: { $0.reason })
        if let profile {
            tuning.removeAll { $0.modelID == profile.modelID }
            tuning.append(profile)
            metrics.write(tuning, named: "tuning-profiles.json")
            await provider.refresh()
        }
    }

    /// Cheap, local, read-only probe for the optional MLX.fast lab.
    func probeLabs() async {
        if let checkout = paths.mlxfastCheckout { mlxfast = await MLXFastProbe.run(checkout: checkout) }
    }
}

enum MLXFastProbe {
    struct Result: Equatable { var localCommit: String?; var benchmark: String? }

    static func run(checkout: URL) async -> Result {
        let git = await ProcessRunner().run(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["rev-parse", "--short=12", "HEAD"],
                                            currentDirectory: checkout, timeout: 8)
        var benchmark: String?
        let file = checkout.appendingPathComponent("benchmark.json")
        if let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let score = object["score"] ?? object["composite"] { benchmark = "\(score)" }
        return Result(localCommit: git.succeeded ? git.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil, benchmark: benchmark)
    }
}
