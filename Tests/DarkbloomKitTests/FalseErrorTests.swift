import XCTest
@testable import DarkbloomKit

/// Things that had worked but were shown as failures (reported 2026-11-24).
final class FalseErrorTests: XCTestCase {
    /// A stand-in controller: `start` succeeds, `status` fails the first `badReads` times.
    private func service(badReads: Int) throws -> WrapperProviderService {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("false-error-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("controller")
        try """
        #!/bin/sh
        [ "$1" = start ] && exit 0
        n=$(cat "\(dir.path)/reads" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "\(dir.path)/reads"
        [ $n -le \(badReads) ] && { echo "jq: invalid JSON text" >&2; exit 2; }
        echo '{"running":true,"phase":"ready"}'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let paths = AppPaths(home: dir, root: dir, controller: script, config: nil, supportDirectory: dir, modelRoots: [],
                             logsDirectory: dir, mlxfastCheckout: nil)
        return WrapperProviderService(paths: paths)
    }

    func testAStartThatWorkedSurvivesAStatusReadThatDoesNot() async throws {
        let snapshot = try await service(badReads: 2).start()
        XCTAssertTrue(snapshot.running)
    }

    func testIfTheStatusNeverReadsItIsSaidToHaveGoneThrough() async throws {
        do { _ = try await service(badReads: 99).start(); XCTFail("expected an unreadable status") }
        catch let error as ProviderError { XCTAssertEqual(error, .statusUnreadableAfterSuccess("Start")) }
    }

    /// With a model loaded the provider doesn't judge a cold load. That showed as a failed check and flagged the base reward.
    func testAnUnjudgedCapacityCheckIsNotAFailure() {
        var report = CapacityReport()
        report.diagnostic = .init(admission: "unknown")
        guard case .notJudged = CapacityPlanner.outcome(report: report, target: nil, targetIsLocal: false) else { return XCTFail("unknown must not be a failure") }
        report.diagnostic = .init(admission: "fail")
        guard case .failed = CapacityPlanner.outcome(report: report, target: nil, targetIsLocal: false) else { return XCTFail("an explicit no is a failure") }
    }

    func testTheOperationLogKeepsTheMessageButNeverAccountLinkingOutput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oplog-\(UUID().uuidString)")
        let log = OperationLog(directory: dir)
        log.record(.startProvider, outcome: "failed", message: "Bootstrap failed: 119\nService is disabled")
        log.record(.linkAccount, outcome: "failed", message: "enter code ABCD-1234")
        let text = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertTrue(text.contains("startProvider\tfailed\tBootstrap failed: 119 | Service is disabled"))
        XCTAssertTrue(text.contains("linkAccount\tfailed"))
        XCTAssertFalse(text.contains("ABCD-1234"))
    }
}
