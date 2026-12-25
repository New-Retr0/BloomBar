import Foundation

/// Canned provider states for demo mode, snapshot rendering and tests.
public enum FixtureScenario: String, CaseIterable, Sendable {
    case stopped, starting, ready, serving, partial, trust, stale, error, twoModels
}

/// Mutable "what's set up on this fake Mac", shared with the app's setup-facts closure so a demo
/// can walk the whole first-run flow.
public final class FixtureSetupState: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (account: Bool, model: Bool, service: Bool)
    /// Reproduces a real Mac where other apps (Docker) hold most of the memory, so the capacity check says no.
    public let memoryShort: Bool
    public init(accountLinked: Bool = true, modelDownloaded: Bool = true, serviceInstalled: Bool = true, memoryShort: Bool = false) {
        values = (accountLinked, modelDownloaded, serviceInstalled)
        self.memoryShort = memoryShort
    }
    public var accountLinked: Bool { get { lock.withLock { values.account } } set { lock.withLock { values.account = newValue } } }
    public var modelDownloaded: Bool { get { lock.withLock { values.model } } set { lock.withLock { values.model = newValue } } }
    public var serviceInstalled: Bool { get { lock.withLock { values.service } } set { lock.withLock { values.service = newValue } } }
}

/// A deterministic in-memory provider. Operations succeed after a short delay
/// and mutate state the way the real controller would, so the whole app —
/// including progress, cancel and earnings — can be exercised with no hardware.
public final class FixtureProviderService: ProviderService, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: ProviderSnapshot
    private var pollCount = 0
    private var failing = false
    private var cancelRequested = false
    private let operationDelay: UInt64
    private let updateAvailable: Bool
    public let setup: FixtureSetupState

    public init(scenario: FixtureScenario = .serving, operationDelay: TimeInterval = 1.2, updateAvailable: Bool = false,
                setup: FixtureSetupState = FixtureSetupState()) {
        self.setup = setup
        self.operationDelay = UInt64(operationDelay * 1_000_000_000)
        self.updateAvailable = updateAvailable
        self.snapshot = Self.snapshot(for: scenario)
    }

    /// Makes `status()` throw, to exercise the "can't read provider" path.
    public func setFailing(_ value: Bool) { lock.withLock { failing = value } }

    /// Realistic peer data for demos (a slice of the live feed).
    public static func demoPeerEarnings() -> PeerEarnings? { PeerEarnings.parse(FixturePeerData.networkJSONRefreshed()) }

    public static let gemma = ModelKey.gemma.modelID
    public static let qwen = ModelKey.qwen.modelID

    public static func snapshot(for scenario: FixtureScenario) -> ProviderSnapshot {
        var s = ProviderSnapshot()
        s.configuredModels = [gemma]
        s.maxConcurrency = 4
        s.memory.totalGB = 64
        s.requestsServed = 1_284
        s.tokensGenerated = 2_410_000
        s.concurrency = 0
        guard scenario != .stopped else { s.stateMessage = "Provider is stopped"; s.actionMessage = "Provider is stopped"; return s }

        s.running = true; s.pid = 4242; s.ageSeconds = 3 * 3600 + 420
        s.state.present = true; s.state.pid = 4242; s.state.pidMatches = true; s.state.fresh = true
        s.process.cpuPercent = 14; s.process.rssMB = 1_840
        s.memory.gpuActiveGB = 17.4; s.memory.gpuCacheGB = 2.1
        s.trustStatus = "online"; s.trustReason = "Provider authorization updated"
        s.activityIsStale = false
        s.activity = "Provider process is alive; waiting for the next model event"

        switch scenario {
        case .stopped: break
        case .starting:
            s.phase = "loading"; s.ageSeconds = 48; s.stateMessage = "0/1 models warm; loading remaining models"
            s.trustStatus = nil; s.trustReason = nil; s.process.rssMB = 620; s.memory.gpuActiveGB = 6.2
            s.requestsServed = 0; s.tokensGenerated = 0
        case .ready:
            s.phase = "ready"; s.warmModels = [gemma]; s.currentModel = gemma
            s.configuredModelsWarm = true; s.readyToServe = true; s.stateMessage = "1/1 configured models warm"
        case .serving:
            s.phase = "ready"; s.warmModels = [gemma]; s.currentModel = gemma
            s.configuredModelsWarm = true; s.readyToServe = true; s.inferenceActive = true
            s.concurrency = 3; s.process.cpuPercent = 62; s.stateMessage = "1/1 configured models warm"
        case .partial:
            s.phase = "partial"; s.configuredModels = [gemma, qwen]; s.warmModels = [gemma]; s.currentModel = gemma
            s.pendingModels = [qwen]; s.readyToServe = false
            s.lastModelLoadError = "Not enough free memory for the second model"
            s.stateMessage = "1/2 models warm; another model was not admitted"
        case .trust:
            s.phase = "trust"; s.warmModels = [gemma]; s.currentModel = gemma; s.configuredModelsWarm = true
            s.trustStatus = "self_signed"; s.trustReason = "Waiting for MDM profile verification"
            s.actionNeeded = true; s.actionMessage = "Keep the warm model resident while coordinator trust recovers"
        case .stale:
            s.phase = "stale"; s.warmModels = [gemma]; s.state.fresh = false; s.stateAgeSeconds = 94
            s.actionNeeded = true; s.actionMessage = "Provider state is stale; wait for a fresh state report before restarting"
        case .error:
            s.phase = "error"; s.lastModelLoadError = "Model failed admission: insufficient unified memory (needs 19.8 GB, 14.1 GB free)"
            s.actionNeeded = true; s.actionMessage = "Model loading reported an error; inspect the detail before retrying"
        case .twoModels:
            s.phase = "ready"; s.configuredModels = [gemma, qwen]; s.warmModels = [gemma, qwen]; s.currentModel = gemma
            s.configuredModelsWarm = true; s.readyToServe = true; s.concurrency = 1
            s.memory.gpuActiveGB = 46.8; s.stateMessage = "2/2 configured models warm"
        }
        return s
    }

    // MARK: ProviderService

    public func status() async throws -> ProviderSnapshot {
        if lock.withLock({ failing }) { throw ProviderError.commandFailed("The controller didn't respond (demo).") }
        return lock.withLock {
            pollCount += 1
            if snapshot.running, snapshot.phase == "ready" {
                // Keep counters moving while serving so the earnings ledger has real deltas.
                let step = snapshot.inferenceActive ? 420 : 0
                snapshot.tokensGenerated = (snapshot.tokensGenerated ?? 0) + step
                if step > 0, pollCount % 2 == 0 { snapshot.requestsServed = (snapshot.requestsServed ?? 0) + 1 }
            }
            if snapshot.phase == "loading", pollCount > 3 {          // starting -> ready
                snapshot = Self.snapshot(for: .ready)
            }
            return snapshot
        }
    }

    public func start() async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock { snapshot = Self.snapshot(for: .ready) }
        return try await status()
    }
    public func setServingLimits(concurrency: Int?, slots: Int) async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock { snapshot.maxConcurrency = concurrency; snapshot.maxModelSlots = slots }
        return try await status()
    }

    public func setSchedule(_ schedule: AvailabilitySchedule) async throws -> ProviderSnapshot {
        if let problem = schedule.problems.first { throw ProviderError.commandFailed(problem.message) }
        try await pause()
        lock.withLock {
            // A running provider keeps the schedule it loaded until it restarts.
            let held = snapshot.schedule.running
            snapshot.schedule = ProviderSnapshot.ScheduleReport(schedule: schedule, savedAt: Date(), restartRequired: snapshot.running, running: snapshot.running ? held : schedule)
        }
        return try await status()
    }

    public func stop() async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock { snapshot = Self.snapshot(for: .stopped) }
        return try await status()
    }
    public func restart() async throws -> ProviderSnapshot { _ = try await stop(); return try await start() }

    public func switchModel(modelID: String) async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock {
            snapshot.configuredModels = [modelID]; snapshot.warmModels = [modelID]; snapshot.currentModel = modelID
        }
        return try await status()
    }
    public func addSecondModel(modelID: String) async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock { snapshot.configuredModels.append(modelID); snapshot.warmModels.append(modelID) }
        return try await status()
    }
    public func replaceSecondModel(modelID: String) async throws -> ProviderSnapshot {
        try await pause()
        lock.withLock {
            snapshot.configuredModels = [snapshot.configuredModels.first ?? Self.gemma, modelID]
            snapshot.warmModels = snapshot.configuredModels
        }
        return try await status()
    }

    public func catalog() async throws -> [ModelCatalogEntry] {
        // The real catalog (including two models that share the display name "Gemma 4 26B").
        CatalogParser.entries(from: FixturePeerData.catalogJSON) ?? []
    }

    public func scanLocalModels(matching catalog: [ModelCatalogEntry]) async -> [LocalModelMeasurement] {
        let now = Date()
        guard setup.modelDownloaded else { return [] }
        return [
            LocalModelMeasurement(id: Self.gemma, path: "~/.cache/huggingface/hub/models--gemma-4-26b-qat-4bit",
                                  fileCount: 14, sizeBytes: 15_400_000_000, measuredAt: now, manifestPresent: true, estimatedMemoryGB: 17.2),
            LocalModelMeasurement(id: Self.qwen, path: "~/.cache/huggingface/hub/models--qwen3.6",
                                  fileCount: 22, sizeBytes: 36_800_000_000, measuredAt: now, manifestPresent: true, estimatedMemoryGB: 41.2),
        ]
    }

    public func download(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> String {
        lock.withLock { cancelRequested = false }
        for step in 1...5 {
            if lock.withLock({ cancelRequested }) { throw ProviderError.cancelled }
            try Task.checkCancellation()
            progress("Downloading \(ModelCatalogEntry.friendlyName(for: modelID)) · \(step * 20)%")
            try await Task.sleep(nanoseconds: operationDelay / 3)
        }
        setup.modelDownloaded = true
        return "Download complete."
    }

    public func linkAccount(progress: @escaping @Sendable (String) -> Void) async throws -> String {
        lock.withLock { cancelRequested = false }
        progress("Open https://example.invalid/device to link this Mac.")
        progress("Enter the code: BLM2-2026")
        for _ in 1...3 {
            if lock.withLock({ cancelRequested }) { throw ProviderError.cancelled }
            try await Task.sleep(nanoseconds: operationDelay / 3)
        }
        setup.accountLinked = true
        return "Linked."
    }

    public func installAndStart(modelID: String, mode: ServeMode) async throws -> ProviderSnapshot {
        guard setup.modelDownloaded else { throw ProviderError.commandFailed("No local model to serve (demo).") }
        try await pause()
        setup.serviceInstalled = true
        lock.withLock { snapshot = Self.snapshot(for: .ready) }
        return try await status()
    }

    public func diagnoseCapacity() async throws -> CapacityReport {
        try await pause()
        // Reproduces what the real provider does: with the configured model missing from disk it checks
        // whichever local model it finds (a speech model, on a real Mac) and still reports a pass.
        if setup.memoryShort && setup.modelDownloaded {
            // The wording and numbers of a real failing check on a 64 GB Mac running Docker Desktop.
            return CapacityReport.decode("""
            {"capacity_line":"gemma-4-26b-qat-4bit needs ~26.6 GB but only 21.1 GB is usable now (5.5 GB short for preload). The `status` hardware budget is not live free RAM.",
             "recommendation":"Free enough unified memory for the selected model, then restart one model",
             "diagnostic":{"checked_at":\(Date().timeIntervalSince1970),"exit_code":1,"admission":"fail"},
             "operations":{"note":null,"warm_model":null,"cold_restart_headroom_only":false,"prevents_sleep":true,"login_required_after_reboot":true}}
            """)!
        }
        let line = setup.modelDownloaded
            ? "gemma-4-26b-qat-4bit needs ~20.2 GB; 41.6 GB usable now."
            : "mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now."
        return CapacityReport.decode("""
        {"capacity_line":"\(line)",
         "pressure_source":{"kind":"virtual_machine","label":"Docker Desktop","is_primary":false,"rss_gb":3.1,"configured_gb":48,"cpus":18,"swap_gb":1,
           "configured_allocation_constrains_admission":true,"configured_allocation_shortfall_gb":2.4},
         "recommendation":"Cold-start RAM admission passed",
         "diagnostic":{"checked_at":\(Date().timeIntervalSince1970),"exit_code":0,"admission":"pass"},
         "operations":{"note":null,"warm_model":"gemma-4-26b-qat-4bit","cold_restart_headroom_only":true,"prevents_sleep":true,"login_required_after_reboot":true}}
        """)!
    }

    public func networkSnapshot() async throws -> NetworkSnapshot {
        try await pause()
        return NetworkSnapshot.decode(FixturePeerData.networkJSONRefreshed())!
    }

    public func networkEconomics() async throws -> NetworkEconomics {
        try await pause()
        guard let economics = NetworkEconomics.parse(Data(FixturePeerData.economicsJSON.utf8)) else { throw ProviderError.invalidResponse("fixture economics") }
        return economics
    }

    public func refreshAttestation() async throws -> AttestationSnapshot {
        try await pause()
        var value = AttestationSnapshot()
        value.appAttest = .verified; value.coordinator = .verified
        value.routingEligible = true; value.checkedAt = Date()
        value.detail = "Provider authorization updated"
        return value
    }

    public func tune(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> ConcurrencyProfile {
        for width in [1, 2, 4, 6, 8] {
            try Task.checkCancellation()
            progress("Testing concurrency width \(width)…")
            try await Task.sleep(nanoseconds: operationDelay / 3)
        }
        return ConcurrencyProfile(modelID: modelID, selectedWidth: 4, testedWidths: [1, 2, 4, 6, 8],
                                  baselineP95TTFT: 410, selectedP95TTFT: 468, decodeTokensPerSecond: 71.5,
                                  memoryGB: 18.9, thermalState: "nominal",
                                  reason: "Width 4 kept p95 TTFT within 15% of baseline", measuredAt: Date())
    }

    public func checkForUpdate() async throws -> ProviderRelease {
        try await pause()
        var release = ProviderRelease()
        release.installedVersion = "0.10.16"; release.latestVersion = updateAvailable ? "0.10.17" : "0.10.16"
        release.state = updateAvailable ? .available : .current
        release.checkedAt = Date()
        return release
    }

    public func installUpdate() async throws -> String { try await pause(); return "Updated to 0.9.9." }
    public func cancelCurrentOperation() { lock.withLock { cancelRequested = true } }

    private func pause() async throws {
        try await Task.sleep(nanoseconds: operationDelay)
    }
}
