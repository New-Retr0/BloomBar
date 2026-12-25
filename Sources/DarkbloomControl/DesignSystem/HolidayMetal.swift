import MetalKit
import SwiftUI
import Combine

/// Compile only the current season. Share a single render pass between the sidebar scene and the falling snow.
final class HolidayPipeline {
    private static let snow = HolidayPipeline(vertex: "snowVertex", extra: WinterShader.source, winter: true)
        ?? HolidayPipeline(vertex: "snowVertex")
    private static let halloween = HolidayPipeline(vertex: "halloweenVertex", fragment: "halloweenPixel", extra: HalloweenShader.source)
    private static let sparks = HolidayPipeline(vertex: "sparkVertex", extra: SparkShader.source)

    static func pipeline(for effect: HolidayEffect) -> HolidayPipeline? {
        switch effect {
        case .snow: return snow
        case .halloween: return halloween
        case .newYear: return sparks
        }
    }
    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    let winterState: MTLRenderPipelineState?

    private init?(vertex: String, fragment: String = "snowPixel", extra: String = "", winter: Bool = false) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Self.shader + "\n" + extra, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            state = try device.makeRenderPipelineState(descriptor: descriptor)
            if winter {
                descriptor.vertexFunction = library.makeFunction(name: "winterVertex")
                descriptor.fragmentFunction = library.makeFunction(name: "winterPixel")
                winterState = try device.makeRenderPipelineState(descriptor: descriptor)
            } else {
                winterState = nil
            }
        } catch {
            NSLog("Holiday shader unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    func encode(_ encoder: MTLRenderCommandEncoder, effect: HolidayEffect, size: CGSize,
                elapsed: Float, dark: Bool, sidebarWidth: CGFloat) {
        var args = SIMD4<Float>(Float(size.width), Float(size.height), elapsed, dark ? 1 : 0)
        encoder.setVertexBytes(&args, length: MemoryLayout.size(ofValue: args), index: 0)
        if sidebarWidth > 0, size.width >= 500, let winterState {
            var width = Float(sidebarWidth)
            encoder.setVertexBytes(&width, length: MemoryLayout<Float>.size, index: 1)
            encoder.setRenderPipelineState(winterState)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let count = effect.instances(width: size.width, height: size.height, showSidebarArt: sidebarWidth > 0)
        encoder.setRenderPipelineState(state)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Flake { float4 position [[position]]; float2 uv; float4 color; float crystal; };
    float hashSnow(float n) { return fract(sin(n * 43.17 + 5.8) * 14729.13); }

    vertex Flake snowVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                            constant float4 &u [[buffer(0)]]) {
        float2 size = max(u.xy, float2(1.0));
        float seed = float(id) + 12.;
        float t = u.z;
        float depth = hashSnow(seed);
        float speed = 14. + 25.*depth;
        float y = fract(hashSnow(seed+143.) + t*speed/(size.y+14.))*(size.y+14.)-7.;
        float drift = sin(t * .68 + seed) + .5*sin(.33*t + y*.025 + seed);
        float x = fract(hashSnow(seed+72.) + (drift*(4.+8.*depth)+t*2.)/size.x)*size.x;
        float crystal = (id%9==1) ? 1. : 0.;
        float radius = mix(.8+depth*1.35, 4.+depth*2., crystal);
        float2 q = float2(vertexID & 1, vertexID >> 1) * 2. - 1.;
        float a = t*.25 + seed;
        Flake out;
        // Rotation has no effect on round flakes.
        out.uv = crystal > 0. ? float2(q.x*cos(a)-q.y*sin(a), q.x*sin(a)+q.y*cos(a)) : q;
        float2 p = (float2(x,y) + q*radius)/size;
        out.position = float4(p.x*2.-1., 1.-p.y*2., 0., 1.);
        float edge = 1. - smoothstep(0., .22, min(p.x,1.-p.x));
        float weight = max(edge, 1.-smoothstep(.0,.32,p.y));
        float opacity = (.13+.43*weight)*(.55+.45*depth);
        out.color = float4(mix(float3(.22,.54,.83),float3(.88,.96,1.),u.w), opacity);
        out.crystal = crystal;
        return out;
    }

    fragment float4 snowPixel(Flake in [[stage_in]]) {
        float r = length(in.uv);
        float coverage = 1. - smoothstep(.18, 1., r);
        if (in.crystal > 0.) {
            // Fold the six identical arms into one 30-degree sector. In the
            // first quadrant the nearest arm is either 0 or 60 degrees.
            float2 p = abs(in.uv);
            if (p.y > .57735026919 * p.x) {
                p = float2(.5*p.x + .86602540378*p.y, abs(.5*p.y - .86602540378*p.x));
            }
            float branch = abs(p.y - (p.x-.43)) + max(0.,p.x-.68)*2.;
            coverage = (1.-smoothstep(.025,.14,min(p.y,branch)))*(1.-smoothstep(.78,.98,r));
        }
        float alpha = coverage*in.color.a;
        return float4(in.color.rgb*alpha,alpha);
    }
    """
}

final class HolidaySurface: AdaptiveMetalView {
    private let effect: HolidayEffect
    private let preferences: Preferences
    private let pipeline: HolidayPipeline
    private var start: CFTimeInterval?
    private var finished = false
    var sidebarWidth: CGFloat = 0 {
        didSet {
            if oldValue != sidebarWidth && isPaused { needsDisplay = true }
        }
    }
    private var dark = false
    override var decorative: Bool { true }
    override var frameLabel: String {
        switch effect {
        case .halloween: return "halloween"
        case .snow: return "snow"
        case .newYear: return "sparks"
        }
    }
    private var pressure: AnyCancellable?

    func follow(_ provider: ProviderStore) {
        // Only decorative rendering changes cadence. Reuse the existing status
        // stream without invalidating the whole window or polling GPU counters.
        pressure = provider.$snapshot.map(FramePolicy.serving).removeDuplicates()
            .sink { [weak self] busy in self?.serving = busy }
    }

    fileprivate init(effect: HolidayEffect, preferences: Preferences, pipeline: HolidayPipeline) {
        self.effect = effect
        self.preferences = preferences
        self.pipeline = pipeline
        super.init(frame: .zero, device: pipeline.device)
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updatePlayback),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePlayback), name: name, object: nil)
        }
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func visibilityChanged() { updatePlayback() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlayback()
    }

    @objc fileprivate func updatePlayback() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.updatePlayback() }; return }
        dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let info = ProcessInfo.processInfo
        var animate = surfaceVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !info.isLowPowerModeEnabled && info.thermalState.rawValue < 2
        if case let .newYear(day) = effect {
            if animate && start == nil && !finished {
                finished = !preferences.claimNewYearBurst(day: day)
            }
            if !animate && start != nil { finished = true }
            animate = animate && !finished
            isHidden = finished
        }
        if animate && start == nil { start = CACurrentMediaTime() }
        if !animate { resetFrameStats() }
        isPaused = !animate
        enableSetNeedsDisplay = !animate
        if !animate && surfaceVisible { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard surfaceVisible, !bounds.isEmpty, !finished else { return }
        let elapsed = isPaused ? 0 : (start.map { CACurrentMediaTime() - $0 } ?? 0)
        if case .newYear = effect, elapsed >= 1.5 {
            finished = true
            isPaused = true
            isHidden = true
            return
        }
        submitFrame { _ in encode(elapsed: Float(elapsed)) }
    }

    private func encode(elapsed: Float) -> MTLCommandBuffer? {
        guard let pass = currentRenderPassDescriptor,
              let buffer = pipeline.queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        pipeline.encode(encoder, effect: effect, size: bounds.size, elapsed: elapsed,
                        dark: dark, sidebarWidth: sidebarWidth)
        encoder.endEncoding()
        return buffer
    }
}

private struct HolidayOverlay: NSViewRepresentable {
    let model: AppModel
    let sidebarWidth: CGFloat
    let effect: HolidayEffect
    let pipeline: HolidayPipeline
    func makeNSView(context: Context) -> HolidaySurface {
        let surface = HolidaySurface(effect: effect, preferences: model.preferences, pipeline: pipeline)
        surface.follow(model.provider)
        return surface
    }
    func updateNSView(_ view: HolidaySurface, context: Context) { view.sidebarWidth = sidebarWidth }
    static func dismantleNSView(_ view: HolidaySurface, coordinator: ()) { view.isPaused = true }
}

private struct SeasonalLayer: View {
    let model: AppModel
    let sidebarWidth: CGFloat
    @State private var effect = HolidayEffect.current()

    // Observe calendar boundaries even in quiet months, without a polling timer.
    private static let changes = Publishers.MergeMany([
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
        NotificationCenter.default.publisher(for: .NSSystemClockDidChange),
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
    ]).receive(on: DispatchQueue.main)

    var body: some View {
        ZStack {
            if let effect, let pipeline = HolidayPipeline.pipeline(for: effect) {
                HolidayOverlay(model: model, sidebarWidth: sidebarWidth, effect: effect, pipeline: pipeline).id(effect)
            }
        }
        .onAppear { effect = HolidayEffect.current() }
        .onReceive(Self.changes) { _ in effect = HolidayEffect.current() }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    func holidayAnimations(_ enabled: Bool, model: AppModel, sidebarWidth: CGFloat = 0) -> some View {
        overlay { if enabled { SeasonalLayer(model: model, sidebarWidth: sidebarWidth) } }
    }
}
