import SwiftUI
import DarkbloomKit

struct TrustView: View {
    @ObservedObject var model: AppModel
    @Environment(\.compactLayout) private var compact
    private var a: AttestationSnapshot { model.provider.attestation }

    var body: some View {
        DetailPage(model: model, title: "Trust", subtitle: "Network access and identity checks.") {
            Card {
                VStack(spacing: 18) {
                    TrustRow(title: "Coordinator", icon: "network", level: a.coordinator,
                             note: "Network connection")
                    TrustRow(title: "App Attest", icon: "checkmark.seal", level: a.appAttest,
                             note: a.appAttest == .unsupported ? "Needs macOS 27 or later"
                                 : "Apple hardware and app verification")
                    TrustRow(title: "Routing", icon: "arrow.triangle.branch",
                             level: a.routingEligible.map { $0 ? .verified : .pending } ?? .unknown,
                             note: "Loaded model and verified connection")
                }
            }
            HStack {
                Button("Refresh trust") { Task { await model.maintenance.refreshTrust() } }.disabled(model.isBusy)
                Spacer()
                if !compact, let checked = a.checkedAt { Text("Last refreshed \(Fmt.ago(checked))").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Text("Refresh reads local status. Unknown means the provider has no result.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Note(text: "App Attest requires macOS 27 or later.")
            if !a.detail.isEmpty {
                SectionTitle("Provider report")
                Card { Text(a.detail).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
            }
        }
    }
}

/// A short informational line with an icon.
private struct Note: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).font(.system(size: 11)).padding(.top, 1)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TrustRow: View {
    let title: String, icon: String, level: AttestationSnapshot.Level, note: String
    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true).help(note)
            }
            Spacer()
            Chip(text: text, tone: tone).fixedSize().frame(minWidth: 96, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
    private var text: String {
        switch level { case .verified: "Verified"; case .pending: "Pending"; case .selfSigned: "Self-signed"; case .failed: "Failed"
        case .unsupported: "Needs macOS 27"; case .unknown: "Unknown" }
    }
    private var tone: Tone {
        switch level { case .verified: .positive; case .pending, .selfSigned, .unsupported: .caution; case .failed: .critical; case .unknown: .neutral }
    }
}
