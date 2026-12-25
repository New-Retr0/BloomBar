import Foundation

/// One cell of the public per-chip earnings table: how machines with `chip` did on `modelID`.
///
/// **Read the numbers carefully** (each caveat below was found by checking the live feed):
/// - A machine is counted under *every* model it advertises, so a model's median includes machines
///   that listed it but served something else. Cells are not "what you'd earn if you ran this model".
/// - Different chips and models often share one identical median, which looks like a flat daily
///   amount rather than usage.
/// - The feed gives no uptime, so "per machine-day" isn't known to mean 24 hours of serving.
public struct PeerCell: Codable, Equatable, Hashable, Sendable {
    public var modelID: String
    public var chip: String
    public var machines: Int
    public var medianUSDPerDay: Double
    public var meanUSDPerDay: Double
    /// How many machines of this chip have this model *loaded right now* (nil when the feed didn't say).
    /// `machines` counts every machine that merely lists the model, most of which serve something else.
    public var servingMachines: Int?
    /// Of those, how many are *busy with a request right now* (status "serving"). Loaded is not the same as busy: on the
    /// live network most loaded machines were idle at any moment (about 10% busy on average over 30 days).
    /// Optional, with its own key, so caches saved before it existed still decode.
    public var busyMachines: Int?

    public init(modelID: String, chip: String, machines: Int, medianUSDPerDay: Double, meanUSDPerDay: Double,
                servingMachines: Int? = nil, busyMachines: Int? = nil) {
        self.modelID = modelID; self.chip = chip; self.machines = machines
        self.medianUSDPerDay = medianUSDPerDay; self.meanUSDPerDay = meanUSDPerDay
        self.servingMachines = servingMachines; self.busyMachines = busyMachines
    }

    /// Too few machines for a median to mean much.
    public var isThinSample: Bool { machines < 10 }

    /// This chip's total earnings on the model over the window (mean × machines counted).
    public var chipTotalUSDPerDay: Double { meanUSDPerDay * Double(machines) }

    /// Average earnings per machine that is actually running the model: the chip's total on the model divided
    /// by the machines running it now. A closer answer to "what does serving this model earn" than a median over
    /// everything that lists it. A snapshot — some of that total may have been earned by machines that have since
    /// switched model — so it is an estimate, not a measurement.
    public var perRunningMachineUSDPerDay: Double? {
        guard let serving = servingMachines, serving > 0 else { return nil }
        return chipTotalUSDPerDay / Double(serving)
    }

    /// Fewer than five machines running it: the average can swing on one machine.
    public var isThinRunningSample: Bool { (servingMachines ?? 0) < 5 }
}

/// Darkbloom's public `model_earnings` block: per-model totals plus per-chip, per-machine-day figures.
public struct PeerEarnings: Codable, Equatable, Sendable {
    public var asOf: Date?
    /// Window of the per-model totals (the feed says "7d").
    public var totalsWindowDays: Double?
    /// Window of the per-chip figures (the feed says "24h") — a single day, which can be unusual.
    public var chipWindowHours: Double?
    public var modelTotalsUSD: [String: Double]
    public var cells: [PeerCell]
    /// The median unified memory (GB) of connected machines of each chip, so "what if I had this chip" can assume a realistic
    /// size (an M5 Ultra isn't a 64 GB machine). Optional, so caches saved before it existed still decode.
    public var chipMemoryGB: [String: Double]?

    public init(asOf: Date? = nil, totalsWindowDays: Double? = nil, chipWindowHours: Double? = nil,
                modelTotalsUSD: [String: Double] = [:], cells: [PeerCell] = [], chipMemoryGB: [String: Double]? = nil) {
        self.asOf = asOf; self.totalsWindowDays = totalsWindowDays; self.chipWindowHours = chipWindowHours
        self.modelTotalsUSD = modelTotalsUSD; self.cells = cells; self.chipMemoryGB = chipMemoryGB
    }

    // MARK: Parsing (lenient: the feed sends micro-USD as decimal *strings*)

