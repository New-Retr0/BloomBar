import XCTest
@testable import DarkbloomKit

/// Requests are paid for the prompt as well as the reply. Pricing replies alone made this Mac's tracked revenue read about
/// a third of what its own counters are worth at list price.
final class PromptPricingTests: XCTestCase {
    private let gemma = PublicPrice(modelID: "gemma-4-26b-qat-4bit", inputUSDPerMillion: 0.05, outputUSDPerMillion: 0.19,
                                    cacheReadUSDPerMillion: 0.0125)

    /// One real provider session (counters read from the daemon's own state): 652,213 reply tokens, 6,336,719 prompt
    /// tokens of which 419,840 were served from cache.
    func testARealSessionIsWorthAboutThreeAndAHalfTimesItsRepliesAlone() throws {
        let replies = try XCTUnwrap(gemma.value(outputTokens: 652_213))
        let all = try XCTUnwrap(gemma.value(outputTokens: 652_213, promptTokens: 6_336_719, cachedTokens: 419_840))
        XCTAssertEqual(replies, 0.1239, accuracy: 0.001)
        XCTAssertEqual(all, 0.4252, accuracy: 0.001)
        XCTAssertGreaterThan(all / replies, 3.3)
    }

    func testAnUnknownRateIsNilNotZero() {
        let outputOnly = PublicPrice(modelID: "m", outputUSDPerMillion: 0.19)
        XCTAssertNotNil(outputOnly.value(outputTokens: 1_000))
        XCTAssertNil(outputOnly.value(outputTokens: 1_000, promptTokens: 1_000))
        // An older saved copy without a cache rate prices cached tokens at the input rate rather than dropping them.
        let noCache = PublicPrice(modelID: "m", inputUSDPerMillion: 0.05, outputUSDPerMillion: 0.19)
        XCTAssertEqual(try XCTUnwrap(noCache.value(outputTokens: 0, promptTokens: 1_000_000, cachedTokens: 400_000)), 0.05, accuracy: 1e-9)
    }

    func testTheLedgerPricesPromptDeltasAndStartsFromTheFirstReading() throws {
        let pricing = PublicPricing(prices: [gemma])
        let ledger = EarningsLedger()
        let t0 = Date()
        ledger.record(requests: 10, tokens: 1_000, promptTokens: 50_000, cachedTokens: 10_000, modelID: gemma.modelID, at: t0)
        ledger.record(requests: 20, tokens: 3_000, promptTokens: 250_000, cachedTokens: 60_000, modelID: gemma.modelID, at: t0.addingTimeInterval(10))
        let window = ledger.window(60, pricing: pricing, now: t0.addingTimeInterval(11))
        XCTAssertEqual(window.promptTokens, 200_000)
        XCTAssertEqual(window.cachedTokens, 50_000)
        // 2,000 reply + 150,000 uncached prompt + 50,000 cached prompt
        XCTAssertEqual(try XCTUnwrap(window.usd), 2_000 * 0.19e-6 + 150_000 * 0.05e-6 + 50_000 * 0.0125e-6, accuracy: 1e-9)
    }

    func testAPerHourRateRestsOnlyOnTimePricedWithPrompts() throws {
        let tracker = UsageTracker(calendar: Calendar(identifier: .gregorian))
        let t0 = Date()
        // Two hours measured the old way (replies only), then two the new way.
        for i in 0...120 { tracker.record(.init(online: true, serving: false, usd: 0.001, includesPrompt: false), at: t0.addingTimeInterval(Double(i) * 60)) }
        for i in 121...240 { tracker.record(.init(online: true, serving: false, usd: 0.004, includesPrompt: true), at: t0.addingTimeInterval(Double(i) * 60)) }
        let rate = try XCTUnwrap(tracker.measuredRate(minimumHours: 1, now: t0.addingTimeInterval(241 * 60)))
        XCTAssertEqual(rate.usdPerHour, 0.004 * 60, accuracy: 0.02)    // $0.24 an hour, not diluted by the old $0.06
        XCTAssertEqual(rate.hours, 2, accuracy: 0.05)
    }
}
