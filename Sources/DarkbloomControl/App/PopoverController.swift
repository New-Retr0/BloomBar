import AppKit
import SwiftUI

/// Present the menu without activating the full controller window. AppKit
/// handles local dismissal. A global mouse monitor covers other apps.
@MainActor
final class PopoverController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let model: AppModel
    private weak var anchor: NSStatusBarButton?

    init(model: AppModel, anchor: @escaping () -> NSStatusBarButton?,
         openDetails: @escaping (DetailsSection) -> Void) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let root = PopoverView(model: model, openDetails: { [weak self] section in
            self?.close()
            openDetails(section)
        }, quit: { NSApp.terminate(nil) })
        let hosting = NSHostingController(rootView: root)
        if model.isDemo, let appearance = NSApp.appearance {
            popover.appearance = appearance
            hosting.view.appearance = appearance
        }
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        self.anchorProvider = anchor
    }

    private var anchorProvider: (() -> NSStatusBarButton?)?
    private var outsideClickMonitor: Any?
    var isShown: Bool { popover.isShown }
    /// The popover's current fitting height, for the tour's size assertions.
    var preferredHeight: CGFloat { popover.contentViewController?.preferredContentSize.height ?? 0 }
    var contentViewController: NSViewController? { popover.contentViewController }

    func toggle() { popover.isShown ? close() : show() }

    func show() {
        guard !popover.isShown, let button = anchorProvider?() else { return }
        // A console visit dismisses the transient popover. Return to the empty
        // secure field once, without interrupting a pending provider action.
        if model.wallet.awaitingKey && model.confirmation == nil && !model.isBusy {
            model.showInline(.earnings)
        }
        // Only an explicit Open BloomBar action should raise the details window.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()
    }

    /// Global monitors only see events that land *outside* this app, which is exactly
    /// "the owner clicked elsewhere". Clicks inside the popover or its menus never reach it.
    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor); outsideClickMonitor = nil }
    }

    func close() { popover.performClose(nil) }

    /// Back to home as soon as closing *starts*: waiting for the close animation to finish would let a quick
    /// reopen land on the page that was showing.
    func popoverWillClose(_ notification: Notification) { model.popoverPage = nil }

    func popoverDidShow(_ notification: Notification) { model.uiVisibilityChanged(.popover, visible: true) }
    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        model.uiVisibilityChanged(.popover, visible: false)
        model.popoverDidClose()
    }
}
