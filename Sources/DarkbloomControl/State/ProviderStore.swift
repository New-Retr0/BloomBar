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

    var onPollFinished: (() -> Void)?
    /// Called after each successful status read (earnings, metrics, notifications).
    var onSnapshot: ((ProviderSnapshot) -> Void)?
    /// Seconds between polls; the app lowers this while its UI is visible.
    var pollInterval: TimeInterval = 20 {
        didSet { if pollInterval != oldValue { schedulePoll() } }
    }

    private let service: ProviderService
    private let detectFacts: () -> SetupFacts
    private var consecutiveFailures = 0
    private var snapshotRevision: UInt64 = 0
    private var inFlight = false
    private var needsWakeRead = false
    private var pollTask: Task<Void, Never>?
    private var polling = false
    private var lastPoll: ContinuousClock.Instant?
    static let failureThreshold = 3

    init(service: ProviderService, paths: AppPaths, facts: (() -> SetupFacts)? = nil) {
        self.service = service
        self.detectFacts = facts ?? { SetupFacts.detect(paths: paths) }
        reachability = paths.controller == nil ? .missing : .unknown
        refreshSetup()
    }

    deinit { pollTask?.cancel() }

    func startPolling() {
        guard !polling, reachability != .missing else { return }
        polling = true
        schedulePoll()
    }

    func stopPolling() {
        polling = false
        pollTask?.cancel()
        pollTask = nil
    }

    // Sleep to the next deadline instead of waking every second to check the time.
    // Only a pending sleep is cancellable. Changing cadence never cancels a status read.
    private func schedulePoll() {
        guard polling, !inFlight else { return }
        pollTask?.cancel()
        let deadline = lastPoll.map { max(.now + .seconds(1), $0 + .seconds(pollInterval)) } ?? .now
        pollTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, tolerance: .milliseconds(250), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.pollTask = nil
            await self?.refresh()
        }
    }

    /// Opening a second surface should reuse a just-completed status read.
    func refreshForDisplay(now: Date = Date()) async {
        if reachability == .ok, let lastSuccessfulRead,
           (0..<2).contains(now.timeIntervalSince(lastSuccessfulRead)) { return }
        await refresh()
    }

    func refreshAfterWake() async {
        if inFlight {
            // Discard a read that started before sleep. Queue just one follow-up.
            snapshotRevision &+= 1
            needsWakeRead = true
            return
        }
        await refresh()
    }

    func refresh() async {
        guard !inFlight, reachability != .missing else { return }
        pollTask?.cancel()
        pollTask = nil
        inFlight = true
        lastPoll = .now
        defer {
            inFlight = false
            if needsWakeRead {
                needsWakeRead = false
                Task { [weak self] in await self?.refresh() }
            } else {
                schedulePoll()
                onPollFinished?()
            }
        }
        // A command can finish while status is in flight. Its result wins.
        let revision = snapshotRevision
        do {
            let value = try await service.status()
            guard revision == snapshotRevision else { return }
            apply(value)
        } catch {
            guard revision == snapshotRevision else { return }
            consecutiveFailures += 1
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            // With no good read yet there is nothing to fall back on; otherwise wait
            // for a run of misses so one slow poll doesn't flicker the menu bar.
            if lastSuccessfulRead == nil || consecutiveFailures >= Self.failureThreshold {
                if reachability != .failing(message) { reachability = .failing(message) }
            }
        }
    }

    /// Accepts a fresh snapshot from a poll or from a mutating command.
    func apply(_ value: ProviderSnapshot) {
        snapshotRevision &+= 1
        consecutiveFailures = 0
        if reachability != .ok { reachability = .ok }
        lastSuccessfulRead = Date()
        if snapshot != value { snapshot = value }
        let next = AttestationSnapshot.fromStatus(value, previous: attestation)
        if attestation != next { attestation = next }
        if !value.running { refreshSetup() }
        onSnapshot?(value)
    }

    func setAttestation(_ value: AttestationSnapshot) {
        var merged = value
        merged.coordinator = attestation.coordinator == .verified ? .verified : value.coordinator
        // The live poll is authoritative for App Attest; a refresh only adds its timestamp and detail.
        if attestation.appAttest != .unknown { merged.appAttest = attestation.appAttest }
        if attestation != merged { attestation = merged }
    }

    /// Re-reads what's installed (cheap file checks) and the issues that follow from it.
    func refreshSetup() {
        let detected = detectFacts()
        if facts != detected { facts = detected }
        let issues = SetupPreflight.issues(facts: detected)
        if setupIssues != issues { setupIssues = issues }
    }
}
