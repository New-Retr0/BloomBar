import XCTest
import CryptoKit
@testable import DarkbloomKit

/// An in-memory stand-in for the catalog + CDN, with switches for the ways a real network misbehaves.
private final class FakeCDN: RangeTransport, @unchecked Sendable {
    let modelID = "gemma-4-26b-qat-4bit"
    let prefix = "v2/gemma-4-26b-qat-4bit--abc123/2026-01-01-test"
    var files: [(path: String, data: Data)] = []
    /// Bytes served in place of the real ones (to simulate corruption the manifest doesn't know about).
    var corrupted: [String: Data] = [:]
    var failGets = Set<String>()
    var failStarts = Set<Int64>()
    var dropOnce = false                  // fail the next big stream after its first chunk
    var ignoreRange = false               // answer like a 200 (stream() must reject)
    var lyingContentRange = false
    var chunkDelayNanos: UInt64 = 0
    private(set) var streamedBytes: Int64 = 0
    private(set) var streamCalls = 0
    private let lock = NSLock()

    static func random(_ n: Int, seed: UInt8) -> Data {
        // This pattern repeats every 2^17 bytes. Generate one period and copy it.
        let period = Data((0..<min(n, 1 << 17)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed) &+ ($0 >> 9)) })
        var result = Data(capacity: n)
        while result.count < n { result.append(period.prefix(n - result.count)) }
        return result
    }

    static func standard() -> FakeCDN {
        let cdn = FakeCDN()
        cdn.files = [
            ("config.json", Data("{\"a\":1}".utf8)),
            ("model-00001-of-00002.safetensors", random(9 << 20, seed: 1)),
            ("model-00002-of-00002.safetensors", random(12 << 20, seed: 7)),
            ("tokenizer.json", random(2 << 20, seed: 3)),
        ]
        return cdn
    }

    var manifestFiles: [ModelManifest.File] {
        files.map { ModelManifest.File(path: $0.path, sha256: SHA256.hash(data: $0.data).map { String(format: "%02x", $0) }.joined(), sizeBytes: Int64($0.data.count)) }
    }
    var total: Int64 { files.reduce(0) { $0 + Int64($1.data.count) } }
    var aggregate: String { ModelManifest.aggregate(of: manifestFiles) }

    var catalogJSON: Data {
        let entry: [String: Any] = ["id": modelID, "active": true, "r2_prefix": prefix, "total_size_bytes": total, "aggregate_sha256": aggregate]
        return try! JSONSerialization.data(withJSONObject: ["models": [entry]])
    }
    var manifestJSON: Data {
        let f: [[String: Any]] = manifestFiles.map { ["path": $0.path, "role": "x", "sha256": $0.sha256, "size_bytes": $0.sizeBytes] }
        let object: [String: Any] = ["schema_version": 1, "model_id": modelID, "r2_prefix": prefix, "file_count": f.count,
                                     "total_size_bytes": total, "aggregate_sha256": aggregate, "files": f]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func get(_ url: URL, maxBytes: Int) async throws -> Data {
        if lock.withLock({ failGets.remove(url.lastPathComponent) != nil }) { throw FastDownloadError.network("offline") }
        if url.lastPathComponent == "catalog" { return catalogJSON }
        if url.lastPathComponent == "manifest.json" { return manifestJSON }
        throw FastDownloadError.network("404")
    }

    func stream(_ url: URL, from start: Int64, to end: Int64, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let name = url.lastPathComponent
        guard let file = files.first(where: { $0.path == name }) else { throw FastDownloadError.network("404") }
        if ignoreRange { throw FastDownloadError.network("server answered 200 to a range request") }
        if lyingContentRange { throw FastDownloadError.integrity("server returned the wrong byte range") }
        let source = corrupted[name] ?? file.data
        lock.withLock { streamCalls += 1 }
        var offset = Int(start)
        var first = true
        while offset < Int(end) {
            try Task.checkCancellation()
            let next = min(Int(end), offset + 256 * 1024)
            try onChunk(source.subdata(in: offset..<next))
            lock.withLock { streamedBytes += Int64(next - offset) }
            offset = next
            if first, lock.withLock({ () -> Bool in
                if failStarts.remove(start) != nil { return true }
                guard dropOnce, end - start > (1 << 20) else { return false }
                dropOnce = false
                return true
            }) { throw FastDownloadError.network("connection reset") }
            first = false
            if chunkDelayNanos > 0 { try await Task.sleep(nanoseconds: chunkDelayNanos) } else { await Task.yield() }
        }
    }
}

