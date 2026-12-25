import SwiftUI
import DarkbloomKit

/// Which apps hold the most memory — shown when the provider's capacity check says a model won't fit, because
/// "21.1 GB usable of 64" is unexplained until you can see where the rest went. Read-only: nothing here quits,
/// pauses or reconfigures another app.
struct MemoryUsersCard: View {
    let report: MemoryReport
    let line: CapacityLine?
    let isRefreshing: Bool
    let refresh: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack {
                    Caption("What's using this Mac's memory")
                    Spacer()
                    Text("Sampled \(Fmt.ago(report.sampledAt))").font(.system(size: 11)).foregroundStyle(.secondary)
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise").loading(isRefreshing)
                    }
                    .buttonStyle(.borderless).help("Sample again").disabled(isRefreshing)
                }

                if let gap = line?.shortfallGB, let biggest = report.userCovering(shortfallGB: gap) {
                    Label("\(biggest.name) alone holds \(gb(biggest.gigabytes)), more than the \(gb(gap)) the model is short by.",
                          systemImage: "lightbulb")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }

                let peak = max(report.users.first?.bytes ?? 1, 1)
                ForEach(report.users) { user in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(user.name).font(.system(size: 13)).lineLimit(1)
                            if user.processCount > 1 {
                                Text("\(user.processCount) processes").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text(gb(user.gigabytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        }
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.75))
                                .frame(width: max(2, geo.size.width * CGFloat(Double(user.bytes) / Double(peak))))
                        }.frame(height: 4)
                    }
                    .accessibilityElement(children: .combine)
                }

                if let hint = report.users.compactMap(\.hint).first {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let system = report.system, let used = system.usedBytes {
                    Divider()
                    Text(systemLine(used: used, system: system)).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Figures match Activity Monitor's Memory column. BloomBar only reports this; it never quits or changes another app.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func gb(_ value: Double) -> String { String(format: "%.1f GB", value) }

    private func systemLine(used: Int64, system: MemorySystem) -> String {
        func g(_ bytes: Int64?) -> String? { bytes.map { String(format: "%.1f", Double($0) / 1_073_741_824) } }
        var parts = ["Whole Mac: \(g(used) ?? "?") GB in use"]
        if let wired = g(system.wiredBytes) { parts.append("\(wired) wired") }
        if let compressed = g(system.compressedBytes) { parts.append("\(compressed) compressed") }
        if let unused = g(system.unusedBytes) { parts.append("\(unused) unused") }
        return parts.joined(separator: " · ")
    }
}
