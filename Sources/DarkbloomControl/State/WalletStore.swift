import SwiftUI
import DarkbloomKit

@MainActor
final class WalletStore: ObservableObject {
    @Published private(set) var balance: WalletBalance?
    @Published private(set) var checked: Date?
    @Published private(set) var error: String?
    @Published private(set) var connected = false
    @Published private(set) var needsUnlock = false
    private enum Activity { case idle, reading, verifying, saving, removing }
    @Published private var activity = Activity.idle
    var busy: Bool { activity != .idle }
    var canCancel: Bool { activity == .verifying }
    private let storage: (any WalletKeyStorage)?
    private let fetch: (String) async throws -> WalletBalance
    private var task: Task<Void, Never>?
    // Keychain remains the only persistent store. Keep the authorized key
    // private to this process so balance polling never requires another grant.
    private var sessionKey: String?
    private var attemptedRestore = false
    private var retryAt: Date?
    private static let retryDelays: [TimeInterval] = [0, 60, 120, 240, 300]
    private var failures = 0

    init(storage: (any WalletKeyStorage)?, fetch: @escaping (String) async throws -> WalletBalance = WalletClient.fetch) {
        self.storage = storage
        self.fetch = fetch
    }

    // Remember navigation only. The browser handoff must never save a form draft.
    private var returnDeadline: Date?
    var awaitingKey: Bool {
        guard let returnDeadline else { return false }
        return !connected && !busy && Date() < returnDeadline
    }

    func expectKeyFromConsole() { returnDeadline = Date().addingTimeInterval(600) }
    func clearKeyReturn() { returnDeadline = nil }

    func refreshIfNeeded(now: Date = Date()) {
        // Only the first restore can ask for access automatically. A denied
        // read or rejected key requires an explicit action in Earnings.
        if attemptedRestore {
            guard sessionKey != nil else { return }
            if let retryAt {
                guard now >= retryAt else { return }
            } else {
                guard let checked, now.timeIntervalSince(checked) >= 60 else { return }
            }
        }
        refresh()
    }

    func refresh(using supplied: String? = nil) {
        guard let storage, !busy, supplied == nil || (!connected && !needsUnlock) else { return }
        clearKeyReturn()
        attemptedRestore = true
        retryAt = nil
        activity = supplied == nil ? .reading : .verifying
        if error != nil { error = nil }
        task = Task {
            defer { if !Task.isCancelled { activity = .idle; task = nil } }
            guard !Task.isCancelled else { return }
            let token: String
            if let supplied {
                token = supplied
            } else if let sessionKey {
                token = sessionKey
            } else {
                do {
                    let saved = try await storage.load()
                    needsUnlock = false
                    connected = saved != nil
                    guard let saved else { balance = nil; checked = nil; return }
                    sessionKey = saved
                    token = saved
                } catch {
                    needsUnlock = true
                    balance = nil
                    checked = nil
                    self.error = "Keychain unavailable. Retry."
                    return
                }
            }

            let result: WalletBalance
            do {
                result = try await fetch(token)
            } catch {
                guard !Task.isCancelled else { return }
                balance = nil
                checked = nil
                if case WalletClient.Failure.invalidKey = error {
                    sessionKey = nil
                    self.error = connected ? "Key rejected. Disconnect to replace." : "Check your inference key."
                } else {
                    // A transient first failure can retry on the next visit.
                    // Reopening the menu during an outage must not hammer the API.
                    if connected {
                        var delay = Self.retryDelays[failures]
                        failures = min(Self.retryDelays.count - 1, failures + 1)
                        if case WalletClient.Failure.retryAfter(let seconds) = error {
                            delay = max(delay, min(seconds, 3600))
                        }
                        retryAt = Date().addingTimeInterval(delay)
                    }
                    self.error = "Balance unavailable. Try again."
                }
                return
            }
            guard !Task.isCancelled else { return }
            if supplied != nil {
                activity = .saving
                do { try await storage.save(token) }
                catch {
                    self.error = "Keychain couldn’t save the key."
                    return
                }
                sessionKey = token
                connected = true
            }
            failures = 0
            if balance != result { balance = result }
            checked = Date()
        }
    }

    func cancelConnection() {
        guard canCancel else { return }
        task?.cancel()
        task = nil
        activity = .idle
    }

    func disconnect() {
        guard let storage, connected, !busy else { return }
        clearKeyReturn()
        activity = .removing
        if error != nil { error = nil }
        task = Task {
            defer { activity = .idle; task = nil }
            do { try await storage.remove() }
            catch {
                self.error = "Key still saved. Try again."
                return
            }
            sessionKey = nil
            retryAt = nil
            failures = 0
            connected = false
            needsUnlock = false
            balance = nil
            checked = nil
        }
    }
}
