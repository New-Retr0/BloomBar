import MetalKit
import SwiftUI

/// Draw only the flakes, using one instanced draw call per surface.
private final class SnowPipeline {
    static let shared = SnowPipeline()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "snowVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "snowPixel")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            state = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Snow shader unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Flake { float4 position [[position]]; float2 uv; float4 color; float crystal; };
    float hashSnow(float n) { return fract(sin(n * 43.17 + 5.8) * 14729.13); }

    vertex Flake snowVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                            constant float4 &u [[buffer(0)]]) {
        float2 size = max(u.xy, float2(1.0));
        bool icon = size.y < 42.;
        float seed = float(id) + 12.;
        float t = u.z;
        float depth = hashSnow(seed);
        float speed = icon ? 4. + 4.*depth : 14. + 25.*depth;
        float y = fract(hashSnow(seed+143.) + t*speed/(size.y+14.))*(size.y+14.)-7.;
        float drift = sin(t * .68 + seed) + .5*sin(.33*t + y*.025 + seed);
        float x = icon ? (id%2 == 0 ? 3. : size.x-3.) + drift :
            fract(hashSnow(seed+72.) + (drift*(4.+8.*depth)+t*2.)/size.x)*size.x;
        float crystal = (!icon && id%9==1) ? 1. : 0.;
        float radius = icon ? .85+depth*.45 : mix(.8+depth*1.35, 4.+depth*2., crystal);
        float2 q = float2(vertexID & 1, vertexID >> 1) * 2. - 1.;
        float a = t*.25 + seed;
        Flake out;
        out.uv = float2(q.x*cos(a)-q.y*sin(a), q.x*sin(a)+q.y*cos(a));
        float2 p = (float2(x,y) + q*radius)/size;
        out.position = float4(p.x*2.-1., 1.-p.y*2., 0., 1.);
        float edge = 1. - smoothstep(0., .22, min(p.x,1.-p.x));
        float weight = max(edge, 1.-smoothstep(.0,.32,p.y));
        float opacity = icon ? .8 : (.13+.43*weight)*(.55+.45*depth);
        out.color = float4(mix(float3(.22,.54,.83),float3(.88,.96,1.),u.w), opacity);
        out.crystal = crystal;
        return out;
    }

    fragment float4 snowPixel(Flake in [[stage_in]]) {
        float r = length(in.uv);
        float coverage = 1. - smoothstep(.18, 1., r);
        if (in.crystal > 0.) {
            float a = abs(fract(atan2(in.uv.y,in.uv.x)*.95492966+.5)-.5)*1.04719755;
            float2 p = float2(cos(a),sin(a))*r;
            float branch = abs(p.y - (p.x-.43)) + max(0.,p.x-.68)*2.;
            coverage = (1.-smoothstep(.025,.14,min(p.y,branch)))*(1.-smoothstep(.78,.98,r));
        }
        float alpha = coverage*in.color.a;
        return float4(in.color.rgb*alpha,alpha);
    }
    """
}

final class SnowSurface: MTKView {
    private let icon: Bool
    private let start = CACurrentMediaTime()
    private var dark = false
    static var supported: Bool { SnowPipeline.shared != nil }

    init(icon: Bool) {
        self.icon = icon
        super.init(frame: .zero, device: SnowPipeline.shared?.device)
        isPaused = true
        layer?.isOpaque = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        preferredFramesPerSecond = icon ? 12 : 24
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updatePlayback),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePlayback), name: name, object: nil)
        }
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePlayback),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updatePlayback()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlayback()
    }

    @objc private func updatePlayback() {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.updatePlayback() }; return }
        dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let info = ProcessInfo.processInfo
        // Menu extras are composited by WindowServer. Their backing windows can
        // remain occluded while the system is displaying the button.
        let visible = window != nil && (icon || window?.occlusionState.contains(.visible) == true)
        let animate = visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !info.isLowPowerModeEnabled && info.thermalState.rawValue < 2
        isPaused = !animate
        enableSetNeedsDisplay = !animate
        if !animate && visible { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard window != nil, bounds.width > 0, bounds.height > 0, let pipeline = SnowPipeline.shared,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = pipeline.queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let count = icon ? 6 : min(800, max(18, Int(bounds.width * bounds.height / 2200)))
        var args = SIMD4<Float>(Float(bounds.width), Float(bounds.height), Float(CACurrentMediaTime() - start), dark ? 1 : 0)
        encoder.setRenderPipelineState(pipeline.state)
        encoder.setVertexBytes(&args, length: MemoryLayout.size(ofValue: args), index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

private struct SnowOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> SnowSurface { SnowSurface(icon: false) }
    func updateNSView(_ view: SnowSurface, context: Context) {}
    static func dismantleNSView(_ view: SnowSurface, coordinator: ()) { view.isPaused = true }
}

extension View {
    func christmasSnow(_ enabled: Bool) -> some View {
        overlay {
            if enabled && SnowSurface.supported {
                SnowOverlay().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
