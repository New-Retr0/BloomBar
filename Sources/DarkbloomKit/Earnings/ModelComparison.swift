import Foundation

/// One model, as it looks for a given chip: what machines with that chip typically earn from requests on it, plus the
/// network-wide signals that hint at potential (supply, demand, how often loaded machines are actually busy, price).
public struct ModelComparisonRow: Identifiable, Equatable, Sendable {
    public var modelID: String
    public var id: String { modelID }
    /// This chip's numbers on the model (nil when the feed has none).
    public var cell: PeerCell?
    /// Typical and upper figures for this chip on this model (nil when the feed has no cell).
    public var usage: UsageEstimate?
    /// Machines of this chip with the model loaded right now, and how many of them are busy with a request this moment.
    public var runningMachines: Int
    public var busyMachines: Int?
    /// All chips: machines advertising the model right now (supply).
    public var networkProviders: Int?
    /// All chips: what the model earned across the whole network, per day (demand).
    public var networkUSDPerDay: Double?
    /// Output price in USD per million tokens.
    public var outputUSDPerMillion: Double?
    /// The network reports demand outrunning supply for this model.
    public var isBottleneck: Bool
    /// Fleet-wide supply/demand over the feed's window (all chips).
    public var economics: ModelEconomics?

    public var typicalPerDay: Double? { usage?.typicalPerDay }
    public var upperPerDay: Double? { usage?.upperPerDay }
    /// Fewer than ten machines of this chip list it, so its median rests on very little.
    public var isThinSample: Bool { (cell?.machines ?? 0) < 10 }
    /// Average earned per advertising provider network-wide: a rough "how crowded is it" signal.
    public var networkUSDPerProviderPerDay: Double? {
        guard let total = networkUSDPerDay, let providers = networkProviders, providers > 0 else { return nil }
        return total / Double(providers)
    }
}

public enum ModelComparison {
    /// Rows for `candidates` (typically the catalog models that could run on this Mac), best typical figure first.
    /// Models with no cell for this chip sort last, by network demand.
    public static func rows(peer: PeerEarnings, chip: String, pricing: PublicPricing?, bottlenecks: Set<String>,
                            candidates: [String], economics: NetworkEconomics? = nil, history: [PeerDay] = []) -> [ModelComparisonRow] {
        let days = max(peer.totalsWindowDays ?? 7, 1)
        let mine = history.filter { $0.chip == chip }
        let rows = candidates.map { id -> ModelComparisonRow in
            let cell = peer.cell(model: id, chip: chip)
            let price = pricing?.price(for: id)
            let saved = PeerHistory.series(mine, model: id).map(\.median)
            return ModelComparisonRow(
                modelID: id, cell: cell, usage: UsageEstimate.make(cell: cell, savedMedians: saved),
                runningMachines: cell?.servingMachines ?? 0, busyMachines: cell?.busyMachines,
                networkProviders: price?.providers,
                networkUSDPerDay: peer.modelTotalsUSD[id].map { $0 / days },
                outputUSDPerMillion: price?.outputUSDPerMillion,
                isBottleneck: bottlenecks.contains(id), economics: economics?.model(id))
        }
        return rows.sorted { a, b in
            switch (a.usage, b.usage) {
            case let (x?, y?): return (x.typicalPerDay, x.upperPerDay ?? 0) > (y.typicalPerDay, y.upperPerDay ?? 0)
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return (a.networkUSDPerDay ?? 0) > (b.networkUSDPerDay ?? 0)
            }
        }
    }

    /// Two typical figures this close are noise: the gap is under a few cents a day, or under a quarter of the leader.
    public static func isWithinNoise(_ leader: Double, _ other: Double) -> Bool {
        leader - other < max(0.02, leader * 0.25)
    }

    /// The best model, but only when it is clearly ahead of the rest. Models with too few machines behind their median are
    /// left out of the contest; if the runner-up is within noise of the best, there is no leader — pennies apart is not a
    /// recommendation.
    public static func leader(_ rows: [ModelComparisonRow]) -> ModelComparisonRow? {
        let pool = contenders(rows)
        guard let top = pool.first, let topValue = top.typicalPerDay else { return nil }
        if let second = pool.dropFirst().first?.typicalPerDay, isWithinNoise(topValue, second) { return nil }
        return top
    }

    /// Models effectively tied for first place (so the UI can say "close — model choice moves pennies").
    public static func tiedForFirst(_ rows: [ModelComparisonRow]) -> [ModelComparisonRow] {
        let pool = contenders(rows)
        guard let top = pool.first?.typicalPerDay else { return [] }
        return pool.filter { isWithinNoise(top, $0.typicalPerDay ?? 0) }
    }

    private static func contenders(_ rows: [ModelComparisonRow]) -> [ModelComparisonRow] {
        rows.filter { $0.typicalPerDay != nil && !$0.isThinSample }
    }
}
