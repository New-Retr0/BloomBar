import Foundation

/// `ProviderService` backed by `bin/darkbloom-provider`, the control workspace's
/// lifecycle wrapper. Every call is an argument array — no shell, and model IDs
/// are checked against the signed catalog before they reach a command line.
public final class WrapperProviderService: ProviderService, @unchecked Sendable {
    private let paths: AppPaths
    private let runner = ProcessRunner()
    // Cancelling a transfer must never kill a concurrent status or catalog read.
    private let cancellableRunner = ProcessRunner()
    private var capacityLog: (readAt: ContinuousClock.Instant, event: String?)?
    private let lock = NSLock()
    private var signedCatalogIDs = Set<String>()
    private var signedCatalogData: Data?
    private let scanner: LocalModelScanner
    private var fastDownloads = true
    private var downloadTask: Task<String, Error>?

    /// Whether `download` first fetches the large files from Darkbloom's CDN over several connections (see
    /// `FastDownloader`). The provider still verifies and installs the result; turning this off uses only the provider.
    public var fastDownloadsEnabled: Bool {
        get { lock.withLock { fastDownloads } }
        set { lock.withLock { fastDownloads = newValue } }
    }

    public init(paths: AppPaths) {
        self.paths = paths
        self.scanner = LocalModelScanner(roots: paths.modelRoots)
    }

    // MARK: Lifecycle

    public func status() async throws -> ProviderSnapshot {
        try await readStatus(forceLog: false)
    }

    private func readStatus(forceLog: Bool) async throws -> ProviderSnapshot {
        // Only the historical log line is cached. Always read live state and counters.
        let now = ContinuousClock.now
        let cached = lock.withLock { capacityLog }
        let skipLog = !forceLog && (cached.map { now < $0.readAt + .seconds(60) } ?? false)
        let result = try await run(["status", "--json"], timeout: 15, operation: "status",
                                   flags: ["DARKBLOOM_SKIP_CAPACITY_LOG": skipLog ? "1" : "0"])
        var snapshot = try decode(ProviderSnapshot.self, from: result.output, what: "status")
        if skipLog {
            snapshot.lastCapacityEvent = cached?.event
        } else {
            lock.withLock {
                if capacityLog.map({ $0.readAt < now }) ?? true {
                    capacityLog = (now, snapshot.lastCapacityEvent)
                }
            }
        }
        return snapshot
    }

    public func start() async throws -> ProviderSnapshot { try await mutate(["start"], timeout: 210, operation: "Start") }
    public func setServingLimits(concurrency: Int?, slots: Int) async throws -> ProviderSnapshot {
        guard (1...4).contains(slots), concurrency.map({ (1...8).contains($0) }) ?? true else {
            throw ProviderError.commandFailed("Those limits are out of range (concurrency 1–8 or automatic, slots 1–4).")
        }
        return try await mutate(["set-limits", "--concurrency", concurrency.map(String.init) ?? "auto", "--slots", String(slots)],
                                timeout: 20, operation: "Saving serving limits")
    }

    public func setSchedule(_ schedule: AvailabilitySchedule) async throws -> ProviderSnapshot {
        if let problem = schedule.problems.first { throw ProviderError.commandFailed(problem.message) }
        let windows = schedule.windows.filter(\.isValid)
        // Nothing to keep: drop the section, so a stale window can't come back the next time it is read.
        if windows.isEmpty { return try await mutate(["set-schedule", "--clear"], timeout: 20, operation: "Saving the schedule") }
        var arguments = ["set-schedule"]
        if !schedule.enabled { arguments.append("--off") }
        // Windows are always sent when there are any, so a turned-off schedule keeps them for later.
        for window in windows { arguments += ["--window", window.controllerArgument] }
        return try await mutate(arguments, timeout: 20, operation: "Saving the schedule")
    }

    // Longer than the controller's own 120 s drain plus its unload wait, so a slow stop is never reported as a time-out.
    public func stop() async throws -> ProviderSnapshot { try await mutate(["stop"], timeout: 240, operation: "Stop") }
    public func restart() async throws -> ProviderSnapshot { try await mutate(["restart"], timeout: 360, operation: "Restart") }

    public func switchModel(modelID: String) async throws -> ProviderSnapshot {
        try await selectModel(modelID, role: "primary")
    }

    public func addSecondModel(modelID: String) async throws -> ProviderSnapshot {
        try await selectModel(modelID, role: "add")
    }

    public func replaceSecondModel(modelID: String) async throws -> ProviderSnapshot {
        try await selectModel(modelID, role: "replace")
    }

