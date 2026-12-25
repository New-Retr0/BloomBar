import Foundation

/// What machines of one chip earn **from requests** on one model: a typical figure, an upper figure, and how many days
/// of saved data the typical figure rests on.
///
/// - *Typical* is the **median** of the chip's machines that list the model (the public feed's per-machine-day median).
///   It is deliberately the headline: requests go to whichever Mac is estimated to answer fastest, so earnings are very
///   uneven (M5 Ultra and Max machines took ~97% of Gemma's money in one 24-hour window), and a median describes the
///   machine in the middle, not the few that do well.
/// - *Upper* is the chip's total on the model divided by the machines that have it loaded right now. It can run many
///   times the median, and swings a lot from one fetch to the next, so it is shown as a ceiling, never as the estimate.
/// - With three or more saved days, *typical* becomes the average of those days' medians, because any single day can be
///   unusual (the same cell has read $0.06 and $0.16 on different days).
public struct UsageEstimate: Equatable, Sendable {
    public var typicalPerDay: Double
    public var upperPerDay: Double?
    /// Days the typical figure rests on: 1 means today's feed only.
    public var daysObserved: Int
    /// Lowest and highest daily median among the saved days (nil with fewer than three).
    public var lowPerDay: Double?
    public var highPerDay: Double?

    public init(typicalPerDay: Double, upperPerDay: Double? = nil, daysObserved: Int = 1, lowPerDay: Double? = nil, highPerDay: Double? = nil) {
        self.typicalPerDay = typicalPerDay
        self.upperPerDay = upperPerDay.map { max($0, typicalPerDay) }
        self.daysObserved = daysObserved
        self.lowPerDay = lowPerDay; self.highPerDay = highPerDay
    }

    public static let minimumDaysForAverage = 3

    /// `savedMedians` are this chip's daily medians for the model from recent saved days (oldest first); today's cell
    /// is included by the caller or not — it only needs to be representative.
    public static func make(cell: PeerCell?, savedMedians: [Double]) -> UsageEstimate? {
        guard let cell else { return nil }
        let recent = Array(savedMedians.suffix(7))
        if recent.count >= minimumDaysForAverage {
            let average = recent.reduce(0, +) / Double(recent.count)
            return UsageEstimate(typicalPerDay: average, upperPerDay: cell.perRunningMachineUSDPerDay, daysObserved: recent.count,
                                 lowPerDay: recent.min(), highPerDay: recent.max())
        }
        return UsageEstimate(typicalPerDay: cell.medianUSDPerDay, upperPerDay: cell.perRunningMachineUSDPerDay)
    }
}

/// Base reward + request earnings, at the hours the owner would run, as per-day / month / year figures with a floor and a
/// ceiling. Revenue only — no power or wear.
public struct RevenueEstimate: Equatable, Sendable {
    public var hoursPerDay: Double
    /// Monthly base reward at these hours ("up to": rationing and missed periods can only lower it).
    public var baseMonthlyUSD: Double
    public var usage: UsageEstimate?

    public init(baseMonthlyUSD fullBase: Double, usage: UsageEstimate?, hoursPerDay: Double) {
        let hours = min(max(hoursPerDay, 0), 24)
        self.hoursPerDay = hours
        self.baseMonthlyUSD = fullBase * hours / 24
        self.usage = usage
    }

    /// Usage scales roughly with hours online: demand is steady around the clock (about 0.83–1.10 of average across the
    /// day, measured on the public series), so an hour is worth about the same whenever it falls.
    private func usageMonthly(_ perDay: Double?) -> Double? { perDay.map { $0 * 30 * hoursPerDay / 24 } }

    public var usageTypicalMonthlyUSD: Double? { usageMonthly(usage?.typicalPerDay) }
    public var usageUpperMonthlyUSD: Double? { usageMonthly(usage?.upperPerDay) }

    /// Base alone: what is plausible even if no request ever arrives.
    public var floorMonthlyUSD: Double { baseMonthlyUSD }
    public var typicalMonthlyUSD: Double { baseMonthlyUSD + (usageTypicalMonthlyUSD ?? 0) }
    public var upperMonthlyUSD: Double { baseMonthlyUSD + (usageUpperMonthlyUSD ?? usageTypicalMonthlyUSD ?? 0) }

    public var typicalPerDayUSD: Double { typicalMonthlyUSD / 30 }
    public var typicalPerWeekUSD: Double { typicalPerDayUSD * 7 }
    public var typicalPerYearUSD: Double { typicalPerDayUSD * 365 }

    /// Share of the typical figure that is the base reward (the part that does not depend on winning requests).
    public var baseShareOfTypical: Double { typicalMonthlyUSD > 0 ? baseMonthlyUSD / typicalMonthlyUSD : 0 }
}
