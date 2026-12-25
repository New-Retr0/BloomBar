import XCTest
@testable import DarkbloomKit

final class EarningsReadTests: XCTestCase {
    func testRollingBoundaryBackwardClockAndRestore() {
        let ledger = EarningsLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: now.addingTimeInterval(-70))
        ledger.record(requests: 1, tokens: 12, modelID: "m", at: now.addingTimeInterval(-60))
        XCTAssertEqual(ledger.window(60, pricing: nil, now: now).tokens, 12)
        XCTAssertEqual(ledger.window(60, pricing: nil, now: now.addingTimeInterval(0.01)).tokens, 0)
        XCTAssertEqual(ledger.window(60, pricing: nil, now: now).tokens, 12)
        ledger.restore(from: [])
        XCTAssertEqual(ledger.window(60, pricing: nil, now: now).tokens, 0)
    }

    func testChartAndTotalsFollowNewPricesSamplesAndHours() {
        let ledger = EarningsLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.record(requests: 0, tokens: 0, modelID: "m", at: now.addingTimeInterval(-1))
        ledger.record(requests: 1, tokens: 10, modelID: "m", at: now)
        let prices = PublicPricing(prices: [PublicPrice(modelID: "m", outputUSDPerMillion: 2)])
        XCTAssertNil(ledger.window(3600, pricing: nil, now: now).usd)
        XCTAssertNil(ledger.hourlyBuckets(pricing: nil, now: now).last?.usd)
        XCTAssertEqual(ledger.window(3600, pricing: prices, now: now).usd, 0.00002)
        XCTAssertEqual(ledger.hourlyBuckets(pricing: prices, now: now).last?.usd, 0.00002)
        ledger.record(requests: 2, tokens: 15, modelID: "m", at: now)
        XCTAssertEqual(ledger.window(3600, pricing: prices, now: now).tokens, 15)
        XCTAssertEqual(ledger.hourlyBuckets(pricing: prices, now: now).last?.tokens, 15)
        XCTAssertEqual(ledger.hourlyBuckets(pricing: prices, now: now.addingTimeInterval(3600)).last?.tokens, 0)
        XCTAssertTrue(ledger.hourlyBuckets(hours: -1, pricing: prices, now: now).isEmpty)
    }
}
