import Foundation

/// One rate from Darkbloom's public pricing feed, in USD per million tokens.
/// This is a network rate, not a statement about any account's payout.
public struct PublicPrice: Equatable, Hashable, Codable, Sendable {
    public let modelID: String
    public let inputUSDPerMillion: Double?
    public let outputUSDPerMillion: Double?
    /// What a prompt token served from the provider's cache pays (a fraction of the input rate). Nil in older saved copies.
    public let cacheReadUSDPerMillion: Double?
    public let providers: Int?

    public init(modelID: String, inputUSDPerMillion: Double? = nil, outputUSDPerMillion: Double? = nil,
                cacheReadUSDPerMillion: Double? = nil, providers: Int? = nil) {
        self.modelID = modelID
        self.inputUSDPerMillion = inputUSDPerMillion
        self.outputUSDPerMillion = outputUSDPerMillion
        self.cacheReadUSDPerMillion = cacheReadUSDPerMillion
        self.providers = providers
    }

    /// What a batch of work is worth at these rates. A request pays for the prompt it was sent (input), the part of that prompt
    /// the provider already had cached (cheaper), and the reply it wrote (output). `cachedTokens` is a subset of `promptTokens`.
    /// Nil when a rate needed for a non-zero count isn't known: an unknown is never shown as $0.
    public func value(outputTokens: Int, promptTokens: Int = 0, cachedTokens: Int = 0) -> Double? {
        let prompt = max(0, promptTokens)
        let cached = min(max(0, cachedTokens), prompt)
        var total = 0.0
        if outputTokens > 0 {
            guard let rate = outputUSDPerMillion else { return nil }
            total += Double(outputTokens) * rate / 1_000_000
        }
        if prompt - cached > 0 {
            guard let rate = inputUSDPerMillion else { return nil }
            total += Double(prompt - cached) * rate / 1_000_000
        }
        if cached > 0 {
            // Older saved copies have no cache rate; the input rate is the safe (slightly high) stand-in.
            guard let rate = cacheReadUSDPerMillion ?? inputUSDPerMillion else { return nil }
            total += Double(cached) * rate / 1_000_000
        }
        return total
    }
}

/// Allow-listed view of a public pricing response. Parsing keeps only model IDs
/// and numeric rates, so nothing else in a larger response is ever retained.
public struct PublicPricing: Equatable, Codable, Sendable {
    public let capturedAt: Date?
    public let prices: [PublicPrice]

    public init(capturedAt: Date? = nil, prices: [PublicPrice]) {
        self.capturedAt = capturedAt
        self.prices = prices
    }

    public func price(for modelID: String?) -> PublicPrice? {
        guard let modelID, !modelID.isEmpty else { return nil }
        return prices.first { $0.modelID == modelID }
    }

    public func outputUSDPerMillion(for modelID: String?) -> Double? { price(for: modelID)?.outputUSDPerMillion }

    /// Worth of a batch of tokens on one model (see `PublicPrice.value`), or nil when the model or a needed rate is unknown.
    public func value(for modelID: String?, outputTokens: Int, promptTokens: Int = 0, cachedTokens: Int = 0) -> Double? {
        price(for: modelID)?.value(outputTokens: outputTokens, promptTokens: promptTokens, cachedTokens: cachedTokens)
    }

    // MARK: Parsing

    /// Accepts the raw feed (`prices`), the controller's network summary
    /// (`models`), compatible envelopes (`data`, `results`), a bare array, or a
    /// model-keyed map. Returns nil when no priced model is present.
    public static func parse(_ text: String) -> PublicPricing? {
        guard let data = JSONText.extract(text) ?? text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return parse(object)
    }

