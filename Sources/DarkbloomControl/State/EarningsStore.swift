import Foundation
import DarkbloomKit

/// Local earnings *estimates*: provider token counters (replies, prompts and cached prompts) × public rates.
/// Never an account balance, and never persisted beyond 24 hours.
@MainActor
final class EarningsStore: ObservableObject {
    @Published private(set) var pricing: PublicPricing? { didSet { comparisonRevision &+= 1 } }
    @Published private(set) var network: NetworkSnapshot? { didSet { comparisonRevision &+= 1 } }
    @Published private(set) var networkError: String?
    @Published private(set) var isFetching = false
    /// Public comparison inputs change independently of local usage and slider changes.
    private(set) var comparisonRevision = 0
    /// One publication per poll covers both the ledger and daily usage.
    @Published private(set) var revision = 0

    /// The public per-chip earnings block (last good copy is kept on disk so the page isn't empty at launch).
    @Published private(set) var peer: PeerEarnings? { didSet { comparisonRevision &+= 1 } }
    @Published private(set) var peerHistory: [PeerDay] = [] { didSet { comparisonRevision &+= 1 } }
    /// Per-model supply and demand (loaded vs busy machines, unmet demand), last good copy kept on disk.
    @Published private(set) var economics: NetworkEconomics? { didSet { comparisonRevision &+= 1 } }

    private let ledger = EarningsLedger()
    let usage: UsageTracker
    let machine: MachineInfo
    private let service: ProviderService
    private let metrics: MetricsStore
    private let keepHistory: () -> Bool
    private var lastUsageSave = Date.distantPast
    /// Public rates change slowly; refetch only when the cache is older than this.
    static let pricingTTL: TimeInterval = 3600

    init(service: ProviderService, metrics: MetricsStore, machine: MachineInfo = .current(), keepHistory: @escaping () -> Bool = { true }) {
        self.service = service
        self.metrics = metrics
        self.machine = machine
        self.keepHistory = keepHistory
        pricing = metrics.read(PublicPricing.self, named: "pricing.json")
        peer = metrics.read(PeerEarnings.self, named: "peer-earnings.json")
        peerHistory = metrics.read([PeerDay].self, named: "peer-history.json") ?? []
        economics = metrics.read(NetworkEconomics.self, named: "network-economics.json")
        usage = UsageTracker(days: metrics.read([DailyUsage].self, named: "daily-usage.json") ?? [])
        ledger.restore(from: metrics.samples())
    }

    func flushMetrics() { metrics.flush() }

    func record(_ snapshot: ProviderSnapshot, at date: Date = Date()) {
        let delta = ledger.record(requests: snapshot.requestsServed, tokens: snapshot.tokensGenerated,
                                  promptTokens: snapshot.promptTokens, cachedTokens: snapshot.cachedInputTokens,
                                  modelID: snapshot.displayModel, at: date)
        // Hours and revenue are tracked only for time we actually watched: a catch-up delta (the app was
        // closed, or the Mac slept) has no hours to go with it, and counting its dollars alone would
        // inflate revenue per hour.
        let counted = !delta.isCatchUp
        let usd = pricing?.value(for: delta.modelID, outputTokens: counted ? delta.tokens : 0,
                                 promptTokens: counted ? delta.promptTokens : 0, cachedTokens: counted ? delta.cachedTokens : 0)
        // Prompt counters only exist on controllers new enough to report them; without them this is a replies-only figure.
        let includesPrompt = snapshot.promptTokens != nil
        usage.record(.init(online: snapshot.running && snapshot.readyToServe, serving: snapshot.running && snapshot.inferenceActive,
                           tokenDelta: counted ? delta.tokens : 0, requestDelta: counted ? delta.requests : 0,
                           usd: usd, includesPrompt: includesPrompt), at: date)
        saveUsageIfDue(now: date)
        metrics.enqueue(PerformanceSample(timestamp: date, modelID: snapshot.displayModel,
                                         requests: snapshot.requestsServed, tokens: snapshot.tokensGenerated,
                                         promptTokens: snapshot.promptTokens, cachedTokens: snapshot.cachedInputTokens,
                                         concurrency: snapshot.concurrency, gpuMemoryGB: snapshot.memory.gpuActiveGB,
                                         rssMB: snapshot.process.rssMB, cpuPercent: snapshot.process.cpuPercent,
                                         error: snapshot.lastModelLoadError))
        revision &+= 1
    }

    /// Demo mode only: a believable 24 hours of polling so charts have shape.
    func seedDemoHistory(endingTokens: Int, endingRequests: Int, modelID: String, now: Date = Date()) {
        let steps = 24 * 6                                   // one poll per 10 minutes
        let weights = (0..<steps).map { i -> Double in
            let step = Double(i)
            let wave = sin(step / 9.0) * sin(step / 23.0 + 1.0)
            let spike = i.isMultiple(of: 7) ? 0.4 : 0.0
            return 0.25 + 0.75 * abs(wave) + spike
        }
        let total = weights.reduce(0, +)
        let tokenBudget = min(1_900_000, endingTokens), requestBudget = min(640, endingRequests)
        var tokens = endingTokens - tokenBudget, requests = endingRequests - requestBudget
        for (i, weight) in weights.enumerated() {
            ledger.record(requests: requests, tokens: tokens, modelID: modelID,
                          at: now.addingTimeInterval(-Double(steps - i) * 600 - 10))
            tokens += Int(Double(tokenBudget) * weight / total)
            requests += Int(Double(requestBudget) * weight / total)
        }
        ledger.record(requests: endingRequests, tokens: endingTokens, modelID: modelID, at: now.addingTimeInterval(-10))
        revision &+= 1
    }

