#if !DEBUG
import XCTest
import DarkbloomKit

/// Run with scripts/test-performance.sh. Compare paired workloads on this
/// runner so scheduler noise and differences between Macs matter less.
final class PerformanceRegressionTests: XCTestCase {
    private func compare(_ name: String, fast: () -> Int, reference: () -> Int, expected: Int) {
        func milliseconds(_ work: () -> Int) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = work()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(result, expected, name)
            return Double(elapsed) / 1_000_000
        }

        // Warm both paths and alternate the order to avoid always measuring
        // the first run with a cold filesystem or a lower CPU clock.
        XCTAssertEqual(reference(), expected)
        XCTAssertEqual(fast(), expected)
        var quick = [Double](), full = [Double]()
        for i in 0..<5 {
            if i.isMultiple(of: 2) {
                quick.append(milliseconds(fast))
                full.append(milliseconds(reference))
            } else {
                full.append(milliseconds(reference))
                quick.append(milliseconds(fast))
            }
        }
        let median = quick.sorted()[2]
        let baseline = full.sorted()[2]
        print(String(format: "BENCH %@ %.3f ms vs %.3f ms full work (%.1fx)", name, median, baseline, baseline / max(0.000001, median)))
        XCTAssertLessThanOrEqual(median * 3, baseline, "\(name) lost its advantage over a full recomputation")
    }

    func testTwentyFourHoursOfEarnings() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // End the day one second before midnight. All 24 chart buckets and
        // rolling windows stay within their boundaries during the test.
        let end = Date(timeIntervalSince1970: 1_728_000_000 - 1)
        let ledger = EarningsLedger()
        for i in 0...8_640 {
            ledger.record(requests: i, tokens: i * 5, modelID: "m14",
                          at: end.addingTimeInterval(Double(i - 8_640) * 10))
        }
        let rates = [1.0, 2.0].map { rate in
            PublicPricing(prices: (0..<15).map { PublicPrice(modelID: "m\($0)", outputUSDPerMillion: rate) })
        }
        let reads = 24
        // Alternating the price changes the value of every sample, forcing
        // the same API to reprice every read. Constant rates allow reuse.
        func windows(_ changing: Bool) -> Int {
            var tokens = 0
            for i in 0..<reads {
                let now = end.addingTimeInterval(Double(i + 1) / 120)
                let pricing = rates[changing ? i % 2 : 0]
                for seconds in [60.0, 3600, 86400] {
                    tokens += ledger.window(seconds, pricing: pricing, now: now).tokens
                }
            }
            return tokens
        }
        func chart(_ changing: Bool) -> Int {
            var tokens = 0
            for i in 0..<reads {
                let now = end.addingTimeInterval(Double(i + 1) / 120)
                let pricing = rates[changing ? i % 2 : 0]
                tokens += ledger.hourlyBuckets(pricing: pricing, now: now, calendar: utc).reduce(0) { $0 + $1.tokens }
            }
            return tokens
        }
        compare("earnings-windows", fast: { windows(false) }, reference: { windows(true) },
                expected: reads * (6 + 360 + 8640) * 5)
        compare("hourly-chart", fast: { chart(false) }, reference: { chart(true) }, expected: reads * 8640 * 5)
    }

    func testScanOnlyCatalogModels() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for i in 0..<32 {
            let folder = root.appendingPathComponent("models--vendor--m\(i)/snapshots/.revision-1")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for j in 0..<12 {
                try Data([1]).write(to: folder.appendingPathComponent("w\(j).safetensors"))
            }
        }
        let scanner = LocalModelScanner(roots: [root])
        var entry = ModelCatalogEntry(id: "model")
        entry.aliases = ["vendor/m17"]
        let catalog = [entry]
        XCTAssertEqual(scanner.scan(matching: catalog).map(\.id), ["vendor/m17"])
        XCTAssertEqual(scanner.scan().count, 32)
        compare("model-scan", fast: {
            scanner.scan(matching: catalog).first?.fileCount ?? 0
        }, reference: {
            scanner.scan().first { $0.id == "vendor/m17" }?.fileCount ?? 0
        }, expected: 12)
    }
}
#endif
