import Foundation
import DarkbloomKit

/// What the Estimator page shows. Revenue only — no costs. It adds up two separate payments:
///
/// 1. **Base reward** — a fixed monthly amount by memory size, paid for having a model loaded and staying connected,
///    whether or not any request arrives. Not in the public earnings feed; it is most of the income of a Mac that wins few requests.
/// 2. **Request earnings** — what machines of this chip typically earn serving a model (the median, with the average of
///    machines that have it loaded as a ceiling).
///
/// Every figure that rests on an assumption exposes it. This Mac's own tracked hours and revenue sit alongside.
@MainActor
final class EstimatorStore: ObservableObject {
    /// nil = follow what this Mac is serving (else its configured model).
    @Published var selectedModel: String?
    @Published var hoursPerDay: Double = 24 { didSet { if !syncingHours { hoursFollowSchedule = false } } }
    /// True until the slider is moved by hand: the hours then track the saved schedule instead of assuming round-the-clock.
    private(set) var hoursFollowSchedule = true
    private var syncingHours = false
    /// nil = this Mac's chip. Lets you ask "what do other chips earn?".
    @Published var chipOverride: String? { didSet { memoryOverride = nil } }
    /// When comparing another chip: the memory size to assume (nil = that chip's typical size on the live network).
    @Published var memoryOverride: Double?

    private let earnings: EarningsStore
    private let provider: ProviderStore
    private let models: ModelsStore
    /// Whether the provider's own capacity check has failed (set by the app model; the setup store owns that verdict).
    var capacityCheckFailed: () -> Bool = { false }
    /// The macOS major version (overridable so tests and demos don't depend on the host).
    var macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion

    init(earnings: EarningsStore, provider: ProviderStore, models: ModelsStore) {
        self.earnings = earnings
        self.provider = provider
        self.models = models
    }

    /// The saved schedule's open hours per day, or nil when it serves around the clock.
    var scheduleHoursPerDay: Double? {
        let s = provider.snapshot.schedule.schedule
        return s.enabled && s.isSavable && !s.coversWholeWeek ? s.hoursPerDay : nil
    }

    /// Follows the saved schedule's hours while the slider hasn't been touched, so the Estimator and the Schedule page agree.
    func scheduleChanged() {
        guard hoursFollowSchedule else { return }
        applyScheduleHours()
    }

    /// "Match my schedule": put the slider back on the schedule's hours (or 24 when there isn't one) and follow it again.
    func applyScheduleHours() {
        let hours = min(24, max(1, scheduleHoursPerDay ?? 24))
        guard hoursPerDay != hours || !hoursFollowSchedule else { return }
        syncingHours = true
        hoursPerDay = hours
        syncingHours = false
        hoursFollowSchedule = true
    }

    // MARK: Inputs

    var machine: MachineInfo { earnings.machine }
    var chip: String { chipOverride ?? machine.chip }
    var isThisMac: Bool { chipOverride == nil || chipOverride == machine.chip }
    var peer: PeerEarnings? { earnings.peer }
    var economics: NetworkEconomics? { earnings.economics }

    /// The model this Mac has loaded and is serving right now, if the provider is running.
    var servingModelID: String? {
        let s = provider.snapshot
        guard s.running else { return nil }
        return s.currentModel ?? s.warmModels.first
    }
    var modelID: String { selectedModel ?? servingModelID ?? provider.snapshot.primaryModelID ?? ModelKey.gemma.modelID }

    // MARK: Base reward (depends on memory, not chip)

    /// This Mac's real memory, or — when comparing another chip — the size you picked, else that chip's typical size on the
    /// live network (an M5 Ultra isn't a 64 GB machine). Zero when unknown.
    var memoryGB: Double {
        isThisMac ? machine.memoryGB : (memoryOverride ?? peer?.chipMemoryGB?[chip] ?? 0)
    }
    /// Sizes offered when comparing another chip: the base-reward tiers.
    static let memoryChoices: [Double] = [24, 32, 48, 64, 96, 128, 192, 256, 512]
    var baseTier: BaseReward.Tier? { BaseReward.tier(memoryGB: memoryGB) }
    /// The full monthly base reward for `memoryGB`. It depends on memory, not chip.
    var baseMonthlyFull: Double { memoryGB > 0 ? BaseReward.monthlyUSD(memoryGB: memoryGB) : 0 }

