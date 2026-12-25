import Foundation

/// A long-running action the app is currently performing. Only one runs at a
/// time; the UI shows it in place of the primary action.
public struct OperationProgress: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case idle, startProvider, stopProvider, restartProvider, switchModel, download
        case capacityCheck, networkCheck, attestation, tuning, updateCheck, updateInstall
        case linkAccount, installService, saveSettings
    }

    public var kind: Kind = .idle
    public var title = ""
    public var detail = ""
    /// 0…1 when the operation can report real progress; `nil` is indeterminate.
    public var fraction: Double?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var isCancellable = false
    public var error: String?

    public init() {}

    public init(kind: Kind, title: String, detail: String, isCancellable: Bool = false, startedAt: Date = Date()) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.isCancellable = isCancellable
        self.startedAt = startedAt
    }

    public var isActive: Bool { kind != .idle && finishedAt == nil && error == nil }
}

/// One privacy-safe operational sample: counters, model IDs, memory and errors.
/// Never prompts, responses, credentials or payloads.
public struct PerformanceSample: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var modelID: String?
    public var requests: Int?
    public var tokens: Int?
    /// The provider's prompt-token counter and the cached part of it (nil in samples saved before these were tracked).
    public var promptTokens: Int?
    public var cachedTokens: Int?
    public var concurrency: Int?
    public var gpuMemoryGB: Double?
    public var rssMB: Double?
    public var cpuPercent: Double?
    public var error: String?

    public init(timestamp: Date, modelID: String? = nil, requests: Int? = nil, tokens: Int? = nil,
                promptTokens: Int? = nil, cachedTokens: Int? = nil, concurrency: Int? = nil, gpuMemoryGB: Double? = nil, rssMB: Double? = nil,
                cpuPercent: Double? = nil, error: String? = nil) {
        self.timestamp = timestamp
        self.modelID = modelID
        self.requests = requests
        self.tokens = tokens
        self.promptTokens = promptTokens
        self.cachedTokens = cachedTokens
        self.concurrency = concurrency
        self.gpuMemoryGB = gpuMemoryGB
        self.rssMB = rssMB
        self.cpuPercent = cpuPercent
        self.error = error
    }
}
