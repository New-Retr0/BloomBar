import XCTest
@testable import DarkbloomKit

final class ProcessOutputTests: XCTestCase {
    // Output calls its observer synchronously on the draining thread.
    private final class Lines: @unchecked Sendable {
        var values: [String] = []
    }

    func testSplitScalarsAndFinalUnterminatedLine() {
        let output = ProcessRunner.Output(limit: 128)
        let lines = Lines()
        let text = "準備 ⠿ 42%\n\nDone 🎄"
        for byte in text.utf8 {
            output.append([byte][...]) { lines.values.append($0) }
        }
        output.flush { lines.values.append($0) }
        output.flush { lines.values.append($0) }
        XCTAssertEqual(lines.values, ["準備 ⠿ 42%", "Done 🎄"])
        XCTAssertEqual(output.text, text)
    }

    func testBurstSkipsOldLinesAndKeepsPartialTail() {
        let output = ProcessRunner.Output(limit: 4)
        let lines = Lines()
        output.append(Array("skip".utf8)[...]) { lines.values.append($0) }
        let burst = (1...3000).map { "\($0)\n\n" }.joined() + "par"
        output.append(Array(burst.utf8)[...]) { lines.values.append($0) }
        output.append(Array("tial\n".utf8)[...]) { lines.values.append($0) }
        XCTAssertEqual(lines.values, (2993...3000).map(String.init) + ["partial"])
        XCTAssertEqual(output.text, "skip\n[output truncated]")
    }

    func testLongLineAndMalformedByteDoNotLoseLaterProgress() {
        let output = ProcessRunner.Output(limit: 64)
        let lines = Lines()
        let block = [UInt8](repeating: 65, count: 65_536)
        for _ in 0..<32 { output.append(block[...]) { lines.values.append($0) } }
        output.append([10, 255, 10, 66, 10][...]) { lines.values.append($0) }
        XCTAssertEqual(lines.values, [String(repeating: "A", count: 240), "�", "B"])
        XCTAssertEqual(output.text, String(repeating: "A", count: 64) + "\n[output truncated]")
    }
}
