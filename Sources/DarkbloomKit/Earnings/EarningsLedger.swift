import Foundation

/// What one status poll observed: new work since the previous poll.
public struct UsageDelta: Equatable, Sendable {
    public var date: Date
    public var modelID: String?
    public var requests: Int
    public var tokens: Int
    /// Prompt tokens read this interval (the input side of the requests), and the part of them served from cache.
    public var promptTokens: Int = 0
    public var cachedTokens: Int = 0
    /// Seconds since the previous poll (0 for the baseline poll).
    public var interval: TimeInterval
    /// True when the gap was too long to be a normal poll — e.g. the first poll
    /// after a relaunch or sleep, which dates hours of tokens to "now". Such
    /// deltas count toward totals but never toward a *rate*.
    public var isCatchUp: Bool
}

/// Totals for one rolling window.
public struct EarningsWindow: Equatable, Sendable {
    public var window: TimeInterval
    public var requests = 0
    /// Output tokens (what the model wrote).
    public var tokens = 0
    public var promptTokens = 0
    public var cachedTokens = 0
    /// Worth of this window's work at public rates: replies, prompts and cached prompts. `nil` when any of it has no
    /// known public price — an unknown is never shown as $0.
    public var usd: Double?
    /// Rate inputs: only continuously-observed polls, never catch-up deltas.
    public var rateSeconds: TimeInterval = 0
    public var rateTokens = 0
    public var rateUSD: Double?

    public var tokensPerSecond: Double? { rateSeconds > 5 ? Double(rateTokens) / rateSeconds : nil }
    public var usdPerHour: Double? {
        guard let rateUSD, rateSeconds > 60 else { return nil }
        return rateUSD / rateSeconds * 3600
    }
}

/// An hour-aligned bucket for sparklines and bar charts.
public struct EarningsBucket: Equatable, Identifiable, Sendable {
    public var id: Date { start }
    public var start: Date
    public var tokens: Int
    public var usd: Double?
}

/// Accumulates usage from the provider's monotonically increasing counters and
/// prices it against the *current* public rates.
///
/// Storing token deltas (not dollars) means a price that arrives late simply
/// re-prices history on the next read — no repair pass, no carry bookkeeping.
/// A counter that moves backwards (provider restart) starts a new segment.
public final class EarningsLedger {
    public static let retention: TimeInterval = 24 * 3600
    /// A poll gap longer than this is treated as catch-up, not a measured rate.
    public static let catchUpGap: TimeInterval = 120
    private var deltas: [UsageDelta] = []
    private var lastRequests: Int?
    private var lastTokens: Int?
    private var lastPrompt: Int?
    private var lastCached: Int?
    private var lastObservation: Date?
    private var firstObservation: Date?
    private let lock = NSLock()

    // The menu, window and status item can request the same totals during
    // every redraw. Reuse them only while the exact set of samples is unchanged.
    private struct WindowRead {
        let pricing: PublicPricing?
        let cutoff: Date
        let oldestIncluded: Date
        let value: EarningsWindow
    }
    private var windowReads: [TimeInterval: WindowRead] = [:]
    private var chart: (hour: Date, calendar: Calendar, pricing: PublicPricing?, values: [EarningsBucket])?

    private func invalidateReads() {
        if !windowReads.isEmpty { windowReads.removeAll(keepingCapacity: true) }
        chart = nil
    }

    public init() {}

    /// Records one poll. The first observation only sets the baseline.
    @discardableResult
    public func record(requests: Int?, tokens: Int?, promptTokens: Int? = nil, cachedTokens: Int? = nil,
                       modelID: String?, at date: Date = Date()) -> UsageDelta {
        lock.lock(); defer { lock.unlock() }
        invalidateReads()
        let previousObservation = lastObservation
        if firstObservation == nil { firstObservation = date }
        lastObservation = date
        let requestDelta = Self.delta(requests, previous: lastRequests)
        let tokenDelta = Self.delta(tokens, previous: lastTokens)
        let promptDelta = Self.delta(promptTokens, previous: lastPrompt)
        let cachedDelta = min(Self.delta(cachedTokens, previous: lastCached), promptDelta)
        if let requests { lastRequests = requests }
        if let tokens { lastTokens = tokens }
        if let promptTokens { lastPrompt = promptTokens }
        if let cachedTokens { lastCached = cachedTokens }
        let interval = previousObservation.map { max(0, date.timeIntervalSince($0)) } ?? 0
        let appended = UsageDelta(date: date, modelID: modelID, requests: requestDelta, tokens: tokenDelta,
                                  promptTokens: promptDelta, cachedTokens: cachedDelta,
                                  interval: interval, isCatchUp: interval > Self.catchUpGap)
        deltas.append(appended)
        let cutoff = date.addingTimeInterval(-Self.retention)
        if let first = deltas.first, first.date < cutoff { deltas.removeAll { $0.date < cutoff } }
        return appended
    }

