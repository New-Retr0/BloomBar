import Foundation

/// A day of the week as the provider's config names it (`mon` … `sun`). Monday is first, as in the vendor's own editor.
public enum ScheduleDay: Int, CaseIterable, Codable, Comparable, Sendable {
    case mon = 0, tue, wed, thu, fri, sat, sun

    public var tomlName: String { ["mon", "tue", "wed", "thu", "fri", "sat", "sun"][rawValue] }
    public var shortLabel: String { ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][rawValue] }
    public var initial: String { ["M", "T", "W", "T", "F", "S", "S"][rawValue] }

    public init?(tomlName: String) {
        guard let match = Self.allCases.first(where: { $0.tomlName == tomlName.lowercased() }) else { return nil }
        self = match
    }

    public static func < (a: ScheduleDay, b: ScheduleDay) -> Bool { a.rawValue < b.rawValue }

    /// The day `Calendar` calls `weekday` (1 = Sunday).
    static func from(weekday: Int) -> ScheduleDay { ScheduleDay(rawValue: (weekday + 5) % 7) ?? .mon }
}

/// One weekly availability window. `days` are the days the window **starts** on; when `end` is not after `start` the window
/// runs past midnight into the next day (Fri 22:00 → 07:00 ends Saturday morning). That is the vendor's rule.
public struct ScheduleWindow: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var days: Set<ScheduleDay>
    /// Minutes after midnight, 0…1439.
    public var startMinutes: Int
    public var endMinutes: Int

    public init(days: Set<ScheduleDay>, startMinutes: Int, endMinutes: Int, id: UUID = UUID()) {
        self.id = id
        self.days = days
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
    }

    private enum CodingKeys: String, CodingKey { case days, start, end }

    /// Decodes the controller's `{"days":["mon"…],"start":"22:00","end":"07:00"}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = try c.decode([String].self, forKey: .days)
        days = Set(names.compactMap(ScheduleDay.init(tomlName:)))
        guard let start = Self.minutes(from: try c.decode(String.self, forKey: .start)),
              let end = Self.minutes(from: try c.decode(String.self, forKey: .end)) else {
            throw DecodingError.dataCorruptedError(forKey: .start, in: c, debugDescription: "Not an HH:MM time")
        }
        startMinutes = start
        endMinutes = end
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(days.sorted().map(\.tomlName), forKey: .days)
        try c.encode(Self.text(minutes: startMinutes), forKey: .start)
        try c.encode(Self.text(minutes: endMinutes), forKey: .end)
    }

    /// "22:00" → 1320. Nil unless it is a real 24-hour time.
    public static func minutes(from text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count <= 2, parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    public static func text(minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }

    public var startText: String { Self.text(minutes: startMinutes) }
    public var endText: String { Self.text(minutes: endMinutes) }

    /// Runs into the next day.
    public var crossesMidnight: Bool { endMinutes <= startMinutes }
    /// Minutes the window stays open once it starts. A start equal to the end is a full 24 hours (the vendor's own all-day
    /// windows are written `00:00 → 00:00`).
    public var lengthMinutes: Int {
        startMinutes == endMinutes ? 1440 : (crossesMidnight ? endMinutes + 1440 - startMinutes : endMinutes - startMinutes)
    }
    public var isAllDay: Bool { startMinutes == endMinutes }
    public var isValid: Bool { !days.isEmpty }

    /// The argument the controller's `set-schedule --window` takes: `mon,tue@22:00-07:00`.
    public var controllerArgument: String { "\(days.sorted().map(\.tomlName).joined(separator: ","))@\(startText)-\(endText)" }
}

/// When this Mac serves, by week. Mirrors the provider's own `[schedule]` section, which the provider enforces: outside a
/// window it finishes accepted requests, disconnects and unloads its models, and loads again when the next window opens.
public struct AvailabilitySchedule: Codable, Equatable, Sendable {
    public static let maxWindows = 8
    public static let minutesPerWeek = 7 * 1440

