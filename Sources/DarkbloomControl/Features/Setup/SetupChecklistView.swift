import SwiftUI
import DarkbloomKit

/// "Set up this Mac": the ordered steps, with one primary action — for the first step that
/// isn't done. Each action is explicit; the last one (install and start) asks first.
struct SetupChecklistView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var setup: SetupStore

    init(model: AppModel) {
        self.model = model
        _setup = ObservedObject(wrappedValue: model.setup)
    }

    var body: some View {
        Card(tint: .orange) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up this Mac").font(.system(size: 15, weight: .semibold))
                    Text("Complete each step in order.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(setup.steps) { step in StepRow(step: step, model: model, setup: setup) }
            }
        }
    }
}

private struct StepRow: View {
    let step: SetupStep
    @ObservedObject var model: AppModel
    @ObservedObject var setup: SetupStore

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Group {
                // The step that is running right now shows the working spinner instead of an arrow.
                if busy && step.state == .current { BrailleSpinner(size: 14) }
                else { Image(systemName: symbol).foregroundStyle(color).font(.system(size: 15)) }
            }.frame(width: 20, height: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(.system(size: 13, weight: step.state == .current ? .semibold : .regular))
                    .foregroundStyle(step.state == .pending ? .secondary : .primary)
                if step.state == .current || step.state == .pending {
                    Text(step.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if step.state == .current { action }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(step.state == .done ? "Done" : step.state == .current ? "Next step" : "Waiting")
    }

    private var busy: Bool { model.isBusy }

    @ViewBuilder private var action: some View {
        switch step.id {
        case .installed:
            Button("Get Darkbloom") { if let url = URL(string: "https://www.darkbloom.dev") { NSWorkspace.shared.open(url) } }
                .bloomButton(primary: true).controlSize(.small)
        case .account:
            Button("Link account…") { Task { await setup.linkAccount() } }
                .bloomButton(primary: true).controlSize(.small).disabled(busy)
        case .model:
            VStack(alignment: .leading, spacing: 4) {
                Button("Download \(setup.targetName)\(sizeSuffix)") { Task { await setup.downloadModel() } }
                    .bloomButton(primary: true).controlSize(.small).disabled(busy || setup.modelBelowMinimum)
                if setup.modelBelowMinimum, let minimum = setup.targetModel?.minRAMGB {
                    Text("The vendor's minimum is \(Int(minimum)) GB RAM, more than this Mac has.")
                        .font(.system(size: 11)).foregroundStyle(.red)
                }
            }
        case .capacity:
            VStack(alignment: .leading, spacing: 4) {
                Button("Run capacity check") { Task { await setup.checkCapacity() } }
                    .bloomButton(primary: true).controlSize(.small).disabled(busy)
                if case .failed = setup.capacityOutcome, let memory = model.maintenance.memory, !memory.users.isEmpty {
                    Text("Most memory: " + memory.users.prefix(3).map { "\($0.name) \(String(format: "%.1f GB", $0.gigabytes))" }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("See what's using memory") { model.open(.memoryUsage) }.buttonStyle(.link).font(.system(size: 11))
                }
            }
        case .service:
            VStack(alignment: .leading, spacing: 6) {
                Picker("Serve", selection: $setup.mode) {
                    ForEach(ServeMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu).frame(width: 270).controlSize(.small)
                Text(setup.mode.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true).help(setup.mode.summary)
                Button("Install and start…") { model.requestInstallAndStart() }
                    .bloomButton(primary: true).controlSize(.small).disabled(busy)
            }
        }
    }

    private var sizeSuffix: String { setup.targetModel?.diskBytes.map { " (\(Fmt.bytes($0)))" } ?? "" }

    private var symbol: String {
        switch step.state { case .done: "checkmark.circle.fill"; case .current: "arrow.right.circle.fill"; case .pending: "circle" }
    }
    private var color: Color {
        switch step.state { case .done: .green; case .current: .orange; case .pending: .secondary }
    }
}
