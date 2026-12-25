import XCTest
@testable import DarkbloomControl

final class VisibilityTests: XCTestCase {
    @MainActor func testSamplingFollowsVisiblePagesAndPollsSlowDownWhenCovered() async {
        let model = AppModel.demo(.serving, operationDelay: 0)
        defer {
            model.earnings.flushMetrics()
            try? FileManager.default.removeItem(at: model.paths.supportDirectory)
        }
        model.uiVisibilityChanged(.popover, visible: true)
        XCTAssertTrue(model.telemetry.visible)
        model.setScreensAsleep(true)
        XCTAssertFalse(model.telemetry.visible)
        XCTAssertEqual(model.provider.pollInterval, 20)
        model.setScreensAsleep(false)
        XCTAssertTrue(model.telemetry.visible)
        model.showInline(.earnings)
        XCTAssertFalse(model.telemetry.visible)
        XCTAssertEqual(model.provider.pollInterval, 10)
        model.uiVisibilityChanged(.details, visible: true)
        XCTAssertTrue(model.telemetry.visible)
        model.uiVisibilityChanged(.popover, visible: false)
        model.setDetailsOccluded(true)
        XCTAssertFalse(model.telemetry.visible)
        XCTAssertEqual(model.provider.pollInterval, 20)
        model.setDetailsOccluded(false)
        XCTAssertTrue(model.telemetry.visible)
        XCTAssertEqual(model.provider.pollInterval, 10)
        model.lastWindowSection = .schedule
        XCTAssertFalse(model.telemetry.visible)
        model.uiVisibilityChanged(.details, visible: false)
        XCTAssertEqual(model.provider.pollInterval, 20)
        await Task.yield()
    }
}
