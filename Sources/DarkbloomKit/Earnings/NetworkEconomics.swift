import Foundation

/// Supply and demand for one model over the feed's window (`GET /v1/network/models`, public, no account).
///
/// This is where *loaded* and *busy* are told apart: `avg_loaded_machines` counts machines with the model ready,
/// `avg_busy_machines` those actually working a request. Over 30 days Gemma averaged ~477 loaded and ~46 busy, so a loaded
/// machine was serving about a tenth of the time — and earnings only accrue while serving.
public struct ModelEconomics: Codable, Equatable, Sendable {
    public var modelID: String
    /// `balanced`, `crowded` (more supply than demand), `needs_machines` (demand going unserved), or `insufficient_data`.
    public var status: String
    public var avgLoadedMachines: Double?
    public var avgBusyMachines: Double?
    public var busyShare: Double?
    public var requests: Int?
    public var served: Int?
    public var inputTokens: Int?
    public var outputTokens: Int?
    /// Per loaded machine, per day, over the window.
    public var servedRequestsPerMachineDay: Double?
    public var inputTokensPerMachineDay: Double?
    public var outputTokensPerMachineDay: Double?

    public init(modelID: String, status: String, avgLoadedMachines: Double? = nil, avgBusyMachines: Double? = nil, busyShare: Double? = nil,
                requests: Int? = nil, served: Int? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil,
                servedRequestsPerMachineDay: Double? = nil, inputTokensPerMachineDay: Double? = nil, outputTokensPerMachineDay: Double? = nil) {
        self.modelID = modelID; self.status = status
        self.avgLoadedMachines = avgLoadedMachines; self.avgBusyMachines = avgBusyMachines; self.busyShare = busyShare
        self.requests = requests; self.served = served; self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.servedRequestsPerMachineDay = servedRequestsPerMachineDay
        self.inputTokensPerMachineDay = inputTokensPerMachineDay; self.outputTokensPerMachineDay = outputTokensPerMachineDay
    }

    /// Share of requests that went unserved (0...1): a model that needs machines pays whoever loads it.
    public var unmetShare: Double? {
        guard let requests, requests > 0, let served else { return nil }
        return max(0, Double(requests - served) / Double(requests))
    }

    /// What an *average* loaded machine earned per day at list prices (prompt tokens at the input rate, output at the
    /// output rate). An upper-ish, fleet-wide figure — chips differ enormously — kept for context, never as a machine's estimate.
    public func fleetUSDPerLoadedMachineDay(price: PublicPrice?) -> Double? {
        guard let price, let i = inputTokensPerMachineDay, let o = outputTokensPerMachineDay,
              let inputRate = price.inputUSDPerMillion, let outputRate = price.outputUSDPerMillion else { return nil }
        return i / 1_000_000 * inputRate + o / 1_000_000 * outputRate
    }

    public var statusTitle: String {
        switch status {
        case "balanced": return "Balanced"
        case "crowded": return "More machines than demand"
        case "needs_machines": return "Demand going unserved"
        default: return "Not enough data"
        }
    }
}

public struct NetworkEconomics: Codable, Equatable, Sendable {
    public var window: String
    public var asOf: Date?
    public var models: [ModelEconomics]

    public init(window: String, asOf: Date? = nil, models: [ModelEconomics]) {
        self.window = window; self.asOf = asOf; self.models = models
    }

    /// The feed's own aggregate id for Gemma is `gemma-4-26b`; the catalog (and the provider) call the 4-bit build
    /// `gemma-4-26b-qat-4bit`. Both mean the same model here.
    private static let aliases = ["gemma-4-26b-qat-4bit": "gemma-4-26b"]

    public func model(_ id: String) -> ModelEconomics? {
        if let exact = models.first(where: { $0.modelID == id }), exact.avgLoadedMachines != nil { return exact }
        if let alias = Self.aliases[id], let found = models.first(where: { $0.modelID == alias }) { return found }
        return models.first { $0.modelID == id }
    }

    /// Parses the feed, dropping its bulky per-hour `time_series` and keeping only what the Estimator uses.
    public static func parse(_ data: Data) -> NetworkEconomics? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["models"] as? [[String: Any]] else { return nil }
        func num(_ v: Any?) -> Double? { (v as? NSNumber).map(\.doubleValue).flatMap { $0.isFinite ? $0 : nil } }
        func int(_ v: Any?) -> Int? { num(v).map { Int($0) } }
        let models = rows.compactMap { row -> ModelEconomics? in
            guard let id = row["model"] as? String, !id.isEmpty else { return nil }
            let supply = row["supply"] as? [String: Any], demand = row["demand"] as? [String: Any], perDay = row["per_machine_day"] as? [String: Any]
            return ModelEconomics(modelID: id, status: (row["status"] as? String) ?? "insufficient_data",
                                  avgLoadedMachines: num(supply?["avg_loaded_machines"]), avgBusyMachines: num(supply?["avg_busy_machines"]),
                                  busyShare: num(supply?["busy_share"]),
                                  requests: int(demand?["requests"]), served: int(demand?["served"]),
                                  inputTokens: int(demand?["input_tokens"]), outputTokens: int(demand?["output_tokens"]),
                                  servedRequestsPerMachineDay: num(perDay?["served_requests"]),
                                  inputTokensPerMachineDay: num(perDay?["input_tokens"]), outputTokensPerMachineDay: num(perDay?["output_tokens"]))
        }
        guard !models.isEmpty else { return nil }
        let asOf = (object["updated_at"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        return NetworkEconomics(window: (object["window"] as? String) ?? "7d", asOf: asOf, models: models)
    }
}
