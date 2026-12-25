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
        task = Task { [weak self] in
            while !Task.isCancelled {
                let sample = await Task.detached(priority: .utility) { GPUReading.read() }.value
                guard !Task.isCancelled, let self else { return }
                if sample != self.gpu { self.gpu = sample }
                let info = ProcessInfo.processInfo
                if self.thermal != info.thermalState { self.thermal = info.thermalState }
                if self.lowPower != info.isLowPowerModeEnabled { self.lowPower = info.isLowPowerModeEnabled }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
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