final class FastDownloaderTests: XCTestCase {
    private var hub: URL!
    private let mib = Int64(1 << 20)

    override func setUpWithError() throws {
        hub = FileManager.default.temporaryDirectory.appendingPathComponent("dbloom-fast-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: hub) }

    private func downloader(_ cdn: FakeCDN, free: Int64? = 500 << 30) -> FastDownloader {
        FastDownloader(transport: cdn, hubRoot: hub,
                       cdnBase: URL(string: "https://models.darkbloom.ai")!,
                       catalogURL: URL(string: "https://api.darkbloom.dev/v1/models/catalog")!,
                       concurrency: 2, retries: 3, retryDelay: 0.01, freeSpace: { _ in free })
    }
    private func staging(_ cdn: FakeCDN) -> URL { FastDownloader.stagingDirectory(hubRoot: hub, modelID: cdn.modelID, r2Prefix: cdn.prefix) }
    private func partData(_ cdn: FakeCDN, _ name: String) throws -> Data { try Data(contentsOf: staging(cdn).appendingPathComponent(name + ".part")) }

    // MARK: Manifest binding

    func testManifestIsBoundToTheCatalog() throws {
        let cdn = FakeCDN.standard()
        let record = try CatalogDownloadRecord.find(modelID: cdn.modelID, in: cdn.catalogJSON)
        XCTAssertNoThrow(try ModelManifest.parse(cdn.manifestJSON, matching: record))

        // A manifest that sums correctly and hashes itself consistently, but isn't the one the catalog published.
        let other = FakeCDN.standard(); other.files[1].data = FakeCDN.random(9 << 20, seed: 99)
        XCTAssertThrowsError(try ModelManifest.parse(other.manifestJSON, matching: record)) {
            guard case FastDownloadError.integrity = $0 else { return XCTFail("\($0)") }
        }
        // A wrong total.
        var bad = record; bad = CatalogDownloadRecord(modelID: bad.modelID, r2Prefix: bad.r2Prefix, totalSizeBytes: bad.totalSizeBytes + 1, aggregateSHA256: bad.aggregateSHA256)
        XCTAssertThrowsError(try ModelManifest.parse(cdn.manifestJSON, matching: bad))
    }

    func testAggregateIsSHA256OfRawDigestsInOrder() {
        let a = ModelManifest.File(path: "a", sha256: String(repeating: "ab", count: 32), sizeBytes: 1)
        let b = ModelManifest.File(path: "b", sha256: String(repeating: "01", count: 32), sizeBytes: 1)
        var h = SHA256(); h.update(data: Data(repeating: 0xab, count: 32)); h.update(data: Data(repeating: 0x01, count: 32))
        XCTAssertEqual(ModelManifest.aggregate(of: [a, b]), h.finalize().map { String(format: "%02x", $0) }.joined())
        XCTAssertNotEqual(ModelManifest.aggregate(of: [b, a]), ModelManifest.aggregate(of: [a, b]))
    }

    func testRealPublishedManifestReproducesItsAggregate() throws {
        // Captured from the live CDN: the aggregate really is SHA-256 over the raw per-file digests in order.
        let url = try XCTUnwrap(Bundle.module.url(forResource: "manifest-gemma-real", withExtension: "json", subdirectory: "Fixtures"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let files = (object["files"] as! [[String: Any]]).map {
            ModelManifest.File(path: $0["path"] as! String, sha256: $0["sha256"] as! String, sizeBytes: ($0["size_bytes"] as! NSNumber).int64Value)
        }
        XCTAssertEqual(ModelManifest.aggregate(of: files), object["aggregate_sha256"] as? String)
    }

    func testUnsafeNamesAreRejected() {
        for bad in ["", "../x", "a/b", "/etc/passwd", ".hidden", "a..b", "a b", "naïve.json", String(repeating: "a", count: 200)] {
            XCTAssertFalse(ModelManifest.isSafeFileName(bad), bad)
        }
        for good in ["config.json", "model-00001-of-00004.safetensors", "chat_template.jinja", "v2"] { XCTAssertTrue(ModelManifest.isSafeFileName(good), good) }
        XCTAssertTrue(ModelManifest.isSafePrefix("v2/gemma-4-26b-qat-4bit--69619d858022/2026-11-13-qat-lattice8-r1"))
        XCTAssertFalse(ModelManifest.isSafePrefix("v2/../etc")); XCTAssertFalse(ModelManifest.isSafePrefix("/abs/path"))
    }

    func testManifestWithPathTraversalIsRejected() throws {
        let cdn = FakeCDN.standard()
        cdn.files[0].path = "../../.zshrc"
        let record = try CatalogDownloadRecord.find(modelID: cdn.modelID, in: cdn.catalogJSON)
        XCTAssertThrowsError(try ModelManifest.parse(cdn.manifestJSON, matching: record))
    }

    func testSignedCatalogArrayAndPublicEnvelopeAgreeForBonsai() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "catalog-real", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let array = try JSONSerialization.data(withJSONObject: XCTUnwrap(object["models"]))
        let model = "EigenLabs/Ternary-Bonsai-2-9B-MLX-2bit"
        XCTAssertTrue(ModelManifest.isSafePrefix(model))
        XCTAssertEqual(try CatalogDownloadRecord.find(modelID: model, in: data),
                       try CatalogDownloadRecord.find(modelID: model, in: array))
    }

    func testConflictingStagingPathsAreRejected() throws {
        for second in ["WEIGHTS", "weights.part"] {
            let cdn = FakeCDN()
            cdn.files = [("weights", Data([1])), (second, Data([2]))]
            let record = try CatalogDownloadRecord.find(modelID: cdn.modelID, in: cdn.catalogJSON)
            XCTAssertThrowsError(try ModelManifest.parse(cdn.manifestJSON, matching: record))
        }
    }

    func testPublicCatalogCannotReplaceSignedDigest() async throws {
        let cdn = FakeCDN()
        cdn.files = [("weights", Data([1]))]
        let signed = try CatalogDownloadRecord.find(modelID: cdn.modelID, in: cdn.catalogJSON)
        cdn.files = [("weights", Data([2]))]
        do {
            _ = try await downloader(cdn).run(modelID: cdn.modelID, signedRecord: signed)
            XCTFail("Should refuse the replacement")
        } catch FastDownloadError.integrity {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).path))
    }

    func testTransientErrorsDuringMetadataPrefixAndTailAreRetried() async throws {
        let cdn = FakeCDN()
        let source = Data(repeating: 7, count: 8 << 20)
        cdn.files = [("weights", source)]
        cdn.failGets = ["catalog", "manifest.json"]
        cdn.failStarts = [0, 7 * mib]
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try source.prefix(512 << 10).write(to: staging(cdn).appendingPathComponent("weights.part"))
        let outcome = try await downloader(cdn).run(modelID: cdn.modelID)
        XCTAssertEqual(outcome.fetchedBytes, 7 * mib - mib / 2)
        XCTAssertEqual(try partData(cdn, "weights"), source.prefix(7 << 20))
        XCTAssertEqual(cdn.streamCalls, 5)
    }

    func testExistingHiddenRevisionSkipsStaging() async throws {
        let cdn = FakeCDN()
        cdn.files = [("weights", Data([1]))]
        let revision = staging(cdn).deletingLastPathComponent().appendingPathComponent(".revision-123")
        try FileManager.default.createDirectory(at: revision, withIntermediateDirectories: true)
        do {
            _ = try await downloader(cdn).run(modelID: cdn.modelID)
            XCTFail("Already downloaded")
        } catch FastDownloadError.unsupported {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).path))
    }

    func testSymlinkInStagingIsRejected() async throws {
        let cdn = FakeCDN()
        cdn.files = [("weights", Data(repeating: 1, count: 8 << 20))]
        let target = hub.appendingPathComponent("other")
        try Data([7]).write(to: target)
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: staging(cdn).appendingPathComponent("weights.part"), withDestinationURL: target)
        do {
            _ = try await downloader(cdn).run(modelID: cdn.modelID)
            XCTFail("Unexpected link")
        } catch FastDownloadError.integrity {}
        XCTAssertEqual(try Data(contentsOf: target), Data([7]))
        XCTAssertEqual(cdn.streamCalls, 0)
    }

    func testStopBeforeProviderHandoffCancelsDownload() async throws {
        try XCTSkipIf(WrapperProviderService.providerDownloadIsRunning(), "Provider is downloading a model")
        let paths = AppPaths(home: hub, root: hub, controller: nil, config: nil, supportDirectory: hub,
                             modelRoots: [], logsDirectory: hub, mlxfastCheckout: nil)
        let service = WrapperProviderService(paths: paths)
        service.fastDownloadsEnabled = false
        do {
            _ = try await service.download(modelID: "facebook/opt-125m") { _ in service.cancelCurrentOperation() }
            XCTFail("A cancelled download must not reach the provider")
        } catch ProviderError.cancelled {}
    }

    func testOnlyTransientHTTPFailuresRetry() {
        for code in [408, 429, 503] {
            guard case .network = URLSessionRangeTransport.failure(for: code) else { return XCTFail("Expected retry") }
        }
        for code in [200, 302, 403, 404, 416] {
            guard case .unsupported = URLSessionRangeTransport.failure(for: code) else { return XCTFail("Expected fallback") }
        }
    }

    // MARK: Download behavior

    func testFreshDownloadLeavesAVerifiedPartMinusTheLastMiBAndSkipsSmallFiles() async throws {
        let cdn = FakeCDN.standard()
        let outcome = try await downloader(cdn).run(modelID: cdn.modelID)
        for name in ["model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"] {
            let source = cdn.files.first { $0.path == name }!.data
            let part = try partData(cdn, name)
            XCTAssertEqual(Int64(part.count), Int64(source.count) - mib, name)
            XCTAssertEqual(part, source.prefix(source.count - Int(mib)), name)
        }
        XCTAssertEqual(Set(outcome.preparedFiles), ["model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"])
        XCTAssertEqual(Set(outcome.skippedFiles), ["config.json", "tokenizer.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).appendingPathComponent("config.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).appendingPathComponent("config.json.part").path))
        XCTAssertEqual(outcome.fetchedBytes, Int64(21 << 20) - 2 * mib)
    }

    func testResumesFromAGoodPrefixAndFetchesOnlyTheRest() async throws {
        let cdn = FakeCDN.standard()
        let name = "model-00001-of-00002.safetensors", source = cdn.files[1].data
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try source.prefix(3 << 20).write(to: staging(cdn).appendingPathComponent(name + ".part"))
        let outcome = try await downloader(cdn).run(modelID: cdn.modelID)
        XCTAssertEqual(try partData(cdn, name), source.prefix(source.count - Int(mib)))
        // file 1 fetched only its remaining (9 - 1 - 3) MiB, file 2 fetched (12 - 1) MiB
        XCTAssertEqual(outcome.fetchedBytes, (5 + 11) * mib)
    }

    func testAPartialFileThatDoesntMatchTheCDNIsDiscarded() async throws {
        let cdn = FakeCDN.standard()
        let name = "model-00001-of-00002.safetensors", source = cdn.files[1].data
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try FakeCDN.random(2 << 20, seed: 200).write(to: staging(cdn).appendingPathComponent(name + ".part"))
        _ = try await downloader(cdn).run(modelID: cdn.modelID)
        XCTAssertEqual(try partData(cdn, name), source.prefix(source.count - Int(mib)))
    }

    func testAPartBeyondTheTargetIsTruncatedNotTrusted() async throws {
        let cdn = FakeCDN.standard()
        let name = "model-00001-of-00002.safetensors", source = cdn.files[1].data
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try source.prefix(source.count - Int(mib) + 4096).write(to: staging(cdn).appendingPathComponent(name + ".part"))
        _ = try await downloader(cdn).run(modelID: cdn.modelID)
        XCTAssertEqual(try partData(cdn, name), source.prefix(source.count - Int(mib)))
    }

    func testAFinishedFileIsLeftAlone() async throws {
        let cdn = FakeCDN.standard()
        let name = "model-00001-of-00002.safetensors"
        try FileManager.default.createDirectory(at: staging(cdn), withIntermediateDirectories: true)
        try cdn.files[1].data.write(to: staging(cdn).appendingPathComponent(name))
        let outcome = try await downloader(cdn).run(modelID: cdn.modelID)
        XCTAssertTrue(outcome.skippedFiles.contains(name))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).appendingPathComponent(name + ".part").path))
    }

    func testRecoversFromADroppedConnectionWithoutGapsOrDuplicates() async throws {
        let cdn = FakeCDN.standard(); cdn.dropOnce = true
        _ = try await downloader(cdn).run(modelID: cdn.modelID)
        for name in ["model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"] {
            let source = cdn.files.first { $0.path == name }!.data
            XCTAssertEqual(try partData(cdn, name), source.prefix(source.count - Int(mib)), name)
        }
    }

    func testCorruptedBytesFailVerificationAndAreDeleted() async throws {
        let cdn = FakeCDN.standard()
        var bad = cdn.files[1].data; bad[5 << 20] ^= 0xFF
        cdn.corrupted["model-00001-of-00002.safetensors"] = bad
        do {
            _ = try await downloader(cdn).run(modelID: cdn.modelID)
            XCTFail("should have failed")
        } catch FastDownloadError.integrity {
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging(cdn).appendingPathComponent("model-00001-of-00002.safetensors.part").path))
        }
    }

    func testRefusesAnUnapprovedHost() async {
        let cdn = FakeCDN.standard()
        let d = FastDownloader(transport: cdn, hubRoot: hub, cdnBase: URL(string: "https://evil.example.com")!, freeSpace: { _ in 1 << 40 })
        do { _ = try await d.run(modelID: cdn.modelID); XCTFail() } catch FastDownloadError.unsupported {} catch { XCTFail("\(error)") }
        let http = FastDownloader(transport: cdn, hubRoot: hub, cdnBase: URL(string: "http://models.darkbloom.ai")!, freeSpace: { _ in 1 << 40 })
        do { _ = try await http.run(modelID: cdn.modelID); XCTFail() } catch FastDownloadError.unsupported {} catch { XCTFail("\(error)") }
    }

    func testStopsBeforeWritingWhenTheDiskIsTooSmall() async {
        let cdn = FakeCDN.standard()
        do { _ = try await downloader(cdn, free: 1 << 20).run(modelID: cdn.modelID); XCTFail() }
        catch FastDownloadError.insufficientSpace {} catch { XCTFail("\(error)") }
        XCTAssertEqual(cdn.streamCalls, 0)
    }

    func testAModelThatAlreadyHasASnapshotIsLeftToTheProvider() async throws {
        let cdn = FakeCDN.standard()
        let snap = hub.appendingPathComponent(DownloadMonitor.cacheFolderName(cdn.modelID)).appendingPathComponent("snapshots/abcdef")
        try FileManager.default.createDirectory(at: snap, withIntermediateDirectories: true)
        do { _ = try await downloader(cdn).run(modelID: cdn.modelID); XCTFail() } catch FastDownloadError.unsupported {} catch { XCTFail("\(error)") }
    }

    func testAServerThatIgnoresRangeIsNeverAppended() async {
        let cdn = FakeCDN.standard(); cdn.ignoreRange = true
        do { _ = try await downloader(cdn).run(modelID: cdn.modelID); XCTFail() } catch FastDownloadError.network {} catch { XCTFail("\(error)") }
        let parts = (try? FileManager.default.contentsOfDirectory(atPath: staging(cdn).path)) ?? []
        for p in parts { XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: staging(cdn).appendingPathComponent(p).path)[.size] as? NSNumber)?.intValue ?? 0, 0, p) }
    }

    func testCancellationInterruptsASlowTransfer() async throws {
        let cdn = FakeCDN.standard(); cdn.chunkDelayNanos = 50_000_000      // ~4 s for the whole job if left alone
        let d = downloader(cdn)
        let started = Date()
        let task = Task { try await d.run(modelID: cdn.modelID) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("a cancelled run must not complete") }
        catch is CancellationError {} catch FastDownloadError.cancelled {} catch { XCTFail("\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5, "cancellation should stop the transfer promptly")
    }

    // MARK: Scanner vs the provider's real layout

    func testScannerRecognizesTheProvidersHiddenRevisionFolder() throws {
        // A real finished download lands in snapshots/.revision-<hash> (hidden). Skipping hidden folders made the app
        // blind to a model it had just downloaded.
        let fm = FileManager.default
        let done = hub.appendingPathComponent("models--gemma-4-26b-qat-4bit/snapshots/.revision-3a19")
        try fm.createDirectory(at: done, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: done.appendingPathComponent("model-00001-of-00004.safetensors"))
        try Data("{}".utf8).write(to: done.appendingPathComponent("config.json"))
        let found = LocalModelScanner(roots: [hub]).scan()
        XCTAssertEqual(found.map(\.id), ["gemma-4-26b-qat-4bit"])
        XCTAssertTrue(found.first?.manifestPresent ?? false)
        XCTAssertEqual(found.first?.sizeBytes, 4096 + 2)
    }

    func testCatalogScanUsesAliasesAndSkipsUnrelatedModels() throws {
        for name in ["vendor--new", "unrelated"] {
            let folder = hub.appendingPathComponent("models--\(name)/snapshots/.revision-123")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("model.safetensors"))
        }
        var item = ModelCatalogEntry(id: "new-model")
        item.aliases = ["Vendor/New"]
        let scanner = LocalModelScanner(roots: [hub])
        XCTAssertEqual(scanner.scan(matching: [item]).map(\.id), ["vendor/new"])
        XCTAssertTrue(scanner.scan(matching: []).isEmpty)
    }

    func testScannerIgnoresAnInProgressDownload() throws {
        let fm = FileManager.default
        let staging = hub.appendingPathComponent("models--gemma-4-26b-qat-4bit/snapshots/.local-staging-v2__x")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4096).write(to: staging.appendingPathComponent("model-00001-of-00004.safetensors.part"))
        try Data(repeating: 1, count: 4096).write(to: staging.appendingPathComponent("model-00004-of-00004.safetensors"))   // a finished shard, but the model isn't
        try Data("{}".utf8).write(to: staging.appendingPathComponent("config.json"))
        XCTAssertTrue(LocalModelScanner(roots: [hub]).scan().isEmpty, "a half-downloaded model must not look runnable")
    }
}
