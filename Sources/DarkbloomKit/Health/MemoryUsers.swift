import Foundation
import Darwin

/// One app (all its helper processes together) and the memory it holds, as Activity Monitor's "Memory" column counts it.
public struct MemoryUser: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let bytes: Int64
    public let processCount: Int

    public init(name: String, bytes: Int64, processCount: Int) {
        self.name = name; self.bytes = bytes; self.processCount = processCount
    }

    public var gigabytes: Double { Double(bytes) / 1_073_741_824 }

    /// A plain-language note for apps whose memory is a *reservation* rather than activity. Advice only: nothing in
    /// this app quits or reconfigures another program.
    public var hint: String? {
        switch name {
        case "Docker", "Docker Desktop":
            return "Docker Desktop keeps memory for its virtual machine even when containers are idle. The limit is in Docker Desktop's Resources settings."
        case "A virtual machine":
            return "A virtual machine reserves the memory it was configured with, whether or not it's busy."
        default:
            return nil
        }
    }
}

/// Mac-wide totals from the header of `top`.
public struct MemorySystem: Equatable, Sendable {
    public var usedBytes: Int64?
    public var wiredBytes: Int64?
    public var compressedBytes: Int64?
    public var unusedBytes: Int64?
}

public struct MemoryReport: Equatable, Sendable {
    public var users: [MemoryUser]
    public var system: MemorySystem?
    public var sampledAt: Date

    public init(users: [MemoryUser], system: MemorySystem? = nil, sampledAt: Date = Date()) {
        self.users = users; self.system = system; self.sampledAt = sampledAt
    }

    /// The biggest app, if it alone holds at least `shortfallGB` — i.e. releasing just that would close the gap.
    public func userCovering(shortfallGB: Double) -> MemoryUser? {
        guard let first = users.first, first.gigabytes >= shortfallGB else { return nil }
        return first
    }
}

/// Which apps hold the most memory right now — read-only, no privileges, nothing stored or sent anywhere.
///
/// The list comes from `top -o mem` (the same ordering Activity Monitor uses; `ps`' resident size misses a virtual
/// machine's memory entirely — Docker showed 1.8 GB there against 19.55 GB in Activity Monitor). `top` rounds anything over
/// 10 GB to whole gigabytes, so for processes this user owns the exact figure is read from `proc_pid_rusage` instead.
/// Processes are grouped by the app bundle that owns them, so a browser's dozens of helpers read as one line.
public enum MemoryUsers {
    public struct TopRow: Equatable, Sendable {
        public var pid: Int32
        public var bytes: Int64
        public var command: String
    }

    // MARK: Parsing

    /// `20G`, `1448M`, `512K`, `900B`, optionally followed by top's `+` / `-` trend marker.
    static func parseBytes(_ token: String) -> Int64? {
        var text = token.trimmingCharacters(in: .whitespaces)
        while let last = text.last, last == "+" || last == "-" { text.removeLast() }
        guard let unit = text.last else { return nil }
        let multiplier: Double
        switch unit {
        case "B": multiplier = 1
        case "K": multiplier = 1024
        case "M": multiplier = 1024 * 1024
        case "G": multiplier = 1024 * 1024 * 1024
        case "T": multiplier = 1024.0 * 1024 * 1024 * 1024
        default: return nil
        }
        guard let value = Double(text.dropLast()) else { return nil }
        return Int64(value * multiplier)
    }

