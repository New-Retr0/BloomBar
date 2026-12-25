import XCTest
@testable import DarkbloomKit

/// Pins the numbers the Estimator page is built on: the base-reward tiers, how base reward and request earnings add up,
/// and the shape of the public supply/demand feed.
final class EstimateTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let parts = name.split(separator: ".")
        let url = try XCTUnwrap(Bundle.module.url(forResource: String(parts[0]), withExtension: String(parts[1]), subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// Tiers from Darkbloom's coordinator source: the largest tier a Mac's memory meets, nothing under 24 GB.
    func testBaseRewardTiersFollowTheCoordinatorsTable() {
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 64), 18)
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 63.9), 18, "a reported 63.9 GB is the 64 GB tier")
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 47), 12, "47 GB sits in the 32 GB tier; 48 jumps to $16")
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 48), 16)
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 16), 0)
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: 512), 40)
    }

    /// The case that started this: a 64 GB M5 Pro earned ~$16 in under a month, which the old estimator ($0.43/day) couldn't explain.
    func testA64GBMacIsEstimatedAsBaseRewardPlusItsMedianUsage() throws {
        let usage = UsageEstimate(typicalPerDay: 0.059, upperPerDay: 0.43)
        let full = RevenueEstimate(baseMonthlyUSD: BaseReward.monthlyUSD(memoryGB: 64), usage: usage, hoursPerDay: 24)
        XCTAssertEqual(full.baseMonthlyUSD, 18, accuracy: 1e-9)
        XCTAssertEqual(full.typicalMonthlyUSD, 18 + 0.059 * 30, accuracy: 1e-9)
        XCTAssertEqual(full.floorMonthlyUSD, 18, accuracy: 1e-9, "the floor is the base reward alone")
        XCTAssertEqual(full.upperMonthlyUSD, 18 + 0.43 * 30, accuracy: 1e-9)
        XCTAssertGreaterThan(full.baseShareOfTypical, 0.9, "for a Mac like this the base reward is nearly all of it")

        let half = RevenueEstimate(baseMonthlyUSD: 18, usage: usage, hoursPerDay: 12)
        XCTAssertEqual(half.typicalMonthlyUSD, full.typicalMonthlyUSD / 2, accuracy: 1e-9, "both parts scale with hours")
    }

    func testBaseRewardIsLeftOutWhenThereIsNone() {
        let est = RevenueEstimate(baseMonthlyUSD: 0, usage: UsageEstimate(typicalPerDay: 4.19), hoursPerDay: 24)
        XCTAssertEqual(est.typicalMonthlyUSD, 4.19 * 30, accuracy: 1e-9)
        XCTAssertEqual(est.baseShareOfTypical, 0)
    }

    /// One day can be unusual (the same cell has read $0.06 and $0.16 on different days), so saved days are averaged once there are enough.
    func testSavedDaysAreAveragedOnlyOnceThereAreThreeOfThem() throws {
        let cell = PeerCell(modelID: "m", chip: "C", machines: 40, medianUSDPerDay: 0.059, meanUSDPerDay: 0.07, servingMachines: 19)
        let oneDay = try XCTUnwrap(UsageEstimate.make(cell: cell, savedMedians: [0.16, 0.10]))
        XCTAssertEqual(oneDay.typicalPerDay, 0.059, "two saved days aren't enough: today's feed stands alone")
        XCTAssertEqual(oneDay.daysObserved, 1)
        let averaged = try XCTUnwrap(UsageEstimate.make(cell: cell, savedMedians: [0.16, 0.06, 0.10]))
        XCTAssertEqual(averaged.typicalPerDay, (0.16 + 0.06 + 0.10) / 3, accuracy: 1e-9)
        XCTAssertEqual(averaged.daysObserved, 3)
        XCTAssertEqual(averaged.lowPerDay, 0.06); XCTAssertEqual(averaged.highPerDay, 0.16)
    }

    /// Pins the shape of `GET /v1/network/models` (captured live 2026-11-22) and the alias the feed uses for Gemma.
    func testTheRealSupplyAndDemandFeedParsesAndLoadedIsNotBusy() throws {
        let economics = try XCTUnwrap(NetworkEconomics.parse(try fixture("network-models-7d-real.json")))
        XCTAssertEqual(economics.window, "7d")
        let gemma = try XCTUnwrap(economics.model("gemma-4-26b-qat-4bit"), "the catalog's 4-bit id maps to the feed's aggregate 'gemma-4-26b'")
        XCTAssertEqual(try XCTUnwrap(gemma.avgLoadedMachines), 460.6, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(gemma.busyShare), 0.136, accuracy: 0.001, "only ~14% of loaded machines were busy")
        XCTAssertLessThan(try XCTUnwrap(gemma.unmetShare), 0.05)
        let glm = try XCTUnwrap(economics.model("glm-5.3-flash"))
        XCTAssertEqual(glm.status, "needs_machines")
        XCTAssertGreaterThan(try XCTUnwrap(glm.unmetShare), 0.5)
        // At list prices a loaded Gemma machine averages ~$1.24 a day fleet-wide — far above what an M5 Pro's median machine sees.
        let price = PublicPrice(modelID: "gemma-4-26b", inputUSDPerMillion: 0.05, outputUSDPerMillion: 0.19)
        XCTAssertEqual(try XCTUnwrap(gemma.fleetUSDPerLoadedMachineDay(price: price)), 1.24, accuracy: 0.02)
    }

    /// The wrapper's `serving_now` now carries a busy count next to the loaded count. Without it, "loaded" and "serving" blur together.
    func testBusyIsReadSeparatelyFromLoadedAndNeverExceedsIt() throws {
        let json = """
        {"model_earnings":{"window":"7d","by_chip_window":"24h","models":[{"id":"gemma","earnings_micro_usd":"1000000",
         "by_chip":[{"chip":"Apple M5 Pro","machines":40,"median_micro_usd_per_machine_day":"59000","mean_micro_usd_per_machine_day":"71000"}]}]},
         "serving_now":[{"chip":"Apple M5 Pro","model":"gemma","machines":19,"busy":1}]}
        """
        let cell = try XCTUnwrap(PeerEarnings.parse(json)?.cells.first)
        XCTAssertEqual(cell.servingMachines, 19); XCTAssertEqual(cell.busyMachines, 1)
        // A feed without busy counts leaves them unknown rather than zero.
        let older = try XCTUnwrap(PeerEarnings.parse(json.replacingOccurrences(of: ",\"busy\":1", with: ""))?.cells.first)
        XCTAssertNil(older.busyMachines)
    }

    /// A cache written before `busyMachines` existed must still load, or every saved day of history would silently vanish.
    func testPeerCellsSavedBeforeBusyCountsStillDecode() throws {
        let old = #"{"modelID":"m","chip":"C","machines":10,"medianUSDPerDay":0.1,"meanUSDPerDay":0.2,"servingMachines":4}"#
        let cell = try JSONDecoder().decode(PeerCell.self, from: Data(old.utf8))
        XCTAssertEqual(cell.servingMachines, 4); XCTAssertNil(cell.busyMachines)
    }

    /// The wrapper reports each chip's median memory so "what if I had an M5 Ultra" doesn't assume this Mac's 64 GB.
    func testTheFeedCarriesTypicalMemoryPerChip() throws {
        let json = """
        {"model_earnings":{"window":"7d","by_chip_window":"24h","models":[{"id":"gemma","earnings_micro_usd":"1000000",
         "by_chip":[{"chip":"Apple M5 Ultra","machines":40,"median_micro_usd_per_machine_day":"4000000","mean_micro_usd_per_machine_day":"4000000"}]}]},
         "chip_memory":[{"chip":"Apple M5 Ultra","memory_gb":256},{"chip":"Apple M5 Pro","memory_gb":64}]}
        """
        let peer = try XCTUnwrap(PeerEarnings.parse(json))
        XCTAssertEqual(peer.chipMemoryGB?["Apple M5 Ultra"], 256)
        XCTAssertEqual(BaseReward.monthlyUSD(memoryGB: try XCTUnwrap(peer.chipMemoryGB?["Apple M5 Ultra"])), 30, "256 GB sits in the 192 GB tier")
        XCTAssertNil(PeerEarnings.parse(json.replacingOccurrences(of: "\"chip_memory\"", with: "\"other\""))?.chipMemoryGB, "an older feed leaves it unknown")
    }
}

/// The wrapper prints drain notices (JSON lines of their own) before the tuner's result; taking "first { to last }" made one
/// invalid document, so a tune that worked was reported as failed.
final class TuneResultTests: XCTestCase {
    func testResultIsTheLastJSONLineEvenAfterOtherJSON() throws {
        let output = """
        Provider is idle; drain complete
        {"coordinator_acknowledged":true,"in_flight":0,"reason":"drained"}
        {"modelID":"gemma-4-26b-qat-4bit","selectedWidth":6,"testedWidths":[1,2,4,6,8],"baselineP95TTFT":null,"selectedP95TTFT":null,"decodeTokensPerSecond":176.0,"reason":"Width 8 didn't fit","measuredAt":"2026-11-23T07:29:15Z"}
        """
        let profile = try XCTUnwrap(ConcurrencyProfile.parse(output: output))
        XCTAssertEqual(profile.selectedWidth, 6)
        XCTAssertEqual(profile.reason, "Width 8 didn't fit")
        XCTAssertNil(ConcurrencyProfile.parse(output: "{\"in_flight\":0}\nno result here"))
    }
}
