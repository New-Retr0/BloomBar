import Foundation
import Combine
import AppKit
import Network
import DarkbloomKit

/// A destructive-ish action that needs the owner's yes before it runs. Both the
/// popover and the menu-bar right-click route through this one mechanism.
struct Confirmation: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var confirmLabel: String
    var action: @MainActor () async -> Void
}

/// Composition root. Views observe this one object; each domain lives in its own
/// store, and every store depends only on `ProviderService`.
@MainActor
final class AppModel: ObservableObject {
    let paths: AppPaths
    let service: ProviderService
    let preferences: Preferences
    let operations: OperationCenter
    let provider: ProviderStore
    let models: ModelsStore
    let earnings: EarningsStore
    let maintenance: MaintenanceStore
    let setup: SetupStore
    let estimator: EstimatorStore
    let schedule: ScheduleStore
    let wallet: WalletStore
    let telemetry: Telemetry
    let isDemo: Bool

    @Published var confirmation: Confirmation?
    /// Set by the menu / popover to ask the shell to open a Details section.
    @Published var requestedSection: DetailsSection?
    /// The inline page showing in the popover; nil is the home screen. Lives here (not in the view)
    /// because the popover's hosting controller is created once and would otherwise reopen on the last page.
    @Published var popoverPage: DetailsSection? {
        didSet { if oldValue != popoverPage { updateTelemetry() } }
    }
    /// Opens the control window (set by the app shell). Inline pages use it for "Continue in window".
    var openWindow: ((DetailsSection) -> Void)?
    var lastWindowSection: DetailsSection = .overview {
        didSet { if oldValue != lastWindowSection { updateTelemetry() } }
    }
    /// Set by `open(_:)`; the page that owns the anchor scrolls to it, then clears this.
    @Published var pendingAnchor: DetailsAnchor?

    /// Opens the control window on the page that owns `anchor` and scrolls to it.
    func open(_ anchor: DetailsAnchor) {
        if anchor == .memoryUsage { maintenance.revealMemory() }
        pendingAnchor = anchor
        openWindow?(anchor.section)
    }

    private var cancellables = Set<AnyCancellable>()
    private var previousHealth: ProviderHealth?
    private let notifier = Notifier()
    private let sleepGuard = SleepGuard()

