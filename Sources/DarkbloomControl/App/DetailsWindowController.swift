import AppKit
import SwiftUI
import Combine

/// Selection shared between the window and whoever asks it to show a section.
@MainActor
final class DetailsRouter: ObservableObject {
    @Published var selection: DetailsSection = .overview
}

/// The full window for everything that isn't glanceable: readiness, models,
/// earnings detail, trust, maintenance and settings.
@MainActor
final class DetailsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: AppModel
    let router = DetailsRouter()
    /// The window, once shown (the scripted tour inspects it).
    var currentWindow: NSWindow? { window }

    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        super.init()
        // While a link code is showing the browser is about to take focus, and this accessory app has
        // no Dock icon or Cmd-Tab entry to get back with — so keep the window (and the code) in front.
        model.operations.$devicePrompt.receive(on: DispatchQueue.main)
            .sink { [weak self] prompt in self?.codeVisibilityChanged(showing: prompt?.code != nil) }
            .store(in: &cancellables)
    }

    private func codeVisibilityChanged(showing: Bool) {
        guard let window else { return }
        window.level = showing ? .floating : .normal
        if showing { window.orderFrontRegardless() }
    }

    func show(section: DetailsSection) {
        router.selection = section
        if window == nil {
            let hosting = NSHostingController(rootView: DetailsView(model: model, router: router))
            let window = NSWindow(contentViewController: hosting)
            window.title = "BloomBar"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 900, height: 700))
            window.minSize = NSSize(width: 760, height: 510)
            window.setFrameAutosaveName("DarkbloomControlDetails")
            window.isReleasedWhenClosed = false
            window.delegate = self
            if !window.setFrameUsingName("DarkbloomControlDetails") { window.center() }
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        model.uiVisibilityChanged(.details, visible: true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        model.setDetailsOccluded(!window.occlusionState.contains(.visible))
    }

    func windowWillClose(_ notification: Notification) { model.uiVisibilityChanged(.details, visible: false) }
}
