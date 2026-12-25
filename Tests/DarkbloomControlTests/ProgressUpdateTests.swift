import XCTest
import Combine
@testable import DarkbloomControl

final class ProgressUpdateTests: XCTestCase {
    @MainActor func testIdenticalProgressOnlyPublishesOnce() async {
        let center = OperationCenter()
        await center.perform(.download, title: "Test", detail: "Starting") {
            var updates = 0
            let observation = center.$current.dropFirst().sink { _ in updates += 1 }
            defer { observation.cancel() }
            for _ in 0..<100 { center.report(detail: "Downloaded 20%") }
            XCTAssertEqual(updates, 1)
            XCTAssertEqual(center.current.fraction, 0.2)
            center.report(detail: "Progress", fraction: .nan)
            XCTAssertEqual(center.current.fraction, 0.2)
        }
    }
}