    init(paths: AppPaths, service: ProviderService, supportDirectory: URL,
         loadedMetrics: MetricsStore? = nil, loadedPreferences: Preferences? = nil,
         facts: (() -> SetupFacts)? = nil, machine: MachineInfo = .current(), isDemo: Bool = false, defaults: UserDefaults = .standard,
         memorySampler: @escaping () async -> MemoryReport? = { await MemoryUsers.sample() }) {
        self.paths = paths
        self.service = service
        self.isDemo = isDemo
        self.wallet = WalletStore(storage: isDemo ? nil : WalletKeychain())
        self.telemetry = Telemetry(demo: isDemo)
        let metrics = loadedMetrics ?? MetricsStore(directory: supportDirectory)
        let operations = OperationCenter()
        operations.log = OperationLog(directory: paths.logsDirectory)
        let provider = ProviderStore(service: service, paths: paths, facts: facts)
        let preferences = loadedPreferences ?? Preferences(defaults: defaults)
        self.preferences = preferences
        self.operations = operations
        self.provider = provider
        self.models = ModelsStore(service: service, operations: operations, provider: provider, metrics: metrics, modelRoots: paths.modelRoots)
        self.earnings = EarningsStore(service: service, metrics: metrics, machine: machine, keepHistory: { preferences.keepDailyTotals })
        self.maintenance = MaintenanceStore(service: service, operations: operations, provider: provider, metrics: metrics, paths: paths,
                                            memorySampler: memorySampler)
        self.estimator = EstimatorStore(earnings: earnings, provider: provider, models: models)
        self.schedule = ScheduleStore(service: service, operations: operations, provider: provider)
        self.setup = SetupStore(service: service, operations: operations, provider: provider, models: models, maintenance: maintenance)
        // The estimator flags a failed capacity check as a reason the base reward isn't being earned; the setup store owns that verdict.
        self.estimator.capacityCheckFailed = { [weak setup = self.setup] in
            if case .failed = setup?.capacityOutcome { return true } else { return false }
        }

        if let wrapper = service as? WrapperProviderService {
            wrapper.fastDownloadsEnabled = preferences.fastDownloads
            preferences.$fastDownloads.dropFirst().sink { wrapper.fastDownloadsEnabled = $0 }.store(in: &cancellables)
        }
        provider.onSnapshot = { [weak self] snapshot in
            guard let self else { return }
            self.earnings.record(snapshot)
            self.models.update(with: snapshot)
            self.schedule.providerChanged()
            self.estimator.scheduleChanged()
            self.updateSleepGuard()
        }
        preferences.$keepAwakeInWindows.dropFirst().sink { [weak self] enabled in self?.updateSleepGuard(enabled) }.store(in: &cancellables)
        preferences.$menuBarDisplay.removeDuplicates().sink { [weak self] mode in
            self?.menuDisplayChanged(mode)
        }.store(in: &cancellables)
        // One observable surface for the views, one place that reacts to health changes.
        [provider.objectWillChange, operations.objectWillChange, models.objectWillChange,
         earnings.objectWillChange, maintenance.objectWillChange, setup.objectWillChange, estimator.objectWillChange, preferences.objectWillChange,
         schedule.objectWillChange]
            .forEach { publisher in publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables) }
        // One health evaluation per batch of provider/operation changes. Navigation,
        // slider changes, and pricing updates don't change the provider's health.
        provider.objectWillChange.merge(with: operations.objectWillChange)
            .sink { [weak self] _ in self?.scheduleHealthCheck() }
            .store(in: &cancellables)
    }

    // MARK: Demo

    /// A fully isolated model backed by deterministic fixtures: temp support
    /// directory, throwaway defaults suite, no real controller or lock.
    static func demo(_ scenario: DemoScenario, operationDelay: TimeInterval = 1.2) -> AppModel {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("darkbloom-demo-\(UUID().uuidString)", isDirectory: true)
        let setupState: FixtureSetupState
        switch scenario {
        case .setupFlow, .linkAccount, .estimatorEmpty: setupState = FixtureSetupState(accountLinked: false, modelDownloaded: false, serviceInstalled: false)
        case .setupReady: setupState = FixtureSetupState(accountLinked: true, modelDownloaded: true, serviceInstalled: false)
        case .capacityShort: setupState = FixtureSetupState(accountLinked: true, modelDownloaded: true, serviceInstalled: false, memoryShort: true)
        default: setupState = FixtureSetupState()
        }
        let service = FixtureProviderService(scenario: scenario.fixture, operationDelay: operationDelay,
                                             updateAvailable: scenario == .update, setup: setupState)
        if scenario == .unreachable { service.setFailing(true) }
        let paths = AppPaths(home: support, root: nil,
                             controller: scenario == .setup ? nil : URL(fileURLWithPath: "/demo/bin/darkbloom-provider"),
                             config: nil, supportDirectory: support, modelRoots: [], logsDirectory: support, mlxfastCheckout: nil)
        let facts: () -> SetupFacts = {
            switch scenario {
            case .vendorMissing: return SetupFacts(vendorInstalled: false)
            case .agentsMissing: return SetupFacts(serviceInstalled: false)
            case .setupFlow, .linkAccount, .setupReady, .estimatorEmpty, .capacityShort:
                return SetupFacts(accountLinked: setupState.accountLinked, serviceInstalled: setupState.serviceInstalled)
            default: return SetupFacts()
            }
        }
        let defaults = UserDefaults(suiteName: "dev.darkbloom.control.demo.\(UUID().uuidString)") ?? .standard
        let model = AppModel(paths: paths, service: service, supportDirectory: support, facts: facts,
                            machine: MachineInfo(chip: "Apple M5 Pro", memoryGB: 64), isDemo: true, defaults: defaults,
                            memorySampler: { var report = MemoryUsers.demoReport; report.sampledAt = Date(); return report })
        if Brand.MarkStyle.darkbloom.isAvailable { model.preferences.menuBarIcon = .darkbloom }
        // A fresh, un-set-up Mac has no tracked history; everything else gets a couple of weeks so the charts have shape.
        let noHistory: Set<DemoScenario> = [.setupFlow, .setupReady, .linkAccount, .estimatorEmpty, .setup, .vendorMissing, .agentsMissing]
        if !noHistory.contains(scenario) { model.earnings.seedDemoDays() }
        let seed = FixtureProviderService.snapshot(for: scenario.fixture)
        model.earnings.seedDemoHistory(endingTokens: seed.tokensGenerated ?? 0, endingRequests: seed.requestsServed ?? 0,
                                       modelID: FixtureProviderService.gemma)
        return model
    }

    // MARK: Derived

    var health: ProviderHealth {
        .evaluate(snapshot: provider.snapshot, reachability: provider.reachability,
                  operation: operations.current, setup: provider.setupIssues)
    }
    var snapshot: ProviderSnapshot { provider.snapshot }
    /// Between scheduled windows the provider has unloaded on purpose, so anything that has to load a model would fail and roll back.
    var isOffHours: Bool { provider.snapshot.isInScheduledOffHours() }
    static let offHoursReason = "Wait for scheduled hours or disable the schedule."
    var isBusy: Bool { operations.isBusy }
    var updateAvailable: Bool { maintenance.release.state == .available }

    // MARK: Keep awake

    /// Hold "don't idle-sleep" only while the provider is running inside a window it has actually loaded. Outside the schedule (or
    /// with no schedule) the app leaves the Mac's sleep alone, exactly as before.
    private func updateSleepGuard(_ enabled: Bool? = nil) {
        sleepGuard.set(holding: !isDemo && (enabled ?? preferences.keepAwakeInWindows) && provider.snapshot.isInScheduledWindow())
    }

    // MARK: Lifecycle

    private var screensAsleep = false
    private var started = false
    private var monitor: NWPathMonitor?
    private var networkWasDown = false

    deinit { monitor?.cancel() }

    func start() {
        guard !started else { return }
        started = true
        if !isDemo {
            // Reuse the provider poll instead of waking up a separate catalog timer.
            provider.onPollFinished = { [weak self] in
                guard let self, !self.networkWasDown else { return }
                Task { [weak self] in
                    guard let self else { return }
                    await self.models.refreshIfNeeded(browsing: self.browsingModels)
                }
            }
            observeRecovery()
        }
        provider.startPolling()
        Task {
            if !isDemo { LoginItem.apply(preferences.openAtLogin) }
            // startPolling already requests a live status. Catalog availability
            // should not depend on how long the system log takes to read.
            await models.refresh()
            if maintenance.updateIsStale { await maintenance.checkForUpdate(silent: true) }
            if preferences.refreshPricingOnOpen { await earnings.refreshPricing() }
        }
    }

    private func observeRecovery() {
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.recover(afterWake: true) }
            }.store(in: &cancellables)
        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.screensDidSleepNotification).map { _ in true }
            .merge(with: center.publisher(for: NSWorkspace.screensDidWakeNotification).map { _ in false })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.setScreensAsleep($0) }
            .store(in: &cancellables)
        let watcher = NWPathMonitor()
        watcher.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let restored = self.networkWasDown && online
                self.networkWasDown = !online
                if restored { await self.recover(afterWake: false) }
            }
        }
        monitor = watcher
        watcher.start(queue: DispatchQueue(label: "BloomBar.reachability", qos: .utility))
    }

    private func recover(afterWake: Bool) async {
        if afterWake { await provider.refreshAfterWake() }
        else { await provider.refreshForDisplay() }
        if !visibleSurfaces.isEmpty || preferences.menuBarDisplay == .iconAndWallet {
            wallet.refreshIfNeeded()
        }
        if !operations.isBusy && models.catalogError != nil && !afterWake {
            await models.refresh()
        } else {
            await models.refreshIfNeeded(browsing: browsingModels)
        }
        if preferences.refreshPricingOnOpen && earnings.networkError != nil {
            await earnings.refreshPricing()
        }
    }

    /// Only compact pages can be displayed in the menu.
    func showInline(_ section: DetailsSection) { popoverPage = section.isInline ? section : nil }
    var detailsVisible: Bool { visibleSurfaces.contains(.details) }

    /// Popover closed: go back to home, and drop an unanswered confirmation unless the control window
    /// is open (a handoff via "Open in window" carries it there and it must survive).
    func popoverDidClose() {
        popoverPage = nil
        if !detailsVisible { confirmation = nil }
    }

    enum UISurface { case popover, details }
    private var visibleSurfaces = Set<UISurface>()

    private var detailsOccluded = false
    private var browsingModels: Bool {
        (detailsVisible && !detailsOccluded && lastWindowSection == .models) ||
            (visibleSurfaces.contains(.popover) && popoverPage == .models)
    }
    func setDetailsOccluded(_ value: Bool) {
        detailsOccluded = value
        updateTelemetry()
    }

    func setScreensAsleep(_ asleep: Bool) {
        screensAsleep = asleep
        updateTelemetry()
    }

    private func updateTelemetry(mode: Preferences.MenuBarDisplay? = nil) {
        let popover = !screensAsleep && visibleSurfaces.contains(.popover)
        let details = !screensAsleep && detailsVisible && !detailsOccluded
        provider.pollInterval = popover || details ? 10 : 20
        // Only the home and Overview pages display the GPU reading.
        let showGPU = (popover && (popoverPage == nil || popoverPage == .overview)) ||
            (details && lastWindowSection == .overview)
        telemetry.setVisible(showGPU, menuBarGPU: !screensAsleep && (mode ?? preferences.menuBarDisplay) == .iconAndGPU)
    }

    private var walletTimer: AnyCancellable?
    private func menuDisplayChanged(_ mode: Preferences.MenuBarDisplay) {
        updateTelemetry(mode: mode)
        walletTimer = nil
        guard mode == .iconAndWallet, !isDemo else { return }
        wallet.refreshIfNeeded()
        walletTimer = Timer.publish(every: 61, tolerance: 5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, !self.screensAsleep, !self.networkWasDown else { return }
                self.wallet.refreshIfNeeded()
            }
    }

    func uiVisibilityChanged(_ surface: UISurface, visible: Bool) {
        let wasHidden = visibleSurfaces.isEmpty
        if visible { visibleSurfaces.insert(surface) } else { visibleSurfaces.remove(surface) }
        updateTelemetry()
        if visible { wallet.refreshIfNeeded() }
        guard visible, wasHidden || surface == .details else { return }
        Task {
            await provider.refreshForDisplay()
            if preferences.refreshPricingOnOpen { await earnings.refreshPricing() }
            await models.refreshIfNeeded(browsing: browsingModels)
            if maintenance.updateIsStale { await maintenance.checkForUpdate(silent: true) }
        }
    }

    // MARK: Provider actions

    func requestToggle() {
        guard !isBusy else { return }
        if provider.snapshot.running {
            guard !provider.snapshot.inferenceActive else { return }
            requestStop()
        } else {
            Task { await startProvider() }
        }
    }

    func requestStop() {
        guard provider.snapshot.running, !isBusy else { return }
        confirmIfWarm(title: "Stop the provider?", confirm: "Stop provider") { await self.stopProvider() }
    }

    func requestRestart() {
        guard !isBusy else { return }
        confirmIfWarm(title: "Restart the provider?", confirm: "Restart") { await self.restartProvider() }
    }

    /// The one setup step with lasting effects, so it spells them out and waits for a yes.
    func requestInstallAndStart() {
        guard !isBusy else { return }
        let name = setup.targetName
        confirmation = Confirmation(
            title: "Install and start Darkbloom?",
            message: "This installs the provider service and its crash-recovery watchdog on this Mac, then starts serving \(name) to the public Darkbloom network. It uses this Mac's GPU and memory and accepts other people's requests. Mode: \(setup.mode.title). The provider saves these choices, and you can stop it any time.",
            confirmLabel: "Install and start") { await self.setup.installAndStart() }
    }

    func requestMakePrimary(_ entry: ModelCatalogEntry) {
        guard !isOffHours else { operations.notify(Self.offHoursReason); return }
        confirmSelection(title: "Switch to \(entry.displayName)?", confirm: "Switch model",
                      message: modelSwitchEstimate(for: entry, keepingPrimary: false) + " This starts the provider with \(entry.displayName) as its only model. BloomBar checks memory first and restores your previous settings if the model fails to load.") {
            await self.models.makePrimary(entry)
        }
    }

    func requestAddSecond(_ entry: ModelCatalogEntry) {
        guard !isOffHours else { operations.notify(Self.offHoursReason); return }
        confirmSelection(title: "Try \(entry.displayName) as a second model?", confirm: "Run experiment",
                      message: modelSwitchEstimate(for: entry, keepingPrimary: true) + " BloomBar will unload the current model and check whether both models fit in memory. If they don’t, it will restore the previous settings.") {
            await self.models.addSecond(entry)
        }
    }

    func requestReplaceSecond(_ entry: ModelCatalogEntry) {
        guard !isOffHours else { operations.notify(Self.offHoursReason); return }
        confirmSelection(title: "Use \(entry.displayName) as the second model?", confirm: "Replace",
                      message: modelSwitchEstimate(for: entry, keepingPrimary: true) + " BloomBar will restart the provider with your primary model and this replacement. If they don’t fit, it will restore the previous settings.") {
            await self.models.replaceSecond(entry)
        }
    }

    private func confirmSelection(title: String, confirm: String, message: String,
                                  action: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        confirmation = Confirmation(title: title, message: message, confirmLabel: confirm) {
            guard !self.isBusy, !self.isOffHours, !self.snapshot.inferenceActive else {
                self.operations.notify("Wait until the provider is available, then try again.")
                return
            }
            await action()
        }
    }

    private func confirmIfWarm(title: String, confirm: String,
                               message: String = "This unloads the model. Starting again requires enough free memory to reload it.",
                               action: @escaping @MainActor () async -> Void) {
        guard provider.snapshot.warmCount > 0 else { Task { await action() }; return }
        confirmation = Confirmation(title: title, message: message, confirmLabel: confirm, action: action)
    }

    func startProvider() async {
        await run(.startProvider, "Starting provider", "Checking memory. Up to four retries, 10 seconds apart.",
                  done: "Waiting for the model to load.") { try await self.service.start() }
    }

    private func stopProvider() async {
        await run(.stopProvider, "Stopping provider", "Draining safely before unloading the model…",
                  done: "Provider stopped safely.") { try await self.service.stop() }
    }

    private func restartProvider() async {
        await run(.restartProvider, "Restarting provider", "Draining requests and applying the saved profile…",
                  done: "Provider restarted. Verifying status.") { try await self.service.restart() }
    }

    private func run(_ kind: OperationProgress.Kind, _ title: String, _ detail: String, done: String,
                     work: @escaping () async throws -> ProviderSnapshot) async {
        if let snapshot = await operations.perform(kind, title: title, detail: detail, work: work, summary: { _ in done }) {
            provider.apply(snapshot)
        } else {
            await provider.refresh()
        }
    }

    func resolveConfirmation(accepted: Bool) {
        let pending = confirmation
        confirmation = nil
        guard accepted, let pending else { return }
        Task { await pending.action() }
    }

    // MARK: Notifications

    private var healthCheckPending = false

    private func scheduleHealthCheck() {
        guard !healthCheckPending else { return }
        healthCheckPending = true
        DispatchQueue.main.async { [weak self] in
            self?.healthCheckPending = false
            self?.healthMayHaveChanged()
        }
    }

    private func healthMayHaveChanged() {
        let now = health
        defer { previousHealth = now }
        guard let before = previousHealth, preferences.notificationsEnabled, !isDemo else { return }
        // A window that opens onto an error is the one failure nobody is watching for: the Mac was meant to be serving unattended.
        let openedOntoFailure = before.kind == .offHours && [.error, .unreachable].contains(now.kind)
        guard before.isOnline || openedOntoFailure, before.kind != now.kind else { return }
        switch now.kind {
        case .attention, .error, .unreachable, .stopped:
            notifier.post(title: now.kind == .stopped ? "Provider stopped" : now.title, body: now.detail)
        default: break
        }
    }
}
