import Foundation

/// One local calendar day of *aggregates* about this Mac. Never prompts, responses or credentials.
public struct DailyUsage: Codable, Equatable, Identifiable, Sendable {
    public var day: String                       // yyyy-MM-dd, local time
    public var id: String { day }
    public var tokens = 0
    public var requests = 0
    /// Seconds the provider was running with a warm, trusted model — i.e. eligible to be routed requests.
    public var onlineSeconds = 0.0
    /// Seconds a routed request was actually being served.
    public var servingSeconds = 0.0
    /// Estimated revenue: replies, prompts and cached prompts at the public rates known at that moment (so it never shifts later).
    /// Days recorded by earlier versions counted replies only.
    public var usd = 0.0
    public var unpricedTokens = 0
    /// Online seconds and revenue recorded while prompt tokens were being priced too (older days priced replies only, so they
    /// read low). A per-hour rate comes from these alone. Nil on days saved before this existed.
    public var fullPricedSeconds: Double?
    public var fullPricedUSD: Double?
    public var usdByHour = [Double](repeating: 0, count: 24)
    public var onlineSecondsByHour = [Double](repeating: 0, count: 24)

    public init(day: String) { self.day = day }

    public var onlineHours: Double { onlineSeconds / 3600 }
    public var servingHours: Double { servingSeconds / 3600 }
    /// Estimated revenue per hour the provider was eligible — the number that makes "run it N hours" meaningful.
    public var usdPerOnlineHour: Double? { onlineSeconds >= 600 ? usd / onlineHours : nil }
    public var hasActivity: Bool { onlineSeconds > 0 || tokens > 0 }
}

/// Accumulates hours online / hours serving / estimated revenue from successive status polls.
///
/// Time is attributed to the *previous* poll's state (that state held until now). A gap longer than
/// `maxGap` — the app was closed, or the Mac slept — is *not* counted: it's unknown, and the UI shows
/// tracked coverage rather than pretending the provider was up or down.
public final class UsageTracker {
    public static let retentionDays = 90
    public static let maxGap: TimeInterval = EarningsLedger.catchUpGap

    public struct Observation: Sendable {
        public var online: Bool
        public var serving: Bool
        public var tokenDelta: Int
        public var requestDelta: Int
        /// Value of `tokenDelta` at the current public rate, or nil when no price is known (counted as unpriced).
        public var usd: Double?
        /// True when `usd` includes the prompt side of the requests, not just the replies.
        public var includesPrompt: Bool
        public init(online: Bool, serving: Bool, tokenDelta: Int = 0, requestDelta: Int = 0, usd: Double? = nil, includesPrompt: Bool = false) {
            self.online = online; self.serving = serving; self.tokenDelta = tokenDelta
            self.requestDelta = requestDelta; self.usd = usd; self.includesPrompt = includesPrompt
        }
    }

    public private(set) var days: [DailyUsage]
    private var last: (date: Date, online: Bool, serving: Bool)?
    private var calendar: Calendar
    private let lock = NSLock()

    public init(days: [DailyUsage] = [], calendar: Calendar = .current) {
        self.days = days.sorted { $0.day < $1.day }
        self.calendar = calendar
    }