    private func recordPeer(_ fresh: PeerEarnings, network: NetworkSnapshot.Aggregate?) {
        peer = fresh
        metrics.write(fresh, named: "peer-earnings.json")
        peerHistory = PeerHistory.recording(peerHistory, peer: fresh, chip: machine.chip,
                                            utilizationPercent: network?.utilizationPercent, activeProviders: network?.activeProviders)
        if keepHistory() { metrics.write(peerHistory, named: "peer-history.json") }
    }

    /// Writes tracked days at most once a minute (the app polls every 10–20 s), and only if the owner allows it.
    private func saveUsageIfDue(now: Date) {
        guard keepHistory(), now.timeIntervalSince(lastUsageSave) >= 60 else { return }
        lastUsageSave = now
        metrics.write(usage.snapshot, named: "daily-usage.json")
    }

    /// "Delete saved history": removes the 90-day totals and the saved peer snapshots from disk and memory.
    func clearSavedHistory() {
        metrics.delete(named: "daily-usage.json")
        metrics.delete(named: "peer-history.json")
        usage.reset()
        peerHistory = []
        revision &+= 1
    }

    /// Demo mode only: ~two weeks of tracked days and saved peer snapshots, so the Estimator has shape.
    func seedDemoDays(now: Date = Date(), calendar: Calendar = .current) {
        var days: [DailyUsage] = []
        var peerDays: [PeerDay] = []
        let base = FixtureProviderService.demoPeerEarnings()
        for offset in stride(from: 13, through: 1, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            var day = DailyUsage(day: usage.key(for: date))
            let wave = 0.55 + 0.45 * sin(Double(offset) * 0.9)
            let online = [22.5, 23.5, 14.0, 20.0, 6.5, 23.0, 21.0][offset % 7]
            day.onlineSeconds = online * 3600
            day.servingSeconds = online * 3600 * (0.10 + 0.12 * wave)
            day.tokens = Int(900_000 * (0.5 + wave) * online / 12)
            day.requests = day.tokens / 2_400
            // The demo rate requires at least one hour with both token prices recorded.
            let promptTokens = day.tokens * 2
            day.usd = (Double(day.tokens) * 0.19 + Double(promptTokens) * 0.05) / 1_000_000
            day.fullPricedSeconds = day.onlineSeconds
            day.fullPricedUSD = day.usd
            for h in 0..<24 where Double(h) < online { day.onlineSecondsByHour[h] = 3600 }
            days.append(day)
            if var peer = base {
                // Gentle day-to-day movement in the typical figures, as the real feed shows.
                peer.cells = peer.cells.map { cell in
                    var cell = cell
                    let jitter = max(0.3, 1 + 0.9 * sin(Double(offset) * 1.7 + Double(cell.machines % 7)))
                    if cell.medianUSDPerDay > 1 { cell.medianUSDPerDay *= jitter; cell.meanUSDPerDay *= jitter }
                    return cell
                }
                peerDays = PeerHistory.recording(peerDays, peer: peer, chip: machine.chip, utilizationPercent: 30 + 25 * wave,
                                                 activeProviders: 1100, now: date, calendar: calendar)
            }
        }
        usage.load(days: days)
        peerHistory = peerDays
        revision &+= 1
    }

    var minute: EarningsWindow { _ = revision; return ledger.window(60, pricing: pricing) }
    var hour: EarningsWindow { _ = revision; return ledger.window(3600, pricing: pricing) }
    var day: EarningsWindow { _ = revision; return ledger.window(24 * 3600, pricing: pricing) }
    var buckets: [EarningsBucket] { _ = revision; return ledger.hourlyBuckets(hours: 24, pricing: pricing) }

    var pricingAge: TimeInterval? { pricing?.capturedAt.map { Date().timeIntervalSince($0) } }
    var pricingIsStale: Bool { (pricingAge ?? .infinity) > Self.pricingTTL }

    /// Fetches public rates (no credentials) — on demand only, never on a timer.
    func refreshPricing(force: Bool = false) async {
        guard !isFetching, force || pricingIsStale else { return }
        isFetching = true
        defer { isFetching = false }
        do {
            let snapshot = try await service.networkSnapshot()
            network = snapshot
            networkError = nil
            if let fresh = snapshot.pricing {
                pricing = fresh
                metrics.write(fresh, named: "pricing.json")
                revision &+= 1
            }
            if let fresh = snapshot.peer { recordPeer(fresh, network: snapshot.network) }
            // Best effort: the supply/demand feed enriches the Estimator but nothing depends on it.
            if let fresh = try? await service.networkEconomics() {
                economics = fresh
                metrics.write(fresh, named: "network-economics.json")
            }
        } catch {
            networkError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