    /// Rebuilds the ledger from persisted samples after a relaunch.
    public func restore(from samples: [PerformanceSample]) {
        lock.lock()
        invalidateReads()
        deltas = []; lastRequests = nil; lastTokens = nil; lastPrompt = nil; lastCached = nil
        lastObservation = nil; firstObservation = nil
        lock.unlock()
        for sample in samples.sorted(by: { $0.timestamp < $1.timestamp }) {
            record(requests: sample.requests, tokens: sample.tokens, promptTokens: sample.promptTokens, cachedTokens: sample.cachedTokens,
                   modelID: sample.modelID, at: sample.timestamp)
        }
    }

    public func window(_ seconds: TimeInterval, pricing: PublicPricing?, now: Date = Date()) -> EarningsWindow {
        lock.lock(); defer { lock.unlock() }
        let cutoff = now.addingTimeInterval(-seconds)
        if let read = windowReads[seconds], cutoff >= read.cutoff, cutoff <= read.oldestIncluded,
           pricing == read.pricing { return read.value }
        var oldest = Date.distantFuture
        var result = EarningsWindow(window: seconds)
        var usd = 0.0, rateUSD = 0.0
        var priced = true, ratePriced = true
        for delta in deltas where delta.date >= cutoff {
            oldest = min(oldest, delta.date)
            result.requests += delta.requests
            result.tokens += delta.tokens
            result.promptTokens += delta.promptTokens
            result.cachedTokens += delta.cachedTokens
            let busy = delta.tokens > 0 || delta.promptTokens > 0
            let value = busy ? pricing?.value(for: delta.modelID, outputTokens: delta.tokens,
                                               promptTokens: delta.promptTokens, cachedTokens: delta.cachedTokens) : nil
            if busy {
                if let value { usd += value } else { priced = false }
            }
            if !delta.isCatchUp {
                result.rateSeconds += delta.interval
                result.rateTokens += delta.tokens
                if busy { if let value { rateUSD += value } else { ratePriced = false } }
            }
        }
        result.usd = priced ? usd : nil
        result.rateUSD = ratePriced ? rateUSD : nil
        if seconds == 60 || seconds == 3600 || seconds == Self.retention {
            windowReads[seconds] = WindowRead(pricing: pricing, cutoff: cutoff, oldestIncluded: oldest, value: result)
        }
        return result
    }

    /// Hour-aligned buckets covering the last `hours` hours, oldest first.
    public func hourlyBuckets(hours: Int = 24, pricing: PublicPricing?, now: Date = Date(),
                              calendar: Calendar = .current) -> [EarningsBucket] {
        lock.lock(); defer { lock.unlock() }
        guard hours > 0, let currentHour = calendar.dateInterval(of: .hour, for: now)?.start else { return [] }
        if let chart, chart.hour == currentHour, chart.calendar == calendar,
           chart.values.count == hours, pricing == chart.pricing { return chart.values }
        var buckets: [EarningsBucket] = (0..<hours).reversed().compactMap { offset in
            calendar.date(byAdding: .hour, value: -offset, to: currentHour).map { EarningsBucket(start: $0, tokens: 0, usd: 0) }
        }
        for delta in deltas where delta.tokens > 0 || delta.promptTokens > 0 {
            guard let index = buckets.lastIndex(where: { $0.start <= delta.date }) else { continue }
            buckets[index].tokens += delta.tokens
            if let value = pricing?.value(for: delta.modelID, outputTokens: delta.tokens,
                                          promptTokens: delta.promptTokens, cachedTokens: delta.cachedTokens),
               let current = buckets[index].usd {
                buckets[index].usd = current + value
            } else { buckets[index].usd = nil }
        }
        chart = (currentHour, calendar, pricing, buckets)
        return buckets
    }

    private static func delta(_ current: Int?, previous: Int?) -> Int {
        guard let current, current >= 0, let previous else { return 0 }
        return current >= previous ? current - previous : current   // counter reset
    }
}
