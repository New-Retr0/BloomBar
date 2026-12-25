import Foundation

/// Trust state. Only values the provider explicitly reports are shown as verified; anything not reported stays `.unknown`.
///
/// Darkbloom authorizes a Mac with **Apple App Attest** (macOS 27 or later). Its older checks — Secure Enclave registration,
/// MDM and Apple Managed Device Attestation — are historical: no new Mac can use them and they grant nothing, so they are not
/// tracked here (the app used to show them as "Unknown" / "Pending", which no action could ever change).
public struct AttestationSnapshot: Decodable, Equatable, Sendable {
    public enum Level: String, Codable, Sendable { case verified, pending, selfSigned = "self_signed", unknown, failed, unsupported }

    /// Whether the coordinator currently authorizes this Mac through App Attest.
    public var appAttest: Level = .unknown
    public var coordinator: Level = .unknown
    public var routingEligible: Bool?
    public var detail: String = ""
    public var checkedAt: Date?

    public init() {}

    /// App Attest needs macOS 27 or later.
    public static let minimumMacOSMajor = 27

    /// What a plain status poll supports: the coordinator's verdict and routing come from the provider's live state, and
    /// the provider reports `online` only while the coordinator's App Attest authorization is current.
    public static func fromStatus(_ snapshot: ProviderSnapshot, previous: AttestationSnapshot,
                                  macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> AttestationSnapshot {
        var value = previous
        switch snapshot.trustStatus {
        case "online": value.coordinator = .verified
        case "self_signed": value.coordinator = .selfSigned
        case .some: value.coordinator = .pending
        case .none: value.coordinator = snapshot.running ? .unknown : previous.coordinator
        }
        if macOSMajor < minimumMacOSMajor { value.appAttest = .unsupported }
        else if !snapshot.running { value.appAttest = .unknown }
        else {
            switch snapshot.trustStatus {
            case "online": value.appAttest = .verified
            case .some: value.appAttest = .pending
            case .none: value.appAttest = .unknown
            }
        }
        value.routingEligible = snapshot.running ? snapshot.readyToServe : nil
        value.detail = snapshot.trustReason ?? previous.detail
        return value
    }

    // The wrapper emits camelCase strings; decode them leniently.
    enum CodingKeys: String, CodingKey { case appAttest, coordinator, routingEligibility, detail, checkedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func level(_ key: CodingKeys) -> Level { Level(rawValue: c.value(key, default: "unknown")) ?? .unknown }
        appAttest = level(.appAttest)
        coordinator = level(.coordinator)
        routingEligible = (try? c.decodeIfPresent(String.self, forKey: .routingEligibility)).map { $0 == "eligible" }
        detail = c.value(.detail, default: "")
        if let text = try? c.decodeIfPresent(String.self, forKey: .checkedAt) {
            checkedAt = ISO8601DateFormatter().date(from: text)
        }
    }
}

/// Result of a concurrency tuning run.
public struct ConcurrencyProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String { modelID }
    public var modelID: String
    public var selectedWidth: Int
    public var testedWidths: [Int]
    public var baselineP95TTFT: Double?
    public var selectedP95TTFT: Double?
    public var decodeTokensPerSecond: Double?
    public var memoryGB: Double?
    public var thermalState: String?
    public var reason: String
    public var measuredAt: Date

    /// The tuner's result out of the wrapper's output. The wrapper prints other lines first (drain notices, which can themselves
    /// be JSON), so "first `{` to last `}`" is not one document; the result is one compact line, the last that decodes.
    public static func parse(output: String) -> ConcurrencyProfile? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for line in output.split(whereSeparator: \.isNewline).reversed() where line.hasPrefix("{") {
            if let profile = try? decoder.decode(ConcurrencyProfile.self, from: Data(line.utf8)) { return profile }
        }
        return nil
    }
}

public enum UpdateState: String, Codable, Sendable { case current, available, unknown }

public struct ProviderRelease: Equatable, Sendable {
    public var installedVersion: String?
    public var latestVersion: String?
    public var state: UpdateState = .unknown
    public var notes: String?
    public var checkedAt: Date?
    public init() {}
}

/// Structured `diagnose --json` output (the read-only cold-admission check).
public struct CapacityReport: Codable, Equatable, Sendable {
    public struct PressureSource: Codable, Equatable, Sendable {
        public var kind: String?
        public var label: String?
        public var isPrimary: Bool?
        public var rssGb: Double?
        public var configuredGb: Double?
        public var cpus: Int?
        public var swapGb: Double?
        public var configuredAllocationConstrainsAdmission: Bool?
        public var configuredAllocationShortfallGb: Double?
    }
    public struct Diagnostic: Codable, Equatable, Sendable {
        public var checkedAt: Double?
        public var exitCode: Int?
        public var admission: String?
    }
    public struct Operations: Codable, Equatable, Sendable {
        public var note: String?
        public var warmModel: String?
        public var coldRestartHeadroomOnly: Bool?
        public var preventsSleep: Bool?
        public var loginRequiredAfterReboot: Bool?
    }
    public var capFraction: Double?
    public var reserveGb: Double?
    public var requiredGb: Double?
    public var capacityLine: String?
    public var pressureSource: PressureSource?
    public var recommendation: String?
    public var diagnostic: Diagnostic?
    public var operations: Operations?

