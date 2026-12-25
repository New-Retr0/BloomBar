import Foundation

/// The three models the controller's `switch` / `parallel` commands understand.
public enum ModelKey: String, CaseIterable, Codable, Sendable {
    case gemma, qwen, oss

    public var modelID: String {
        switch self {
        case .gemma: return "gemma-4-26b-qat-4bit"
        case .qwen: return "qwen3.6-35b-a3b-vl-mtp-mxfp8"
        case .oss: return "gpt-oss-20b"
        }
    }

    public var displayName: String {
        switch self {
        case .gemma: return "Gemma 4 26B"
        case .qwen: return "Qwen 3.6 35B"
        case .oss: return "GPT-OSS 20B"
        }
    }

    public static func key(forModelID id: String) -> ModelKey? { allCases.first { $0.modelID == id } }
}

/// One model as the signed catalog describes it, merged with what is cached
/// locally and what the provider currently has warm.
public struct ModelCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var version: String?
    public var family: String?
    public var quantization: String?
    public var capabilities: [String]
    // Optional so catalogs saved before this field was tracked still decode.
    public var requiredProviderCapabilities: [String]?
    public var fileCount: Int?
    public var totalSizeBytes: Int64?
    public var estimatedMemoryGB: Double?
    public var minRAMGB: Double?
    public var maxContextLength: Int?
    public var maxOutputLength: Int?
    public var summary: String?
    /// Other names this model is cached under (the catalog's Hugging Face ids). The vendor lists
    /// downloaded models by repo id, which can differ from the catalog `id`.
    public var aliases: [String] = []
    public var localPath: String?
    public var localSizeBytes: Int64?
    public var localFileCount: Int?
    public var manifestPresent = false
    public var isLocal = false
    public var isConfigured = false
    public var isWarm = false

    public init(id: String, displayName: String? = nil, version: String? = nil, family: String? = nil,
                quantization: String? = nil, capabilities: [String] = [], fileCount: Int? = nil,
                totalSizeBytes: Int64? = nil, estimatedMemoryGB: Double? = nil, minRAMGB: Double? = nil,
                maxContextLength: Int? = nil, maxOutputLength: Int? = nil, summary: String? = nil) {
        self.id = id
        self.displayName = displayName ?? Self.friendlyName(for: id)
        self.version = version
        self.family = family
        self.quantization = quantization
        self.capabilities = capabilities
        self.fileCount = fileCount
        self.totalSizeBytes = totalSizeBytes
        self.estimatedMemoryGB = estimatedMemoryGB
        self.minRAMGB = minRAMGB
        self.maxContextLength = maxContextLength
        self.maxOutputLength = maxOutputLength
        self.summary = summary
    }

    public static func friendlyName(for id: String) -> String {
        switch id {
        case "gemma-4-26b-qat-4bit": return "Gemma 4 26B (QAT 4-bit)"
        case "gemma-4-26b": return "Gemma 4 26B"
        case "gemma-4-26b-8bit": return "Gemma 4 26B (8-bit)"
        case "qwen3.6-35b-a3b-vl-mtp-mxfp8": return "Qwen 3.6 35B A3B VL"
        case "qwen3.5-35b-a3b": return "Qwen 3.5 35B A3B"
        case "qwen3-vl-30b-a3b-instruct": return "Qwen 3 VL 30B A3B"
        case "gpt-oss-20b": return "GPT-OSS 20B"
        case "mlx-community/Qwen2.5-0.5B-Instruct-4bit": return "Qwen 2.5 0.5B Instruct"
        case "facebook/opt-125m": return "OPT 125M"
        default: return id.split(separator: "/").last.map(String.init)?
            .replacingOccurrences(of: "-", with: " ").capitalized ?? id
        }
    }

    /// True when `name` (a local cache id) refers to this catalog model under any of its names.
    public func matches(localID name: String) -> Bool {
        let wanted = name.lowercased()
        return ([id] + aliases).contains { $0.lowercased() == wanted }
    }

    public var diskBytes: Int64? { localSizeBytes ?? totalSizeBytes }

    public enum Status: String, Sendable { case warm, configured, downloaded, catalogOnly }
    public var status: Status {
        if isWarm { return .warm }
        if isConfigured { return .configured }
        if isLocal { return .downloaded }
        return .catalogOnly
    }
}

/// A model snapshot found in a Hugging Face cache folder.
public struct LocalModelMeasurement: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var path: String
    public var fileCount: Int
    public var sizeBytes: Int64
    public var measuredAt: Date
    public var manifestPresent: Bool
    public var estimatedMemoryGB: Double?

    public init(id: String, path: String, fileCount: Int, sizeBytes: Int64, measuredAt: Date,
                manifestPresent: Bool, estimatedMemoryGB: Double?) {
        self.id = id
        self.path = path
        self.fileCount = fileCount
        self.sizeBytes = sizeBytes
        self.measuredAt = measuredAt
        self.manifestPresent = manifestPresent
        self.estimatedMemoryGB = estimatedMemoryGB
    }
}