    public var enabled: Bool
    public var windows: [ScheduleWindow]

    public init(enabled: Bool = false, windows: [ScheduleWindow] = []) {
        self.enabled = enabled
        self.windows = windows
    }

    public static let off = AvailabilitySchedule()

    /// Same on/off and the same windows in the same order, ignoring the windows' identities (those change on every read).
    public func isSame(as other: AvailabilitySchedule) -> Bool {
        enabled == other.enabled && windows.count == other.windows.count
            && zip(windows, other.windows).allSatisfy { $0.days == $1.days && $0.startMinutes == $1.startMinutes && $0.endMinutes == $1.endMinutes }
    }

    // MARK: Presets

    /// Every night, e.g. 22:00 → 07:00.
    public static func nightly(from start: Int = 22 * 60, to end: Int = 7 * 60) -> ScheduleWindow {
        ScheduleWindow(days: Set(ScheduleDay.allCases), startMinutes: start, endMinutes: end)
    }
    public static func weekdayNights(from start: Int = 22 * 60, to end: Int = 7 * 60) -> ScheduleWindow {
        ScheduleWindow(days: [.mon, .tue, .wed, .thu, .fri], startMinutes: start, endMinutes: end)
    }
    /// Saturday and Sunday, around the clock.
    public static func weekends() -> ScheduleWindow { ScheduleWindow(days: [.sat, .sun], startMinutes: 0, endMinutes: 0) }

    // MARK: Validity

    public enum Problem: Equatable, Sendable {
        case noWindows, tooMany, emptyDays(Int)
        public var message: String {
            switch self {
            case .noWindows: return "Add at least one window, or turn the schedule off."
            case .tooMany: return "The provider takes at most \(AvailabilitySchedule.maxWindows) windows."
            case .emptyDays(let i): return "Window \(i + 1) has no days selected."
            }
        }
    }

    /// Why this schedule can't be saved, if it can't. An off schedule is always fine.
    public var problems: [Problem] {
        guard enabled else { return [] }
        var found: [Problem] = []
        if windows.isEmpty { found.append(.noWindows) }
        if windows.count > Self.maxWindows { found.append(.tooMany) }
        for (i, w) in windows.enumerated() {
            if w.days.isEmpty { found.append(.emptyDays(i)) }
        }
        return found
    }
    public var isSavable: Bool { problems.isEmpty }

    // MARK: Time maths (Mac-local wall-clock time, as the provider uses)

    /// Weekly intervals in minutes since Monday 00:00, each `[start, start + length)`; a window past Sunday midnight wraps.
    private var intervals: [(start: Int, length: Int)] {
        windows.filter(\.isValid).flatMap { w in w.days.map { ((($0.rawValue * 1440) + w.startMinutes), w.lengthMinutes) } }
    }

