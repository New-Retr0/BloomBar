import Foundation
import CryptoKit

/// Fetches a model's large weight files from Darkbloom's CDN faster than the provider's own downloader managed here
/// (measured: ~25 MB/s per connection against ~0.8 MB/s for the whole provider download), then leaves the final
/// step to the provider.
///
/// **The handoff.** For each large file this writes `<name>.part` containing every byte except the last MiB, after
/// checking the SHA-256 of the whole file (prefix + that last MiB, read from the CDN) against the manifest. The
/// provider then resumes the `.part` the way it resumes its own: it fetches the final MiB, verifies the model's
/// aggregate hash and moves the files into place. So the provider stays the only thing that decides a model is
/// installed — this only moves bytes. (Verified against provider 0.10.17: it adopts such a `.part` and finalizes it.)
///
/// One append-only connection per file, up to `concurrency` files at once, so resuming is just "start at the file's
/// size" and a crash can never leave a gap.
public final class FastDownloader: @unchecked Sendable {
    public static let tailBytes: Int64 = 1 << 20
    /// Files smaller than this are left entirely to the provider (they take seconds either way).
    public static let minFastFileBytes: Int64 = 8 << 20
    public static let defaultCDN = URL(string: "https://models.darkbloom.ai")!
    public static let defaultCatalog = URL(string: "https://api.darkbloom.dev/v1/models/catalog")!

    public struct Progress: Sendable {
        public var fetchedBytes: Int64      // received this run
        public var plannedBytes: Int64      // to receive this run
    }

    public struct Outcome: Sendable, Equatable {
        public var fetchedBytes: Int64
        public var preparedFiles: [String]
        public var skippedFiles: [String]
        public var seconds: TimeInterval
        public var averageBytesPerSecond: Double { seconds > 0 ? Double(fetchedBytes) / seconds : 0 }
    }

    private let transport: RangeTransport
    private let hubRoot: URL
    private let cdnBase: URL
    private let catalogURL: URL
    private let allowedHosts: Set<String>
    private let concurrency: Int
    private let retries: Int
    private let retryDelay: TimeInterval
    private let freeSpace: @Sendable (URL) -> Int64?
    private let log: @Sendable (String) -> Void
    private let fm = FileManager.default

    public init(transport: RangeTransport = URLSessionRangeTransport(),
                hubRoot: URL,
                cdnBase: URL = FastDownloader.defaultCDN,
                catalogURL: URL = FastDownloader.defaultCatalog,
                allowedHosts: Set<String> = ["models.darkbloom.ai", "api.darkbloom.dev"],
                concurrency: Int = 4,
                retries: Int = 6,
                retryDelay: TimeInterval = 1,
                freeSpace: @escaping @Sendable (URL) -> Int64? = { FastDownloader.volumeFreeBytes($0) },
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.transport = transport; self.hubRoot = hubRoot; self.cdnBase = cdnBase; self.catalogURL = catalogURL
        self.allowedHosts = allowedHosts; self.concurrency = max(1, concurrency); self.retries = max(0, retries)
        self.retryDelay = min(60, max(0, retryDelay)); self.freeSpace = freeSpace; self.log = log
    }