    public func key(for date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func record(_ o: Observation, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        let index = indexForToday(date)
        let hour = calendar.component(.hour, from: date)
        if let last {
            let interval = date.timeIntervalSince(last.date)
            if interval > 0, interval <= Self.maxGap {
                if last.online {
                    days[index].onlineSeconds += interval; days[index].onlineSecondsByHour[hour] += interval
                    if o.includesPrompt { days[index].fullPricedSeconds = (days[index].fullPricedSeconds ?? 0) + interval }
                }
                if last.serving { days[index].servingSeconds += interval }
            }
        }
        days[index].tokens += max(0, o.tokenDelta)
        days[index].requests += max(0, o.requestDelta)
        if let usd = o.usd {
            days[index].usd += usd; days[index].usdByHour[hour] += usd
            if o.includesPrompt { days[index].fullPricedUSD = (days[index].fullPricedUSD ?? 0) + usd }
        } else if o.tokenDelta > 0 {
            days[index].unpricedTokens += o.tokenDelta
        }
        last = (date, o.online, o.serving)
        prune(now: date)
    }

    private func indexForToday(_ date: Date) -> Int {
        let key = key(for: date)
        if let i = days.firstIndex(where: { $0.day == key }) { return i }
        days.append(DailyUsage(day: key)); days.sort { $0.day < $1.day }
        return days.firstIndex { $0.day == key } ?? days.count - 1
    }

    private func prune(now: Date) {
        guard let cutoff = calendar.date(byAdding: .day, value: -Self.retentionDays, to: now) else { return }
        let cutoffKey = key(for: cutoff)
        if let first = days.first, first.day < cutoffKey { days.removeAll { $0.day < cutoffKey } }
    }

    /// The last `count` calendar days ending today, oldest first, with empty days filled in.
    public func recent(_ count: Int, now: Date = Date()) -> [DailyUsage] {
        lock.lock(); defer { lock.unlock() }
        return (0..<count).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: now).map { date in
                let day = key(for: date)
                return days.first { $0.day == day } ?? DailyUsage(day: day)
            }
        }
    }

    /// Revenue per online hour across recent days, counting only time recorded with prompt tokens priced (older days read
    /// low). Nil until there is enough such time to say anything; the hours it rests on come back with it.
    public func measuredRate(lastDays: Int = 14, minimumHours: Double = 1, now: Date = Date()) -> (usdPerHour: Double, hours: Double)? {
        let window = recent(lastDays, now: now)
        let hours = window.reduce(0) { $0 + ($1.fullPricedSeconds ?? 0) } / 3600
        guard hours >= minimumHours else { return nil }
        return (window.reduce(0) { $0 + ($1.fullPricedUSD ?? 0) } / hours, hours)
    }

    /// `measuredRate` without the hours, kept for the callers that only need the figure.
    public func usdPerOnlineHour(lastDays: Int = 14, now: Date = Date()) -> Double? {
        measuredRate(lastDays: lastDays, now: now)?.usdPerHour
    }

    /// Replaces tracked days (demo data and restores).
    public func load(days: [DailyUsage]) { lock.withLock { self.days = days.sorted { $0.day < $1.day }; last = nil } }

    public func reset() { lock.withLock { days = []; last = nil } }

    public var hasHistory: Bool { lock.withLock { days.contains { $0.hasActivity } } }
    public var snapshot: [DailyUsage] { lock.withLock { days } }
}

// MARK: - Peer history

/// A saved day of the public peer figures for *this chip* only (public data, so nothing private).
public struct PeerDay: Codable, Equatable, Identifiable, Sendable {
    public var day: String
    public var id: String { day }
    public var asOf: Date
    public var chip: String
    public var cells: [PeerCell]
    public var utilizationPercent: Double?
    public var activeProviders: Int?

    public init(day: String, asOf: Date, chip: String, cells: [PeerCell], utilizationPercent: Double? = nil, activeProviders: Int? = nil) {
        self.day = day; self.asOf = asOf; self.chip = chip; self.cells = cells
        self.utilizationPercent = utilizationPercent; self.activeProviders = activeProviders
    }
}

public enum PeerHistory {
    public static let retentionDays = 120

    /// Adds today's snapshot (replacing an earlier one from the same day) and trims old days.
    public static func recording(_ history: [PeerDay], peer: PeerEarnings, chip: String, utilizationPercent: Double? = nil,
                                 activeProviders: Int? = nil, now: Date = Date(), calendar: Calendar = .current) -> [PeerDay] {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let key = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let mine = peer.cells.filter { $0.chip == chip }
        guard !mine.isEmpty else { return history }
        var result = history.filter { $0.day != key }
        result.append(PeerDay(day: key, asOf: peer.asOf ?? now, chip: chip, cells: mine,
                              utilizationPercent: utilizationPercent, activeProviders: activeProviders))
        result.sort { $0.day < $1.day }
        return Array(result.suffix(retentionDays))
    }

    /// Average $/day per machine actually running the model, across saved days, oldest first.
    public static func seriesPerRunning(_ history: [PeerDay], model: String) -> [(day: String, value: Double)] {
        history.compactMap { day in
            day.cells.first { $0.modelID == model }.flatMap { $0.perRunningMachineUSDPerDay }.map { (day.day, $0) }
        }
    }

    /// Median $/day for one model across saved days, oldest first.
    public static func series(_ history: [PeerDay], model: String) -> [(day: String, median: Double)] {
        history.compactMap { day in day.cells.first { $0.modelID == model }.map { (day.day, $0.medianUSDPerDay) } }
    }
}
