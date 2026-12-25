import Foundation
import Metal
import DarkbloomKit

/// Advisory only. The provider measures the actual working set after unloading.
struct ModelSwitchEstimate: Equatable {
    let neededGB: Double?
    let availableGB: Double?
    let includesUnload: Bool

    var tight: Bool {
        guard let neededGB, let availableGB else { return false }
        return neededGB > availableGB
    }

    var summary: String {
        guard let neededGB else { return "Memory estimate unavailable." }
        let need = (tight ? "Memory may be tight. " : "") + "Estimated load \(Fmt.gb(neededGB))."
        guard let availableGB else { return need }
        let when = includesUnload ? "after unloading" : "now"
        let amount = availableGB > 0 ? Fmt.gb(availableGB) : "0 GB"
        return "\(need) Up to \(amount) available \(when)."
    }
}

/// Shared by every model row. Take one sample per provider update and a fresh
/// sample on confirmation. Never run the vendor diagnostic while serving.
struct ModelMemoryBudget: Equatable {
    let availableGB: Double?
    let loadHeadroomGB: Double
    let includesUnload: Bool

    init(physicalGB: Double, reclaimableGB: Double?, metalLimitGB: Double?,
         snapshot: ProviderSnapshot, current: Bool, report: CapacityReport?) {
        let memory = snapshot.memory
        let fresh = current && snapshot.running && snapshot.state.fresh && snapshot.state.pidMatches
        let active = memory.gpuActiveGB
        // GPU cache can already be included in the OS reclaimable count. Even
        // active memory is an upper bound, never a promise it will be freed.
        let release = fresh && !snapshot.warmModels.isEmpty && active.isFinite && active > 0 ? active : 0
        includesUnload = release > 0
        let headroom = memory.loadHeadroomGB ?? 0
        loadHeadroomGB = headroom.isFinite && headroom > 0 ? headroom : 0
        guard physicalGB.isFinite, physicalGB > 0, let reclaimableGB,
              reclaimableGB.isFinite, reclaimableGB >= 0 else {
            availableGB = nil
            return
        }
        var limit = min(physicalGB, reclaimableGB + release)
        if let metalLimitGB, metalLimitGB.isFinite, metalLimitGB > 0 { limit = min(limit, metalLimitGB) }
        var reserve = max(0, report?.reserveGb ?? 0)
        if let cap = memory.capFraction ?? report?.capFraction, cap > 0, cap <= 1 {
            reserve = max(reserve, physicalGB * (1 - cap))
        }
        availableGB = max(0, limit - reserve)
    }

    func estimate(_ entries: [ModelCatalogEntry]) -> ModelSwitchEstimate {
        var total = 0.0
        for entry in entries {
            let footprint = entry.estimatedMemoryGB ?? 0
            let bytes = max(entry.localSizeBytes ?? 0, entry.totalSizeBytes ?? 0)
            let weights = Double(bytes) / 1_073_741_824
            // Catalog estimates may include runtime overhead. Never count
            // that overhead twice, or confuse the Mac's minimum RAM with weights.
            guard footprint.isFinite, footprint > 0 || weights > 0 else {
                return ModelSwitchEstimate(neededGB: nil, availableGB: availableGB, includesUnload: includesUnload)
            }
            total += max(footprint, weights + loadHeadroomGB)
        }
        return ModelSwitchEstimate(neededGB: total.isFinite && total > 0 ? total : nil,
                                   availableGB: availableGB, includesUnload: includesUnload)
    }

    @MainActor private static let device = MTLCreateSystemDefaultDevice()

    @MainActor static func sample(_ model: AppModel) -> Self {
        let recent = model.provider.lastSuccessfulRead.map {
            (0...(2 * model.provider.pollInterval)).contains(Date().timeIntervalSince($0))
        } ?? false
        let limit = model.isDemo ? nil : device.map { Double($0.recommendedMaxWorkingSetSize) / 1_073_741_824 }
        return Self(physicalGB: model.earnings.machine.memoryGB,
                    reclaimableGB: model.isDemo ? nil : MemoryInfo.roughlyAvailableGB(),
                    metalLimitGB: limit, snapshot: model.snapshot,
                    current: recent && model.provider.reachability == .ok, report: model.maintenance.capacity)
    }
}

extension AppModel {
    func modelSwitchEstimate(for entry: ModelCatalogEntry, keepingPrimary: Bool) -> String {
        let budget = ModelMemoryBudget.sample(self)
        if keepingPrimary {
            guard let primary = models.primary, primary.id != entry.id else {
                return "Combined memory estimate unavailable."
            }
            return budget.estimate([primary, entry]).summary
        }
        return budget.estimate([entry]).summary
    }
}
