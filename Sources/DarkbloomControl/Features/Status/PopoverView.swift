import SwiftUI
import DarkbloomKit

struct PopoverView: View {
    @ObservedObject var model: AppModel
    var openDetails: (DetailsSection) -> Void
    var quit: () -> Void

    private var health: ProviderHealth { model.health }
    private var snapshot: ProviderSnapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let page = model.popoverPage {
                inlineHeader(page).frame(height: 28)
                InlinePageHost(model: model, section: page)
            } else {
                header.frame(height: 28)
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView { content }
                }.frame(maxHeight: .infinity, alignment: .top)
                actionBar.frame(height: 64)
            }
        }
        .padding(15)
        .frame(width: Theme.popoverWidth, height: Theme.popoverHeight)
        .background(.ultraThinMaterial)
        .christmasSnow(model.preferences.christmasSnow)
        .environment(\.compactLayout, true)
    }

    private func back() {
        model.popoverPage = nil
    }

    private func inlineHeader(_ page: DetailsSection) -> some View {
        HStack(spacing: 10) {
            Button(action: back) { Image(systemName: "chevron.left") }
                .bloomButton().keyboardShortcut(.cancelAction).accessibilityLabel("Back")
            Text(page.title).font(.system(size: 17, weight: .semibold))
            Spacer()
            Button { openDetails(page) } label: { Image(systemName: "arrow.up.forward.app") }
                .bloomButton().help("Open in window").accessibilityLabel("Open in window")
        }.glassGroup()
    }

    private var header: some View {
        HStack(spacing: 12) {
            Wordmark()
            Spacer()
            Button { Task { await model.provider.refresh() } } label: {
                Image(systemName: "arrow.clockwise").frame(width: 17, height: 17)
            }.buttonStyle(.borderless).help("Refresh status").accessibilityLabel("Refresh status")
            Menu {
                ForEach(DetailsSection.inlineSections) { section in
                    Button { model.showInline(section) } label: { Label(section.title, systemImage: section.symbol) }
                }
                Divider()
                ForEach([DetailsSection.schedule, .maintenance, .settings]) { section in
                    Button { openDetails(section) } label: { Label(section.title + "…", systemImage: section.symbol) }
                }
                Divider()
                Link(destination: URL(string: "https://console.darkbloom.dev")!) {
                    Label("Darkbloom Console", systemImage: "arrow.up.right")
                }
                Button("Quit BloomBar", action: quit)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 17))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
        }
        .padding(.horizontal, 4)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let confirmation = model.confirmation {
                ConfirmationCard(confirmation: confirmation) { model.resolveConfirmation(accepted: $0) }
                    .frame(minHeight: 150)
                revenue
            } else if health.kind == .working {
                OperationCard(operations: model.operations, onCancel: { model.models.cancelDownload() })
                    .frame(minHeight: 150)
                if model.operations.devicePrompt == nil { revenue }
            } else {
                ProviderSummary(model: model, small: true).padding(.horizontal, 5).frame(height: 150)
                switch health.kind {
                case .setupRequired:
                    SetupCard(health: health, issue: model.provider.setupIssues.first,
                              openSettings: { openDetails(.settings) }, openSetup: { openDetails(.overview) })
                case .unreachable:
                    Banner(tone: .critical, icon: "exclamationmark.octagon.fill", title: "Status unavailable",
                           message: health.suggestion, actionTitle: "Maintenance") { openDetails(.maintenance) }
                default:
                    if !hasBanner { revenue }
                }
                banners
            }
        }
    }

    private var revenue: some View {
        RevenueStrip(prefs: model.preferences, earnings: model.earnings, wallet: model.wallet) { model.showInline(.earnings) }
    }

    private var hasBanner: Bool {
        model.operations.lastError != nil || model.operations.lastNotice != nil ||
        ((health.kind == .attention || health.kind == .error) && health.suggestion != nil) ||
        (snapshot.running && snapshot.profileRestartRequired) || model.updateAvailable
    }

    @ViewBuilder private var banners: some View {
        if let error = model.operations.lastError {
            Banner(tone: .critical, icon: "xmark.octagon.fill", title: "Action failed", message: error,
                   actionTitle: "Dismiss") { model.operations.dismissError() }
        }
        if let notice = model.operations.lastNotice {
            Banner(tone: .neutral, icon: "info.circle", title: notice,
                   actionTitle: "Dismiss") { model.operations.dismissNotice() }
        }
        if (health.kind == .attention || health.kind == .error), let suggestion = health.suggestion {
            Banner(tone: health.tone, icon: "exclamationmark.triangle.fill", title: suggestion,
                   actionTitle: "Open Maintenance") { openDetails(.maintenance) }
        }
        if snapshot.running, snapshot.profileRestartRequired {
            Banner(tone: .info, icon: "arrow.triangle.2.circlepath", title: "Restart to apply model changes",
                   actionTitle: "Review…") { openDetails(.overview) }
        }
        if model.updateAvailable {
            HStack {
                Label("Update \(model.maintenance.release.latestVersion ?? "") available", systemImage: "arrow.down.circle")
                Spacer()
                Button("Review…") { openDetails(.maintenance) }.buttonStyle(.link)
            }.font(.callout).padding(.horizontal, 4)
        }
    }

    private var actionBar: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                Button { model.requestToggle() } label: {
                    Label(snapshot.running ? "Stop" : "Start", systemImage: snapshot.running ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .bloomButton(primary: !snapshot.running && health.kind != .setupRequired && health.kind != .unreachable)
                .disabled(model.confirmation != nil || model.isBusy || snapshot.inferenceActive ||
                          health.kind == .setupRequired || health.kind == .unreachable)
                Button { openDetails(model.lastWindowSection) } label: {
                    Text("Open BloomBar").frame(maxWidth: .infinity)
                }.bloomButton(primary: snapshot.running || health.kind == .setupRequired || health.kind == .unreachable)
            }.controlSize(.large).glassGroup()
            Text(snapshot.inferenceActive && !model.isBusy && model.confirmation == nil
                 ? "Stop unlocks when requests finish." : "GPU usage includes all apps on this Mac.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(height: 15)
        }
    }
}

