import Foundation

enum DetailsSection: String, CaseIterable, Identifiable, Hashable {
    case overview, models, schedule, earnings, estimator, trust, maintenance, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .models: return "Models"
        case .schedule: return "Schedule"
        case .earnings: return "Earnings"
        case .estimator: return "Estimator"
        case .trust: return "Trust"
        case .maintenance: return "Maintenance"
        case .settings: return "Settings"
        }
    }

    /// Glance-sized pages that open inside the popover. The rest are long-running or need room
    /// (setup and account linking, diagnostics, settings with a folder picker), so they use the window.
    var isInline: Bool { [.overview, .earnings, .estimator, .trust, .models].contains(self) }
    static let inlineSections: [DetailsSection] = [.overview, .earnings, .estimator, .trust, .models]

    var symbol: String {
        switch self {
        case .overview: return "rectangle.grid.2x2"
        case .models: return "square.stack.3d.up"
        case .schedule: return "calendar.badge.clock"
        case .earnings: return "dollarsign.circle"
        case .estimator: return "chart.line.uptrend.xyaxis"
        case .trust: return "checkmark.shield"
        case .maintenance: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        }
    }
}

/// A place inside a Details page that a link elsewhere can jump to (the page scrolls there when it opens).
enum DetailsAnchor: String {
    case memoryUsage = "memory-usage"

    var section: DetailsSection {
        switch self { case .memoryUsage: return .maintenance }
    }
}
