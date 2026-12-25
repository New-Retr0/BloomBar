import Foundation

/// Display formatting in one place. Unknown values are always "—", never a guess.
enum Fmt {
    static let dash = "—"

    /// Round only for display. Wallet values arrive as integer millionths of a dollar.
    static func cents(_ dollars: Decimal) -> String {
        dollars.formatted(.currency(code: "USD").precision(.fractionLength(2))
            .rounded(rule: .toNearestOrAwayFromZero).locale(Locale(identifier: "en_US")))
    }

    static func usd(_ value: Double?) -> String {
        guard let value, value.isFinite, let decimal = Decimal(string: String(value)) else { return dash }
        return cents(decimal)
    }

    /// Keep tiny estimates and fractional token prices visible in native tooltips.
    static func fullUSD(_ value: Double?) -> String {
        guard let value, value.isFinite, let decimal = Decimal(string: String(value)) else { return dash }
        return decimal.formatted(.currency(code: "USD").precision(.fractionLength(2...18))
            .locale(Locale(identifier: "en_US")))
    }

    static func count(_ value: Int?) -> String {
        guard let value else { return dash }
        return value.formatted(.number.grouping(.automatic))
    }

    static func tokens(_ value: Int?) -> String {
        guard let value else { return dash }
        switch value {
        case 1_000_000...: return String(format: "%.1fM", Double(value) / 1_000_000)
        case 10_000...: return String(format: "%.0fK", Double(value) / 1_000)
        case 1_000...: return String(format: "%.1fK", Double(value) / 1_000)
        default: return String(value)
        }
    }

    static func gb(_ value: Double?) -> String {
        guard let value, value > 0 else { return dash }
        return String(format: "%.1f GB", value)
    }

    static func bytes(_ value: Int64?) -> String {
        guard let value else { return dash }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    /// "about 7 h", "about 40 min", "under a minute" — an ETA that doesn't pretend to be precise.
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "under a minute" }
        if seconds < 90 * 60 { return "about \(Int((seconds / 60).rounded())) min" }
        let hours = seconds / 3600
        return hours < 10 ? String(format: "about %.1f h", hours) : "about \(Int(hours.rounded())) h"
    }

    /// "223 MB of 18.0 GB · 0.7 MB/s · about 7 h left", built from bytes actually on disk.
    static func downloadStatus(bytes: Int64, total: Int64, rate: DownloadRate) -> String {
        var parts = [total > 0 ? "\(Fmt.bytes(bytes)) of \(Fmt.bytes(total))" : "\(Fmt.bytes(bytes)) downloaded"]
        if let speed = rate.bytesPerSecond { parts.append("\(Fmt.bytes(Int64(speed)))/s") }
        if total > 0, let eta = rate.secondsRemaining(total: total) { parts.append("\(duration(eta)) left") }
        else if rate.bytesPerSecond == nil, bytes > 0 { parts.append("measuring speed…") }
        return parts.joined(separator: " · ")
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return dash }
        return String(format: "%.0f%%", value)
    }

    static func rate(_ tokensPerSecond: Double?) -> String {
        guard let tokensPerSecond else { return dash }
        return String(format: "%.0f tok/s", tokensPerSecond)
    }

    static func uptime(_ seconds: Int) -> String {
        guard seconds > 0 else { return dash }
        let h = seconds / 3600, m = (seconds % 3600) / 60
        if h >= 24 { return "\(h / 24)d \(h % 24)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(max(1, m))m"
    }

    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return dash }
        let s = Int(now.timeIntervalSince(date))
        if s < 10 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }

    static func model(_ id: String?) -> String {
        guard let id else { return dash }
        return ModelNames.label(id) ?? ModelKeyName.name(id)
    }
}

import DarkbloomKit

enum ModelKeyName {
    static func name(_ id: String) -> String {
        ModelKey.key(forModelID: id)?.displayName ?? ModelCatalogEntry.friendlyName(for: id)
    }
}

/// Unique catalog labels, published by the models store whenever the catalog changes, so every list in
/// the app names a model the same way (and two models never read identically).
enum ModelNames {
    private static let lock = NSLock()
    private static var labels: [String: String] = [:]
    static func update(_ new: [String: String]) { lock.withLock { labels = new } }
    static func label(_ id: String) -> String? { lock.withLock { labels[id] } }
}