    /// Accepts the `model_earnings` object, or any object that contains it (the controller's network snapshot).
    public static func parse(_ text: String) -> PeerEarnings? {
        guard let object = JSONText.object(text) else { return nil }
        return parse(object)
    }

    public static func parse(_ object: Any) -> PeerEarnings? {
        guard var root = object as? [String: Any] else { return nil }
        let outer = root
        // A network snapshot has its own `models` (price rows); the earnings block, when present, is the one we want.
        if let nested = root["model_earnings"] as? [String: Any] { root = nested }
        guard let models = root["models"] as? [[String: Any]] else { return nil }

        var totals: [String: Double] = [:]
        var cells: [PeerCell] = []
        for model in models {
            guard let id = model["id"] as? String, !id.isEmpty else { continue }
            if let micro = number(model["earnings_micro_usd"]) { totals[id] = micro / 1_000_000 }
            for chip in (model["by_chip"] as? [[String: Any]]) ?? [] {
                guard let name = chip["chip"] as? String,
                      let machines = number(chip["machines"]).map({ Int($0) }), machines > 0,
                      let median = number(chip["median_micro_usd_per_machine_day"]),
                      let mean = number(chip["mean_micro_usd_per_machine_day"]) else { continue }
                cells.append(PeerCell(modelID: id, chip: name, machines: machines,
                                      medianUSDPerDay: median / 1_000_000, meanUSDPerDay: mean / 1_000_000))
            }
        }
        guard !cells.isEmpty || !totals.isEmpty else { return nil }
        // Chip + model counts of machines running a model now. If the feed carried them, a cell with no row is
        // genuinely zero; if it didn't, the count stays unknown.
        if let rows = outer["serving_now"] as? [[String: Any]] {
            var counts: [String: Int] = [:], busy: [String: Int] = [:]
            var busyReported = false
            for row in rows {
                guard let chip = row["chip"] as? String, let model = row["model"] as? String,
                      let machines = number(row["machines"]).map({ Int($0) }) else { continue }
                let key = "\(chip)\u{1F}\(model)"
                counts[key, default: 0] += machines
                if let b = number(row["busy"]).map({ Int($0) }) { busy[key, default: 0] += b; busyReported = true }
            }
            cells = cells.map { cell in
                var c = cell
                let key = "\(cell.chip)\u{1F}\(cell.modelID)"
                c.servingMachines = counts[key] ?? 0
                if busyReported { c.busyMachines = min(busy[key] ?? 0, c.servingMachines ?? 0) }
                return c
            }
        }
        var chipMemory: [String: Double]?
        if let rows = outer["chip_memory"] as? [[String: Any]] {
            var found: [String: Double] = [:]
            for row in rows { if let chip = row["chip"] as? String, let gb = number(row["memory_gb"]), gb > 0 { found[chip] = gb } }
            if !found.isEmpty { chipMemory = found }
        }
        return PeerEarnings(asOf: (root["as_of"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) },
                            totalsWindowDays: window(root["window"], unit: "d"),
                            chipWindowHours: window(root["by_chip_window"], unit: "h"),
                            modelTotalsUSD: totals, cells: cells, chipMemoryGB: chipMemory)
    }