    public static func parse(_ object: Any) -> PublicPricing? {
        var records: [(hint: String?, item: [String: Any])] = []
        var root: [String: Any] = [:]

        if let dictionary = object as? [String: Any] {
            root = dictionary
            for key in ["prices", "models", "data", "results"] {
                if let values = dictionary[key] as? [Any] {
                    records += values.compactMap { ($0 as? [String: Any]).map { (nil, $0) } }
                }
            }
            if records.isEmpty, first(dictionary, ["model", "model_id", "modelID", "id"]) != nil {
                records.append((nil, dictionary))
            }
            if records.isEmpty {
                let envelope: Set<String> = ["prices", "models", "data", "results", "source", "captured_at", "capturedat", "timestamp"]
                for (key, value) in dictionary where !envelope.contains(key.lowercased()) {
                    if let item = value as? [String: Any] { records.append((key, item)) }
                }
            }
        } else if let values = object as? [Any] {
            records = values.compactMap { ($0 as? [String: Any]).map { (nil, $0) } }
        }

        var merged: [String: PublicPrice] = [:]
        for record in records {
            guard let price = parsePrice(record.item, hint: record.hint) else { continue }
            if let existing = merged[price.modelID] {
                merged[price.modelID] = PublicPrice(modelID: price.modelID,
                                                    inputUSDPerMillion: price.inputUSDPerMillion ?? existing.inputUSDPerMillion,
                                                    outputUSDPerMillion: price.outputUSDPerMillion ?? existing.outputUSDPerMillion,
                                                    cacheReadUSDPerMillion: price.cacheReadUSDPerMillion ?? existing.cacheReadUSDPerMillion,
                                                    providers: price.providers ?? existing.providers)
            } else { merged[price.modelID] = price }
        }
        guard !merged.isEmpty else { return nil }
        let sorted = merged.values.sorted { $0.modelID.localizedStandardCompare($1.modelID) == .orderedAscending }
        return PublicPricing(capturedAt: date(first(root, ["captured_at", "capturedAt", "timestamp"])), prices: sorted)
    }

    private static func parsePrice(_ item: [String: Any], hint: String?) -> PublicPrice? {
        let model = string(first(item, ["model", "model_id", "modelID", "id"])) ?? hint
        guard let model, !model.isEmpty else { return nil }
        let input = rate(first(item, ["input_usd", "input_price_usd", "input_usd_per_million_tokens", "inputUSDPerMillionTokens", "input"]))
        let output = rate(first(item, ["output_usd", "output_price_usd", "output_usd_per_million_tokens", "outputUSDPerMillionTokens", "output"]))
        let cacheRead = rate(first(item, ["cache_read_usd", "cache_read_price_usd", "cache_read_usd_per_million_tokens", "cacheReadUSDPerMillionTokens"]))
        guard input != nil || output != nil else { return nil }
        return PublicPrice(modelID: model, inputUSDPerMillion: input, outputUSDPerMillion: output, cacheReadUSDPerMillion: cacheRead,
                           providers: integer(first(item, ["providers", "provider_count", "advertised_providers"])))
    }

    private static func first(_ object: [String: Any], _ keys: [String]) -> Any? {
        for key in keys { if let value = object[key] { return value } }
        let lowered = Dictionary(object.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        for key in keys { if let value = lowered[key.lowercased()] { return value } }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    // NOTE: bare `input_price` / `output_price` are deliberately NOT read. The
    // public feed publishes those in micro-USD, which would overstate any
    // estimate by 1,000,000x; only dollar-denominated keys are accepted.

    /// Non-negative finite number; accepts `0.22`, `"0.22"` and `"$0.2200"`.
    private static func rate(_ value: Any?) -> Double? {
        let parsed: Double?
        if let number = value as? NSNumber { parsed = number.doubleValue }
        else if let text = value as? String {
            parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ""))
        } else { parsed = nil }
        guard let parsed, parsed.isFinite, parsed >= 0 else { return nil }
        return parsed
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, number.intValue >= 0 { return number.intValue }
        if let text = value as? String, let number = Int(text.trimmingCharacters(in: .whitespaces)), number >= 0 { return number }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        guard let text = value as? String else { return nil }
        if let seconds = Double(text) { return Date(timeIntervalSince1970: seconds) }
        return ISO8601DateFormatter().date(from: text)
    }
}
