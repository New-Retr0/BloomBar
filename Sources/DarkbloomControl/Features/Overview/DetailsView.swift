import SwiftUI
import DarkbloomKit

/// The Details window: a sidebar of sections, one focused view per section.
struct DetailsView: View {
    let model: AppModel
    @ObservedObject private var preferences: Preferences
    @ObservedObject var router: DetailsRouter
    @State private var sidebarWidth: CGFloat = 0
    @State private var columns: NavigationSplitViewVisibility = .automatic

    init(model: AppModel, router: DetailsRouter) {
        self.model = model
        self.router = router
        self.preferences = model.preferences
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $router.selection) {
                Section("Provider") { rows([.overview, .models, .schedule]) }
                Section("Revenue") { rows([.earnings, .estimator]) }
                Section("System") { rows([.trust, .maintenance, .settings]) }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 192, max: 230)
            .safeAreaInset(edge: .bottom) {
                SidebarStatus(model: model)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
            }
        } detail: {
            Group {
                switch router.selection {
                case .overview: OverviewView(model: model)
                case .models: ModelsView(model: model)
                case .schedule: ScheduleView(model: model)
                case .earnings: EarningsView(model: model)
                case .estimator: EstimatorView(model: model)
                case .trust: TrustView(model: model)
                case .maintenance: MaintenanceView(model: model)
                case .settings: SettingsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 760, minHeight: 510)
        .holidayAnimations(preferences.holidayAnimations, model: model, sidebarWidth: columns == .detailOnly ? 0 : sidebarWidth)
        .onChange(of: router.selection) { model.lastWindowSection = $0 }
    }

    private func rows(_ sections: [DetailsSection]) -> some View {
        ForEach(sections) { section in
            Label(section.title, systemImage: section.symbol).tag(section)
        }
    }
}

private struct SidebarStatus: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let health = model.health
        HStack(spacing: 9) {
            StatusDot(tone: health.tone, size: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(health.title).font(.callout.weight(.medium)).lineLimit(1).help(health.title)
                Text(model.earnings.machine.chip).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(18)
    }
}

/// The live operation / confirmation / error strip, so a running action is visible from any page.
struct PageStrips: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if model.confirmation != nil || model.operations.current.isActive ||
           model.operations.lastError != nil || model.operations.lastNotice != nil {
            ViewThatFits(in: .vertical) {
                status.fixedSize(horizontal: false, vertical: true)
                ScrollView { status }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial)
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let confirmation = model.confirmation {
                ConfirmationCard(confirmation: confirmation) { model.resolveConfirmation(accepted: $0) }
            }
            if model.operations.current.isActive {
                OperationCard(operations: model.operations, onCancel: { model.models.cancelDownload() })
            }
            if let error = model.operations.lastError {
                Banner(tone: .critical, icon: "xmark.octagon.fill", title: "Action failed", message: error,
                       actionTitle: "Dismiss") { model.operations.dismissError() }
            }
            if let notice = model.operations.lastNotice {
                Banner(tone: .neutral, icon: "info.circle", title: notice,
                       actionTitle: "Dismiss") { model.operations.dismissNotice() }
            }
        }
        .padding(8)
    }
}

/// Shared page chrome. In the window it adds the title, padding and scrolling; inline (compact) the
/// popover supplies its own header and scroll view, so only the strips and the content remain.
struct DetailPage<Content: View>: View {
    @ObservedObject var model: AppModel
    let title: String
    var subtitle: String? = nil
    @Environment(\.compactLayout) private var compact
    @ViewBuilder var content: Content

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: 23, weight: .semibold))
                            if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary) }
                        }
                        content
                    }
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 1000, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { PageStrips(model: model) }
                .onAppear { scrollToPendingAnchor(proxy) }
                .onChange(of: model.pendingAnchor) { _ in scrollToPendingAnchor(proxy) }
            }
        }
    }

    /// A link elsewhere asked for a spot on *this* page: wait a beat for the page to lay out, scroll there, then clear the request.
    private func scrollToPendingAnchor(_ proxy: ScrollViewProxy) {
        guard let anchor = model.pendingAnchor, anchor.section.title == title else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(anchor.rawValue, anchor: .top) }
            if model.pendingAnchor == anchor { model.pendingAnchor = nil }
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 15, weight: .semibold)).padding(.top, Theme.Space.xs) }
}
