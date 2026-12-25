import Combine
import XCTest
import DarkbloomKit
@testable import DarkbloomControl

final class EstimatorCacheTests: XCTestCase {
    @MainActor func testSliderKeepsRankingAndChangingChipOrClearingHistoryUpdatesIt() async {
        let model = AppModel.demo(.serving, operationDelay: 0)
        defer { model.earnings.flushMetrics(); try? FileManager.default.removeItem(at: model.paths.supportDirectory) }
        let est = model.estimator
        await model.models.refresh()
        await est.refresh()
        let ranked = est.rankedWithData
        XCTAssertFalse(ranked.isEmpty)
        XCTAssertNotNil(est.trackedUsdPerOnlineHour)
        let fullDay = est.estimate?.typicalMonthlyUSD
        est.hoursPerDay = 12
        XCTAssertEqual(est.rankedWithData, ranked)
        XCTAssertNotEqual(est.estimate?.typicalMonthlyUSD, fullDay)
        est.chipOverride = "Apple M5 Ultra"
        XCTAssertFalse(est.rankedWithData.isEmpty)
        XCTAssertEqual(est.rankedWithData.first?.cell?.chip, "Apple M5 Ultra")
        est.chipOverride = nil
        XCTAssertEqual(est.rankedWithData, ranked)

        model.earnings.clearSavedHistory()
        XCTAssertFalse(est.hasTrackedActivity)
        XCTAssertNil(est.trackedUsdPerOnlineHour)
        XCTAssertTrue(est.rankedWithData.allSatisfy { ($0.usage?.daysObserved ?? 0) <= 1 })
    }

    @MainActor func testPollPublishesUsageOnceAndSkipsUnchangedSchedule() {
        let model = AppModel.demo(.serving, operationDelay: 0)
        defer { model.earnings.flushMetrics(); try? FileManager.default.removeItem(at: model.paths.supportDirectory) }
        var earningsUpdates = 0
        var estimatorUpdates = 0
        let earnings = model.earnings.objectWillChange.sink { earningsUpdates += 1 }
        let estimator = model.estimator.objectWillChange.sink { estimatorUpdates += 1 }
        withExtendedLifetime((earnings, estimator)) {
            model.earnings.record(FixtureProviderService.snapshot(for: .serving))
            model.estimator.scheduleChanged()
            XCTAssertEqual(earningsUpdates, 1)
            XCTAssertEqual(estimatorUpdates, 0)
        }
    }
}
