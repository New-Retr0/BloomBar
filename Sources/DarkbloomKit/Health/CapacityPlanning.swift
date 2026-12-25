import Foundation
import Darwin

/// The provider's one-line capacity verdict, e.g.
/// `mlx-community/whisper-large-v3-turbo needs ~8.3 GB; 19.6 GB usable now.`
public struct CapacityLine: Equatable, Sendable {
    public var modelID: String
    public var neededGB: Double?
    public var usableGB: Double?
    /// "(5.5 GB short for preload)" when the provider says so; otherwise derived from needed − usable.
    public var shortfallGB: Double?

    /// Handles both phrasings the provider uses:
    /// `X needs ~8.3 GB; 19.6 GB usable now.` and
    /// `X needs ~26.6 GB but only 21.1 GB is usable now (5.5 GB short for preload).`
    public static func parse(_ text: String?) -> CapacityLine? {
        guard let text,
              let regex = try? NSRegularExpression(pattern: #"^\s*(\S+)\s+needs\s+~?([0-9.]+)\s*GB(?:(?:[;,]\s*|\s+but\s+only\s+)([0-9.]+)\s*GB)?"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let id = Range(match.range(at: 1), in: text) else { return nil }
        func number(_ group: Int) -> Double? {
            Range(match.range(at: group), in: text).flatMap { Double(text[$0]) }
        }
        let needed = number(2), usable = number(3)
        var shortfall: Double?
        if let short = try? NSRegularExpression(pattern: #"\(([0-9.]+)\s*GB\s+short"#),
           let m = short.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(m.range(at: 1), in: text) { shortfall = Double(text[r]) }
        if shortfall == nil, let needed, let usable, needed > usable { shortfall = needed - usable }
        return CapacityLine(modelID: String(text[id]), neededGB: needed, usableGB: usable, shortfallGB: shortfall)
    }
}

/// What a capacity check actually *means for the model the owner will serve*.
///
/// The provider's diagnostic tests whichever local model it finds when the configured one isn't on
/// disk — on a real Mac it tested a speech-recognition model and reported "fits". That result says
/// nothing about the owner's model, so it is never presented (or counted) as a pass.
public enum CapacityOutcome: Equatable, Sendable {
    case notRun
    /// The provider's check needs the model on disk; running it now would test something else.
    case needsModelDownloaded(modelName: String)
    case passed(CapacityReport)
    case failed(CapacityReport)
    /// The check ran but gave no verdict: the provider doesn't judge a cold load while a model is already resident. Not a failure.
    case notJudged(CapacityReport)
    /// The provider checked a different model than the one that matters. Not a result.
    case aboutAnotherModel(checked: String, expected: String)

    public var isPass: Bool { if case .passed = self { return true } else { return false } }
}

public enum CapacityPlanner {
    public static func outcome(report: CapacityReport?, target: ModelCatalogEntry?, targetIsLocal: Bool) -> CapacityOutcome {
        guard let target else { return report.map(verdict) ?? .notRun }
        // Without the model on disk the provider can only have tested something else.
        guard targetIsLocal else { return .needsModelDownloaded(modelName: target.displayName) }
        guard let report else { return .notRun }
        if let line = CapacityLine.parse(report.capacityLine), !target.matches(localID: line.modelID) {
            return .aboutAnotherModel(checked: line.modelID, expected: target.displayName)
        }
        return verdict(report)
    }

    /// Only an explicit "no" is a failure; anything the provider didn't judge stays unjudged.
    private static func verdict(_ report: CapacityReport) -> CapacityOutcome {
        switch report.diagnostic?.admission {
        case "pass", "fits": return .passed(report)
        case "fail", "error": return .failed(report)
        default: return .notJudged(report)
        }
    }

    /// Catalog models that meet the vendor's published minimum RAM for a Mac with `physicalGB`, and those
    /// that need more than this Mac has. The vendor minimum is a hard floor, so nothing below it is offered.
    public static func runnable(catalog: [ModelCatalogEntry], physicalGB: Double) -> (runnable: [ModelCatalogEntry], needsMoreRAM: [ModelCatalogEntry]) {
        var runnable: [ModelCatalogEntry] = [], tooBig: [ModelCatalogEntry] = []
        for entry in catalog {
            let floor = entry.minRAMGB ?? (entry.estimatedMemoryGB.map { $0 * 2 })   // no published minimum: be conservative
            if let floor, floor > physicalGB + 0.5 { tooBig.append(entry) } else { runnable.append(entry) }
        }
        let byNeed: (ModelCatalogEntry, ModelCatalogEntry) -> Bool = { ($0.estimatedMemoryGB ?? 0) < ($1.estimatedMemoryGB ?? 0) }
        return (runnable.sorted(by: byNeed), tooBig.sorted(by: byNeed))
    }
}

public enum MemoryInfo {
    // Mach free_count includes speculative pages, which also appear in the file cache.
    public static func availablePages(free: UInt64, inactive: UInt64, speculative: UInt64,
                                      external: UInt64, purgeable: UInt64) -> UInt64 {
        max(free + inactive, free - min(free, speculative) + external + purgeable)
    }
    public static func roughlyAvailableGB() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = availablePages(free: UInt64(stats.free_count), inactive: UInt64(stats.inactive_count),
                                   speculative: UInt64(stats.speculative_count), external: UInt64(stats.external_page_count),
                                   purgeable: UInt64(stats.purgeable_count))
        return Double(pages * UInt64(vm_kernel_page_size)) / 1_073_741_824
    }
}