    private func selectModel(_ id: String, role: String) async throws -> ProviderSnapshot {
        guard lock.withLock({ signedCatalogIDs.contains(id) }) else { throw ProviderError.unknownModel }
        // Include time for a cold start and recovery if the new model fails.
        return try await mutate(["select-model", role, id], timeout: 900, operation: "Switch model")
    }

    // MARK: Models

    public func catalog() async throws -> [ModelCatalogEntry] {
        let result = try await run(["catalog", "--json"], timeout: 45, operation: "Catalog refresh")
        guard let entries = CatalogParser.entries(from: result.output) else {
            throw ProviderError.invalidResponse("catalog")
        }
        let ids = Set(entries.map(\.id))
        guard !ids.isEmpty, ids.count == entries.count, !ids.contains("unknown"), !ids.contains("") else {
            throw ProviderError.invalidResponse("catalog")
        }
        let data = JSONText.extract(result.output)
        lock.withLock {
            signedCatalogIDs = ids
            signedCatalogData = data
        }
        return entries
    }

    public func scanLocalModels(matching catalog: [ModelCatalogEntry]) async -> [LocalModelMeasurement] {
        await Task.detached(priority: .utility) { [scanner] in scanner.scan(matching: catalog) }.value
    }

    public func download(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> String {
        guard isSafeModelID(modelID) else { throw ProviderError.unknownModel }
        // Two writers on one staging folder would corrupt each other, and this app (or an older build still running)
        // may have started a provider download already.
        let busy = ProviderError.commandFailed("A model download is already running on this Mac. Let it finish, or stop it, then try again.")
        // Track the whole operation so a cancellation between staging and handoff
        // cannot start a new provider process after the user pressed Stop.
        let task = try lock.withLock {
            guard downloadTask == nil else { throw busy }
            let task = Task {
                if Self.providerDownloadIsRunning() { throw busy }
                return try await performDownload(modelID: modelID, progress: progress)
            }
            downloadTask = task
            return task
        }
        defer { lock.withLock { downloadTask = nil } }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError { throw ProviderError.cancelled }
    }

    private func performDownload(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> String {
        try Task.checkCancellation()
        let name = ModelCatalogEntry.friendlyName(for: modelID)
        let log = DownloadLog(directory: paths.logsDirectory, modelID: modelID)
        log.write("download requested: \(modelID)")
        progress("Preparing signed download for \(name)")

        // Use the same signed metadata for new and existing models. Models
        // without a complete manifest stay on the provider's normal path.
        if fastDownloadsEnabled, ModelManifest.isSafePrefix(modelID),
           let data = lock.withLock({ signedCatalogData }),
           let signed = try? CatalogDownloadRecord.find(modelID: modelID, in: data) {
            progress("Fetching \(name) from Darkbloom's CDN over several connections")
            do {
                try await runFastStage(signed: signed, log: log)
            } catch FastDownloadError.cancelled {
                log.write("cancelled during the fast stage"); throw ProviderError.cancelled
            } catch is CancellationError {
                log.write("cancelled during the fast stage"); throw ProviderError.cancelled
            } catch let error as FastDownloadError {
                log.write("fast stage failed: \(error.localizedDescription)")
                switch error {
                case .integrity, .insufficientSpace:
                    throw ProviderError.commandFailed(error.localizedDescription)
                case .unsupported, .network, .cancelled:
                    progress("The faster download isn't available right now; using the provider's standard download.")
                }
            }
        }

        try Task.checkCancellation()
        progress("Letting the provider verify and finish the download")
        log.write("provider download step starting")
        do {
            // No short cap: a slow link can legitimately take hours, and a hard timeout killed a real download at
            // 30 minutes. Cancel from the app stops it; the 12-hour limit only guards against a hung process.
            let result = try await run(["download", modelID], timeout: 12 * 3600, operation: "Download", cancellable: true,
                                       onLine: { line in log.write(line); progress(line) })
            log.write("provider download step finished")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            log.write("provider download step failed: \(error.localizedDescription)")
            throw error
        }
    }

    private func runFastStage(signed: CatalogDownloadRecord, log: DownloadLog) async throws {
        let modelID = signed.modelID
        let fast = FastDownloader(hubRoot: downloadHub(for: modelID), log: { log.write($0) })
        let outcome = try await fast.run(modelID: modelID, signedRecord: signed)
        log.write("fast stage fetched \(outcome.fetchedBytes) bytes at \(Int(outcome.averageBytesPerSecond / 1_000_000)) MB/s")
    }

    /// Where the provider stages downloads: the cache folder that already holds this model, else the standard
    /// Hugging Face location the provider itself would use.
    func downloadHub(for modelID: String) -> URL {
        let fm = FileManager.default
        let folder = DownloadMonitor.cacheFolderName(modelID)
        if let existing = paths.modelRoots.first(where: { fm.fileExists(atPath: $0.appendingPathComponent(folder).path) }) { return existing }
        let env = ProcessInfo.processInfo.environment
        if let hub = env["HF_HUB_CACHE"], !hub.isEmpty { return URL(fileURLWithPath: hub, isDirectory: true) }
        if let home = env["HF_HOME"], !home.isEmpty { return URL(fileURLWithPath: home + "/hub", isDirectory: true) }
        return paths.home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
    }

    /// True while any `darkbloom models download` process exists (started by anyone).
    static func providerDownloadIsRunning() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", "darkbloom models download"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: Diagnostics

    public func diagnoseCapacity() async throws -> CapacityReport {
        let result = try await run(["diagnose", "--json"], timeout: 75, operation: "Capacity check")
        guard let report = CapacityReport.decode(result.output) else { throw ProviderError.invalidResponse("capacity report") }
        return report
    }

    public func networkSnapshot() async throws -> NetworkSnapshot {
        let result = try await run(["network", "--json"], timeout: 45, operation: "Network check")
        guard let snapshot = NetworkSnapshot.decode(result.output) else { throw ProviderError.invalidResponse("network snapshot") }
        if let error = snapshot.error { throw ProviderError.commandFailed(error) }
        return snapshot
    }

    /// `GET https://api.darkbloom.dev/v1/network/models?window=7d` — public, unauthenticated, ~130 KB; the per-hour
    /// `time_series` is dropped at parse. Fixed host and path: nothing here is built from outside input.
    public func networkEconomics() async throws -> NetworkEconomics {
        guard let url = URL(string: "https://api.darkbloom.dev/v1/network/models?window=7d") else { throw ProviderError.invalidResponse("economics URL") }
        do {
            let data = try await URLSessionRangeTransport().get(url, maxBytes: 4 << 20)
            guard let economics = NetworkEconomics.parse(data) else { throw ProviderError.invalidResponse("network economics") }
            return economics
        } catch let error as FastDownloadError {
            throw ProviderError.commandFailed(error.localizedDescription)
        }
    }

    public func refreshAttestation() async throws -> AttestationSnapshot {
        let result = try await run(["refresh-attestation", "--json"], timeout: 90, operation: "Trust refresh")
        return try decode(AttestationSnapshot.self, from: result.output, what: "attestation")
    }

    public func tune(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> ConcurrencyProfile {
        guard isSafeModelID(modelID) else { throw ProviderError.unknownModel }
        progress("Checking the idle window and cold memory fit")
        let result: CommandResult
        do {
            result = try await run(["tune", modelID, "--json"], timeout: 30 * 60, operation: "Concurrency tuning", onLine: progress)
        } catch ProviderError.commandFailed(let message) {
            // The failure output also carries the JSON result and drain chatter; the owner needs the plain reason.
            let readable = message.split(separator: "\n").map(String.init)
                .filter { !$0.hasPrefix("{") && !$0.hasPrefix("Provider is idle") }.joined(separator: " ")
            throw ProviderError.commandFailed(readable.isEmpty ? message : readable)
        }
        guard let profile = ConcurrencyProfile.parse(output: result.output) else { throw ProviderError.invalidResponse("tuning") }
        return profile
    }

    public func checkForUpdate() async throws -> ProviderRelease {
        let result = try await run(["update-check", "--json"], timeout: 60, operation: "Update check")
        return UpdateParser.release(from: result.output)
    }

    public func installUpdate() async throws -> String {
        let result = try await run(["update-install"], timeout: 10 * 60, operation: "Update")
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: First-time setup (vendor binary, because the wrapper's start needs plists that don't exist yet)

    public func linkAccount(progress: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let vendor = paths.vendorBinary else { throw ProviderError.vendorMissing }
        var args = ["login"]
        if let config = paths.config { args += ["--config", config.path] }
        // The vendor prints the one-time code and then waits for the owner to enter it in a
        // browser. Over a pipe its stdio holds that output until exit — which can't happen
        // until the code is entered — so the code would never be seen. `script` gives it a
        // pseudo-terminal, which makes the output arrive line by line.
        let result = await cancellableRunner.run(executable: URL(fileURLWithPath: "/usr/bin/script"),
                                      arguments: ["-q", "/dev/null", vendor.path] + args,
                                      timeout: 15 * 60,
                                      onLine: { progress(DeviceCodeParser.strip($0).trimmingCharacters(in: .whitespacesAndNewlines)) })
        if result.wasCancelled { throw ProviderError.cancelled }
        if result.timedOut { throw ProviderError.timedOut("Account link") }
        let text = DeviceCodeParser.strip(result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0 else { throw ProviderError.commandFailed(text.isEmpty ? "Account link failed (exit \(result.exitCode))." : String(text.suffix(600))) }
        return text
    }

    public func installAndStart(modelID: String, mode: ServeMode) async throws -> ProviderSnapshot {
        guard isSafeModelID(modelID) else { throw ProviderError.unknownModel }
        var args = ["start"]
        if let config = paths.config { args += ["--config", config.path] }
        args += ["--model", modelID, mode.flag]
        _ = try await runVendor(args, timeout: 300, operation: "Install and start")
        return try await status()
    }

    public func cancelCurrentOperation() {
        cancellableRunner.cancelActive()
        lock.withLock { downloadTask }?.cancel()
    }

    // MARK: Plumbing

    private func mutate(_ arguments: [String], timeout: TimeInterval, operation: String) async throws -> ProviderSnapshot {
        _ = try await run(arguments, timeout: timeout, operation: operation, flags: ["DARKBLOOM_MUTATION_QUIET": "1"])
        // The command succeeded. A provider in the middle of (re)starting can be unreadable for a moment: that is not a failure.
        for attempt in 1...4 {
            if let snapshot = try? await readStatus(forceLog: true) { return snapshot }
            if attempt < 4 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }
        throw ProviderError.statusUnreadableAfterSuccess(operation)
    }

    private func run(_ arguments: [String], timeout: TimeInterval, operation: String,
                     flags: [String: String] = [:], cancellable: Bool = false,
                     onLine: (@Sendable (String) -> Void)? = nil) async throws -> CommandResult {
        guard let controller = paths.controller else { throw ProviderError.controllerMissing }
        var environment = flags
        if let config = paths.config { environment["DARKBLOOM_CONFIG"] = config.path }
        if let root = paths.root { environment["DARKBLOOM_CONTROL_ROOT"] = root.path }
        if let vendor = paths.vendorBinary { environment["DARKBLOOM_BIN"] = vendor.path }
        let result = await (cancellable ? cancellableRunner : runner).run(executable: controller, arguments: arguments, environment: environment,
                                      timeout: timeout, onLine: onLine)
        if result.wasCancelled { throw ProviderError.cancelled }
        if result.timedOut { throw ProviderError.timedOut(operation) }
        guard result.exitCode == 0 else {
            var detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            // The controller reports some failures as {"error": "..."}; show the message, not JSON.
            if let object = JSONText.object(detail) as? [String: Any], let message = object["error"] as? String { detail = message }
            throw ProviderError.commandFailed(detail.isEmpty ? "\(operation) failed (exit \(result.exitCode))." : detail)
        }
        return result
    }

    private func runVendor(_ arguments: [String], timeout: TimeInterval, operation: String,
                           onLine: (@Sendable (String) -> Void)? = nil) async throws -> CommandResult {
        guard let vendor = paths.vendorBinary else { throw ProviderError.vendorMissing }
        let result = await runner.run(executable: vendor, arguments: arguments, timeout: timeout, onLine: onLine)
        if result.wasCancelled { throw ProviderError.cancelled }
        if result.timedOut { throw ProviderError.timedOut(operation) }
        guard result.exitCode == 0 else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProviderError.commandFailed(detail.isEmpty ? "\(operation) failed (exit \(result.exitCode))." : String(detail.suffix(600)))
        }
        return result
    }

    private func decode<T: Decodable>(_ type: T.Type, from output: String, what: String) throws -> T {
        guard let data = JSONText.extract(output) else { throw ProviderError.invalidResponse(what) }
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ProviderError.invalidResponse(what) }
    }

    private func isSafeModelID(_ id: String) -> Bool {
        let known = Set(ModelKey.allCases.map(\.modelID) + ["mlx-community/Qwen2.5-0.5B-Instruct-4bit", "facebook/opt-125m"])
        lock.lock(); defer { lock.unlock() }
        return known.contains(id) || signedCatalogIDs.contains(id)
    }
}
