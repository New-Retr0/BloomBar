import Foundation

enum HolidayEffect: Hashable {
    case halloween, snow, newYear(day: Int)

    static func current(at date: Date = Date(), timeZone: TimeZone = .current) -> Self? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        switch month {
        case 10: return .halloween
        case 12: return .snow
        case 1 where day <= 3: return .newYear(day: year * 10000 + 100 + day)
        default: return nil
        }
    }

    func instances(width: CGFloat, height: CGFloat, showSidebarArt: Bool = true) -> Int {
        switch self {
        case .snow: return min(800, max(18, Int(width * height / 2200)))
        case .halloween: return width < 500 ? 2 : (showSidebarArt ? 6 : 1)
        case .newYear: return 56
        }
    }
}
