import XCTest
@testable import DarkbloomKit

final class MemoryUsersTests: XCTestCase {
    // Shaped like real `top -l 1 -o mem -n 80 -stats pid,mem,command` output from a 64 GB Mac running Docker Desktop.
    private let topSample = """
    Processes: 812 total, 4 running, 808 sleeping, 3956 threads
    2026/11/22 00:20:11
    Load Avg: 2.1, 2.0, 2.1
    MemRegions: 703569 total, 9313M resident, 481M private, 6904M shared.
    PhysMem: 62G used (7169M wired, 17G compressor), 1063M unused.
    VM: 205T vsize, 4528M framework vsize, 0(0) swapins, 0(0) swapouts.

    PID    MEM    COMMAND
    4686   20G    com.docker.sailo
    430    1448M  WindowServer
    63895  779M   Claude Helper (R
    21269  643M+  Mail
    63868  438M-  Claude Helper
    69224  431M   Discord Helper (
    7621   418M   Vorssaint
    9      12K    tiny
    """

    private let psSample = """
      4686     4355 /Users/someone/Applications/Docker.app/Contents/MacOS/com.docker.sailor
       430        1 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
     63895    63858 /Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)
     63868    63858 /Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper
     21269        1 /System/Applications/Mail.app/Contents/MacOS/Mail
     69224    68250 /Applications/Discord.app/Contents/Frameworks/Discord Helper (Renderer).app/Contents/MacOS/Discord Helper (Renderer)
    """

