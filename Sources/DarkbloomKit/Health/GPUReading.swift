import Foundation
import IOKit

/// IOAccelerator properties are optional. Never equate busy time with powered cores.
public struct GPUReading: Sendable, Equatable {
    public let cores: Int?
    public let utilization: Double?
    public let renderer: Double?
    public let tiler: Double?

    public init(cores: Int?, utilization: Double?, renderer: Double?, tiler: Double?) {
        func valid(_ value: Double?) -> Double? { value.flatMap { (0...100).contains($0) ? $0 : nil } }
        self.cores = cores.flatMap { (1...1024).contains($0) ? $0 : nil }
        self.utilization = valid(utilization)
        self.renderer = valid(renderer)
        self.tiler = valid(tiler)
    }

    public static func read() -> Self {
        let gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard gpu != 0 else { return Self(cores: nil, utilization: nil, renderer: nil, tiler: nil) }
        defer { IOObjectRelease(gpu) }
        func property(_ name: String) -> Any? {
            IORegistryEntryCreateCFProperty(gpu, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let stats = property("PerformanceStatistics") as? [String: Any]
        return Self(cores: property("gpu-core-count") as? Int,
                    utilization: stats?["Device Utilization %"] as? Double,
                    renderer: stats?["Renderer Utilization %"] as? Double,
                    tiler: stats?["Tiler Utilization %"] as? Double)
    }
}
