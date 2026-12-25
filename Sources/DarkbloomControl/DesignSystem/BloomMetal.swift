import SwiftUI
import MetalKit

/// A small, transparent Metal surface. One pipeline for the app, including
/// offline stills. Runtime compilation also supports the single-file updater.
private final class BloomPipeline {
    static let shared = BloomPipeline()
    let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let queue: MTLCommandQueue

    private init?() {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else { return nil }
        device = gpu
        queue = commands
        do {
            let library = try gpu.makeLibrary(source: Self.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "plane")
            desc.fragmentFunction = library.makeFunction(name: "bloom")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try gpu.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Bloom shader unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    func encode(to target: MTLTexture, time: Float, load: Float) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var args = SIMD4<Float>(Float(target.width), Float(target.height), time, load)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&args, length: MemoryLayout.size(ofValue: args), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return command
    }

    // cacheDisplay cannot capture a CAMetalLayer. Snapshot mode renders the same
    // shader at a fixed phase into a CPU-readable texture.
    func still(load: Float) -> NSImage? {
        let n = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: n, height: n, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor: desc),
              let command = encode(to: texture, time: 0, load: load) else { return nil }
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        var bytes = Data(count: n*n*4)
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: n*4, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0)
        }
        let flags = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let data = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n*4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags, provider: data, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: n, height: n))
    }

    // One rounded progress arc. The highlight moves only while a new sample settles.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 plane(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0, 1);
    }
    fragment float4 bloom(float4 xy [[position]], constant float4& u [[buffer(0)]]) {
        float2 p = (2.0*xy.xy - u.xy) / min(u.x, u.y);
        if (u.w <= 0.0) return float4(0);
        float d = abs(length(p) - 0.897);
        float aa = 1.5 / min(u.x,u.y);
        if (d >= 0.088 + aa) return float4(0);
        float angle = fract(atan2(p.y,p.x) / 6.2831853 + 0.25);
        float end = u.w * 6.2831853;
        if (angle > u.w) {
            float2 tip = 0.897 * float2(sin(end), -cos(end));
            d = min(distance(p,tip), distance(p,float2(0,-0.897)));
        }
        float alpha = 1.0 - smoothstep(0.088-aa,0.088+aa,d);
        float3 blue = float3(0.025,0.47,0.99);
        float3 sky = float3(0.12,0.74,0.99);
        float3 tint = mix(blue,sky,0.5 + 0.5*p.x);
        tint += 0.12 * sin(u.z*3.14159) * smoothstep(0.75,1.0,angle / u.w);
        return float4(tint * alpha, alpha);
    }
    """
}

private final class BloomSurface: AdaptiveMetalView {
    private var target: Float = 0
    private var origin: Float = 0
    private var displayed: Float = 0
    private var started: CFTimeInterval = 0

    func update(_ load: Float, animate: Bool) {
        guard target != load || (!animate && !isPaused) else { return }
        origin = animate && surfaceVisible ? displayed : load
        target = load
        guard surfaceVisible else { return }
        if origin == target {
            showTarget()
        } else {
            if isPaused { resetFrameStats() }
            started = CACurrentMediaTime()
            enableSetNeedsDisplay = false
            isPaused = false
        }
    }

    private func showTarget() {
        origin = target
        displayed = target
        isPaused = true
        enableSetNeedsDisplay = true
        needsDisplay = true
    }

    override func visibilityChanged() {
        if surfaceVisible { showTarget() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard surfaceVisible else { return }
        let phase = min(1, Float(CACurrentMediaTime() - started) / 0.36)
        let value = origin + (target - origin) * phase * phase * (3 - 2 * phase)
        let submitted = submitFrame(final: phase >= 1) { drawable in
            return BloomPipeline.shared?.encode(to: drawable.texture, time: origin == target ? 0 : phase,
                                                load: value)
        }
        // Keep ticking until the final frame has actually been submitted.
        guard submitted else { return }
        displayed = value
        if phase >= 1 || origin == target {
            isPaused = true
            enableSetNeedsDisplay = true
        }
    }
}

private struct BloomRenderer: NSViewRepresentable {
    let load: Float
    let moving: Bool
    func makeNSView(context: Context) -> BloomSurface {
        BloomSurface(frame: .zero, device: BloomPipeline.shared?.device)
    }
    func updateNSView(_ view: BloomSurface, context: Context) {
        view.update(load, animate: moving)
    }
    static func dismantleNSView(_ view: BloomSurface, coordinator: ()) { view.isPaused = true }
}

struct GPURing: View {
    @ObservedObject var telemetry: Telemetry
    @Environment(\.accessibilityReduceMotion) private var reduce
    private static let snapshot = CommandLine.arguments.contains("--snapshot")

    var body: some View {
        let percent = telemetry.gpu.utilization
        let load = Float((percent ?? 0) / 100)
        let moving = telemetry.visible && !reduce && !telemetry.lowPower && telemetry.thermal.rawValue < 2
        ZStack {
            Circle().strokeBorder(Color.blue.opacity(0.13), lineWidth: 6)
            if Self.snapshot, let image = BloomPipeline.shared?.still(load: load) {
                Image(nsImage: image).resizable()
            } else if BloomPipeline.shared != nil {
                BloomRenderer(load: load, moving: moving)
            } else {
                Circle().trim(from: 0, to: CGFloat(load)).stroke(.blue, style: StrokeStyle(lineWidth: 6, lineCap: .round)).padding(3).rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(Fmt.percent(percent)).monospacedDigit().font(.system(size: 14, weight: .semibold))
                Text("GPU").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("System GPU utilization, \(Fmt.percent(percent))")
    }
}