    private static func minuteOfWeek(_ date: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        return ScheduleDay.from(weekday: c.weekday ?? 2).rawValue * 1440 + (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// True when `date` falls inside a window. Meaningless (always true) when the schedule is off: the provider serves whenever
    /// it runs.
    public func isOpen(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return true }
        return Self.contains(date, calendar: calendar, spans: intervals)
    }

    private static func contains(_ date: Date, calendar: Calendar, spans: [(start: Int, length: Int)]) -> Bool {
        let now = minuteOfWeek(date, calendar)
        return spans.contains { (now - $0.start + minutesPerWeek) % minutesPerWeek < $0.length }
    }

    /// The next time the provider goes from closed to open or open to closed, and which it is. Nil when the schedule is off or
    /// never changes (windows covering the whole week, or none).
    public func nextTransition(after date: Date, calendar: Calendar = .current) -> (opens: Bool, at: Date)? {
        guard enabled else { return nil }
        // All candidate checks share the same windows, including across daylight-saving changes.
        let spans = intervals
        guard !spans.isEmpty else { return nil }
        func open(_ instant: Date) -> Bool {
            Self.contains(instant, calendar: calendar, spans: spans)
        }
        let current = open(date)
        // Every boundary is a window start or end on some day; test each one's next occurrence and keep the earliest that flips the state.
        var candidates: Set<Int> = []
        for i in spans { candidates.insert(i.start); candidates.insert((i.start + i.length) % Self.minutesPerWeek) }
        var best: (opens: Bool, at: Date)?
        for minute in candidates {
            let day = ScheduleDay(rawValue: minute / 1440) ?? .mon
            var parts = DateComponents()
            parts.weekday = (day.rawValue + 1) % 7 + 1          // back to Calendar's 1 = Sunday
            parts.hour = minute % 1440 / 60
            parts.minute = minute % 60
            guard let when = calendar.nextDate(after: date, matching: parts, matchingPolicy: .nextTime) else { continue }
            if let best, when >= best.at { continue }
            let opens = open(when.addingTimeInterval(1))
            guard opens != current, opens != open(when.addingTimeInterval(-1)) else { continue }
            best = (opens, when)
        }
        return best
    }

    /// A window opened within the last `seconds` (open now, closed that long ago).
    public func openedWithin(_ seconds: TimeInterval, of date: Date, calendar: Calendar = .current) -> Bool {
        enabled && isOpen(at: date, calendar: calendar) && !isOpen(at: date.addingTimeInterval(-seconds), calendar: calendar)
    }

    /// Hours a week the provider is open (overlapping windows counted once).
    public var hoursPerWeek: Double {
        guard enabled else { return 7 * 24 }
        // Union whole ranges instead of rebuilding and scanning a 10,080-minute bitmap on each edit.
        var open = IndexSet()
        for i in intervals {
            let end = i.start + i.length
            open.insert(integersIn: i.start..<min(end, Self.minutesPerWeek))
            if end > Self.minutesPerWeek {
                open.insert(integersIn: 0..<(end - Self.minutesPerWeek))
            }
        }
        return Double(open.count) / 60
    }
    /// Average open hours per day, the figure the Estimator's hours slider takes.
    public var hoursPerDay: Double { hoursPerWeek / 7 }

    /// True when the windows cover every minute of the week: the provider never goes quiet.
    public var coversWholeWeek: Bool { enabled && hoursPerWeek >= 7 * 24 - 0.001 }
}

// MARK: - Plain-language descriptions

public enum ScheduleText {
    public static func days(_ days: Set<ScheduleDay>) -> String {
        let set = Set(days)
        if set.count == 7 { return "Every day" }
        if set == [.mon, .tue, .wed, .thu, .fri] { return "Weekdays" }
        if set == [.sat, .sun] { return "Weekends" }
        let sorted = set.sorted()
        // A run of three or more consecutive days reads better as a range.
        if sorted.count >= 3, sorted.last!.rawValue - sorted.first!.rawValue == sorted.count - 1 {
            return "\(sorted.first!.shortLabel)–\(sorted.last!.shortLabel)"
        }
        return sorted.map(\.shortLabel).joined(separator: ", ")
    }

    /// "10 PM", "7:30 AM".
    public static func clock(_ minutes: Int, calendar: Calendar = .current) -> String {
        var parts = DateComponents(); parts.hour = minutes / 60 % 24; parts.minute = minutes % 60
        let date = calendar.date(from: parts) ?? Date()
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate(minutes % 60 == 0 ? "j" : "jmm")
        return formatter.string(from: date)
    }

    /// A moment in plain words relative to now: "today at 10 PM", "tomorrow at 7 AM", "Wed at 10 PM".
    public static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        let time = clock(minutes, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(time)" }
        let day = ScheduleDay.from(weekday: calendar.component(.weekday, from: date))
        return "\(day.shortLabel) at \(time)"
    }

    public static func summary(of window: ScheduleWindow) -> String {
        if window.isAllDay { return "\(days(window.days)), all day" }
        return "\(days(window.days)), \(clock(window.startMinutes)) to \(clock(window.endMinutes))\(window.crossesMidnight ? " next day" : "")"
    }
}
