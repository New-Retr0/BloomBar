import Foundation
import DarkbloomKit

@MainActor
final class Telemetry: ObservableObject {
    @Published private(set) var gpu: GPUReading
    @Published private(set) var thermal: ProcessInfo.ThermalState = .nominal
    @Published private(set) var lowPower = false
    @Published private(set) var visible = false
    private var task: Task<Void, Never>?
    private let demo: Bool
    private static let missing = GPUReading(cores: nil, utilization: nil, renderer: nil, tiler: nil)

    init(demo: Bool) {
        self.demo = demo
        gpu = demo ? GPUReading(cores: 20, utilization: 68, renderer: 64, tiler: 12) : Self.missing
    }

    deinit { task?.cancel() }

    /// Sampling the status item must never keep the hidden Metal ring animating.
    func setVisible(_ value: Bool, menuBarGPU: Bool) {
        if visible != value { visible = value }
        guard !demo else { return }
        guard value || menuBarGPU else {
            task?.cancel()
            task = nil
            if gpu != Self.missing { gpu = Self.missing }
            return
        }
        guard task == nil else { return }
        // A single utility task owns the sampling loop. Only publish on the main actor.
        task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let sample = GPUReading.read()
                let info = ProcessInfo.processInfo
                let thermal = info.thermalState
                let lowPower = info.isLowPowerModeEnabled
                await self?.publish(sample, thermal: thermal, lowPower: lowPower)
                let constrained = lowPower || thermal == .serious || thermal == .critical
                try? await Task.sleep(for: .seconds(constrained ? 3 : 1),
                                      tolerance: .milliseconds(constrained ? 300 : 50))
            }
        }
    }

    private func publish(_ sample: GPUReading, thermal: ProcessInfo.ThermalState, lowPower: Bool) {
        guard !Task.isCancelled else { return }
        if sample != gpu { gpu = sample }
        if self.thermal != thermal { self.thermal = thermal }
        if self.lowPower != lowPower { self.lowPower = lowPower }
    }

    var thermalLabel: String {
        switch thermal {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "High"
        case .critical: return "Critical"
        @unknown default: return Fmt.dash
        }
    }
}