    public static func volumeFreeBytes(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// `~/.cache/huggingface/hub/models--<id>/snapshots/.local-staging-<prefix with / as __>`: where the provider keeps
    /// a model while it downloads.
    public static func stagingDirectory(hubRoot: URL, modelID: String, r2Prefix: String) -> URL {
        hubRoot.appendingPathComponent(DownloadMonitor.cacheFolderName(modelID), isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(".local-staging-" + r2Prefix.replacingOccurrences(of: "/", with: "__"), isDirectory: true)
    }

    // MARK: Run

    public func run(modelID: String, signedRecord: CatalogDownloadRecord? = nil, progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Outcome {
        let started = Date()
        try checkHost(cdnBase); try checkHost(catalogURL)

        let modelDirectory = hubRoot.appendingPathComponent(DownloadMonitor.cacheFolderName(modelID), isDirectory: true)
        let snapshots = modelDirectory.appendingPathComponent("snapshots", isDirectory: true)
        try requireType(.typeDirectory, at: modelDirectory)
        try requireType(.typeDirectory, at: snapshots)
        if let existing = try? fm.contentsOfDirectory(atPath: snapshots.path),
           existing.contains(where: { !$0.hasPrefix(".") || $0.hasPrefix(".revision-") }) {
            throw FastDownloadError.unsupported("\(modelID) already has a finished download.")
        }

        let catalog = try await retryRead("catalog") { try await transport.get(catalogURL, maxBytes: 4 << 20) }
        let record = try CatalogDownloadRecord.find(modelID: modelID, in: catalog)
        if let signedRecord, record != signedRecord {
            throw FastDownloadError.integrity("The catalog changed. Refresh Models and try again.")
        }
        let manifestURL = cdnBase.appendingPathComponent(record.r2Prefix).appendingPathComponent("manifest.json")
        let document = try await retryRead("manifest") { try await transport.get(manifestURL, maxBytes: 1 << 20) }
        let manifest = try ModelManifest.parse(document, matching: record)
        log("manifest verified: \(manifest.files.count) files, \(manifest.totalSizeBytes) bytes, aggregate \(manifest.aggregateSHA256.prefix(12))…")

        let staging = Self.stagingDirectory(hubRoot: hubRoot, modelID: modelID, r2Prefix: record.r2Prefix)
        try requireType(.typeDirectory, at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let big = manifest.files.filter { $0.sizeBytes >= Self.minFastFileBytes }.sorted { $0.sizeBytes > $1.sizeBytes }
        let small = manifest.files.filter { $0.sizeBytes < Self.minFastFileBytes }.map(\.path)

        // Plan + disk-space check before touching anything.
        var planned: Int64 = 0
        var remaining: Int64 = 0
        for file in manifest.files {
            let final = staging.appendingPathComponent(file.path)
            let partial = partURL(staging, file)
            try requireType(.typeRegular, at: final)
            try requireType(.typeRegular, at: partial)
            if size(of: final) == file.sizeBytes { continue }
            let have = min(size(of: partial), file.sizeBytes)
            remaining += file.sizeBytes - have
            if file.sizeBytes >= Self.minFastFileBytes {
                planned += max(0, file.sizeBytes - Self.tailBytes - have)
            }
        }
        // Leave room for the provider's final tails and smaller metadata files.
        let needed = min(remaining, Int64.max - (2 << 30)) + (2 << 30)
        if let free = freeSpace(hubRoot), free < needed {
            throw FastDownloadError.insufficientSpace(needed: needed, available: free)
        }
        log("plan: \(planned) bytes to fetch across \(big.count) large files; \(small.count) small files left to the provider")

        let counter = ByteCounter()
        let reporter = Task { [planned] in
            while !Task.isCancelled {
                progress(Progress(fetchedBytes: counter.value, plannedBytes: planned))
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        defer { reporter.cancel() }

        var prepared: [String] = [], skipped: [String] = small
        try await withThrowingTaskGroup(of: (String, Bool).self) { group in
            var iterator = big.makeIterator()
            var running = 0
            func addNext(_ group: inout ThrowingTaskGroup<(String, Bool), Error>) -> Bool {
                guard let file = iterator.next() else { return false }
                group.addTask { [self] in (file.path, try await prepare(file, staging: staging, root: manifest, counter: counter)) }
                return true
            }
            while running < concurrency, addNext(&group) { running += 1 }
            while let (path, wasPrepared) = try await group.next() {
                if wasPrepared { prepared.append(path) } else { skipped.append(path) }
                if addNext(&group) { continue }
                running -= 1
            }
        }
        try Task.checkCancellation()
        progress(Progress(fetchedBytes: counter.value, plannedBytes: planned))
        let outcome = Outcome(fetchedBytes: counter.value, preparedFiles: prepared.sorted(), skippedFiles: skipped.sorted(),
                              seconds: Date().timeIntervalSince(started))
        log("fast stage done: \(outcome.fetchedBytes) bytes in \(Int(outcome.seconds)) s (\(Int(outcome.averageBytesPerSecond / 1_000_000)) MB/s)")
        return outcome
    }

    // MARK: One file

    /// Returns true when the file now has a verified `.part` ready for the provider, false when there was nothing to do.
    private func prepare(_ file: ModelManifest.File, staging: URL, root manifest: ModelManifest, counter: ByteCounter) async throws -> Bool {
        let finalURL = staging.appendingPathComponent(file.path)
        if size(of: finalURL) == file.sizeBytes { log("\(file.path): already finished"); return false }
        let part = partURL(staging, file)
        let url = cdnBase.appendingPathComponent(manifest.r2Prefix).appendingPathComponent(file.path)
        let target = file.sizeBytes - Self.tailBytes

        var have = size(of: part)
        if have > file.sizeBytes { try fm.removeItem(at: part); have = 0; log("\(file.path): discarded an oversized partial file") }
        if have > target { try truncate(part, to: target); have = target }
        if have > 0, have < target, !(try await prefixMatches(url: url, part: part, have: have)) {
            try fm.removeItem(at: part); have = 0
            log("\(file.path): existing partial file didn't match the CDN; starting over")
        }
        if have < target {
            log("\(file.path): fetching bytes \(have)..<\(target)")
            try await fetch(url: url, part: part, from: have, to: target, counter: counter, name: file.path)
        }
        try await verify(file, part: part, url: url, target: target)
        log("\(file.path): verified, handed to the provider for the final \(Self.tailBytes) bytes")
        return true
    }

    private func fetch(url: URL, part: URL, from start: Int64, to target: Int64, counter: ByteCounter, name: String) async throws {
        var have = start
        var attempt = 0
        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        while have < target {
            try Task.checkCancellation()
            do {
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(have))
                try await transport.stream(url, from: have, to: target) { chunk in
                    try handle.write(contentsOf: chunk)
                    counter.add(Int64(chunk.count))
                }
                have = target
            } catch let error as FastDownloadError {
                switch error {
                case .cancelled, .integrity, .insufficientSpace, .unsupported: throw error
                case .network:
                    attempt += 1
                    if attempt > retries { throw error }
                    try requireType(.typeRegular, at: part)
                    have = size(of: part)
                    guard have <= target else { throw FastDownloadError.integrity("The partial file changed during download.") }
                    log("\(name): \(error.localizedDescription); retry \(attempt) from \(have)")
                    try await Task.sleep(nanoseconds: UInt64(retryDelay * pow(2, Double(min(attempt - 1, 5))) * 1_000_000_000))
                }
            } catch is CancellationError {
                throw FastDownloadError.cancelled
            } catch {
                // A local write failure (disk full, permissions): not worth retrying.
                if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC {
                    throw FastDownloadError.insufficientSpace(needed: target - have, available: freeSpace(hubRoot) ?? 0)
                }
                throw error
            }
        }
    }

    /// SHA-256 of the whole file as it will be — the `.part` plus the final MiB from the CDN — against the manifest.
    /// A mismatch deletes the `.part`; the provider is never handed bytes that failed this.
    private func verify(_ file: ModelManifest.File, part: URL, url: URL, target: Int64) async throws {
        let verified = try await hashWithTail(file, part: part, url: url, target: target)
        if verified != file.sha256 {
            try? fm.removeItem(at: part)
            throw FastDownloadError.integrity("\(file.path) doesn't match its published SHA-256; the partial file was deleted")
        }
    }

    private func hashWithTail(_ file: ModelManifest.File, part: URL, url: URL, target: Int64) async throws -> String {
        let hasher = HashBox()
        let hashing = Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: part)
            defer { try? handle.close() }
            var remaining = target
            while remaining > 0 {
                try Task.checkCancellation()
                guard let data = try handle.read(upToCount: Int(min(8 << 20, remaining))), !data.isEmpty else { break }
                hasher.update(data)
                remaining -= Int64(data.count)
            }
            guard remaining == 0 else { throw FastDownloadError.integrity("\(file.path) is shorter than expected on disk") }
        }
        try await withTaskCancellationHandler { try await hashing.value } onCancel: { hashing.cancel() }
        // Never mix the bytes from a failed tail request into a successful retry.
        let tail = try await readRemoteRange(url, from: target, to: file.sizeBytes)
        hasher.update(tail)
        return hasher.finish()
    }

    /// Cheap sanity check on a leftover `.part`: its first and last MiB must equal the CDN's bytes at the same offsets.
    private func prefixMatches(url: URL, part: URL, have: Int64) async throws -> Bool {
        let n = have <= 2 * Self.tailBytes ? have : Self.tailBytes
        for offset in (have == n ? [Int64(0)] : [0, have - n]) {
            let local = try readRange(part, offset: offset, count: Int(n))
            let remote = try await readRemoteRange(url, from: offset, to: offset + n)
            if local != remote { return false }
        }
        return true
    }

    // MARK: Small helpers

    private func readRemoteRange(_ url: URL, from start: Int64, to end: Int64) async throws -> Data {
        try await retryRead(url.lastPathComponent) {
            let buffer = ChunkBuffer()
            try await transport.stream(url, from: start, to: end) { buffer.append($0) }
            let bytes = buffer.data
            guard bytes.count == end - start else { throw FastDownloadError.network("Incomplete range") }
            return bytes
        }
    }

    private func retryRead(_ name: String, work: () async throws -> Data) async throws -> Data {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do { return try await work() }
            catch let error as FastDownloadError {
                guard case .network = error, attempt < min(retries, 2) else { throw error }
                attempt += 1
                log("\(name): retrying interrupted read (\(attempt))")
                try await Task.sleep(for: .seconds(retryDelay * Double(attempt)))
            }
        }
    }

    private func requireType(_ type: FileAttributeType, at url: URL) throws {
        do {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type,
                  type != .typeRegular || (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else {
                throw FastDownloadError.integrity("Unexpected item in the model cache: \(url.lastPathComponent)")
            }
        } catch CocoaError.fileReadNoSuchFile { return }
    }

    private func checkHost(_ url: URL) throws {
        guard url.scheme == "https", let host = url.host, allowedHosts.contains(host) else {
            throw FastDownloadError.unsupported("\(url.host ?? "that host") isn't an approved download host.")
        }
    }
    private func partURL(_ staging: URL, _ file: ModelManifest.File) -> URL { staging.appendingPathComponent(file.path + ".part") }
    private func size(of url: URL) -> Int64 {
        ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
    private func truncate(_ url: URL, to length: Int64) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(length))
    }
    private func readRange(_ url: URL, offset: Int64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }
}

// MARK: - Tiny thread-safe boxes

private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock(); private var total: Int64 = 0
    func add(_ n: Int64) { lock.withLock { total += n } }
    var value: Int64 { lock.withLock { total } }
}
private final class ChunkBuffer: @unchecked Sendable {
    private let lock = NSLock(); private var storage = Data()
    func append(_ d: Data) { lock.withLock { storage.append(d) } }
    var data: Data { lock.withLock { storage } }
}
private final class HashBox: @unchecked Sendable {
    private let lock = NSLock(); private var hasher = SHA256()
    func update(_ d: Data) { lock.withLock { hasher.update(data: d) } }
    func finish() -> String { lock.withLock { hasher.finalize().map { String(format: "%02x", $0) }.joined() } }
}
