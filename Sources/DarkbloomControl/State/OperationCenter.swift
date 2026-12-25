import Foundation
import DarkbloomKit

/// Owns "what long-running thing is the app doing right now". Only one runs at a
/// time; every store funnels through `perform` so progress, errors and cleanup
/// behave identically everywhere.
@MainActor
final class OperationCenter: ObservableObject {
    @Published private(set) var current = OperationProgress()
    /// The last failure, kept until dismissed or another operation starts.
    @Published private(set) var lastError: String?
    /// Which operation produced `lastError`, so a page can show the failure beside the thing that failed.
    @Published private(set) var lastErrorKind: OperationProgress.Kind?
    @Published private(set) var lastSuccess: String?
    /// A neutral outcome (e.g. "Cancelled") that isn't a failure and needs no retry.
    @Published private(set) var lastNotice: String?
    /// The one-time code and page the owner must use during an account link (parsed from the vendor's output).
    @Published private(set) var devicePrompt: DevicePrompt?

    private var generation: UInt64 = 0
    private var clearTask: Task<Void, Never>?
    var isBusy: Bool { current.isActive }

    /// Where each action and its outcome are written down (nil in isolated tests).
    var log: OperationLog?

    /// Runs `work` as the active operation. Returns nil if another operation is
    /// running or `work` throws (the error is recorded for the UI).
    @discardableResult
    func perform<T>(_ kind: OperationProgress.Kind, title: String, detail: String, cancellable: Bool = false,
                    work: () async throws -> T, summary: (T) -> String? = { _ in nil }) async -> T? {
        guard !current.isActive else { return nil }
        generation &+= 1
        clearTask?.cancel()
        lastError = nil
        lastErrorKind = nil
        lastSuccess = nil
        lastNotice = nil
        devicePrompt = nil
        current = OperationProgress(kind: kind, title: title, detail: detail, isCancellable: cancellable)
        do {
            let value = try await work()
            let text = summary(value)
            log?.record(kind, outcome: "ok", message: text)
            finish(detail: text)
            return value
        } catch ProviderError.statusUnreadableAfterSuccess(let operation) {
            let message = ProviderError.statusUnreadableAfterSuccess(operation).errorDescription
            log?.record(kind, outcome: "ok-status-unread", message: message)
            devicePrompt = nil
            current = OperationProgress()
            lastNotice = message
            return nil
        } catch ProviderError.cancelled {
            log?.record(kind, outcome: "cancelled")
            devicePrompt = nil
            current = OperationProgress()
            lastNotice = ProviderError.cancelled.errorDescription
            return nil
        } catch is CancellationError {
            devicePrompt = nil
            current = OperationProgress()
            return nil
        } catch {
            log?.record(kind, outcome: "failed", message: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            fail(error)
            return nil
        }
    }

    // A line queued just before completion must not spill into the next action.
    func progressHandler() -> @Sendable (String) -> Void {
        let expected = generation
        return { [weak self] line in
            Task { @MainActor in
                guard let self, self.generation == expected else { return }
                self.report(detail: line)
            }
        }
    }

    func report(detail: String, fraction: Double? = nil) {
        guard current.isActive else { return }
        var next = current
        next.detail = detail
        if current.kind == .linkAccount {
            let found = DeviceCodeParser.parse(detail)
            var merged = devicePrompt ?? DevicePrompt()
            if let code = found.code { merged.code = code }
            if let url = found.url { merged.url = url }
            if !merged.isEmpty, merged != devicePrompt { devicePrompt = merged }
        }
        if let fraction = fraction ?? Self.percent(in: detail), fraction.isFinite {
            next.fraction = min(1, max(0, fraction))
        }
        if next != current { current = next }
    }

    /// Pulls "NN%" out of a progress line so downloads get a real progress bar.
    static func percent(in line: String) -> Double? {
        guard line.contains("%"), let range = line.range(of: #"(\d{1,3}(?:\.\d+)?)\s?%"#, options: .regularExpression) else { return nil }
        let digits = line[range].filter { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value >= 0, value <= 100 else { return nil }
        return value / 100
    }

    func dismissError() { lastError = nil; lastErrorKind = nil }
    func dismissNotice() { lastNotice = nil }
    /// A neutral message that isn't a failure (e.g. "download the model first").
    func notify(_ text: String) { lastNotice = text }

    private func finish(detail: String?) {
        devicePrompt = nil
        var value = current
        value.finishedAt = Date()
        value.fraction = 1
        if let detail { value.detail = detail; lastSuccess = detail }
        current = value
        clearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, !self.current.isActive else { return }
            self.current = OperationProgress()
        }
    }

    private func fail(_ error: Error) {
        devicePrompt = nil
        lastErrorKind = current.kind
        current = OperationProgress()
        lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