    /// Rows under the `PID  MEM  COMMAND` header, plus the `PhysMem:` summary line.
    static func parseTop(_ text: String) -> (rows: [TopRow], system: MemorySystem?) {
        var rows: [TopRow] = []
        var system: MemorySystem?
        var inTable = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("PhysMem:") { system = parsePhysMem(line); continue }
            if line.hasPrefix("PID") { inTable = true; continue }
            guard inTable else { continue }
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let bytes = parseBytes(String(parts[1])) else { continue }
            rows.append(TopRow(pid: pid, bytes: bytes, command: String(parts[2]).trimmingCharacters(in: .whitespaces)))
        }
        return (rows, system)
    }

    /// `PhysMem: 62G used (7169M wired, 17G compressor), 1063M unused.`
    static func parsePhysMem(_ line: String) -> MemorySystem? {
        let pattern = #"PhysMem:\s*(\S+)\s+used\s*\((\S+)\s+wired,\s*(\S+)\s+compressor\),\s*(\S+)\s+unused"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func value(_ group: Int) -> Int64? {
            Range(match.range(at: group), in: line).flatMap { parseBytes(String(line[$0]).trimmingCharacters(in: CharacterSet(charactersIn: ".,"))) }
        }
        return MemorySystem(usedBytes: value(1), wiredBytes: value(2), compressedBytes: value(3), unusedBytes: value(4))
    }

    /// `ps -axo pid=,ppid=,comm=` → pid to full executable path (`comm` is the whole path on macOS, spaces included).
    static func parseProcessList(_ text: String) -> [Int32: String] {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*(\d+)\s+(\d+)\s+(.+?)\s*$"#) else { return [:] }
        var paths: [Int32: String] = [:]
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let pid = Range(match.range(at: 1), in: line).flatMap({ Int32(line[$0]) }),
                  let path = Range(match.range(at: 3), in: line).map({ String(line[$0]) }) else { continue }
            paths[pid] = path
        }
        return paths
    }

    // MARK: Grouping

    /// The owning app's name: the *outermost* `.app` in the path (a browser's `Helper (Renderer).app` lives inside the
    /// browser's own bundle), else the executable's name.
    static func appName(forPath path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        if let app = components.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        let name = components.last ?? path
        switch name {
        case "com.apple.Virtualization.VirtualMachine": return "A virtual machine"
        case "com.apple.WebKit.WebContent": return "Web pages (WebKit)"
        default: return name
        }
    }

    /// Sums per app, biggest first. `footprint` supplies an exact figure where one is available; `top`'s own value is
    /// the fallback. Apps under `minBytes` are dropped.
    static func group(rows: [TopRow], paths: [Int32: String], footprint: (Int32) -> Int64?,
                      limit: Int, minBytes: Int64 = 150 << 20) -> [MemoryUser] {
        var totals: [String: (bytes: Int64, count: Int)] = [:]
        for row in rows {
            let name = appName(forPath: paths[row.pid] ?? row.command)
            let bytes = footprint(row.pid) ?? row.bytes
            totals[name, default: (0, 0)].bytes += bytes
            totals[name, default: (0, 0)].count += 1
        }
        return totals.map { MemoryUser(name: $0.key, bytes: $0.value.bytes, processCount: $0.value.count) }
            .filter { $0.bytes >= minBytes }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
            .prefix(limit).map { $0 }
    }

    // MARK: Sampling

    /// Physical footprint (what Activity Monitor shows) for a process this user can inspect; nil for system processes.
    public static func exactFootprint(pid: Int32) -> Int64? {
        var info = rusage_info_v4()
        let status: Int32 = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Int64(info.ri_phys_footprint) : nil
    }

    /// Takes one sample (about half a second). Returns nil if `top` can't be run.
    public static func sample(limit: Int = 6, runner: ProcessRunner = ProcessRunner()) async -> MemoryReport? {
        let top = await runner.run(executable: URL(fileURLWithPath: "/usr/bin/top"),
                                   arguments: ["-l", "1", "-o", "mem", "-n", "80", "-stats", "pid,mem,command"], timeout: 20)
        guard top.succeeded else { return nil }
        let parsed = parseTop(top.output)
        guard !parsed.rows.isEmpty else { return nil }
        let list = await runner.run(executable: URL(fileURLWithPath: "/bin/ps"), arguments: ["-axo", "pid=,ppid=,comm="], timeout: 10)
        let paths = list.succeeded ? parseProcessList(list.output) : [:]
        let users = group(rows: parsed.rows, paths: paths, footprint: { exactFootprint(pid: $0) }, limit: limit)
        return MemoryReport(users: users, system: parsed.system)
    }

    /// A fixed example (a Mac with Docker Desktop running) for demos, snapshots and the scripted tour.
    public static let demoReport = MemoryReport(
        users: [
            MemoryUser(name: "Docker", bytes: 20_990_000_000, processCount: 9),
            MemoryUser(name: "WindowServer", bytes: 1_520_000_000, processCount: 1),
            MemoryUser(name: "Claude", bytes: 1_270_000_000, processCount: 7),
            MemoryUser(name: "Mail", bytes: 690_000_000, processCount: 1),
            MemoryUser(name: "Discord", bytes: 480_000_000, processCount: 5),
        ],
        system: MemorySystem(usedBytes: 62 << 30, wiredBytes: 7169 << 20, compressedBytes: 17 << 30, unusedBytes: 1063 << 20))
}
