import SwiftUI
import DarkbloomKit

struct WalletView: View {
    @ObservedObject var wallet: WalletStore
    let demo: Bool
    @State private var entering = false
    @State private var key = ""
    @State private var confirming = false
    @State private var hovering = false
    @Environment(\.openURL) private var openURL
    @FocusState private var keyFocused: Bool
    @Environment(\.compactLayout) private var compact

    var body: some View {
        Card {
            Group {
                if entering && !wallet.connected && !wallet.busy && !wallet.needsUnlock { connectionForm }
                else { summary }
            }
            .font(.callout).controlSize(.small)
            .frame(maxWidth: .infinity, minHeight: 94, maxHeight: 94, alignment: .leading)
        }
        .onDisappear { key = ""; entering = false; confirming = false; hovering = false }
        .onChange(of: wallet.busy) { busy in
            if busy { entering = false; key = ""; hovering = false }
        }
        .onChange(of: wallet.connected) { connected in
            if !connected { confirming = false }
        }
        .onAppear {
            if compact && wallet.awaitingKey {
                wallet.clearKeyReturn()
                entering = true
            }
            wallet.refreshIfNeeded()
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Wallet", systemImage: "wallet.bifold").font(.headline)
                Spacer()
                if !compact {
                    Link(destination: URL(string: "https://console.darkbloom.dev/providers/earnings")!) {
                        Label("Your earnings", systemImage: "arrow.up.right")
                    }
                }
                Button {
                    if wallet.connected || wallet.needsUnlock { wallet.refresh() } else { entering = true }
                } label: {
                    Text(wallet.needsUnlock ? "Retry" : wallet.connected ? "Refresh" : "Connect…").frame(width: 64).loading(wallet.busy)
                }
                .disabled(demo || wallet.busy || confirming)
                .help(demo ? "Wallet disabled in demo mode" : "Read the current Darkbloom balance")
            }.frame(height: 20)
            HStack {
                walletAmount("Balance", micro: wallet.balance?.total)
                walletAmount("Withdrawable", micro: wallet.balance?.withdrawable)
            }.frame(height: 42)
            HStack(spacing: 8) {
                if confirming && wallet.connected {
                    Text("Remove saved key?").fontWeight(.medium)
                    Spacer(minLength: 0)
                    Button("Remove", role: .destructive) { confirming = false; wallet.disconnect() }
                        .foregroundStyle(.red)
                        .disabled(wallet.busy)
                        .accessibilityLabel("Disconnect and remove key from Keychain")
                    Button("Cancel") { confirming = false }
                        .frame(minWidth: 64, alignment: .trailing)
                } else {
                    Group {
                        if let error = wallet.error { Text(error).foregroundStyle(.orange).help(error) }
                        else if wallet.connected, let checked = wallet.checked { Text("Checked \(checked, style: .time)") }
                        else if wallet.busy { Text("Checking wallet…") }
                        else { Text(demo ? "Wallet unavailable in demo mode." : "Connect with an inference key.") }
                    }.foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if wallet.connected {
                        Button {
                            confirming = true
                            hovering = false
                        } label: {
                            Text("Disconnect")
                                .foregroundStyle(hovering ? Color.red : Color.accentColor)
                                .frame(height: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering = $0 }
                        .disabled(wallet.busy)
                        .help("Disconnect and remove the saved key from this Mac")
                    } else if wallet.canCancel {
                        Button("Cancel") { wallet.cancelConnection() }.buttonStyle(.link)
                    }
                }
            }.font(.caption).lineLimit(1).frame(height: 20)
        }
    }

    private func walletAmount(_ label: String, micro: Int64?) -> some View {
        StatTile(label: label, value: micro.map { Fmt.cents(Decimal($0) / 1_000_000) } ?? Fmt.dash)
            .help(micro.map(WalletBalance.usd) ?? "Balance unavailable")
    }

    private var connectionForm: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("BloomBar saves your key in Keychain and only reads your balance. This key can authorize charges.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Darkbloom inference key · sk-db-…", text: $key)
                .textFieldStyle(.roundedBorder)
                .focused($keyFocused)
                .onAppear { keyFocused = !demo }
                .disabled(demo)
            HStack(spacing: 8) {
                Button {
                    if compact { wallet.expectKeyFromConsole() }
                    openURL(WalletClient.consoleURL)
                } label: {
                    HStack(spacing: 3) {
                        Text("Get API key")
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }
                }
                .buttonStyle(.link)
                .help("Open Darkbloom’s API keys page and choose Create key")
                .disabled(demo)
                Spacer(minLength: 0)
                Button("Cancel") { key = ""; entering = false; wallet.clearKeyReturn() }
                Button("Read balance") {
                    wallet.refresh(using: key.trimmingCharacters(in: .whitespacesAndNewlines))
                    key = ""
                    entering = false
                }.disabled(demo || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).bloomButton(primary: true)
            }
        }
    }
}
