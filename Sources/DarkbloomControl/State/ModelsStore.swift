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
    var catalogIsStale: Bool {
        Self.refreshDue(lastAttempt: lastAttempt, captured: catalogCapturedAt, now: Date())
    }

    static func refreshDue(lastAttempt: Date?, captured: Date?, now: Date) -> Bool {
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < 60 { return false }
        return captured.map { now.timeIntervalSince($0) >= refreshInterval } ?? true
    }

    func refreshIfNeeded() async {
        guard !operations.isBusy, catalogIsStale else { return }
        await refresh()
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        lastAttempt = Date()
        defer { refreshing = false }
        local = await service.scanLocalModels()
        rebuild()
        do {
            let fresh = try await service.catalog()
            guard !fresh.isEmpty else { throw ProviderError.invalidResponse("catalog") }
            catalog = fresh
            verifiedCatalog = true
            catalogCapturedAt = Date()
            catalogError = nil
            metrics.write(CatalogCache(capturedAt: Date(), models: catalog), named: "catalog.json")
        } catch {
            // A network outage must not blank the list; keep the cached catalog.
            catalogError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        rebuild()
    }

    func update(with snapshot: ProviderSnapshot) { lastSnapshot = snapshot; rebuild() }

    // MARK: Actions

    /// Only the three models the controller can switch to may be made primary.
    static func canActivate(_ entry: ModelCatalogEntry) -> Bool { ModelKey.key(forModelID: entry.id) != nil }

    func makePrimary(_ key: ModelKey) async {
        await run(.switchModel, "Switching to \(key.displayName)",
                  "Keeping the current profile until \(key.displayName) passes its cold check…",
                  done: "\(key.displayName) passed the handoff.") { try await self.service.switchModel(key) }
    }

    func addSecond(_ key: ModelKey) async {
        guard lastSnapshot.configuredCount < 2 else { return }
        await run(.switchModel, "Adding \(key.displayName)",
                  "Advanced: a two-model cold-admission experiment. Both start only if the combined plan passes.",
                  done: "Second model admitted.") { try await self.service.addSecondModel(key) }
    }

    func replaceSecond(_ key: ModelKey) async {
        await run(.switchModel, "Replacing second model", "The primary stays selected while the new one is cold-checked…",
                  done: "Second model replaced.") { try await self.service.replaceSecondModel(key) }
    }

    func download(_ entry: ModelCatalogEntry) async {
        guard !entry.isLocal else { return }
        failedDownload = nil
        let result: String? = await operations.perform(
            .download, title: "Downloading \(entry.displayName)",
            detail: "Starting the download. The model stays inactive until you choose it.", cancellable: true,
            work: {
                // Progress comes from the files on disk: the provider's own progress line stayed at "0%" while
                // gigabytes arrived. (With no cache folder to watch — demo mode — fall back to its lines.)
                let monitor = self.monitorDisk(for: entry)
                defer { monitor?.cancel() }
                return try await self.service.download(modelID: entry.id) { [weak operations = self.operations, watching = (monitor != nil)] line in
                    guard !watching else { return }
                    Task { @MainActor in operations?.report(detail: line) }
                }
            }, summary: { _ in "Download complete. The model is inactive until you choose it." })
        if result != nil {
            // A catalog request may have scanned the disk before this download finished.
            if refreshing { local = await service.scanLocalModels(); rebuild() }
            else { await refresh() }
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
                rate.add(bytes: bytes)
                let detail = Fmt.downloadStatus(bytes: bytes, total: total, rate: rate)
                let fraction = total > 0 ? min(1, Double(bytes) / Double(total)) : nil
                await MainActor.run { operations?.report(detail: detail, fraction: fraction) }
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
            return ModelKey.key(forModelID: e.id) != nil ? 3 : 4      // activatable models before download-only ones
        }
        entries = values.sorted { (rank($0), $0.displayName) < (rank($1), $1.displayName) }
    }
}
