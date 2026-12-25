import Foundation

public enum ProviderError: LocalizedError, Equatable {
    case controllerMissing
    case commandFailed(String)
    case timedOut(String)
    case cancelled
    case invalidResponse(String)
    case unknownModel
    case vendorMissing
    /// The action itself worked; only reading the status afterwards didn't. Never shown as a failure.
    case statusUnreadableAfterSuccess(String)

    public var errorDescription: String? {
        switch self {
        case .controllerMissing: return "The Darkbloom controller wasn't found."
        case .commandFailed(let message): return message
        case .timedOut(let operation): return "\(operation) timed out; the provider was left in its last safe state."
        case .cancelled: return "Cancelled; no model was activated."
        case .invalidResponse(let what): return "The provider returned an unreadable response (\(what))."
        case .unknownModel: return "That model isn't in the signed catalog."
        case .vendorMissing: return "The signed Darkbloom provider wasn't found on this Mac."
        case .statusUnreadableAfterSuccess(let operation): return "\(operation) went through. The provider's status couldn't be read just then; it refreshes by itself."
        }
    }
}

/// Everything the app needs from a Darkbloom provider. The UI and stores depend
/// only on this protocol, so the same app runs against the real controller, a
/// future vendor-CLI backend, or deterministic fixtures for demos and tests.
///
/// Mutating calls return the fresh status so callers never act on stale state.
public protocol ProviderService: Sendable {
    func status() async throws -> ProviderSnapshot

    func start() async throws -> ProviderSnapshot
    func stop() async throws -> ProviderSnapshot
    func restart() async throws -> ProviderSnapshot

    func switchModel(modelID: String) async throws -> ProviderSnapshot
    func addSecondModel(modelID: String) async throws -> ProviderSnapshot
    func replaceSecondModel(modelID: String) async throws -> ProviderSnapshot

    /// Saves how many requests one loaded model works on at once (`nil` = automatic, the provider chooses) and how many models
    /// may be resident. Writes the provider's config only; it takes effect the next time the provider starts, and nothing is
    /// started, stopped or restarted. Returns the fresh status.
    func setServingLimits(concurrency: Int?, slots: Int) async throws -> ProviderSnapshot

    /// Saves when this Mac serves, as the provider's own weekly `[schedule]`. Writes the config only: the provider reads it when it
    /// starts, so a running provider needs a restart to apply it, and nothing is started or stopped here. Returns the fresh status.
    func setSchedule(_ schedule: AvailabilitySchedule) async throws -> ProviderSnapshot

    func catalog() async throws -> [ModelCatalogEntry]
    func scanLocalModels(matching catalog: [ModelCatalogEntry]) async -> [LocalModelMeasurement]
    func download(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> String

    func diagnoseCapacity() async throws -> CapacityReport
    func networkSnapshot() async throws -> NetworkSnapshot
    /// Per-model supply and demand (how many loaded machines are actually busy, what goes unserved) from Darkbloom's public
    /// network feed. No account involved.
    func networkEconomics() async throws -> NetworkEconomics
    func refreshAttestation() async throws -> AttestationSnapshot
    func tune(modelID: String, progress: @escaping @Sendable (String) -> Void) async throws -> ConcurrencyProfile
    func checkForUpdate() async throws -> ProviderRelease
    func installUpdate() async throws -> String

    /// First-time setup. `linkAccount` runs the vendor's browser device-code sign-in (no
    /// credential passes through this app). `installAndStart` calls the vendor's own `start`,
    /// which installs the provider service and watchdog and begins serving.
    func linkAccount(progress: @escaping @Sendable (String) -> Void) async throws -> String
    func installAndStart(modelID: String, mode: ServeMode) async throws -> ProviderSnapshot

    /// Stops the command currently running (a download or benchmark). Never
    /// touches the provider process itself.
    func cancelCurrentOperation()
}
