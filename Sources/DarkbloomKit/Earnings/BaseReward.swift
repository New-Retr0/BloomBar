import Foundation

/// Darkbloom's **base reward**: a payment for having a model loaded and staying connected, added on top of what
/// requests pay. It is separate from token earnings, so the public `model_earnings` feed does not include it — and for
/// a Mac that wins few requests it is most of the income (a 64 GB Mac measured $0.002083 per 5-minute period, about
/// $18 a month, and little else).
///
/// **Where the numbers come from.** Darkbloom's open-source coordinator, `coordinator/payments/baserewards` at commit
/// `080d7e6` of `Layr-Labs/d-inference` (published October 2026): `floor.go` for the tiers and the availability ramp,
/// `engine.go` for the eligibility gates, `alloc.go` for how the shared pool is rationed. The vendor says the current
/// allocator has since moved to a private repository, so the *live* policy may differ; nothing here is a promise.
public enum BaseReward {
    public struct Tier: Equatable, Sendable {
        public let minGB: Int
        public let monthlyUSD: Double
    }

    /// Largest tier a Mac's memory meets is the one it is paid; under 24 GB there is no base reward.
    public static let tiers: [Tier] = [
        Tier(minGB: 512, monthlyUSD: 40), Tier(minGB: 192, monthlyUSD: 30), Tier(minGB: 128, monthlyUSD: 26),
        Tier(minGB: 96, monthlyUSD: 22), Tier(minGB: 64, monthlyUSD: 18), Tier(minGB: 48, monthlyUSD: 16),
        Tier(minGB: 32, monthlyUSD: 12), Tier(minGB: 24, monthlyUSD: 10),
    ]

    /// The shared monthly pool the rewards are rationed from (about $9,000).
    public static let monthlyPoolUSD = 9_000.0

    public static let sourceNote = "From Darkbloom's open-source coordinator (October 2026). The live policy isn't published and may differ."

    /// The monthly amount for a Mac with `memoryGB` of unified memory (reported sizes like 63.9 round to the nominal tier).
    public static func monthlyUSD(memoryGB: Double) -> Double {
        let gb = Int(memoryGB.rounded())
        return tiers.first { gb >= $0.minGB }?.monthlyUSD ?? 0
    }

    public static func tier(memoryGB: Double) -> Tier? {
        let gb = Int(memoryGB.rounded())
        return tiers.first { gb >= $0.minGB }
    }

    /// Expected per day when the Mac is loaded and connected for `hoursPerDay`. Linear in hours: each qualifying period pays
    /// its slice. "Up to": pool rationing, missed periods (restarts, model switches, memory pressure) can only lower it.
    public static func perDayUSD(memoryGB: Double, hoursPerDay: Double) -> Double {
        monthlyUSD(memoryGB: memoryGB) / 30 * min(max(hoursPerDay, 0), 24) / 24
    }

    // MARK: Conditions the app can actually observe

    public enum Condition: Equatable, Sendable {
        case providerNotRunning
        case noModelLoaded
        case accountNotLinked
        case macOSTooOld(current: Int)
        case capacityCheckFailed
        case outsideSchedule
        case memoryBelowTiers(gb: Int)
    }

    /// Reasons this Mac is **not** earning the base reward right now, from facts the app can see. Memory pressure and
    /// the hardware-model catalogue are checked by Darkbloom's coordinator and can't be seen from here, so they aren't
    /// guessed at.
    public static func blockers(memoryGB: Double, providerRunning: Bool, modelLoaded: Bool, accountLinked: Bool,
                                macOSMajor: Int, capacityCheckFailed: Bool, outsideSchedule: Bool = false) -> [Condition] {
        var found: [Condition] = []
        if monthlyUSD(memoryGB: memoryGB) == 0 { found.append(.memoryBelowTiers(gb: Int(memoryGB.rounded()))) }
        if macOSMajor < 27 { found.append(.macOSTooOld(current: macOSMajor)) }
        if !accountLinked { found.append(.accountNotLinked) }
        if !providerRunning { found.append(.providerNotRunning) }
        else if outsideSchedule { found.append(.outsideSchedule) }
        else if !modelLoaded { found.append(.noModelLoaded) }
        if capacityCheckFailed { found.append(.capacityCheckFailed) }
        return found
    }

    public static func explain(_ condition: Condition) -> String {
        switch condition {
        case .providerNotRunning: return "The provider isn't running, so nothing is being earned."
        case .noModelLoaded: return "No model is loaded. The reward pays only while one is loaded, whether or not requests arrive."
        case .accountNotLinked: return "No Darkbloom account is linked, so there's nowhere to credit it."
        case .macOSTooOld(let current): return "The reward needs macOS 27 or later (App Attest); this Mac is on macOS \(current)."
        case .capacityCheckFailed: return "The capacity check failed, so the model may not load."
        case .outsideSchedule: return "It's between your scheduled windows, so the model is unloaded on purpose. The reward is earned only inside them."
        case .memoryBelowTiers(let gb): return "\(gb) GB is below the smallest reward tier (24 GB)."
        }
    }
}
