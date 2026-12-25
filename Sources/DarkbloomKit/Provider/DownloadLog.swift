import Foundation

/// A per-download log file (`~/Library/Logs/Darkbloom/download-<time>-<model>.log`, owner-only).
///
/// The provider prints its progress to a pipe and keeps nothing, so a download that dies — as one did at a hard
/// 30-minute cap — left no trace of why. This keeps the app's own events (manifest check, resumes, retries, hash
/// results) and the provider's progress lines. Nothing sensitive goes in: URLs are public CDN paths, and the
/// provider's progress lines carry no credentials.
public final class DownloadLog: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()
    private let handle: FileHandle?

    public init(directory: URL, modelID: String, keep: Int = 8, now: Date = Date()) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter.logStamp.string(from: now)
        let safeModel = String(modelID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" })
        url = directory.appendingPathComponent("download-\(stamp)-\(safeModel).log")
        fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
        Self.prune(directory: directory, keep: keep)
    }

    deinit { try? handle?.close() }

    public func write(_ message: String) {
        guard let handle else { return }
        lock.withLock {
            let line = "[\(formatter.string(from: Date()))] \(message)\n"
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    /// Keeps the newest `keep` download logs.
    static func prune(directory: URL, keep: Int) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let logs = names.filter { $0.hasPrefix("download-") && $0.hasSuffix(".log") }.sorted()   // timestamped: name order = age
        for name in logs.dropLast(keep) { try? fm.removeItem(at: directory.appendingPathComponent(name)) }
    }
}

private extension DateFormatter {
    static let logStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}
