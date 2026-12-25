import AppKit
import Combine
import DarkbloomKit

/// The menu-bar item. Its image is a static, state-aware mark (never animated);
/// left-click opens the popover, right-click opens a real menu.
@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let model: AppModel
    private let togglePopover: () -> Void
    private let showPopover: () -> Void
    private let openDetails: (DetailsSection) -> Void
    private var cancellables = Set<AnyCancellable>()
    private var lastRendered: (kind: ProviderHealth.Kind, tone: Tone, style: Brand.MarkStyle)?
    private var refreshPending = false
    private var lastTitle: String?

    init(model: AppModel, item: NSStatusItem? = nil, togglePopover: @escaping () -> Void, showPopover: @escaping () -> Void,
         openDetails: @escaping (DetailsSection) -> Void) {
        self.statusItem = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.model = model
        self.togglePopover = togglePopover
        self.showPopover = showPopover
        self.openDetails = openDetails
        super.init()
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
        // Subscribe only to state displayed by the status item. Editing a schedule
        // or moving the estimator slider must not recompute a 24-hour estimate.
        [model.provider.objectWillChange, model.preferences.objectWillChange]
            .forEach { publisher in
                publisher.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &cancellables)
            }
        model.operations.$current.dropFirst().sink { [weak self] _ in
            self?.scheduleRefresh()
        }.store(in: &cancellables)
        model.earnings.objectWillChange.sink { [weak self] _ in
            if self?.model.preferences.menuBarDisplay == .iconAndEstimate { self?.scheduleRefresh() }
        }.store(in: &cancellables)
        model.telemetry.$gpu.map(\.utilization).removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                if self?.model.preferences.menuBarDisplay == .iconAndGPU { self?.scheduleRefresh() }
            }.store(in: &cancellables)
        model.wallet.objectWillChange.sink { [weak self] _ in
            if self?.model.preferences.menuBarDisplay == .iconAndWallet { self?.scheduleRefresh() }
        }.store(in: &cancellables)
        // Deliberately no effectiveAppearance observer: the image's drawing handler resolves
        // its colours at draw time, so light/dark follow automatically. An observer that
        // re-sets the image feeds back into the menu bar's redraw and pins a CPU core.
        refresh()
    }

    var button: NSStatusBarButton? { statusItem.button }

    /// A status read changes several properties synchronously. Read the settled
    /// values just once after the current main-thread turn.
    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    /// Re-renders only when something visible changed.
    func refresh() {
        guard let button = statusItem.button else { return }
        let health = model.health
        let style = model.preferences.menuBarIcon
        if lastRendered?.kind != health.kind || lastRendered?.tone != health.tone || lastRendered?.style != style {
            button.image = Brand.statusImage(for: health, style: style)
            lastRendered = (health.kind, health.tone, style)
        }
        let value: String
        let detail: String
        switch model.preferences.menuBarDisplay {
        case .iconOnly:
            value = ""
            detail = ""
        case .iconAndEstimate:
            let estimate = model.provider.snapshot.running ? model.earnings.day.usd : nil
            value = Fmt.usd(estimate)
            detail = "24h request estimate " + Fmt.fullUSD(estimate) + " (base excluded)"
        case .iconAndWallet:
            let amount = model.wallet.balance?.total
            value = amount.map { Fmt.cents(Decimal($0) / 1_000_000) } ?? Fmt.dash
            detail = amount.map { "Wallet " + WalletBalance.usd($0) }
                ?? model.wallet.error ?? (model.wallet.busy ? "Checking wallet…" : "Connect your wallet in Earnings")
        case .iconAndGPU:
            value = Fmt.percent(model.telemetry.gpu.utilization)
            detail = "GPU utilization across all apps " + value
        }
        let summary = detail.isEmpty ? health.accessibilitySummary : health.accessibilitySummary + "\n" + detail
        if button.toolTip != summary {
            button.toolTip = summary
            button.setAccessibilityLabel(summary)
        }
        let title = value.isEmpty ? "" : " " + value
        if title != lastTitle {
            if lastTitle?.isEmpty != title.isEmpty {
                statusItem.length = title.isEmpty ? NSStatusItem.variableLength : 98
                button.alignment = title.isEmpty ? .center : .left
            }
            lastTitle = title
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)])
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp { showMenu() } else { togglePopover() }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let health = model.health
        let header = NSMenuItem(title: health.title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if model.provider.snapshot.running {
            let stop = NSMenuItem(title: "Stop Provider…", action: #selector(stopProvider), keyEquivalent: "")
            stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
            stop.target = self
            stop.isEnabled = !model.isBusy && !model.provider.snapshot.inferenceActive
            menu.addItem(stop)
        } else if health.kind != .setupRequired {
            let start = NSMenuItem(title: "Start Provider", action: #selector(startProvider), keyEquivalent: "")
            start.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            start.target = self
            start.isEnabled = !model.isBusy && health.kind != .unreachable
            menu.addItem(start)
        }
        let details = NSMenuItem(title: "Open BloomBar", action: #selector(showDetails), keyEquivalent: ",")
        details.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        details.target = self
        menu.addItem(details)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit BloomBar", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func startProvider() { model.requestToggle() }
    @objc private func stopProvider() {
        model.requestStop()
        // The confirmation is inline in the popover, so make sure it's visible.
        if model.confirmation != nil { showPopover() }
    }
    @objc private func showDetails() { openDetails(model.lastWindowSection) }
    @objc private func quit() { NSApp.terminate(nil) }
}
