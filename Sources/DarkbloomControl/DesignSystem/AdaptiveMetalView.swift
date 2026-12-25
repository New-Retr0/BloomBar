import MetalKit
import DarkbloomKit

enum FramePolicy {
    static func rate(screenHz: Int, decorative: Bool, serving: Bool) -> Int {
        min(screenHz > 0 ? screenHz : 60, decorative && serving ? 60 : 120)
    }

    static func serving(_ snapshot: ProviderSnapshot) -> Bool {
        snapshot.running && snapshot.state.pidMatches && snapshot.state.fresh && snapshot.inferenceActive
    }
}

/// Only actual drawable presentation times count toward FPS. Metal sends zero
/// when a drawable is dropped, unlike a tick skipped before encoding.
struct FramePacing {
    private var previous: TimeInterval?
    private(set) var intervals = 0
    private(set) var elapsed = 0.0
    private(set) var longest = 0.0
    private(set) var dropped = 0
    var fps: Double { elapsed > 0 ? Double(intervals) / elapsed : 0 }

    mutating func record(_ time: TimeInterval) {
        guard time > 0 else { dropped += 1; return }
        if let previous {
            guard time > previous else { return }
            let interval = time - previous
            intervals += 1
            elapsed += interval
            longest = max(longest, interval)
        }
        previous = time
    }
}

/// Opt-in diagnostics for both demo and normal launches. Presentation callbacks
/// may run off the main thread. Each visible animation has its own recorder.
private final class PresentationLog: @unchecked Sendable {
    static let enabled = ProcessInfo.processInfo.environment["BLOOMBAR_FRAME_STATS"] == "1"
    private let lock = NSLock()
    private var pacing = FramePacing()
    private var skipped = 0
    func skip() { lock.withLock { skipped += 1 } }

    func presented(_ time: TimeInterval, surface: String, target: Int, final: Bool) {
        let line: String? = lock.withLock {
            pacing.record(time)
            guard final || pacing.elapsed >= 1 else { return nil }
            let result = String(format: "BloomBar frames %@ target=%d fps=%.1f longest_ms=%.2f dropped=%d skipped=%d",
                                surface, target, pacing.fps, pacing.longest * 1000, pacing.dropped, skipped)
            pacing = FramePacing()
            if !final && time > 0 { pacing.record(time) }
            skipped = 0
            return result
        }
        if let line { NSLog("%@", line) }
    }
}

/// Limit GPU work to two animation frames per surface. Skip stale
/// animation ticks before asking Metal for a drawable on the main thread.
final class AnimationFrameBudget: Sendable {
    private let available = DispatchSemaphore(value: 2)

    func acquire() -> Bool { available.wait(timeout: .now()) == .success }
    func release() { available.signal() }
}

/// MTKView owns frame pacing. Follow the screen, including when dragging a
/// window between a ProMotion panel and an external display.
class AdaptiveMetalView: MTKView {
    private let budget = AnimationFrameBudget()
    private var screensAsleep = false
    private var presentationLog: PresentationLog?
    var decorative: Bool { false }
    var frameLabel: String { "ring" }
    var serving = false {
        didSet { if oldValue != serving { updateSurface() } }
    }

    func resetFrameStats() { presentationLog = nil }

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

    override func setFrameSize(_ newSize: NSSize) {
        let wasEmpty = bounds.isEmpty
        super.setFrameSize(newSize)
        if wasEmpty != bounds.isEmpty { updateSurface() }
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
        let visible = !bounds.isEmpty && window != nil && !screensAsleep && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        if visible {
            let hz = (window?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60
            let fps = FramePolicy.rate(screenHz: hz, decorative: decorative, serving: serving)
            if preferredFramesPerSecond != fps {
                resetFrameStats()
                preferredFramesPerSecond = fps
            }
        }
        guard visible != surfaceVisible else { return }
        surfaceVisible = visible
        if !visible { isPaused = true; resetFrameStats() }
        visibilityChanged()
    }

    /// Static redraws have no next tick, so always submit those. Animated
    /// surfaces advance by elapsed time even when the GPU skips a sample.
    @discardableResult
    func submitFrame(final: Bool = false, _ encode: (CAMetalDrawable) -> MTLCommandBuffer?) -> Bool {
        let animated = !isPaused
        if animated && !budget.acquire() { presentationLog?.skip(); return false }
        guard let drawable = currentDrawable, let command = encode(drawable) else {
            presentationLog?.skip()
            if animated { budget.release() }
            return false
        }
        if animated {
            command.addCompletedHandler { [budget] _ in budget.release() }
            if PresentationLog.enabled {
                let recorder = presentationLog ?? PresentationLog()
                presentationLog = recorder
                let surface = frameLabel
                let target = preferredFramesPerSecond
                drawable.addPresentedHandler { frame in
                    recorder.presented(frame.presentedTime, surface: surface, target: target, final: final)
                }
            }
        }
        command.present(drawable)
        command.commit()
        return true
    }

    func visibilityChanged() {}
}
