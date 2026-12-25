import Foundation
import DarkbloomKit

/// The live provider snapshot: polling, reachability, trust and setup issues.
///
/// Polling never overlaps (a slow status call is skipped, not queued), runs
/// faster while the UI is open, and treats a run of failures as "can't read the
/// provider" rather than silently showing the last good state forever.
@MainActor
final class ProviderStore: ObservableObject {
    @Published private(set) var snapshot = ProviderSnapshot()
    @Published private(set) var reachability: ControllerReachability
    @Published private(set) var attestation = AttestationSnapshot()
    @Published private(set) var lastSuccessfulRead: Date?
    @Published private(set) var setupIssues: [SetupIssue] = []
    @Published private(set) var facts = SetupFacts()

    /// Called after each successful status read (earnings, metrics, notifications).
    var onSnapshot: ((ProviderSnapshot) -> Void)?
    /// Seconds between polls; the app lowers this while its UI is visible.
    var pollInterval: TimeInterval = 20

    private let service: ProviderService
    private let detectFacts: () -> SetupFacts
    private var consecutiveFailures = 0
    private var inFlight = false
    private var pollTask: Task<Void, Never>?
    private var lastPoll = Date.distantPast
    static let failureThreshold = 3

    init(service: ProviderService, paths: AppPaths, facts: (() -> SetupFacts)? = nil) {
        self.service = service
        self.detectFacts = facts ?? { SetupFacts.detect(paths: paths) }
        reachability = paths.controller == nil ? .missing : .unknown
        refreshSetup()
    }

    deinit { pollTask?.cancel() }

    func startPolling() {
        guard pollTask == nil, reachability != .missing else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if Date().timeIntervalSince(self.lastPoll) >= self.pollInterval { await self.refresh() }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stopPolling() { pollTask?.cancel(); pollTask = nil }

    func refresh() async {
        guard !inFlight, reachability != .missing else { return }
        inFlight = true
        lastPoll = Date()
        defer { inFlight = false }
        do {
            apply(try await service.status())
        } catch {
            consecutiveFailures += 1
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            // With no good read yet there is nothing to fall back on; otherwise wait
            // for a run of misses so one slow poll doesn't flicker the menu bar.
            if lastSuccessfulRead == nil || consecutiveFailures >= Self.failureThreshold {
                reachability = .failing(message)
            }
        }
    }

    /// Accepts a fresh snapshot from a poll or from a mutating command.
    func apply(_ value: ProviderSnapshot) {
        consecutiveFailures = 0
        reachability = .ok
        lastSuccessfulRead = Date()
        snapshot = value
        attestation = .fromStatus(value, previous: attestation)
        if !value.running { refreshSetup() }
        onSnapshot?(value)
    }

    func setAttestation(_ value: AttestationSnapshot) {
        var merged = value
        merged.coordinator = attestation.coordinator == .verified ? .verified : value.coordinator
        // The live poll is authoritative for App Attest; a refresh only adds its timestamp and detail.
        if attestation.appAttest != .unknown { merged.appAttest = attestation.appAttest }
        attestation = merged
    }

    /// Re-reads what's installed (cheap file checks) and the issues that follow from it.
    func refreshSetup() {
        facts = detectFacts()
        setupIssues = SetupPreflight.issues(facts: facts)
    }
}
