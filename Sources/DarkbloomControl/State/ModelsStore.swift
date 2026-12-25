import Foundation
import DarkbloomKit

/// The signed catalog merged with what is cached locally and what is warm.
/// Downloads and activation are always explicit, one at a time.
@MainActor
final class ModelsStore: ObservableObject {
    @Published private(set) var entries: [ModelCatalogEntry]
    @Published private(set) var failedDownload: ModelCatalogEntry?
    @Published private(set) var catalogError: String?
    @Published private(set) var catalogCapturedAt: Date?

    @Published private(set) var refreshing = false
    @Published private(set) var verifiedCatalog = false
    static let refreshInterval: TimeInterval = 15 * 60
    private var lastAttempt: Date?
    private var catalog: [ModelCatalogEntry]
    private var local: [LocalModelMeasurement] = []
    private var scanRevision: UInt64 = 0
    private var lastSnapshot = ProviderSnapshot()
    private let service: ProviderService
    private let operations: OperationCenter
    private let provider: ProviderStore
    private let metrics: MetricsStore
    private let modelRoots: [URL]

    private struct CatalogCache: Codable { var capturedAt: Date; var models: [ModelCatalogEntry] }

    init(service: ProviderService, operations: OperationCenter, provider: ProviderStore, metrics: MetricsStore, modelRoots: [URL] = []) {
        self.modelRoots = modelRoots
        self.service = service
        self.operations = operations
        self.provider = provider
        self.metrics = metrics
        let cached = metrics.read(CatalogCache.self, named: "catalog.json")
        catalog = cached?.models ?? ModelKey.allCases.map { ModelCatalogEntry(id: $0.modelID) }
        catalogCapturedAt = cached?.capturedAt
        entries = catalog
        rebuild()
    }

    var primary: ModelCatalogEntry? { entries.first { $0.id == lastSnapshot.primaryModelID } }
    // Browsing the catalog warrants a fresher check than a background poll.
    static func refreshDue(lastAttempt: Date?, captured: Date?, now: Date, browsing: Bool = false) -> Bool {
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < 60 { return false }
        // The timer has five seconds of tolerance. A response just after a tick
        // should still be eligible on the next tick, with the attempt guard above.
        let interval = browsing ? 55 : refreshInterval
        return captured.map { now.timeIntervalSince($0) >= interval } ?? true
    }

