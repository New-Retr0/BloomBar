import SwiftUI
import DarkbloomKit

struct ProviderSummary: View {
    @ObservedObject var model: AppModel
    var small: Bool
    private var health: ProviderHealth { model.health }
    private var s: ProviderSnapshot { model.snapshot }

    var body: some View {
        let fresh = s.running && s.state.fresh && s.state.pidMatches && health.kind != .unreachable
        VStack(alignment: .leading, spacing: small ? 14 : 18) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 9) {
                        ZStack {
                            if health.kind == .working || health.kind == .starting {
                                BrailleSpinner(size: 14, tint: health.tone.color)
                            } else { StatusDot(tone: health.tone, size: 9) }
                        }.frame(width: 17, height: 17)
                        Text(health.title).font(.system(size: small ? 21 : 24, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.72).help(health.title)
                    }.frame(height: small ? 25 : 30)
                    Text(health.detail).font(.body).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail).help(health.detail)
                    Text(s.running ? "Up \(Fmt.uptime(s.ageSeconds))" : "Provider offline")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading)
                GPURing(telemetry: model.telemetry, animate: model.preferences.animateGPU)
                    .frame(width: small ? 66 : 78, height: small ? 66 : 78)
                    .help("GPU use across all apps on this Mac")
            }
            Divider()
            HStack(spacing: 12) {
                StatTile(label: "Requests", value: fresh ? Fmt.count(s.requestsServed) : Fmt.dash)
                StatTile(label: "Tokens", value: fresh ? Fmt.tokens(s.tokensGenerated) : Fmt.dash)
                StatTile(label: "Active slots", value: fresh ? slots : Fmt.dash)
                if !small { StatTile(label: "GPU memory", value: fresh ? Fmt.gb(s.memory.gpuActiveGB) : Fmt.dash) }
            }
                .help("Session totals and concurrent requests")
        }
    }

    private var slots: String {
        guard let active = s.concurrency else { return Fmt.dash }
        return s.maxConcurrency.map { "\(active) of \($0)" } ?? String(active)
    }
}

struct HardwarePanel: View {
    @ObservedObject var telemetry: Telemetry
    let chip: String

    var body: some View {
        let gpu = telemetry.gpu
        Card {
            VStack(spacing: 14) {
                HStack {
                    Label(chip, systemImage: "cpu").font(.headline)
                    Spacer()
                    if let cores = gpu.cores { Text("\(cores) GPU cores").font(.callout).foregroundStyle(.secondary) }
                }
                HStack(spacing: 10) {
                    StatTile(label: "Renderer", value: Fmt.percent(gpu.renderer))
                    StatTile(label: "Tiler", value: Fmt.percent(gpu.tiler))
                    StatTile(label: "Thermal state", value: telemetry.thermalLabel)
                }
            }
        }
    }
}
