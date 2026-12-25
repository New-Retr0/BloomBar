import XCTest
import DarkbloomKit
@testable import DarkbloomControl

final class SwitchMemoryTests: XCTestCase {
    private func budget(_ snapshot: ProviderSnapshot = ProviderSnapshot(), current: Bool = true,
                        free: Double? = 8, report: CapacityReport? = nil) -> ModelMemoryBudget {
        ModelMemoryBudget(physicalGB: 32, reclaimableGB: free, metalLimitGB: 25, snapshot: snapshot,
                          current: current, report: report)
    }

    func testOnlyFreshWarmProviderCanReturnActiveMemory() {
        var s = ProviderSnapshot()
        s.running = true
        s.state.fresh = true
        s.state.pidMatches = true
        s.memory.gpuActiveGB = 12
        s.memory.gpuCacheGB = 6
        s.memory.capFraction = 0.875
        XCTAssertEqual(budget(s).availableGB, 4)
        s.warmModels = ["a"]
        XCTAssertEqual(budget(s).availableGB, 16)
        XCTAssertEqual(budget(s, current: false).availableGB, 4)
        s.state.pidMatches = false
        XCTAssertEqual(budget(s).availableGB, 4)
        s.state.pidMatches = true
        s.state.fresh = false
        XCTAssertEqual(budget(s).availableGB, 4)
    }

    func testWorkingSetLimitAndLargerExplicitReserve() {
        let report = CapacityReport.decode(#"{"reserve_gb":7,"cap_fraction":0.875}"#)
        XCTAssertEqual(budget(free: 30, report: report).availableGB, 18)
        XCTAssertEqual(budget(free: 3, report: report).availableGB, 0)
        XCTAssertNil(budget(free: nil, report: report).availableGB)
    }

    func testPairUsesBothSizesAndProviderHeadroom() {
        var s = ProviderSnapshot()
        s.memory.loadHeadroomGB = 3
        var a = ModelCatalogEntry(id: "a", totalSizeBytes: 4 << 30, estimatedMemoryGB: 5)
        a.localSizeBytes = 5 << 30
        let b = ModelCatalogEntry(id: "b", totalSizeBytes: 2 << 30, estimatedMemoryGB: 6)
        let sample = budget(s)
        XCTAssertEqual(sample.estimate([a]).neededGB, 8)
        XCTAssertFalse(sample.estimate([a]).tight)
        XCTAssertEqual(sample.estimate([a, b]).neededGB, 14)
        XCTAssertTrue(sample.estimate([a, b]).tight)
    }

    func testUnknownSizeNeverUsesMachineMinimumOrPartialTotal() {
        let a = ModelCatalogEntry(id: "a", estimatedMemoryGB: 3)
        let b = ModelCatalogEntry(id: "b", minRAMGB: 24)
        XCTAssertNil(budget().estimate([a, b]).neededGB)
        XCTAssertFalse(budget(free: nil).estimate([a]).tight)
    }
}