    public static func decode(_ text: String) -> CapacityReport? {
        guard let data = JSONText.extract(text) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(CapacityReport.self, from: data)
    }
}

/// Structured `network --json` output: public pricing plus aggregate capacity.
public struct NetworkSnapshot: Codable, Equatable, Sendable {
    public struct Aggregate: Codable, Equatable, Sendable {
        public var activeProviders: Int?
        public var activeRequests: Int?
        public var queuedRequests: Int?
        public var utilizationPercent: Double?
        public var bottleneckModel: String?
        public var capacityTps: Double?
    }
    public struct ModelRow: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var inputPriceUsd: Double?
        public var outputPriceUsd: Double?
        public var cacheReadPriceUsd: Double?
        public var providers: Int?
        public var configured: Bool?
        public var bottleneck: Bool?

        enum CodingKeys: String, CodingKey { case id, inputPriceUsd, outputPriceUsd, cacheReadPriceUsd, providers, configured, bottleneck }

        /// The live feed sends prices as dollar *strings* ("$0.1900"), older builds as
        /// numbers. Either must decode — one strict field would drop the whole snapshot.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            inputPriceUsd = Self.flexible(c, .inputPriceUsd)
            outputPriceUsd = Self.flexible(c, .outputPriceUsd)
            cacheReadPriceUsd = Self.flexible(c, .cacheReadPriceUsd)
            providers = try? c.decodeIfPresent(Int.self, forKey: .providers)
            configured = try? c.decodeIfPresent(Bool.self, forKey: .configured)
            bottleneck = try? c.decodeIfPresent(Bool.self, forKey: .bottleneck)
        }

        private static func flexible(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
            if let number = try? c.decodeIfPresent(Double.self, forKey: key) { return number.isFinite && number >= 0 ? number : nil }
            guard let text = try? c.decodeIfPresent(String.self, forKey: key) else { return nil }
            let value = Double(text.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespaces))
            return value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
    }
    public var capturedAt: String?
    public var network: Aggregate?
    public var models: [ModelRow] = []
    public var error: String?
    /// The public per-chip earnings block, when the controller passed it through.
    public var peer: PeerEarnings?

    enum CodingKeys: String, CodingKey { case capturedAt, network, models, error }

    /// Public rates in this snapshot, usable directly by the earnings ledger.
    public var pricing: PublicPricing? {
        let prices = models.compactMap { row -> PublicPrice? in
            guard row.inputPriceUsd != nil || row.outputPriceUsd != nil else { return nil }
            return PublicPrice(modelID: row.id, inputUSDPerMillion: row.inputPriceUsd,
                               outputUSDPerMillion: row.outputPriceUsd, cacheReadUSDPerMillion: row.cacheReadPriceUsd,
                               providers: row.providers)
        }
        guard !prices.isEmpty else { return nil }
        return PublicPricing(capturedAt: capturedAt.flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date(), prices: prices)
    }

    public static func decode(_ text: String) -> NetworkSnapshot? {
        guard let data = JSONText.extract(text) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard var snapshot = try? decoder.decode(NetworkSnapshot.self, from: data) else { return nil }
        snapshot.peer = PeerEarnings.parse(text)           // decoded leniently, apart from the strict fields above
        return snapshot
    }
}

/// Pulls a JSON object/array out of command output that may be wrapped in
/// log lines.
public enum JSONText {
    public static func extract(_ output: String) -> Data? {
        // ASCII delimiters cannot occur inside a multibyte UTF-8 sequence. Stop at the first
        // opening delimiter and copy only the payload, without an intermediate String.
        let bytes = output.utf8
        let object = UInt8(ascii: "{"), array = UInt8(ascii: "[")
        guard let start = bytes.firstIndex(where: { $0 == object || $0 == array }) else { return nil }
        let payload = bytes[start...]
        if bytes[start] == array, let end = payload.lastIndex(of: UInt8(ascii: "]")),
           !payload[end...].contains(UInt8(ascii: "}")) {
            return Data(payload[...end])
        }
        // An unmatched '[' in a log prefix can precede a valid object.
        guard let begin = payload.firstIndex(of: object),
              let end = payload[begin...].lastIndex(of: UInt8(ascii: "}")) else { return nil }
        return Data(payload[begin...end])
    }

    public static func object(_ output: String) -> Any? {
        guard let data = extract(output) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
