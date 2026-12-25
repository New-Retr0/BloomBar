import XCTest
import DarkbloomKit

final class GPUReadingTests: XCTestCase {
    func testMissingOrInvalidValues() {
        let value = GPUReading(cores: 0, utilization: .nan, renderer: -1, tiler: 101)
        XCTAssertNil(value.cores)
        XCTAssertNil(value.utilization)
        XCTAssertNil(value.renderer)
        XCTAssertNil(value.tiler)
        let idle = GPUReading(cores: 20, utilization: 0, renderer: nil, tiler: 100)
        XCTAssertEqual(idle.cores, 20)
        XCTAssertEqual(idle.utilization, 0)
        XCTAssertEqual(idle.tiler, 100)
    }
}