    func refreshIfNeeded(browsing: Bool = false) async {
        guard !operations.isBusy,
              Self.refreshDue(lastAttempt: lastAttempt, captured: catalogError == nil ? catalogCapturedAt : nil,
                              now: Date(), browsing: browsing) else { return }
        await refresh()
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        lastAttempt = Date()
        defer { refreshing = false }
        do {
            let fresh = try await service.catalog()
            guard !fresh.isEmpty else { throw ProviderError.invalidResponse("catalog") }
            catalog = fresh
            if !verifiedCatalog { verifiedCatalog = true }
            catalogCapturedAt = Date()
            if catalogError != nil { catalogError = nil }
            metrics.write(CatalogCache(capturedAt: Date(), models: catalog), named: "catalog.json")
        } catch {
            // A network outage must not blank the list; keep the cached catalog.
            catalogError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        // Scan after the response so newly listed models and aliases appear together.
        await rescan()
    }

    private func rescan() async {
        scanRevision &+= 1
        let revision = scanRevision
        let measurements = await service.scanLocalModels(matching: catalog)
        guard revision == scanRevision else { return }
        local = measurements
        if let failedDownload, !catalog.contains(where: { $0.id == failedDownload.id }) {
            self.failedDownload = nil
        }
        rebuild()
    }

    func update(with snapshot: ProviderSnapshot) {
        guard snapshot.configuredModels != lastSnapshot.configuredModels ||
              snapshot.warmModels != lastSnapshot.warmModels else { return }
        lastSnapshot = snapshot
        rebuild()
    }

    // MARK: Actions

    func makePrimary(_ entry: ModelCatalogEntry) async {
        await run(.switchModel, "Switching to \(entry.displayName)",
                  "Checking the download and available memory…",
                  done: "\(entry.displayName) is ready.") { try await self.service.switchModel(modelID: entry.id) }
    }

    func addSecond(_ entry: ModelCatalogEntry) async {
        guard lastSnapshot.configuredCount < 2 else { return }
        await run(.switchModel, "Adding \(entry.displayName)",
                  "Checking whether both models fit in memory…",
                  done: "Second model admitted.") { try await self.service.addSecondModel(modelID: entry.id) }
    }

    func replaceSecond(_ entry: ModelCatalogEntry) async {
        await run(.switchModel, "Replacing second model", "The primary stays selected while the new one is cold-checked…",
                  done: "Second model replaced.") { try await self.service.replaceSecondModel(modelID: entry.id) }
    }

    func download(_ entry: ModelCatalogEntry) async {
        guard !operations.isBusy, let entry = entries.first(where: { $0.id == entry.id }), !entry.isLocal,
              catalog.contains(where: { $0.id == entry.id }) else { return }
        failedDownload = nil
        let result: String? = await operations.perform(
            .download, title: "Downloading \(entry.displayName)",
            detail: "Starting the download. The model stays inactive until you choose it.", cancellable: true,
            work: {
                // Progress comes from the files on disk: the provider's own progress line stayed at "0%" while
                // gigabytes arrived. (With no cache folder to watch — demo mode — fall back to its lines.)
                let progress = self.operations.progressHandler()
                let monitor = self.monitorDisk(for: entry)
                defer { monitor?.cancel() }
                return try await self.service.download(modelID: entry.id) { [watching = (monitor != nil)] line in
                    if !watching { progress(line) }
                }
            }, summary: { _ in "Download complete. The model is inactive until you choose it." })
        if result != nil {
            // Downloading changes local files, not the signed catalog.
            await rescan()
        }
        else if operations.lastError != nil { failedDownload = entry }   // a cancel is not a failure
    }

    func cancelDownload() { service.cancelCurrentOperation() }

    /// Polls the model's cache folder every couple of seconds and reports real bytes, speed and an ETA.
    private func monitorDisk(for entry: ModelCatalogEntry) -> Task<Void, Never>? {
        guard !modelRoots.isEmpty else { return nil }
        let names = [entry.id] + entry.aliases, roots = modelRoots, total = entry.totalSizeBytes ?? entry.diskBytes ?? 0
        return Task { [weak operations] in
            var rate = DownloadRate()
            while !Task.isCancelled {
                let bytes = await Task.detached(priority: .utility) { DownloadMonitor.bytesOnDisk(names: names, roots: roots) }.value
                guard !Task.isCancelled else { return }
                rate.add(bytes: bytes)
                let detail = Fmt.downloadStatus(bytes: bytes, total: total, rate: rate)
                let fraction = total > 0 ? min(1, Double(bytes) / Double(total)) : nil
                operations?.report(detail: detail, fraction: fraction)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func run(_ kind: OperationProgress.Kind, _ title: String, _ detail: String, done: String,
                     work: @escaping () async throws -> ProviderSnapshot) async {
        if let snapshot = await operations.perform(kind, title: title, detail: detail, work: work, summary: { _ in done }) {
            provider.apply(snapshot)
        } else {
            await provider.refresh()
        }
    }

    private func rebuild() {
        // Catalog models only: the Hugging Face cache is shared with other tools, and an
        // unrelated model there isn't something this app can activate or should list.
        var values = catalog
        let labels = ModelNaming.labels(for: values)
        ModelNames.update(labels)
        values = values.map { entry in
            var value = entry
            if let unique = labels[entry.id] { value.displayName = unique }
            if let m = local.first(where: { entry.matches(localID: $0.id) }) {
                value.isLocal = true
                value.localPath = m.path
                value.localSizeBytes = m.sizeBytes
                value.localFileCount = m.fileCount
                value.manifestPresent = m.manifestPresent
                if value.estimatedMemoryGB == nil { value.estimatedMemoryGB = m.estimatedMemoryGB }
            } else { value.isLocal = false }
            value.isConfigured = lastSnapshot.configuredModels.contains(entry.id)
            value.isWarm = lastSnapshot.warmModels.contains(entry.id)
            return value
        }
        // Primary first, then secondary, then downloaded, then the rest.
        let primaryID = lastSnapshot.primaryModelID, secondaryID = lastSnapshot.secondaryModelID
        func rank(_ e: ModelCatalogEntry) -> Int {
            if e.id == primaryID { return 0 }
            if e.id == secondaryID { return 1 }
            if e.isLocal { return 2 }
            return 3
        }
        let sorted = values.sorted { (rank($0), $0.displayName, $0.id) < (rank($1), $1.displayName, $1.id) }
        if sorted != entries { entries = sorted }
    }
}
