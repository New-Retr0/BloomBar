import MetalKit

/// MTKView owns frame pacing. Follow the screen, including when dragging a
/// window between a ProMotion panel and an external display.
class AdaptiveMetalView: MTKView {
    private var screensAsleep = false
    private(set) var surfaceVisible = false
    override init(frame: NSRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        isPaused = true
        layer?.isOpaque = false
        NotificationCenter.default.addObserver(self, selector: #selector(updateSurface),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self, selector: #selector(screenPowerChanged(_:)), name: name, object: nil)
        }
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }

    @objc private func screenPowerChanged(_ note: Notification) {
        screensAsleep = note.name == NSWorkspace.screensDidSleepNotification
        updateSurface()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(updateSurface), name: name, object: window)
            }
        }
        updateSurface()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateSurface()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateSurface()
    }

    @objc private func updateSurface() {
        let visible = window != nil && !screensAsleep && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        if visible {
            let hz = (window?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
            let fps = hz > 0 ? min(120, hz) : 60
            if preferredFramesPerSecond != fps { preferredFramesPerSecond = fps }
        }
        guard visible != surfaceVisible else { return }
        surfaceVisible = visible
        if !visible { isPaused = true }
        visibilityChanged()
    }

    func visibilityChanged() {}
}
