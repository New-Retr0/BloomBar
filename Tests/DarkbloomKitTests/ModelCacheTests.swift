import XCTest
import DarkbloomKit

final class ModelCacheTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var model: URL { root.appendingPathComponent("models--org--model") }
    private var revision: URL { model.appendingPathComponent("snapshots/.revision-1") }
    private var scanner: LocalModelScanner { LocalModelScanner(roots: [root]) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: revision, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testLinkedWeightsMustResolveToNonemptyFileAndCountOnce() throws {
        let blob = model.appendingPathComponent("blob")
        let link = revision.appendingPathComponent("model.safetensors")
        try Data([0]).write(to: revision.appendingPathComponent("config.json"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: blob)
        XCTAssertTrue(scanner.scan().isEmpty)
        try Data().write(to: blob)
        XCTAssertTrue(scanner.scan().isEmpty)
        try Data([1, 2]).write(to: blob)
        let entry = try XCTUnwrap(scanner.scan().first)
        XCTAssertTrue(entry.manifestPresent)
        XCTAssertEqual(entry.fileCount, 2)
        XCTAssertEqual(entry.sizeBytes, 3)
    }

    func testPartialBlobLinkAndWeightsOutsideSnapshotsAreIgnored() throws {
        let partial = model.appendingPathComponent("blob.incomplete")
        try Data([1]).write(to: partial)
        try Data([1]).write(to: model.appendingPathComponent("unused.safetensors"))
        try FileManager.default.createSymbolicLink(at: revision.appendingPathComponent("model.safetensors"),
                                                    withDestinationURL: partial)
        XCTAssertTrue(scanner.scan().isEmpty)
    }

    func testProgressIncludesStagingWhileFinishedSnapshotExcludesIt() throws {
        let staging = model.appendingPathComponent("snapshots/.local-staging-v2__1")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: staging.appendingPathComponent("model.safetensors"))
        try Data([1]).write(to: staging.appendingPathComponent("config.json"))
        try Data([0]).write(to: revision.appendingPathComponent("model.safetensors.part"))
        try Data().write(to: revision.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(scanner.scan().isEmpty)
        try Data([1]).write(to: revision.appendingPathComponent("model.safetensors"))
        let entry = try XCTUnwrap(scanner.scan().first)
        XCTAssertFalse(entry.manifestPresent)
        XCTAssertEqual(entry.sizeBytes, 1)
        XCTAssertEqual(DownloadMonitor.bytesOnDisk(names: ["org/model", "org/model"], roots: [root, root]), 5)
    }
}