    /// Reasons this Mac isn't collecting the base reward right now, from facts the app can see.
    var baseBlockers: [BaseReward.Condition] {
        let s = provider.snapshot
        return BaseReward.blockers(memoryGB: memoryGB, providerRunning: s.running, modelLoaded: !s.warmModels.isEmpty || s.currentModel != nil,
                                   accountLinked: provider.facts.accountLinked, macOSMajor: macOSMajor,
                                   capacityCheckFailed: capacityCheckFailed(), outsideSchedule: s.isInScheduledOffHours())
    }
    var providerIsRunning: Bool { provider.snapshot.running }

    // MARK: The breakdown by model

    /// Models to compare. For this Mac: catalog models that meet the vendor's minimum RAM (nothing it couldn't run).
    /// For another chip: every model that chip has data for.
    private var candidates: [String] {
        guard let peer else { return [] }
        if isThisMac {
            let runnable = CapacityPlanner.runnable(catalog: models.entries, physicalGB: machine.memoryGB).runnable.map(\.id)
            return runnable.isEmpty ? peer.models : runnable
        }
        // Another chip: the models it has data for that fit in the memory being assumed (when that is known).
        let ids = peer.cells.filter { $0.chip == chip }.map(\.modelID)
        guard memoryGB > 0 else { return ids }
        let fits = Set(CapacityPlanner.runnable(catalog: models.entries, physicalGB: memoryGB).runnable.map(\.id))
        return ids.filter { id in fits.contains(id) || models.entries.first(where: { $0.id == id }) == nil }
    }

    // Keep just the current ranking. Neither the hours slider nor a model selection changes it.
    private struct ComparisonKey: Equatable {
        let revision: Int
        let chip: String
        let memoryGB: Double
        let entries: [ModelCatalogEntry]
    }
    private var ranking: (key: ComparisonKey, rows: [ModelComparisonRow])?

    var comparison: [ModelComparisonRow] {
        guard let peer else { return [] }
        let key = ComparisonKey(revision: earnings.comparisonRevision, chip: chip, memoryGB: memoryGB,
                                entries: models.entries)
        if let ranking, ranking.key == key { return ranking.rows }
        let bottlenecks = Set((earnings.network?.models ?? []).filter { $0.bottleneck == true }.map(\.id))
        let rows = ModelComparison.rows(peer: peer, chip: chip, pricing: earnings.pricing, bottlenecks: bottlenecks,
                                        candidates: candidates, economics: economics, history: earnings.peerHistory)
        ranking = (key, rows)
        return rows
    }
    var rankedWithData: [ModelComparisonRow] { comparison.filter { $0.usage != nil } }
    var withoutData: [ModelComparisonRow] { comparison.filter { $0.usage == nil } }
    /// A clear winner, or nil when the top models are within noise of each other.
    var leader: ModelComparisonRow? { ModelComparison.leader(comparison) }
    /// Models effectively tied for first (more than one means model choice moves pennies).
    var tiedForFirst: [ModelComparisonRow] { ModelComparison.tiedForFirst(comparison) }

    // MARK: The selected model

    var row: ModelComparisonRow? { comparison.first { $0.modelID == modelID } }
    var cell: PeerCell? { peer?.cell(model: modelID, chip: chip) }
    /// What machines like this one earn from requests on the chosen model (the public feed).
    var peerUsage: UsageEstimate? { row?.usage }

    /// Hours of this Mac's own, fully priced time needed before its own rate outranks the chip's median.
    static let minimumMeasuredHours = 6.0

    /// This Mac's own request earnings per online hour (replies, prompts and cached prompts at list rates), once enough hours
    /// are tracked. Only for this Mac and the model it has been serving: a rate earned on one model says nothing about another.
    var measuredRate: (usdPerHour: Double, hours: Double)? {
        guard isThisMac, let displayed = provider.snapshot.displayModel, displayed == modelID else { return nil }
        guard let rate = history.rate, rate.hours >= Self.minimumMeasuredHours else { return nil }
        return rate
    }