private struct RevenueStrip: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var earnings: EarningsStore
    @ObservedObject var wallet: WalletStore
    let open: () -> Void

    var body: some View {
        let day = earnings.day
        let tokens = prefs.menuCard.showsTokens(usd: day.usd)
        let value = tokens ? Fmt.tokens(day.tokens) : Fmt.usd(day.usd)
        let total = wallet.balance.map { Fmt.cents(Decimal($0.total) / 1_000_000) }
        let caption = tokens ? "24-hour tokens" : "24h request estimate"
        let history = total == nil && (tokens || day.usd != nil)
            ? earnings.buckets.map { tokens ? Double($0.tokens) : ($0.usd ?? 0) } : []
        let requestDetail = day.usd.map { "24h requests " + Fmt.fullUSD($0) + " (base excluded)" }
            ?? "Request estimate unavailable. Missing public rates."
        let detail = ["24h output tokens: \(day.tokens.formatted())", requestDetail,
                      wallet.balance.map { "Wallet " + WalletBalance.usd($0.total) }]
            .compactMap { $0 }.joined(separator: " · ")
        Button(action: open) {
            Card {
                HStack(spacing: 10) {
                    // Select one type size for both amounts, keeping the row height constant.
                    ViewThatFits(in: .horizontal) {
                        ForEach([21, 18, 15, 12], id: \.self) { size in
                            HStack(spacing: 0) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Caption(caption)
                                    Text(value).frame(height: 25)
                                }
                                Spacer(minLength: 12)
                                if let total {
                                    VStack(alignment: .trailing, spacing: 5) {
                                        Caption("Wallet")
                                        Text(total).frame(height: 25)
                                    }
                                } else {
                                    Sparkline(values: history, tone: .accentColor).frame(width: 112, height: 28)
                                        .opacity(history.isEmpty ? 0 : 1)
                                }
                            }
                            .font(.system(size: CGFloat(size), weight: .semibold)).monospacedDigit().lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail.isEmpty ? "View earnings" : "View earnings\n" + detail)
    }
}

// MARK: - Inline pages

/// Leave the same header and margins on every page.
struct InlinePageHost: View {
    @ObservedObject var model: AppModel
    let section: DetailsSection
    static let height: CGFloat = Theme.popoverHeight - 70

    var body: some View {
        ScrollView(showsIndicators: false) {
            page
                .environment(\.compactLayout, true)
                .padding(.bottom, Theme.Space.xs)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { PageStrips(model: model) }
        .frame(height: Self.height)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .overview: OverviewView(model: model)
        case .earnings: EarningsView(model: model)
        case .estimator: EstimatorView(model: model)
        case .trust: TrustView(model: model)
        case .models: ModelsView(model: model)
        case .schedule, .maintenance, .settings: EmptyView()      // window-only; never routed here
        }
    }
}

// MARK: - Pieces

struct SetupCard: View {
    var health: ProviderHealth
    var issue: SetupIssue?
    var openSettings: () -> Void
    var openSetup: () -> Void

    var body: some View {
        if issue?.id == "vendor" {
            Banner(tone: .caution, icon: "arrow.down.app.fill", title: issue?.title ?? health.detail, message: health.suggestion,
                   actionTitle: "Get Darkbloom") {
                if let url = URL(string: "https://www.darkbloom.dev") { NSWorkspace.shared.open(url) }
            }
        } else if issue == nil {
            // The control folder is missing: Settings has a picker that can fix exactly this.
            Banner(tone: .caution, icon: "wrench.and.screwdriver.fill", title: health.detail,
                   message: health.suggestion, actionTitle: "Open Settings", action: openSettings)
        } else {
            Banner(tone: .caution, icon: "wrench.and.screwdriver.fill", title: issue?.title ?? health.detail,
                   message: health.suggestion, actionTitle: "Set up this Mac…", action: openSetup)
        }
    }
}

struct OperationCard: View {
    @ObservedObject var operations: OperationCenter
    var showsTitle = true
    var onCancel: () -> Void

    var body: some View {
        let op = operations.current
        Card {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if showsTitle {
                    HStack(spacing: 6) {
                        BrailleSpinner()
                        Text(op.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    }
                }
                if let prompt = operations.devicePrompt, let code = prompt.code {
                    DeviceCodeView(code: code, url: prompt.url)
                } else {
                    Text(op.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(3, reservesSpace: true).fixedSize(horizontal: false, vertical: true).help(op.detail)
                }
                ProgressView(value: op.fraction ?? 0).opacity(op.fraction == nil ? 0 : 1).accessibilityHidden(op.fraction == nil)
                // Cancel only where cancelling is safe: a download or the account sign-in. Killing a
                // switch, tune, update or service install mid-flight would skip the controller's
                // restore-the-prior-profile path.
                Button("Cancel", action: onCancel).controlSize(.small)
                    .disabled(!op.isCancellable).opacity(op.isCancellable ? 1 : 0)
                    .accessibilityHidden(!op.isCancellable)
            }
        }
    }
}

/// The one-time code for linking this Mac. The vendor's web page says "enter the code shown in your
/// terminal", and this app has no terminal — so the code must be shown here, large and copyable.
struct DeviceCodeView: View {
    let code: String
    var url: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Caption("Your code")
            Text(code)
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityLabel("Your link code is \(code.map(String.init).joined(separator: " "))")
            Text("Enter this code in your browser. Keep this window open.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Copy code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                if let url { Button("Open page") { NSWorkspace.shared.open(url) } }
            }
            .controlSize(.small)
        }
    }
}

struct ConfirmationCard: View {
    var confirmation: Confirmation
    var resolve: (Bool) -> Void

    var body: some View {
        Card(tint: .orange) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(confirmation.title).font(.system(size: 13, weight: .semibold))
                Text(confirmation.message).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { resolve(false) }.keyboardShortcut(.cancelAction)
                    Button(confirmation.confirmLabel) { resolve(true) }.bloomButton(primary: true).tint(.orange)
                }
            }
        }
    }
}
