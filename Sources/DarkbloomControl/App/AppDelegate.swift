import AppKit
import DarkbloomKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private var lock: SingleInstanceLock?
    private var model: AppModel?
    private var status: StatusItemController?
    private var popover: PopoverController?
    private var details: DetailsWindowController?

    init(options: LaunchOptions) { self.options = options }

    func applicationWillTerminate(_ notification: Notification) { model?.earnings.flushMetrics() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()
        switch options.mode {
        case .normal: launchNormal()
        case .demo(let scenario):
            if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
            if CommandLine.arguments.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
            launch(model: AppModel.demo(scenario, operationDelay: options.exercise ? 0.3 : 1.2), start: true)
            if options.exercise { Task { await exercise() } }
        case .probeDownload(let id):
            // Read-only: measures how many bytes of `id` are on disk and how fast they're arriving, then exits.
            Task.detached {
                let roots = AppPaths.resolve().modelRoots
                var rate = DownloadRate()
                for _ in 0..<5 {
                    let bytes = DownloadMonitor.bytesOnDisk(names: [id], roots: roots)
                    rate.add(bytes: bytes)
                    print(Fmt.downloadStatus(bytes: bytes, total: 17_994_477_744, rate: rate))
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
                exit(0)
            }
        case .probeMemory:
            Task.detached {
                guard let report = await MemoryUsers.sample(limit: 8) else { print("couldn't sample memory"); exit(1) }
                for user in report.users {
                    print(String(format: "%6.2f GB  %@%@", user.gigabytes, user.name, user.processCount > 1 ? "  (\(user.processCount) processes)" : ""))
                }
                if let s = report.system, let used = s.usedBytes {
                    print(String(format: "whole Mac: %.1f GB used, %.1f wired, %.1f compressed", Double(used) / 1_073_741_824,
                                 Double(s.wiredBytes ?? 0) / 1_073_741_824, Double(s.compressedBytes ?? 0) / 1_073_741_824))
                }
                exit(0)
            }
        case .runDownload(let id):
            let noFast = options.noFast
            Task.detached {
                let paths = AppPaths.resolve()
                let service = WrapperProviderService(paths: paths)
                service.fastDownloadsEnabled = !noFast
                _ = try? await service.catalog()          // lets the service learn the signed model IDs
                let total: Int64 = 17_994_477_744
                let watcher = Task.detached {
                    var rate = DownloadRate()
                    while !Task.isCancelled {
                        let bytes = DownloadMonitor.bytesOnDisk(names: [id], roots: paths.modelRoots)
                        rate.add(bytes: bytes)
                        print("[disk] " + Fmt.downloadStatus(bytes: bytes, total: total, rate: rate)); fflush(stdout)
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                    }
                }
                let started = Date()
                do {
                    let output = try await service.download(modelID: id) { print("[step] \($0)"); fflush(stdout) }
                    watcher.cancel()
                    print("DOWNLOAD OK in \(Int(Date().timeIntervalSince(started))) s\n\(output)")
                    exit(0)
                } catch {
                    watcher.cancel()
                    print("DOWNLOAD FAILED after \(Int(Date().timeIntervalSince(started))) s: \(error.localizedDescription)")
                    exit(1)
                }
            }
        case .snapshot(let directory):
            Task { @MainActor in
                await SnapshotRenderer.run(into: directory)
                NSApp.terminate(nil)
            }
        }
    }

    /// A scripted tour of the real controllers (status item, popover, details window) and
    /// the state machine, against fixtures. Prints a line per check; exits non-zero on failure.
    private func exercise() async {
        guard let model, let popover, let details else { return }
        var failures = 0
        // DARKBLOOM_EXERCISE_FORCE_FAIL=1 proves the harness itself can fail (see scripts/test-contracts.sh).
        let forceFail = ProcessInfo.processInfo.environment["DARKBLOOM_EXERCISE_FORCE_FAIL"] == "1"
        func check(_ name: String, _ ok: Bool) {
            let passed = ok && !(forceFail && name == "serving state loaded")
            print((passed ? "ok   " : "FAIL ") + name); if !passed { failures += 1 }
        }
        func settle(_ seconds: Double = 0.6) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

        await settle(1.5)
        check("serving state loaded", model.health.kind == .serving)
        status?.button?.performClick(nil)
        await settle()
        check("menu click leaves the main window closed", details.currentWindow == nil)
        check("popover shows", popover.isShown)
        check("polling is fast while visible", model.provider.pollInterval == 10)

        // Every inline page: the popover must fit it (non-zero, bounded), and reopening must land on home.
        var heights: [CGFloat] = [popover.preferredHeight]
        check("home has a fixed height", abs(popover.preferredHeight - Theme.popoverHeight) < 1)
        for section in DetailsSection.inlineSections {
            model.showInline(section); await settle(0.4)
            // Wait for the popover to finish resizing: read until two reads 0.3 s apart agree (a fixed delay raced on a busy Mac).
            var height = popover.preferredHeight
            for _ in 0..<20 {
                await settle(0.3)
                let again = popover.preferredHeight
                if abs(again - height) < 0.5 { break }
                height = again
            }
            heights.append(height)
            check("inline \(section.rawValue) page fits (\(Int(height)) pt)", height > 150 && height < 640)
        }
        check("every inline page is the same height, so the popover doesn't jump", (heights.max() ?? 0) - (heights.min() ?? 0) < 1)
        check("window-only pages never route inline", { model.showInline(.settings); return model.popoverPage == nil }())
        model.showInline(.earnings); await settle(0.3)
        popover.close()
        for _ in 0..<40 where popover.isShown { await settle(0.1) }     // wait until it is really closed
        check("closing resets to home immediately", model.popoverPage == nil)
        popover.show(); await settle(0.5)
        check("reopening the popover lands on home, not the last inline page", model.popoverPage == nil && popover.isShown)

        // Simulate leaving for the key console without opening a browser or using a real key.
        model.wallet.expectKeyFromConsole()
        popover.close()
        for _ in 0..<40 where popover.isShown { await settle(0.1) }
        popover.show(); await settle(0.7)
        check("key console returns to Earnings once", model.popoverPage == .earnings && !model.wallet.awaitingKey)
        check("key entry preserves popover height", abs(popover.preferredHeight - heights[0]) < 1)
        check("opening key entry does not connect", !model.wallet.connected && !model.wallet.busy)
        popover.close()
        for _ in 0..<40 where popover.isShown { await settle(0.1) }
        popover.show(); await settle(0.5)
        check("ordinary reopening after the key handoff goes home", model.popoverPage == nil)

        model.requestStop(); await settle(0.3)
        check("confirmation keeps the home height", abs(popover.preferredHeight - heights[0]) < 1)
        check("stop asks for confirmation while a model is warm", model.confirmation != nil)
        model.resolveConfirmation(accepted: false); await settle(0.3)
        check("declining leaves the provider running", model.snapshot.running && model.confirmation == nil)

        // Serving blocks Stop; move to ready by switching the fixture state via restart path.
        popover.close()
        var closedAfter = -1.0
        for step in 1...20 { await settle(0.1); if !popover.isShown { closedAfter = Double(step) * 0.1; break } }
        print("     popover closed after \(closedAfter) s")
        check("popover closes", !popover.isShown)
        check("polling stays fast while details is the only surface", { details.show(section: .overview); return model.provider.pollInterval == 10 }())

        for section in DetailsSection.allCases { details.show(section: section); await settle(0.25) }
        check("every details section selectable", details.router.selection == .settings)

        await model.maintenance.refreshTrust()
        check("trust refresh runs and records verified state", model.provider.attestation.appAttest == .verified && model.provider.attestation.coordinator == .verified)
        await model.maintenance.runCapacityCheck()
        check("capacity check yields a structured report", model.maintenance.capacity?.diagnostic?.admission == "pass")
        await model.earnings.refreshPricing(force: true)
        check("public rates load and price the ledger", model.earnings.pricing != nil && model.earnings.day.usd != nil)
        await model.maintenance.checkForUpdate()
        check("update check completes", model.maintenance.release.checkedAt != nil)

        // ---- Names: two catalog models share a display name, and must still read differently everywhere ----
        let shown = model.models.entries.map(\.displayName)
        check("no two models in the Models list share a name", Set(shown.map { $0.lowercased() }).count == shown.count)
        check("the same-named Gemma variants are told apart in every list", Fmt.model("gemma-4-26b-qat-4bit") != Fmt.model("gemma-4-26b")
              && Fmt.model("gemma-4-26b-qat-4bit").contains("4-bit"))

        // ---- Estimator ----
        let est = model.estimator
        check("estimator knows this chip and finds peer data for the configured model", est.chip == "Apple M5 Pro" && est.cell != nil)
        // Pinned to a 64 GB Mac: $18 a month base reward, whatever the host's own memory is.
        check("the demo Mac is a 64 GB M5 Pro with an $18 base reward tier", est.memoryGB == 64 && est.baseMonthlyFull == 18)
        est.hoursPerDay = 24
        let full = est.estimate?.typicalMonthlyUSD ?? 0
        let usageFull = est.estimate?.usageTypicalMonthlyUSD ?? -1
        est.hoursPerDay = 12
        check("12 h/day halves both the base reward and request earnings",
              abs((est.estimate?.typicalMonthlyUSD ?? -1) - full / 2) < 0.0001 && abs((est.estimate?.baseMonthlyUSD ?? -1) - 9) < 0.0001
              && abs((est.estimate?.usageTypicalMonthlyUSD ?? -1) - usageFull / 2) < 0.0001 && full > 18)
        est.hoursPerDay = 24
        let totals = est.estimate
        check("the total is the base reward plus typical request earnings, and never less than the base alone",
              totals.map { abs($0.typicalMonthlyUSD - ($0.baseMonthlyUSD + ($0.usageTypicalMonthlyUSD ?? 0))) < 0.0001
                           && $0.floorMonthlyUSD == 18 && $0.upperMonthlyUSD >= $0.typicalMonthlyUSD } ?? false)
        // The breakdown by model.
        let ranked = est.rankedWithData
        check("the breakdown ranks models by the typical (median) figure, best first",
              ranked.count >= 3 && ranked.map { $0.typicalPerDay ?? 0 } == ranked.map { $0.typicalPerDay ?? 0 }.sorted(by: >))
        let physical = est.machine.memoryGB
        check("it lists only catalog models that meet the vendor's minimum RAM for this Mac",
              est.comparison.allSatisfy { row in (est.entry(for: row.modelID)?.minRAMGB ?? 0) <= physical + 0.5 })
        check("a thin sample or a near-tie can never be crowned the leader",
              est.leader.map { !$0.isThinSample } ?? true)
        check("loaded and busy are reported separately for this chip", est.row?.busyMachines != nil && (est.row?.busyMachines ?? 99) <= (est.row?.runningMachines ?? 0))
        check("supply and demand for the model are loaded, with loaded > busy",
              (est.modelEconomics?.avgLoadedMachines ?? 0) > (est.modelEconomics?.avgBusyMachines ?? 0) && est.modelEconomics?.busyShare != nil)
        check("this chip's share of the model's money is small next to the top chips'",
              (est.chipShare ?? 1) < (est.topChips?.share ?? 0) && (est.topChips?.share ?? 0) > 0.5)
        details.show(section: .estimator)
        await settle(0.4)
        if let scroll = Self.pageScroll(in: details.currentWindow), let doc = scroll.documentView {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 640))
            scroll.reflectScrolledClipView(scroll.contentView)
            await settle(0.2)
            let y = scroll.documentVisibleRect.minY
            let height = doc.frame.height
            for row in ranked {
                est.selectedModel = row.modelID
                await settle(0.2)
                check("model selection retains page height and scroll position (\(row.modelID), \(height) → \(doc.frame.height))",
                      y > 0 && abs(scroll.documentVisibleRect.minY - y) < 1 && abs(doc.frame.height - height) < 1)
            }
            est.selectedModel = nil
        } else { check("estimator scroll view visible", false) }

        if let button = status?.button {
            for (mode, expected) in [(Preferences.MenuBarDisplay.iconAndEstimate, Fmt.usd(model.earnings.day.usd)),
                                     (.iconAndGPU, "68%"), (.iconAndWallet, Fmt.dash), (.iconOnly, "")] {
                model.preferences.menuBarDisplay = mode
                await settle(0.2)
                check("menu label " + mode.label, button.attributedTitle.string.trimmingCharacters(in: .whitespaces) == expected)
            }
            model.preferences.holidayAnimations = true
            await settle(0.5)
            check("holiday animations leave the icon clear", !button.subviews.contains { $0 is HolidaySurface })
            model.preferences.holidayAnimations = false
        }
        let before = est.modelID
        if let other = ranked.first(where: { $0.modelID != before })?.modelID {
            est.selectedModel = other
            check("choosing a model in the breakdown changes the projection", est.modelID == other)
            est.selectedModel = nil
        }
        check("the model this Mac is serving is the default", est.servingModelID == nil || est.modelID == est.servingModelID)
        check("the league ranks this chip and lists others", est.rank != nil && est.league.count > 1)
        est.chipOverride = "Apple M5 Ultra"
        check("comparing another chip uses that chip's typical memory, not this Mac's, for the base reward",
              (est.cell?.medianUSDPerDay ?? 0) > 5 && est.memoryGB == 256 && est.baseMonthlyFull == 30)
        est.memoryOverride = 512
        check("picking 512 GB gives the $40 tier and a Mac that size could run the bigger models",
              est.baseMonthlyFull == 40 && (est.estimate?.baseMonthlyUSD ?? 0) == 40)
        est.chipOverride = "Apple M5 Max"
        check("changing the chip drops the memory pick back to that chip's typical size", est.memoryOverride == nil && est.memoryGB == 128)
        est.chipOverride = nil
        est.macOSMajor = 26
        check("an old macOS is flagged as blocking the base reward", est.baseBlockers.contains(.macOSTooOld(current: 26)))
        est.macOSMajor = 27
        check("tracked hours are available and give a per-hour rate", est.hasTrackedActivity && est.trackedUsdPerOnlineHour != nil)
        model.earnings.clearSavedHistory()
        check("deleting saved history empties tracking", !est.hasTrackedActivity && est.peerSeries.isEmpty)

        // Serving limits: saving writes settings only. It never restarts the provider.
        let pidBefore = model.snapshot.pid
        await model.maintenance.saveServingLimits(concurrency: 6, slots: 2)
        check("saving serving limits stores them", model.snapshot.maxConcurrency == 6 && model.snapshot.maxModelSlots == 2)
        check("and restarts nothing: the same provider keeps running", model.snapshot.running && model.snapshot.pid == pidBefore)
        await model.maintenance.saveServingLimits(concurrency: nil, slots: 3)
        check("automatic concurrency is saved as 'no explicit value'", model.snapshot.maxConcurrency == nil && model.snapshot.maxModelSlots == 3)

        // A failed tune is attributed to the tuning operation, so the Concurrency section can show it beside its button
        // (and the page header doesn't repeat it).
        _ = await model.operations.perform(.tuning, title: "Tuning concurrency", detail: "…",
                                           work: { throw ProviderError.commandFailed("simulated tune failure") }, summary: { (_: Int) in nil })
        check("a failed tune is attributed to the tuning operation", model.operations.lastError != nil && model.operations.lastErrorKind == .tuning)
        model.operations.dismissError()
        check("dismissing clears both the message and its attribution", model.operations.lastError == nil && model.operations.lastErrorKind == nil)

        if let entry = model.models.entries.first(where: { !$0.isLocal }) {
            let download = Task { await model.models.download(entry) }
            await settle(0.4)
            check("a download is cancellable", model.operations.current.isCancellable)
            model.models.cancelDownload()
            await download.value
            check("cancel is neutral: notice shown, no error, no Retry", model.operations.lastNotice != nil
                  && model.operations.lastError == nil && model.models.failedDownload == nil)
            model.operations.dismissNotice()
        }

        // ---- first-run setup, end to end, on a fresh fake Mac ----
        let fresh = AppModel.demo(.setupFlow, operationDelay: 0.25)
        await fresh.provider.refresh(); await fresh.models.refresh()
        check("a new Mac has no tracked history, and says so instead of showing zeros", !fresh.estimator.hasTrackedActivity)
        check("fresh Mac reports setup needed", fresh.health.kind == .setupRequired && fresh.setup.needsSetup)
        check("first outstanding step is the account link", fresh.setup.currentStep?.id == .account)
        let linking = Task { await fresh.setup.linkAccount() }
        await settle(0.2)
        check("the link code is shown while linking is still in progress", fresh.operations.devicePrompt?.code == "BLM2-2026")
        check("linking can be cancelled safely", fresh.operations.current.isCancellable)
        await linking.value
        check("the code is cleared once linking ends", fresh.operations.devicePrompt == nil)
        check("linking advances to the model download", fresh.setup.currentStep?.id == .model && fresh.provider.facts.accountLinked)
        // The real-Mac bug: before the model is on disk the provider tests whatever else it finds and says "pass".
        await fresh.setup.checkCapacity()
        check("the provider check refuses to run before the model is downloaded, and says why",
              fresh.operations.lastNotice != nil && fresh.maintenance.capacity == nil)
        fresh.operations.dismissNotice()
        await fresh.maintenance.runCapacityCheck()                  // even if something forces it through...
        var unrelatedIsNotAPass = false
        if case .needsModelDownloaded = fresh.setup.capacityOutcome { unrelatedIsNotAPass = true }
        check("a result about an unrelated model is never a pass, and setup stays on the download step",
              unrelatedIsNotAPass && fresh.setup.currentStep?.id == .model)
        await fresh.setup.downloadModel()
        await fresh.models.refresh()
        check("download completes and the model reads as downloaded", fresh.setup.targetModel?.isLocal == true && fresh.setup.currentStep?.id == .capacity)
        await fresh.setup.checkCapacity()
        check("a passing capacity check unlocks install", fresh.setup.currentStep?.id == .service)
        fresh.requestInstallAndStart()
        check("installing asks first and names the serve mode", fresh.confirmation?.message.contains(fresh.setup.mode.title) == true)
        fresh.resolveConfirmation(accepted: false); await settle(0.3)
        check("declining installs nothing", !fresh.provider.facts.serviceInstalled && !fresh.snapshot.running)
        fresh.requestInstallAndStart(); fresh.resolveConfirmation(accepted: true); await settle(1.2)
        check("accepting installs the service and starts it", fresh.provider.facts.serviceInstalled && fresh.snapshot.running)
        check("setup is complete afterwards", !fresh.setup.needsSetup && fresh.health.isOnline)

        // The status menu and popover use the same toggle as Overview.
        let stopped = AppModel.demo(.stopped, operationDelay: 0.1)
        await stopped.provider.refresh()
        check("a configured stopped Mac can start from the status menu", !stopped.snapshot.running && stopped.health.kind != .setupRequired && stopped.health.kind != .unreachable)
        stopped.requestToggle()
        for _ in 0..<30 where !stopped.snapshot.readyToServe { await settle(0.1) }
        check("the menu toggle starts the saved model", stopped.snapshot.running && stopped.snapshot.readyToServe)

        // A Mac whose memory is held by other apps (Docker): the check fails, and the app explains where the memory went.
        let tight = AppModel.demo(.capacityShort, operationDelay: 0.1)
        await tight.provider.refresh(); await tight.models.refresh(); await settle(0.4)
        check("no memory report until a check has failed or been asked for", tight.maintenance.memory == nil && !tight.maintenance.memoryVisible)
        await tight.setup.checkCapacity()
        var failedCheck = false
        if case .failed = tight.setup.capacityOutcome { failedCheck = true }
        check("a check that doesn't fit is reported as failed, not passed", failedCheck && !tight.setup.capacityOutcome.isPass)
        check("a failed check lists what is using the memory, biggest first",
              tight.maintenance.memoryVisible && tight.maintenance.memory?.users.first?.name == "Docker"
              && (tight.maintenance.memory?.users.map(\.bytes) ?? []) == (tight.maintenance.memory?.users.map(\.bytes).sorted(by: >) ?? []))
        let gap = CapacityLine.parse(tight.maintenance.capacity?.capacityLine)?.shortfallGB
        check("the shortfall is read from the provider's message", gap == 5.5)
        check("the biggest app is identified as covering the shortfall", tight.maintenance.memory?.userCovering(shortfallGB: gap ?? 0)?.name == "Docker")
        await tight.maintenance.toggleMemory()
        check("the memory list can be hidden", !tight.maintenance.memoryVisible)
        await tight.maintenance.toggleMemory()
        check("and shown again with a fresh sample", tight.maintenance.memoryVisible && tight.maintenance.memory != nil)

        // Deep link: a link elsewhere (the Setup row) opens Maintenance and scrolls to the memory card.
        details.show(section: .maintenance); await settle(0.8)
        let offsetBefore = Self.scrollOffset(in: details.currentWindow)
        check("Maintenance opens at the top", offsetBefore < 30)
        details.show(section: .overview); await settle(0.5)
        model.open(.memoryUsage); await settle(1.4)
        check("the memory link opens Maintenance", details.router.selection == .maintenance)
        check("and shows the memory list", model.maintenance.memoryVisible && model.maintenance.memory != nil)
        check("and the request is consumed", model.pendingAnchor == nil)
        let after = Self.scrollOffset(in: details.currentWindow)
        check("and the page actually scrolled to the memory card (\(Int(offsetBefore)) -> \(Int(after)))", after > 150)

        details.show(section: .overview)
        print(failures == 0 ? "EXERCISE OK" : "EXERCISE FAILED (\(failures))")
        fflush(stdout)
        // Exit directly: NSApp.terminate would end the process with status 0 before any failure code.
        exit(failures == 0 ? 0 : 1)
    }

    /// How far the page's main scroll view is scrolled from the top (the tallest scroll view in the window, not the sidebar).
    private static func pageScroll(in window: NSWindow?) -> NSScrollView? {
        guard let root = window?.contentView else { return nil }
        var all: [NSScrollView] = []
        func walk(_ v: NSView) { if let sv = v as? NSScrollView { all.append(sv) }; v.subviews.forEach(walk) }
        walk(root)
        return all.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
    }

    private static func scrollOffset(in window: NSWindow?) -> CGFloat {
        guard let main = pageScroll(in: window),
              let doc = main.documentView else { return -1 }
        let visible = main.documentVisibleRect
        return doc.isFlipped ? visible.minY : doc.frame.height - visible.maxY
    }

    /// An accessory app has no menu bar of its own, but the Details window still needs the
    /// standard key equivalents (close, quit, copy/paste in selectable text).
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(); main.addItem(holder)
            let menu = NSMenu(title: title); items.forEach(menu.addItem); holder.submenu = menu
        }
        add("BloomBar", [NSMenuItem(title: "Quit BloomBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
        add("Edit", [
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")])
        add("Window", [
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")])
        return main
    }

    private var openWhenReady = false
    @objc private func requestMenuDuringLaunch() { openWhenReady.toggle() }

    private func launchNormal() {
        let paths: AppPaths
        do {
            paths = try AppPaths.forLaunch(preferredRoot: UserDefaults.standard.string(forKey: "controlRoot"))
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "BloomBar couldn’t prepare its control folder."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        guard let lock = SingleInstanceLock(directory: paths.supportDirectory) else { NSApp.terminate(nil); return }
        self.lock = lock
        // Reuse the same menu item when the history is ready. Clicks during
        // startup are honored without opening or activating a details window.
        let prefs = Preferences()
        let item = NSStatusBar.system.statusItem(withLength: prefs.menuBarDisplay == .iconOnly ? NSStatusItem.variableLength : 98)
        let starting = ProviderHealth.evaluate(snapshot: ProviderSnapshot(), reachability: .unknown)
        item.button?.image = Brand.statusImage(for: starting, style: prefs.menuBarIcon)
        item.button?.imagePosition = .imageLeading
        item.button?.alignment = prefs.menuBarDisplay == .iconOnly ? .center : .left
        item.button?.toolTip = "Opening BloomBar…"
        item.button?.target = self
        item.button?.action = #selector(requestMenuDuringLaunch)
        Task {
            let metrics = await Task.detached(priority: .userInitiated) {
                MetricsStore(directory: paths.supportDirectory)
            }.value
            let model = AppModel(paths: paths, service: WrapperProviderService(paths: paths),
                                 supportDirectory: paths.supportDirectory, loadedMetrics: metrics, loadedPreferences: prefs)
            launch(model: model, start: true, item: item)
            if openWhenReady { popover?.show() }
        }
    }

    private func launch(model: AppModel, start: Bool, item: NSStatusItem? = nil) {
        self.model = model
        let details = DetailsWindowController(model: model)
        self.details = details
        let open: (DetailsSection) -> Void = { [weak model] section in
            model?.lastWindowSection = section
            details.show(section: section)
        }
        model.openWindow = open
        var popoverRef: PopoverController?
        let status = StatusItemController(model: model, item: item,
                                          togglePopover: { popoverRef?.toggle() },
                                          showPopover: { popoverRef?.show() },
                                          openDetails: open)
        let popover = PopoverController(model: model, anchor: { status.button }, openDetails: open)
        popoverRef = popover
        self.status = status
        self.popover = popover
        if start { model.start() }
    }
}