    /// The request earnings the estimate uses: this Mac's own measured rate when there is one, else the peer median.
    var usage: UsageEstimate? {
        guard let measured = measuredRate else { return peerUsage }
        return UsageEstimate(typicalPerDay: measured.usdPerHour * 24, upperPerDay: peerUsage?.upperPerDay,
                             daysObserved: max(1, Int((measured.hours / 24).rounded(.down))))
    }
    var usingMeasuredRate: Bool { measuredRate != nil }
    var modelEconomics: ModelEconomics? { economics?.model(modelID) }

    /// Base + usage at the chosen hours. Nil only when there is neither a base reward nor any usage data to show.
    var estimate: RevenueEstimate? {
        let base = baseMonthlyFull
        let requests = usage
        guard base > 0 || requests != nil else { return nil }
        return RevenueEstimate(baseMonthlyUSD: base, usage: requests, hoursPerDay: hoursPerDay)
    }

    func estimate(for row: ModelComparisonRow) -> RevenueEstimate {
        RevenueEstimate(baseMonthlyUSD: baseMonthlyFull, usage: row.usage, hoursPerDay: hoursPerDay)
    }

    var league: [PeerCell] { peer?.league(model: modelID) ?? [] }
    var rank: Int? { league.firstIndex { $0.chip == chip }.map { $0 + 1 } }
    /// This chip's share of the model's money over the per-chip window, and who took most of the rest.
    var chipShare: Double? { peer?.chipShare(model: modelID, chip: chip) }
    var topChips: (chips: [String], share: Double)? { peer?.topChips(model: modelID, count: 2) }

    // MARK: This Mac, tracked

    // The seven-day chart and fourteen-day rate depend on local days, not on hours or chip selection.
    private struct History {
        let revision: Int
        let day: String
        let tracked: [DailyUsage]
        let rate: (usdPerHour: Double, hours: Double)?
    }
    private var cachedHistory: History?
    private var history: History {
        let now = Date()
        let day = earnings.usage.key(for: now)
        if let cachedHistory, cachedHistory.revision == earnings.revision, cachedHistory.day == day {
            return cachedHistory
        }
        let result = History(revision: earnings.revision, day: day, tracked: earnings.usage.recent(7, now: now),
                             rate: earnings.usage.measuredRate(now: now))
        cachedHistory = result
        return result
    }
    var tracked: [DailyUsage] { history.tracked }
    var hasTrackedActivity: Bool { tracked.contains { $0.hasActivity } }
    var trackedUsdPerOnlineHour: Double? { history.rate?.usdPerHour }
    /// Tracked days from before prompt tokens were priced: they counted replies only, so they read low.
    var trackedHasRepliesOnlyDays: Bool { tracked.contains { $0.hasActivity && $0.fullPricedSeconds == nil } }
    var trackedProjection: RevenueProjection? {
        trackedUsdPerOnlineHour.map { RevenueProjection(perDay: $0 * min(max(hoursPerDay, 0), 24)) }
    }
    var trackedTotalOnlineHours: Double { tracked.reduce(0) { $0 + $1.onlineHours } }
    var trackedTotalServingHours: Double { tracked.reduce(0) { $0 + $1.servingHours } }
    var trackedTotalUSD: Double { tracked.reduce(0) { $0 + $1.usd } }

    // MARK: Over time

    var peerSeries: [(day: String, median: Double)] {
        PeerHistory.series(earnings.peerHistory.filter { $0.chip == chip }, model: modelID)
    }
    var daysOfPeerHistory: Int { peerSeries.count }
    var peerAsOf: Date? { peer?.asOf }
    var economicsAsOf: Date? { economics?.asOf }

    func refresh() async { await earnings.refreshPricing(force: true) }
    var isFetching: Bool { earnings.isFetching }
    var fetchError: String? { earnings.networkError }

    /// Is this model already on disk (so switching to it costs nothing but a restart)?
    func entry(for id: String) -> ModelCatalogEntry? { models.entries.first { $0.id == id } }
}
