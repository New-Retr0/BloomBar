import Foundation

/// Measures a model download from the files on disk, because the provider's own progress line is not reliable
/// (a real download sat at "0%" in the UI while gigabytes arrived). Works for any Hugging Face-style cache.
public enum DownloadMonitor {
    /// The cache folder name for a model id: `org/name` becomes `models--org--name`.
    public static func cacheFolderName(_ modelID: String) -> String { "models--" + modelID.replacingOccurrences(of: "/", with: "--") }

    /// Bytes currently on disk for a model, counting in-flight `.part` / `.incomplete` files. The model can be
    /// cached under any of its names, so the largest match wins.
    public static func bytesOnDisk(names: [String], roots: [URL], fileManager fm: FileManager = .default) -> Int64 {
        var best: Int64 = 0
        // The two catalog alias fields often name the same repository.
        let folders = Set(names.map(cacheFolderName))
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        for root in Set(roots) {
            for folder in folders {
                let dir = root.appendingPathComponent(folder, isDirectory: true)
                guard fm.fileExists(atPath: dir.path),
                      let walker = fm.enumerator(at: dir, includingPropertiesForKeys: Array(keys), options: []) else { continue }
                var total: Int64 = 0
                for case let url as URL in walker {
                    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                    total += Int64(values.fileSize ?? 0)
                }
                best = max(best, total)
            }
        }
        return best
    }
}

/// Smooths download speed over a sliding window so the ETA doesn't jump around.
public struct DownloadRate: Sendable {
    private var samples: [(date: Date, bytes: Int64)] = []
    public let window: TimeInterval
    public init(window: TimeInterval = 30) { self.window = window }

    public mutating func add(bytes: Int64, at date: Date = Date()) {
        samples.append((date, bytes))
        let cutoff = date.addingTimeInterval(-window)
        while samples.count > 2, let first = samples.first, first.date < cutoff { samples.removeFirst() }
    }

    /// nil until there are two samples at least a couple of seconds apart, or when nothing is arriving.
    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let elapsed = last.date.timeIntervalSince(first.date)
        guard elapsed >= 2, last.bytes >= first.bytes else { return nil }
        let rate = Double(last.bytes - first.bytes) / elapsed
        return rate > 0 ? rate : nil
    }

    public func secondsRemaining(total: Int64) -> TimeInterval? {
        guard let rate = bytesPerSecond, let last = samples.last, total > last.bytes else { return nil }
        return Double(total - last.bytes) / rate
    }
}
