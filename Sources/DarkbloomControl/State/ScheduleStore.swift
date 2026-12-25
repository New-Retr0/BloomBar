import Foundation
import DarkbloomKit

/// The weekly availability the owner is editing, and the saved one the provider holds.
///
/// The provider itself enforces the schedule (it drains, disconnects and unloads outside a window), so this store only edits and
/// saves it. Saving writes the provider's config and nothing else; the provider reads it when it starts, so a running provider
/// needs a restart to apply it, which the page offers but never does on its own.
@MainActor
final class ScheduleStore: ObservableObject {
    @Published var draft = AvailabilitySchedule.off
    /// The saved schedule last copied into `draft`. While the draft still matches it, the draft follows the provider.
    private var synced = AvailabilitySchedule.off
    private var hasSynced = false

    private let service: ProviderService
    private let operations: OperationCenter
    private let provider: ProviderStore

    init(service: ProviderService, operations: OperationCenter, provider: ProviderStore) {
        self.service = service
        self.operations = operations
        self.provider = provider
    }

    var saved: AvailabilitySchedule { provider.snapshot.schedule.schedule }
    var isDirty: Bool { !draft.isSame(as: synced) }
    var restartRequired: Bool { provider.snapshot.schedule.restartRequired }
    var providerRunning: Bool { provider.snapshot.running }
    var problems: [AvailabilitySchedule.Problem] { draft.problems }

    /// Called after every status read: adopt what the provider has saved unless there are edits in progress.
    func providerChanged() {
        guard provider.reachability == .ok || !hasSynced else { return }
        let current = saved
        // `draft.isSame(as: current)`: the draft is what the provider now has saved, so there is nothing left unsaved.
        if !hasSynced || draft.isSame(as: current) || (!isDirty && !current.isSame(as: synced)) {
            synced = current
            draft = current
            hasSynced = true
        }
    }

    func revert() { draft = synced }

    // MARK: Editing

    func add(_ window: ScheduleWindow) {
        guard draft.windows.count < AvailabilitySchedule.maxWindows else { return }
        draft.windows.append(window)
        draft.enabled = true
    }

    func remove(_ id: ScheduleWindow.ID) {
        draft.windows.removeAll { $0.id == id }
    }

    func update(_ window: ScheduleWindow) {
        guard let index = draft.windows.firstIndex(where: { $0.id == window.id }) else { return }
        draft.windows[index] = window
    }

    // MARK: Saving

    /// Writes the draft to the provider's config. Nothing starts, stops or restarts.
    func save() async {
        guard draft.isSavable, isDirty else { return }
        let schedule = draft
        let detail = providerRunning ? "Writing the provider's config. Nothing restarts." : "Writing the provider's config."
        let done = providerRunning ? "Saved. Restart the provider to apply it." : "Saved. It applies when the provider starts."
        if let snapshot = await operations.perform(.saveSettings, title: "Saving the schedule", detail: detail,
                                                   work: { try await self.service.setSchedule(schedule) }, summary: { _ in done }) {
            provider.apply(snapshot)
            synced = snapshot.schedule.schedule
            draft = synced
        }
    }

    // MARK: Derived text

    /// Open hours per day of the saved schedule (24 when it isn't limiting anything).
    var savedHoursPerDay: Double { saved.enabled ? saved.hoursPerDay : 24 }

    /// Where the provider is in its schedule right now, in plain words.
    func statusLine(now: Date = Date()) -> String? {
        let s = provider.snapshot
        guard saved.enabled else { return nil }
        if restartRequired { return "Saved. The running provider is still on its old hours until it restarts." }
        guard s.running else { return "The provider is stopped. Start it and it follows this schedule." }
        let next = saved.nextTransition(after: now)
        if saved.isOpen(at: now) {
            return next.map { "Open now. Closes \(ScheduleText.when($0.at, now: now))." } ?? "Open all week."
        }
        return next.map { "Closed now. Opens \(ScheduleText.when($0.at, now: now))." } ?? "Closed."
    }
}
