import DarkbloomKit
import XCTest

final class MetricsRecoveryTests: XCTestCase {
    func testInterruptedLastLineDoesNotLoseNextSample() throws {
        for suffix in ["", "\n{"] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let original = MetricsStore(directory: dir)
            original.append(PerformanceSample(timestamp: Date(), tokens: 1))
            var bytes = try Data(contentsOf: original.metricsURL)
            bytes.removeLast()
            bytes.append(contentsOf: suffix.utf8)
            try bytes.write(to: original.metricsURL)
            MetricsStore(directory: dir).append(PerformanceSample(timestamp: Date(), tokens: 2))
            XCTAssertEqual(MetricsStore(directory: dir).samples().map(\.tokens), [1, 2])
        }
    }
}