    func testReclaimableMemory() {
        XCTAssertEqual(MemoryInfo.availablePages(free: 100, inactive: 150, speculative: 30, external: 80, purgeable: 10), 250)
        XCTAssertEqual(MemoryInfo.availablePages(free: 100, inactive: 20, speculative: 30, external: 150, purgeable: 10), 230)
        XCTAssertEqual(MemoryInfo.availablePages(free: 1, inactive: 0, speculative: 2, external: 4, purgeable: 0), 4)
        let report = CapacityReport.decode(#"{"cap_fraction":0.95,"reserve_gb":3.2,"required_gb":26.6}"#)
        XCTAssertEqual(report?.reserveGb, 3.2)
        XCTAssertEqual(report?.capFraction, 0.95)
        XCTAssertEqual(report?.requiredGb, 26.6)
    }

    func testByteUnits() {
        XCTAssertEqual(MemoryUsers.parseBytes("20G"), 20 << 30)
        XCTAssertEqual(MemoryUsers.parseBytes("1448M"), 1448 << 20)
        XCTAssertEqual(MemoryUsers.parseBytes("512K"), 512 << 10)
        XCTAssertEqual(MemoryUsers.parseBytes("900B"), 900)
        XCTAssertEqual(MemoryUsers.parseBytes("643M+"), 643 << 20, "top's trend markers are ignored")
        XCTAssertEqual(MemoryUsers.parseBytes("438M-"), 438 << 20)
        XCTAssertEqual(MemoryUsers.parseBytes("1.5G"), Int64(1.5 * 1024 * 1024 * 1024))
        XCTAssertNil(MemoryUsers.parseBytes("lots")); XCTAssertNil(MemoryUsers.parseBytes(""))
    }

    func testParsesTopRowsAndTheSystemSummary() {
        let parsed = MemoryUsers.parseTop(topSample)
        XCTAssertEqual(parsed.rows.count, 8)
        XCTAssertEqual(parsed.rows.first, MemoryUsers.TopRow(pid: 4686, bytes: 20 << 30, command: "com.docker.sailo"))
        XCTAssertEqual(parsed.rows[2].command, "Claude Helper (R", "a command with spaces stays whole")
        XCTAssertEqual(parsed.system?.usedBytes, 62 << 30)
        XCTAssertEqual(parsed.system?.wiredBytes, 7169 << 20)
        XCTAssertEqual(parsed.system?.compressedBytes, 17 << 30)
        XCTAssertEqual(parsed.system?.unusedBytes, 1063 << 20)
    }

    func testParsesTheProcessListIncludingPathsWithSpaces() {
        let paths = MemoryUsers.parseProcessList(psSample)
        XCTAssertEqual(paths[4686], "/Users/someone/Applications/Docker.app/Contents/MacOS/com.docker.sailor")
        XCTAssertEqual(paths[63895], "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)")
    }

    func testAppNamesUseTheOutermostBundle() {
        XCTAssertEqual(MemoryUsers.appName(forPath: "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)"), "Claude")
        XCTAssertEqual(MemoryUsers.appName(forPath: "/Users/x/Applications/Docker.app/Contents/MacOS/com.docker.sailor"), "Docker")
        XCTAssertEqual(MemoryUsers.appName(forPath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"), "WindowServer")
        XCTAssertEqual(MemoryUsers.appName(forPath: "node"), "node")
        XCTAssertEqual(MemoryUsers.appName(forPath: "/System/Library/Frameworks/Virtualization.framework/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"), "A virtual machine")
    }

    func testGroupsHelpersIntoTheirAppAndSortsBiggestFirst() {
        let rows = MemoryUsers.parseTop(topSample).rows
        let users = MemoryUsers.group(rows: rows, paths: MemoryUsers.parseProcessList(psSample), footprint: { _ in nil }, limit: 10)
        XCTAssertEqual(users.map(\.name), ["Docker", "WindowServer", "Claude", "Mail", "Discord", "Vorssaint"])
        let claude = users.first { $0.name == "Claude" }
        XCTAssertEqual(claude?.processCount, 2)
        XCTAssertEqual(claude?.bytes, (779 + 438) << 20, "two helpers summed")
        XCTAssertFalse(users.contains { $0.name == "tiny" }, "negligible apps are left out")
        XCTAssertEqual(MemoryUsers.group(rows: rows, paths: [:], footprint: { _ in nil }, limit: 2).count, 2)
    }

    func testPrefersTheExactFootprintOverTopsRoundedFigure() {
        // top says "20G"; Activity Monitor says 19.55 GB for the same process.
        let exact = Int64(19.55 * 1_073_741_824)
        let users = MemoryUsers.group(rows: MemoryUsers.parseTop(topSample).rows, paths: MemoryUsers.parseProcessList(psSample),
                                      footprint: { $0 == 4686 ? exact : nil }, limit: 3)
        XCTAssertEqual(users.first?.bytes, exact)
        XCTAssertEqual(users.first?.gigabytes ?? 0, 19.55, accuracy: 0.005)
        XCTAssertEqual(users[1].name, "WindowServer", "a process with no exact figure keeps top's value")
    }

    func testTheBiggestAppCoversTheShortfallOnlyIfItIsBigEnough() {
        let report = MemoryReport(users: [MemoryUser(name: "Docker", bytes: 20 << 30, processCount: 9), MemoryUser(name: "Mail", bytes: 1 << 30, processCount: 1)])
        XCTAssertEqual(report.userCovering(shortfallGB: 5.5)?.name, "Docker")
        XCTAssertNil(report.userCovering(shortfallGB: 25))
        XCTAssertNil(MemoryReport(users: []).userCovering(shortfallGB: 1))
        XCTAssertNotNil(MemoryUser(name: "Docker", bytes: 1, processCount: 1).hint)
        XCTAssertNil(MemoryUser(name: "Mail", bytes: 1, processCount: 1).hint)
    }

    func testParsesTheProvidersFailingCapacityMessage() {
        let real = "gemma-4-26b-qat-4bit needs ~26.6 GB but only 21.1 GB is usable now (5.5 GB short for preload). The `status` hardware budget is not live free RAM."
        let line = CapacityLine.parse(real)
        XCTAssertEqual(line?.modelID, "gemma-4-26b-qat-4bit")
        XCTAssertEqual(line?.neededGB, 26.6); XCTAssertEqual(line?.usableGB, 21.1); XCTAssertEqual(line?.shortfallGB, 5.5)
        // The older phrasing still parses, and a shortfall is derived when the provider doesn't state one.
        let old = CapacityLine.parse("mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now.")
        XCTAssertEqual(old?.usableGB, 19.6); XCTAssertNil(old?.shortfallGB)
        XCTAssertEqual(CapacityLine.parse("m needs ~30 GB; 21 GB usable now.")?.shortfallGB ?? 0, 9, accuracy: 0.001)
    }

    // MARK: Against this Mac (read-only)

    func testExactFootprintWorksForThisProcess() throws {
        let bytes = try XCTUnwrap(MemoryUsers.exactFootprint(pid: getpid()))
        XCTAssertGreaterThan(bytes, 1 << 20)
    }

    func testSamplingTheRealMacProducesAPlausibleReport() async throws {
        let sampled = await MemoryUsers.sample(limit: 5)
        let report = try XCTUnwrap(sampled)
        XCTAssertFalse(report.users.isEmpty)
        XCTAssertGreaterThan(report.users[0].bytes, 100 << 20)
        XCTAssertEqual(report.users.map(\.bytes), report.users.map(\.bytes).sorted(by: >), "biggest first")
        XCTAssertLessThanOrEqual(report.users.count, 5)
        XCTAssertNotNil(report.system?.usedBytes, "PhysMem summary should parse on this macOS")
    }
}
