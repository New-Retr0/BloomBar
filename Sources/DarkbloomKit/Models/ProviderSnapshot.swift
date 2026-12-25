import Foundation

/// The provider controller's stable `status --json` contract.
///
/// Every field is tolerant of omission: an older controller or a half-written
/// state file decodes to a safe default, and the UI renders "—" for anything
/// genuinely unknown rather than guessing.
public struct ProviderSnapshot: Codable, Equatable, Sendable {
    /// The saved weekly availability (the provider's own `[schedule]`), and what the running provider is actually enforcing.
    public struct ScheduleReport: Codable, Equatable, Sendable {
        public var schedule = AvailabilitySchedule.off
        public var savedAt: Date?
        /// Saved after the running provider started, so it only takes effect at its next start.
        public var restartRequired = false
        /// The schedule the running provider loaded: the saved one, unless an edit is waiting for a restart (then the one from before
        /// that edit). Nil when it can't be known, in which case nothing is claimed about off-hours.
        public var running: AvailabilitySchedule?
        public init() { running = .off }
        public init(schedule: AvailabilitySchedule, savedAt: Date? = nil, restartRequired: Bool = false, running: AvailabilitySchedule? = nil) {
            self.schedule = schedule; self.savedAt = savedAt; self.restartRequired = restartRequired
            self.running = running ?? (restartRequired ? nil : schedule)
        }
        enum CodingKeys: String, CodingKey { case enabled, windows, savedAt = "saved_at", restartRequired = "restart_required", running = "running_schedule" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schedule = AvailabilitySchedule(enabled: c.value(.enabled, default: false),
                                            windows: (try? c.decode([ScheduleWindow].self, forKey: .windows)) ?? [])
            if let seconds = try? c.decodeIfPresent(Double.self, forKey: .savedAt), seconds > 0 { savedAt = Date(timeIntervalSince1970: seconds) }
            restartRequired = c.value(.restartRequired, default: false)
            if c.contains(.running) {
                running = (try? c.decodeIfPresent(AvailabilitySchedule.self, forKey: .running)) ?? nil     // null = unknown
            } else {
                running = restartRequired ? nil : schedule                                                   // an older controller
            }
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(schedule.enabled, forKey: .enabled)
            try c.encode(schedule.windows, forKey: .windows)
            try c.encodeIfPresent(savedAt.map { $0.timeIntervalSince1970 }, forKey: .savedAt)
            try c.encode(restartRequired, forKey: .restartRequired)
            try c.encode(running, forKey: .running)
        }
    }

    public struct Memory: Codable, Equatable, Sendable {
        public var gpuActiveGB: Double = 0
        public var gpuCacheGB: Double = 0
        public var totalGB: Double = 0
        public var capFraction: Double?
        public var loadHeadroomGB: Double?
        public init() {}
        enum CodingKeys: String, CodingKey {
            case gpuActiveGB = "gpu_active_gb", gpuCacheGB = "gpu_cache_gb", totalGB = "total_gb"
            case capFraction = "cap_fraction", loadHeadroomGB = "load_headroom_gb"
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            gpuActiveGB = c.value(.gpuActiveGB, default: 0)
            gpuCacheGB = c.value(.gpuCacheGB, default: 0)
            totalGB = c.value(.totalGB, default: 0)
            capFraction = try? c.decodeIfPresent(Double.self, forKey: .capFraction)
            loadHeadroomGB = try? c.decodeIfPresent(Double.self, forKey: .loadHeadroomGB)
        }
    }

    public struct ProcessInfo: Codable, Equatable, Sendable {
        public var cpuPercent: Double = 0
        public var rssMB: Double = 0
        public init() {}
        enum CodingKeys: String, CodingKey { case cpuPercent = "cpu_percent", rssMB = "rss_mb" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            cpuPercent = c.value(.cpuPercent, default: 0)
            rssMB = c.value(.rssMB, default: 0)
        }
    }

