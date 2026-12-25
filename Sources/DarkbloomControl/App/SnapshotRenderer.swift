import AppKit
import SwiftUI
import DarkbloomKit

/// Renders the real views, from fixtures, to PNGs in light and dark — the
/// verification path that needs no provider. Uses an opaque backing (offscreen
/// capture can't draw the popover's live material) and sets each appearance
/// explicitly.
@MainActor
enum SnapshotRenderer {
    static func run(into directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let tag = appearance == .aqua ? "light" : "dark"
            for scenario in DemoScenario.allCases {
                let model = AppModel.demo(scenario, operationDelay: (scenario == .download || scenario == .linkAccount) ? 3 : 0)
                await prepare(model, scenario: scenario)
                let view = PopoverView(model: model, openDetails: { _ in }, quit: {})
                write(view, width: Theme.popoverWidth, height: nil, appearance: appearance,
                      to: directory.appendingPathComponent("popover-\(scenario.rawValue)-\(tag).png"))
            }
            // Inline pages, from the popover, at real data sizes.
            let inlineModel = AppModel.demo(.serving, operationDelay: 0)
            await prepare(inlineModel, scenario: .serving)
            for section in DetailsSection.inlineSections {
                inlineModel.popoverPage = section
                write(PopoverView(model: inlineModel, openDetails: { _ in }, quit: {}), width: Theme.popoverWidth, height: nil,
                      appearance: appearance, to: directory.appendingPathComponent("inline-\(section.rawValue)-\(tag).png"))
            }
            // The Estimator on a Mac with no history and no provider set up — what a new owner sees.
            let emptyEst = AppModel.demo(.estimatorEmpty, operationDelay: 0)
            await prepare(emptyEst, scenario: .estimatorEmpty)
            let emptyRouter = DetailsRouter(); emptyRouter.selection = .estimator
            write(DetailsView(model: emptyEst, router: emptyRouter), width: 820, height: 1300, appearance: appearance,
                  to: directory.appendingPathComponent("details-estimator-empty-\(tag).png"))
            emptyEst.popoverPage = .estimator
            write(PopoverView(model: emptyEst, openDetails: { _ in }, quit: {}), width: Theme.popoverWidth, height: nil,
                  appearance: appearance, to: directory.appendingPathComponent("inline-estimator-empty-\(tag).png"))
            let readyModel = AppModel.demo(.setupReady, operationDelay: 0)
            await prepare(readyModel, scenario: .setupReady)
            let readyRouter = DetailsRouter(); readyRouter.selection = .overview
            write(DetailsView(model: readyModel, router: readyRouter), width: 820, height: 700, appearance: appearance,
                  to: directory.appendingPathComponent("details-setup-ready-\(tag).png"))
            let inlineSetup = AppModel.demo(.setupFlow, operationDelay: 0)
            await prepare(inlineSetup, scenario: .setupFlow)
            inlineSetup.popoverPage = .overview
            write(PopoverView(model: inlineSetup, openDetails: { _ in }, quit: {}), width: Theme.popoverWidth, height: nil,
                  appearance: appearance, to: directory.appendingPathComponent("inline-overview-setup-\(tag).png"))
            // Maintenance on a Mac whose model isn't downloaded yet, after the provider tested the wrong one.
            let capModel = AppModel.demo(.setupFlow, operationDelay: 0)
            await prepare(capModel, scenario: .setupFlow)
            await capModel.maintenance.runCapacityCheck()
            let capRouter = DetailsRouter(); capRouter.selection = .maintenance
            write(DetailsView(model: capModel, router: capRouter), width: 820, height: 1100, appearance: appearance,
                  to: directory.appendingPathComponent("details-maintenance-notdownloaded-\(tag).png"))
            // A Mac with Docker holding most of the memory: the check fails and the app shows where the memory went.
            let tight = AppModel.demo(.capacityShort, operationDelay: 0)
            await prepare(tight, scenario: .capacityShort)
            await tight.setup.checkCapacity()
            let tightRouter = DetailsRouter(); tightRouter.selection = .maintenance
            write(DetailsView(model: tight, router: tightRouter), width: 820, height: 1300, appearance: appearance,
                  to: directory.appendingPathComponent("details-maintenance-memory-short-\(tag).png"))
            tight.popoverPage = .overview
            write(PopoverView(model: tight, openDetails: { _ in }, quit: {}), width: Theme.popoverWidth, height: nil,
                  appearance: appearance, to: directory.appendingPathComponent("inline-overview-memory-short-\(tag).png"))
            let tightOverview = DetailsRouter(); tightOverview.selection = .overview
            write(DetailsView(model: tight, router: tightOverview), width: 820, height: 760, appearance: appearance,
                  to: directory.appendingPathComponent("details-overview-memory-short-\(tag).png"))
            // A provider that has just started: readiness rows show progress, not warnings.
            let starting = AppModel.demo(.starting, operationDelay: 0)
            await prepare(starting, scenario: .starting)
            let startingRouter = DetailsRouter(); startingRouter.selection = .overview
            write(DetailsView(model: starting, router: startingRouter), width: 820, height: 620, appearance: appearance,
                  to: directory.appendingPathComponent("details-overview-starting-\(tag).png"))
            // Comparing another chip: it shows that chip's typical memory (not this Mac's) and a Memory picker.
            let ultra = AppModel.demo(.serving, operationDelay: 0)
            await prepare(ultra, scenario: .serving)
            ultra.estimator.chipOverride = "Apple M5 Ultra"
            ultra.estimator.memoryOverride = 512
            let ultraRouter = DetailsRouter(); ultraRouter.selection = .estimator
            write(DetailsView(model: ultra, router: ultraRouter), width: 820, height: 1250, appearance: appearance,
                  to: directory.appendingPathComponent("details-estimator-ultra512-\(tag).png"))
            // A tune in progress, then a failed one: both show inside the Concurrency section, not at the top of the page.
            let tuneRunning = AppModel.demo(.serving, operationDelay: 0)
            await prepare(tuneRunning, scenario: .serving)
            let runner = Task { @MainActor in
                _ = await tuneRunning.operations.perform(.tuning, title: "Tuning concurrency",
                                                         detail: "The provider is offline while this runs: measuring throughput at widths 1, 2, 4, 6 and 8, then restarting…",
                                                         work: { try await Task.sleep(nanoseconds: 4_000_000_000) }, summary: { (_: Void) in nil })
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let tuneRouter = DetailsRouter(); tuneRouter.selection = .maintenance
            write(DetailsView(model: tuneRunning, router: tuneRouter), width: 820, height: 1500, appearance: appearance,
                  to: directory.appendingPathComponent("details-maintenance-tuning-\(tag).png"))
            await runner.value
            let tuneFailed = AppModel.demo(.serving, operationDelay: 0)
            await prepare(tuneFailed, scenario: .serving)
            _ = await tuneFailed.operations.perform(.tuning, title: "Tuning concurrency", detail: "…",
                                                    work: { throw ProviderError.commandFailed("Benchmark failed (exit 1); configuration was restored") }, summary: { (_: Int) in nil })
            write(DetailsView(model: tuneFailed, router: tuneRouter), width: 820, height: 1500, appearance: appearance,
                  to: directory.appendingPathComponent("details-maintenance-tunefailed-\(tag).png"))
            let setupModel = AppModel.demo(.setupFlow, operationDelay: 0)
            await prepare(setupModel, scenario: .setupFlow)
            let setupRouter = DetailsRouter(); setupRouter.selection = .overview
            write(DetailsView(model: setupModel, router: setupRouter), width: 820, height: 700, appearance: appearance,
                  to: directory.appendingPathComponent("details-setup-flow-\(tag).png"))
            let model = AppModel.demo(.serving, operationDelay: 0)
            await prepare(model, scenario: .serving)
            for section in DetailsSection.allCases {
                let router = DetailsRouter(); router.selection = section
                write(DetailsView(model: model, router: router), width: 940, height: section == .estimator ? 2500 : (section == .maintenance ? 1200 : 720), appearance: appearance,
                      to: directory.appendingPathComponent("details-\(section.rawValue)-\(tag).png"))
            }
            writeStatusStrip(appearance: appearance, to: directory.appendingPathComponent("statusitem-\(tag).png"))
            writeIconStyles(appearance: appearance, to: directory.appendingPathComponent("icon-styles-\(tag).png"))
        }
        print("Snapshots written to \(directory.path)")
    }