    /// Numbers arrive as JSON numbers or decimal strings.
    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue.isFinite ? n.doubleValue : nil }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite { return d }
        return nil
    }

    /// "7d" / "24h" -> a number of days / hours.
    private static func window(_ value: Any?, unit: Character) -> Double? {
        guard let text = (value as? String)?.lowercased(), text.last == unit else { return nil }
        return Double(text.dropLast())
    }

    // MARK: Queries

    public var chips: [String] { Array(Set(cells.map(\.chip))).sorted() }
    public var models: [String] { Array(Set(cells.map(\.modelID))).sorted() }

    public func cell(model: String, chip: String) -> PeerCell? { cells.first { $0.modelID == model && $0.chip == chip } }

    /// The share (0...1) of a model's money, over the per-chip window, that went to machines of `chip`.
    public func chipShare(model: String, chip: String) -> Double? {
        let all = cells.filter { $0.modelID == model }
        let total = all.reduce(0) { $0 + $1.chipTotalUSDPerDay }
        guard total > 0, let mine = all.first(where: { $0.chip == chip }) else { return nil }
        return mine.chipTotalUSDPerDay / total
    }

    /// The `count` chips that took the most of a model's money, with their combined share.
    public func topChips(model: String, count: Int = 2) -> (chips: [String], share: Double)? {
        let all = cells.filter { $0.modelID == model }
        let total = all.reduce(0) { $0 + $1.chipTotalUSDPerDay }
        guard total > 0 else { return nil }
        let top = all.sorted { $0.chipTotalUSDPerDay > $1.chipTotalUSDPerDay }.prefix(count)
        return (top.map(\.chip), top.reduce(0) { $0 + $1.chipTotalUSDPerDay } / total)
    }

    /// Every chip for one model, best median first (ties broken by sample size).
    public func league(model: String) -> [PeerCell] {
        cells.filter { $0.modelID == model }.sorted { ($0.medianUSDPerDay, $0.machines) > ($1.medianUSDPerDay, $1.machines) }
    }

    /// The nonzero median that appears across several *different chips and models*. When one exact
    /// amount shows up that widely it looks like a flat daily baseline, not something that scales with
    /// usage. Heuristic, and labelled as such in the UI.
    public func commonBaseline(minCells: Int = 3, minMedian: Double = 0.05) -> Double? {
        // Only cells with a real sample and a non-trivial amount: tiny medians ($0.01, $0.02…) collide
        // by chance everywhere and would drown out a genuine repeated figure.
        let groups = Dictionary(grouping: cells.filter { !$0.isThinSample && $0.medianUSDPerDay >= minMedian },
                                by: { (($0.medianUSDPerDay * 100).rounded() / 100) })
        let candidates = groups.filter { _, group in
            group.count >= minCells && Set(group.map(\.chip)).count >= 2 && Set(group.map(\.modelID)).count >= 2
        }
        return candidates.max { $0.value.count < $1.value.count }?.key
    }

    public func looksLikeBaseline(_ cell: PeerCell, tolerance: Double = 0.005) -> Bool {
        guard let baseline = commonBaseline() else { return false }
        return abs(cell.medianUSDPerDay - baseline) <= tolerance
    }
}

extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
}

// MARK: - Projection

public struct RevenueProjection: Equatable, Sendable {
    public var perDay: Double
    public init(perDay: Double) { self.perDay = perDay }
    public var perWeek: Double { perDay * 7 }
    public var perMonth: Double { perDay * 30 }
    public var perYear: Double { perDay * 365 }
}

public enum Projector {
    /// Scales a typical machine's daily figure to `hoursPerDay`.
    ///
    /// This is linear in hours and assumes the typical machine's figure came from `peerHours` of
    /// running (default 24). The feed states neither, so both are *assumptions* the UI says out loud.
    public static func project(typicalPerDay: Double, hoursPerDay: Double, assumedPeerHours: Double = 24) -> RevenueProjection {
        let hours = min(max(hoursPerDay, 0), 24)
        let peer = max(assumedPeerHours, 0.5)
        return RevenueProjection(perDay: typicalPerDay * hours / peer)
    }
}

// MARK: - This machine

public struct MachineInfo: Equatable, Sendable {
    /// e.g. "Apple M5 Pro" — the same spelling the public feed uses for chips.
    public var chip: String
    public var memoryGB: Double

    public init(chip: String, memoryGB: Double) { self.chip = chip; self.memoryGB = memoryGB }

    public static func current() -> MachineInfo {
        func string(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buffer = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
            return String(cString: buffer)
        }
        var mem: UInt64 = 0
        var memSize = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &mem, &memSize, nil, 0)
        return MachineInfo(chip: string("machdep.cpu.brand_string") ?? "Unknown chip", memoryGB: Double(mem) / 1_073_741_824)
    }
}
