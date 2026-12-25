import SwiftUI
import DarkbloomKit

/// When this Mac serves. The provider enforces the schedule itself (outside a window it finishes accepted requests, disconnects and
/// unloads its model), so this page edits and saves it; nothing starts or stops from here.
struct ScheduleView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var store: ScheduleStore
    @ObservedObject private var prefs: Preferences

    init(model: AppModel) {
        self.model = model
        _store = ObservedObject(wrappedValue: model.schedule)
        _prefs = ObservedObject(wrappedValue: model.preferences)
    }

    var body: some View {
        DetailPage(model: model, title: "Schedule",
                   subtitle: "Set weekly hours in local time.") {
            masterCard
            if store.draft.enabled { windowsSection }
            if store.draft.enabled || store.saved.enabled || store.isDirty { saveBar }
            if store.restartRequired, !store.isDirty {
                Banner(tone: .info, icon: "arrow.triangle.2.circlepath", title: "Saved. These hours apply when the provider restarts",
                       message: "Nothing changes on the running provider until then. Restarting finishes accepted requests first, then follows the schedule.",
                       actionTitle: "Restart…") { model.requestRestart() }
            }
            if store.draft.enabled || store.saved.enabled { awakeSection }
            DisclosureGroup("How scheduling works") { aboutSection.padding(.top, 10) }
        }
    }

    // MARK: On / off

    private var enabledBinding: Binding<Bool> {
        Binding(get: { store.draft.enabled }, set: { on in
            store.draft.enabled = on
            if on, store.draft.windows.isEmpty { store.add(AvailabilitySchedule.nightly()) }
        })
    }

    private var masterCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Toggle(isOn: enabledBinding) {
                    Text("Use schedule").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch).controlSize(.mini)
                if store.draft.enabled {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        HStack(spacing: 6) {
                            StatusDot(tone: store.isDirty ? .info : tone(at: context.date), size: 7)
                            Text(store.isDirty ? "Unsaved changes." : store.statusLine(now: context.date) ?? "Schedule enabled.")
                                .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.85)
                        }.frame(height: 16)
                    }
                    Text(store.draft.isSavable ? hoursText(store.draft) : "Check the windows below.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("The provider accepts requests whenever it runs.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func tone(at date: Date) -> Tone {
        guard store.providerRunning, !store.restartRequired else { return .neutral }
        return store.saved.isOpen(at: date) ? .positive : .info
    }

    private func hoursText(_ schedule: AvailabilitySchedule) -> String {
        let perDay = schedule.hoursPerDay
        let perWeek = schedule.hoursPerWeek
        if schedule.coversWholeWeek { return "These windows cover the whole week, so the provider never goes quiet." }
        return String(format: "Open about %.1f h a day (%.0f h a week).", perDay, perWeek)
            .replacingOccurrences(of: ".0 h a day", with: " h a day")
    }

    // MARK: Windows

    private var windowsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Windows")
            ForEach(store.draft.windows) { window in
                WindowCard(window: window, update: { store.update($0) }, remove: { store.remove(window.id) })
            }
            HStack {
                Menu {
                    Button("Every night, 10 PM to 7 AM") { store.add(AvailabilitySchedule.nightly()) }
                    Button("Weekday nights, 10 PM to 7 AM") { store.add(AvailabilitySchedule.weekdayNights()) }
                    Button("Weekends, all day") { store.add(AvailabilitySchedule.weekends()) }
                    Button("Weekdays, 9 AM to 5 PM") {
                        store.add(ScheduleWindow(days: [.mon, .tue, .wed, .thu, .fri], startMinutes: 9 * 60, endMinutes: 17 * 60))
                    }
                } label: { Label("Add a window", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(store.draft.windows.count >= AvailabilitySchedule.maxWindows)
                Spacer()
            }
            ForEach(Array(store.problems.enumerated()), id: \.offset) { _, problem in
                Note(icon: "exclamationmark.triangle", tone: .caution, text: problem.message)
            }
            Text("Select the start day. Matching start and end times mean 24 hours.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var saveBar: some View {
        HStack(spacing: Theme.Space.s) {
            Button("Save schedule") { Task { await store.save() } }
                .controlSize(.regular).keyboardShortcut(.defaultAction)
                .disabled(!store.isDirty || !store.draft.isSavable || model.isBusy)
            Button("Revert") { store.revert() }.buttonStyle(.link).font(.system(size: 12)).disabled(!store.isDirty || model.isBusy)
            Spacer()
        }
    }

    // MARK: Staying awake

    private var awakeSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle("Staying awake")
            Card {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Toggle("Prevent sleep during scheduled hours", isOn: $prefs.keepAwakeInWindows)
                        .toggleStyle(.checkbox)
                    Text("Wake this Mac before a window starts and keep the lid open.").padding(.leading, 20)
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: How it works

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    point("The provider follows saved hours after restart, even when BloomBar is closed.")
                    point("Between windows, active requests finish before the model unloads.")
                    point("Allow a few minutes for the model to load at the start of each window.")
                    point("The estimator follows scheduled hours until you adjust its slider.")
                }
            }
            Button("Open the Estimator") { model.openWindow?(.estimator) }.buttonStyle(.link).font(.system(size: 12))
        }
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - One window

private struct WindowCard: View {
    let window: ScheduleWindow
    let update: (ScheduleWindow) -> Void
    let remove: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(spacing: 6) {
                    ForEach(ScheduleDay.allCases, id: \.self) { day in dayChip(day) }
                    Spacer()
                    Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Remove this window")
                }
                HStack(spacing: Theme.Space.s) {
                    Text("From").font(.system(size: 12)).foregroundStyle(.secondary)
                    DatePicker("", selection: timeBinding(window.startMinutes) { var w = window; w.startMinutes = $0; update(w) },
                               displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                    Text("to").font(.system(size: 12)).foregroundStyle(.secondary)
                    DatePicker("", selection: timeBinding(window.endMinutes) { var w = window; w.endMinutes = $0; update(w) },
                               displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                    Spacer()
                }
                Text(ScheduleText.summary(of: window)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8).help(ScheduleText.summary(of: window))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func dayChip(_ day: ScheduleDay) -> some View {
        let on = window.days.contains(day)
        return Button {
            var w = window
            if on { w.days.remove(day) } else { w.days.insert(day) }
            update(w)
        } label: {
            Text(day.initial).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24)
                .background(Circle().fill(on ? Color.accentColor : Color.primary.opacity(0.08)))
                .foregroundStyle(on ? Color(nsColor: .alternateSelectedControlTextColor) : Color.primary)
        }
        .buttonStyle(.plain)
        .help(day.shortLabel)
        .accessibilityLabel(day.shortLabel)
        .accessibilityValue(on ? "Selected" : "Not selected")
    }

    private func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); set((c.hour ?? 0) * 60 + (c.minute ?? 0)) })
    }
}

/// A small inline caveat with an icon.
private struct Note: View {
    let icon: String
    var tone: Tone = .neutral
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).foregroundStyle(tone.color).font(.system(size: 11)).padding(.top, 1)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