    private static func prepare(_ model: AppModel, scenario: DemoScenario) async {
        await model.provider.refresh()
        await model.models.refresh()
        await model.maintenance.checkForUpdate(silent: true)
        await model.earnings.refreshPricing(force: true)
        await model.maintenance.probeLabs()
        switch scenario {
        case .confirmStop: model.requestStop()
        case .download:
            if let entry = model.models.entries.first(where: { !$0.isLocal }) {
                Task { await model.models.download(entry) }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        case .setupReady:
            await model.maintenance.runCapacityCheck()           // so the "Install and start" step is current
        case .linkAccount:
            Task { await model.setup.linkAccount() }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        default: break
        }
    }

    private static func write<V: View>(_ view: V, width: CGFloat, height: CGFloat?, appearance: NSAppearance.Name, to url: URL) {
        let ns = NSAppearance(named: appearance)!
        let root = view.frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = ns
        let size = NSSize(width: width, height: height ?? max(hosting.fittingSize.height, 80))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = ns
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }

    /// Every menu-bar icon style (rows) in four states (columns), at menu-bar size, magnified.
    private static func writeIconStyles(appearance: NSAppearance.Name, to url: URL) {
        let ns = NSAppearance(named: appearance)!
        let states: [FixtureScenario] = [.stopped, .ready, .serving, .error]
        let styles = Brand.MarkStyle.allCases
        let scale: CGFloat = 4, cell: CGFloat = 28
        let size = NSSize(width: cell * CGFloat(states.count), height: cell * CGFloat(styles.count))
        let image = NSImage(size: size)
        image.lockFocus()
        ns.performAsCurrentDrawingAppearance {
            (appearance == .aqua ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (row, style) in styles.enumerated() {
                for (column, scenario) in states.enumerated() {
                    let health = ProviderHealth.evaluate(snapshot: FixtureProviderService.snapshot(for: scenario), reachability: .ok)
                    Brand.statusImage(for: health, style: style).draw(in: NSRect(x: CGFloat(column) * cell + 5, y: size.height - CGFloat(row + 1) * cell + 5, width: 18, height: 18))
                }
            }
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        rep.size = NSSize(width: size.width * scale, height: size.height * scale)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func writeStatusStrip(appearance: NSAppearance.Name, to url: URL) {
        let ns = NSAppearance(named: appearance)!
        let kinds: [FixtureScenario] = [.stopped, .ready, .serving, .partial, .error, .starting]
        let scale: CGFloat = 4, cell: CGFloat = 28
        let size = NSSize(width: cell * CGFloat(kinds.count), height: cell)
        let image = NSImage(size: size)
        image.lockFocus()
        ns.performAsCurrentDrawingAppearance {
            (appearance == .aqua ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (index, scenario) in kinds.enumerated() {
                let health = ProviderHealth.evaluate(snapshot: FixtureProviderService.snapshot(for: scenario), reachability: .ok)
                Brand.statusImage(for: health, style: .bloom).draw(in: NSRect(x: CGFloat(index) * cell + 5, y: 5, width: 18, height: 18))
            }
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        rep.size = NSSize(width: size.width * scale, height: size.height * scale)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
