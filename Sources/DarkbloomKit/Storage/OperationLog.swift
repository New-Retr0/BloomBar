import Foundation

/// One line per app action and how it ended, so a reported error can be looked up instead of guessed at. Holds the action, the
/// outcome and the message shown; never prompts or responses, and nothing at all from account linking (its output carries the
/// one-time sign-in code).
public final class OperationLog: @unchecked Sendable {
    public static let maxBytes = 256 * 1024
    public let url: URL
    private let lock = NSLock()

    public init(directory: URL) { url = directory.appendingPathComponent("operations.log") }

    public func record(_ kind: OperationProgress.Kind, outcome: String, message: String? = nil, at date: Date = Date()) {
        var line = "\(ISO8601DateFormatter().string(from: date))\t\(kind.rawValue)\t\(outcome)"
        if kind != .linkAccount, let message, !message.isEmpty {
            line += "\t" + String(message.split(whereSeparator: \.isNewline).joined(separator: " | ").prefix(2000))
        }
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var existing = (try? Data(contentsOf: url)) ?? Data()
        if existing.count > Self.maxBytes {
            let tail = existing.suffix(Self.maxBytes / 2)
            existing = Data(tail.drop { $0 != 0x0A }.dropFirst())          // keep whole lines
        }
        existing.append(contentsOf: Data((line + "\n").utf8))
        try? existing.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
