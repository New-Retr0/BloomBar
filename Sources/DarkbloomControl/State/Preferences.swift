import Foundation
import Combine

/// User-facing settings, persisted in UserDefaults. Nothing here is sensitive.
@MainActor
final class Preferences: ObservableObject {
    enum MenuBarDisplay: String, CaseIterable, Identifiable {
        case iconOnly, iconAndEstimate, iconAndWallet, iconAndGPU
        var id: String { rawValue }
        var label: String {
            switch self {
            case .iconOnly: "Icon only"
            case .iconAndEstimate: "Icon and 24h estimate"
            case .iconAndWallet: "Icon and wallet balance"
            case .iconAndGPU: "Icon and GPU utilization"
            }
        }

        var description: String {
            switch self {
            case .iconOnly: "Show provider status on the icon."
            case .iconAndEstimate: "Last 24h of requests. Base excluded."
            case .iconAndWallet: "Show your balance. Connect in Earnings."
            case .iconAndGPU: "GPU use across all apps on this Mac."
            }
        }
    }

    enum MenuCard: String, CaseIterable, Identifiable {
        case automatic, estimate, tokens
        var id: String { rawValue }
        var label: String {
            switch self {
            case .automatic: "Automatic"
            case .estimate: "Request estimate"
            case .tokens: "Tokens"
            }
        }

        var description: String {
            switch self {
            case .automatic: "Show 24h tokens when rates are missing."
            case .estimate: "24h usage at public rates. Base excluded."
            case .tokens: "Output tokens generated in the last 24h."
            }
        }

        func showsTokens(usd: Double?) -> Bool {
            self == .tokens || (self == .automatic && usd == nil)
        }
    }

    @Published var menuCard: MenuCard { didSet { defaults.set(menuCard.rawValue, forKey: "menuCard") } }
    @Published var holidayAnimations: Bool { didSet { defaults.set(holidayAnimations, forKey: "christmasSnow") } }
    private let defaults: UserDefaults

    /// The first visible surface claims the burst for both windows and future launches.
    func claimNewYearBurst(day: Int) -> Bool {
        let key = "lastNewYearBurst"
        guard defaults.integer(forKey: key) != day else { return false }
        defaults.set(day, forKey: key)
        return true
    }

    @Published var menuBarDisplay: MenuBarDisplay { didSet { defaults.set(menuBarDisplay.rawValue, forKey: "menuBarDisplay") } }
    /// The glyph shown in the menu bar. Defaults to the Bloom; Darkbloom's own mark is optional.
    @Published var menuBarIcon: Brand.MarkStyle { didSet { defaults.set(menuBarIcon.rawValue, forKey: "menuBarIcon") } }
    @Published var notificationsEnabled: Bool { didSet { defaults.set(notificationsEnabled, forKey: "notificationsEnabled") } }
    @Published var refreshPricingOnOpen: Bool { didSet { defaults.set(refreshPricingOnOpen, forKey: "refreshPricingOnOpen") } }
    /// Keep daily totals (hours online, estimated revenue) for 90 days so trends can be shown. Off = nothing
    /// beyond the 24-hour window is written to disk.
    @Published var keepDailyTotals: Bool { didSet { defaults.set(keepDailyTotals, forKey: "keepDailyTotals") } }
    /// Fetch model files from Darkbloom's CDN over several connections before the provider verifies them. Off = the
    /// provider's own downloader only (much slower on some networks, but one fewer moving part).
    @Published var fastDownloads: Bool { didSet { defaults.set(fastDownloads, forKey: "fastDownloads") } }

    /// While a scheduled window is open, stop this Mac from idle-sleeping (the provider is useless asleep). Off = leave sleep alone.
    @Published var keepAwakeInWindows: Bool { didSet { defaults.set(keepAwakeInWindows, forKey: "keepAwakeInWindows") } }

    /// Open BloomBar when you log in, so the menu-bar icon is back after a restart. Re-applied on every launch (see LoginItem).
    /// This is separate from the provider: the provider is never started at login by BloomBar.
    @Published var openAtLogin: Bool { didSet { defaults.set(openAtLogin, forKey: "openAtLogin") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        holidayAnimations = defaults.bool(forKey: "christmasSnow")
        openAtLogin = defaults.object(forKey: "openAtLogin") as? Bool ?? true
        menuCard = MenuCard(rawValue: defaults.string(forKey: "menuCard") ?? "") ?? .automatic
        menuBarDisplay = MenuBarDisplay(rawValue: defaults.string(forKey: "menuBarDisplay") ?? "") ?? .iconOnly
        let stored = Brand.MarkStyle(rawValue: defaults.string(forKey: "menuBarIcon") ?? "") ?? .bloom
        menuBarIcon = stored.isAvailable ? stored : .bloom
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        refreshPricingOnOpen = defaults.object(forKey: "refreshPricingOnOpen") as? Bool ?? true
        keepDailyTotals = defaults.object(forKey: "keepDailyTotals") as? Bool ?? true
        fastDownloads = defaults.object(forKey: "fastDownloads") as? Bool ?? true
        keepAwakeInWindows = defaults.object(forKey: "keepAwakeInWindows") as? Bool ?? true
    }
}
