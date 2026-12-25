import SwiftUI
import DarkbloomKit

struct OverviewView: View {
    @ObservedObject var model: AppModel
    @Environment(\.compactLayout) private var compact
    private var s: ProviderSnapshot { model.snapshot }
    private var health: ProviderHealth { model.health }

    var body: some View {
        DetailPage(model: model, title: "Overview") {
            if model.setup.needsSetup {
                if compact { SetupSummaryCard(model: model) } else { SetupChecklistView(model: model) }
            } else {
                Card {
                    VStack(spacing: 16) {
                        ProviderSummary(model: model, small: compact)
                        if !compact { controls }
                    }
                }
            }
            HardwarePanel(telemetry: model.telemetry, chip: model.earnings.machine.chip)
            if health.kind != .unreachable {
                SectionTitle("Readiness")
                Card {
                    VStack(spacing: 10) {
                        ForEach(ReadinessGate.gates(for: s)) { gate in GateRow(gate: gate) }
                    }
                }
                if s.running { session }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if s.inferenceActive {
                Label("Controls unlock after the request", systemImage: "lock").font(.callout).foregroundStyle(.secondary)
            } else if let last = model.provider.lastSuccessfulRead {
                Label("Checked \(last, style: .time)", systemImage: "clock").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if health.kind == .unreachable {
                Button("Retry") { Task { await model.provider.refresh() } }.bloomButton()
            } else if s.running {
                Button { model.requestRestart() } label: { Label("Restart…", systemImage: "arrow.clockwise") }
                    .bloomButton().disabled(model.isBusy || s.inferenceActive)
                Button { model.requestStop() } label: { Label("Stop…", systemImage: "stop.fill") }
                    .bloomButton().disabled(model.isBusy || s.inferenceActive)
            } else if health.kind != .setupRequired {
                Button { model.requestToggle() } label: { Label("Start provider", systemImage: "play.fill") }
                    .bloomButton(primary: true).disabled(model.isBusy)
            }
        }.lineLimit(1).frame(height: 32).glassGroup()
    }

    @ViewBuilder private var session: some View {
        SectionTitle("Session details")
        Card {
            VStack(spacing: 8) {
                KeyValueRow(key: "Model", value: Fmt.model(s.displayModel))
                let fresh = s.state.fresh && s.state.pidMatches
                KeyValueRow(key: "Tokens", value: fresh ? "\(Fmt.tokens(s.promptTokens)) in · \(Fmt.tokens(s.tokensGenerated)) out" : Fmt.dash)
                KeyValueRow(key: "Cached input", value: fresh ? Fmt.tokens(s.cachedInputTokens) : Fmt.dash)
                KeyValueRow(key: "GPU memory", value: fresh ? "\(Fmt.gb(s.memory.gpuActiveGB)) active · \(Fmt.gb(s.memory.gpuCacheGB)) cache" : Fmt.dash)
                KeyValueRow(key: "Provider", value: "\(Fmt.percent(s.process.cpuPercent)) CPU · \(String(format: "%.0f", s.process.rssMB)) MB")
                KeyValueRow(key: "Watchdog", value: s.watchdog.running ? "Running" : "Stopped")
                if s.profileRestartRequired { KeyValueRow(key: "Saved profile", value: "Restart to apply", tone: .info) }
                if !s.activity.isEmpty || s.lastCapacityEvent != nil {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        if !s.activity.isEmpty {
                            Label(s.activity, systemImage: s.activityIsStale ? "clock" : "waveform.path.ecg")
                        }
                        if let event = s.lastCapacityEvent { Label(event, systemImage: "memorychip") }
                    }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Inline stand-in for the setup checklist: what's next, and a hand-off to the window.
private struct SetupSummaryCard: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let step = model.setup.currentStep
        Banner(tone: .caution, icon: "wrench.and.screwdriver.fill", title: "Set up this Mac",
               message: step.map { "Next: \($0.title). \($0.detail)" } ?? "Setup is waiting for you.",
               actionTitle: "Continue in window ↗") { model.openWindow?(.overview) }
    }
}

private struct GateRow: View {
    let gate: ReadinessGate
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Group {
                if gate.state == .pending { BrailleSpinner(size: 13) }
                else { Image(systemName: symbol).foregroundStyle(color) }
            }.frame(width: 18, height: 18)
            Text(gate.title).font(.system(size: 13))
            Spacer()
            Text(gate.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).help(gate.detail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(valueText)
    }
    private var symbol: String {
        switch gate.state { case .pass: "checkmark.circle.fill"; case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.circle.fill"; case .unknown, .pending: "circle.dotted" }
    }
    private var color: Color {
        switch gate.state { case .pass: .green; case .warn: .orange; case .fail: .red; case .unknown, .pending: .secondary }
    }
    private var valueText: String {
        switch gate.state { case .pass: "Passing"; case .pending: "In progress"; case .warn: "Needs attention"; case .fail: "Failing"; case .unknown: "Unknown" }
    }
}