    public struct StateReport: Codable, Equatable, Sendable {
        public var present = false
        public var pid: Int?
        public var pidMatches = false
        public var fresh = false
        public init() {}
        enum CodingKeys: String, CodingKey { case present, pid, pidMatches = "pid_matches", fresh }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            present = c.value(.present, default: false)
            pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
            pidMatches = c.value(.pidMatches, default: false)
            fresh = c.value(.fresh, default: false)
        }
    }

    public struct Watchdog: Codable, Equatable, Sendable {
        public var running = false
        public var pid: Int?
        public init() {}
    }

    public var running = false
    public var pid: Int?
    /// Controller phase: stopped, loading, stale, partial, error, trust, ready.
    public var phase = "stopped"
    public var stateMessage = ""
    public var activity = ""
    public var activityAgeSeconds: Int?
    public var activityIsStale = false
    public var actionNeeded = false
    public var actionMessage = ""
    public var configuredModels: [String] = []
    public var configuredModelsWarm = false
    public var readyToServe = false
    public var activeLaunchModels: [String] = []
    public var profileRestartRequired = false
    public var profileRestartRecommended = false
    public var warmModels: [String] = []
    public var pendingModels: [String] = []
    public var currentModel: String?
    public var inferenceActive = false
    public var lastModelLoadError: String?
    public var lastCapacityEvent: String?
    public var startedAt: Date?
    public var writtenAt: Date?
    public var ageSeconds = 0
    public var stateAgeSeconds = 0
    public var state = StateReport()
    public var trustStatus: String?
    public var trustReason: String?
    public var watchdog = Watchdog()
    public var process = ProcessInfo()
    public var memory = Memory()
    public var requestsServed: Int?
    public var tokensGenerated: Int?
    /// Prompt tokens the provider has read this session, and how many of them came from its cache. Requests are paid for
    /// the prompt as well as the reply, so these belong in any revenue estimate.
    public var promptTokens: Int?
    public var cachedInputTokens: Int?
    public var concurrency: Int?
    public var maxConcurrency: Int?
    /// Saved `max_model_slots` (how many models may be resident at once); nil when the config doesn't say.
    public var maxModelSlots: Int?
    public var schedule = ScheduleReport()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case running, pid, phase
        case stateMessage = "state_message", activity
        case activityAgeSeconds = "activity_age_secs", activityIsStale = "activity_is_stale"
        case actionNeeded = "action_needed", actionMessage = "action_message"
        case configuredModels = "configured_models", configuredModelsWarm = "configured_models_warm"
        case readyToServe = "ready_to_serve", activeLaunchModels = "active_launch_models"
        case profileRestartRequired = "profile_restart_required"
        case profileRestartRecommended = "profile_restart_recommended"
        case warmModels = "warm_models", pendingModels = "pending_models"
        case currentModel = "current_model", inferenceActive = "inference_active"
        case lastModelLoadError = "last_model_load_error", lastCapacityEvent = "last_capacity_event"
        case startedAt = "started_at", writtenAt = "written_at"
        case ageSeconds = "age_secs", stateAgeSeconds = "state_age_secs"
        case state, trustStatus = "trust_status", trustReason = "trust_reason"
        case watchdog, process, memory
        case requestsServed = "requests_served", tokensGenerated = "tokens_generated"
        case promptTokens = "prompt_tokens", cachedInputTokens = "cached_input_tokens"
        case concurrency, maxConcurrency = "max_concurrency", maxModelSlots = "max_model_slots"
        case schedule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        running = c.value(.running, default: false)
        pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
        phase = c.value(.phase, default: "stopped")
        stateMessage = c.value(.stateMessage, default: "")
        activity = c.value(.activity, default: "")
        activityAgeSeconds = try? c.decodeIfPresent(Int.self, forKey: .activityAgeSeconds)
        activityIsStale = c.value(.activityIsStale, default: false)
        actionNeeded = c.value(.actionNeeded, default: false)
        actionMessage = c.value(.actionMessage, default: "")
        configuredModels = c.value(.configuredModels, default: [])
        configuredModelsWarm = c.value(.configuredModelsWarm, default: false)
        readyToServe = c.value(.readyToServe, default: false)
        activeLaunchModels = c.value(.activeLaunchModels, default: [])
        profileRestartRequired = c.value(.profileRestartRequired, default: false)
        profileRestartRecommended = c.value(.profileRestartRecommended, default: false)
        warmModels = c.value(.warmModels, default: [])
        pendingModels = c.value(.pendingModels, default: [])
        currentModel = try? c.decodeIfPresent(String.self, forKey: .currentModel)
        inferenceActive = c.value(.inferenceActive, default: false)
        lastModelLoadError = try? c.decodeIfPresent(String.self, forKey: .lastModelLoadError)
        lastCapacityEvent = try? c.decodeIfPresent(String.self, forKey: .lastCapacityEvent)
        startedAt = Self.decodeDate(c, .startedAt)
        writtenAt = Self.decodeDate(c, .writtenAt)
        ageSeconds = c.value(.ageSeconds, default: 0)
        stateAgeSeconds = c.value(.stateAgeSeconds, default: 0)
        state = c.value(.state, default: StateReport())
        trustStatus = try? c.decodeIfPresent(String.self, forKey: .trustStatus)
        trustReason = try? c.decodeIfPresent(String.self, forKey: .trustReason)
        watchdog = c.value(.watchdog, default: Watchdog())
        process = c.value(.process, default: ProcessInfo())
        memory = c.value(.memory, default: Memory())
        requestsServed = try? c.decodeIfPresent(Int.self, forKey: .requestsServed)
        tokensGenerated = try? c.decodeIfPresent(Int.self, forKey: .tokensGenerated)
        promptTokens = try? c.decodeIfPresent(Int.self, forKey: .promptTokens)
        cachedInputTokens = try? c.decodeIfPresent(Int.self, forKey: .cachedInputTokens)
        concurrency = try? c.decodeIfPresent(Int.self, forKey: .concurrency)
        maxConcurrency = try? c.decodeIfPresent(Int.self, forKey: .maxConcurrency)
        maxModelSlots = try? c.decodeIfPresent(Int.self, forKey: .maxModelSlots)
        schedule = c.value(.schedule, default: ScheduleReport())
    }

    private static func decodeDate(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        // 0 means "never"; the controller emits epoch seconds, older builds ISO-8601.
        if let seconds = try? c.decodeIfPresent(Double.self, forKey: key) {
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        if let text = try? c.decodeIfPresent(String.self, forKey: key) {
            return ISO8601DateFormatter().date(from: text)
        }
        return nil
    }

    // MARK: Derived

    public var warmCount: Int { warmModels.count }
    public var configuredCount: Int { configuredModels.count }
    public var primaryModelID: String? { configuredModels.first }
    public var secondaryModelID: String? { configuredModels.dropFirst().first }
    /// The best single model to name in the UI.
    public var displayModel: String? { currentModel ?? warmModels.first ?? configuredModels.first }

    /// The provider is running on a schedule it has actually loaded, and a window is open right now. Judged by the hours the running
    /// provider enforces, not by an edit still waiting for a restart.
    public func isInScheduledWindow(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard running, let held = schedule.running, held.enabled else { return false }
        return held.isOpen(at: date, calendar: calendar)
    }

    /// The provider is running on a schedule it has actually loaded, and it is between windows: it has drained, disconnected and
    /// unloaded on purpose.
    public func isInScheduledOffHours(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard running, let held = schedule.running, held.enabled else { return false }
        return !held.isOpen(at: date, calendar: calendar)
    }
}

extension KeyedDecodingContainer {
    /// Decodes a value, falling back to `fallback` when the key is missing,
    /// null, or of an unexpected type.
    func value<T: Decodable>(_ key: Key, default fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}
