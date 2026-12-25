import Foundation

/// Owner-only operational history in the app's support directory.
///
/// Loads the 24-hour JSONL once, then keeps samples in memory and appends one
/// line per poll. Old lines are dropped by a compaction at launch and hourly —
/// never by re-reading the file on every write. Contains counters, model IDs,
/// memory figures and errors; never prompts, responses or credentials.
public final class MetricsStore: @unchecked Sendable {
    public static let retention: TimeInterval = 24 * 3600

    public let directory: URL
    private let queue = DispatchQueue(label: "dev.darkbloom.control.metrics")
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var cache: [PerformanceSample] = []
    private var lastCompaction = Date()
    private let fm = FileManager.default

    public init(directory: URL) {
        self.directory = directory
        encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        queue.sync {
            ensureDirectory()
            cache = loadFromDisk()
            compact()
        }
    }

    public var metricsURL: URL { directory.appendingPathComponent("metrics.jsonl") }

    /// Samples from the last `seconds` (default 24h), oldest first.
    public func samples(within seconds: TimeInterval = MetricsStore.retention) -> [PerformanceSample] {
        queue.sync {
            let cutoff = Date().addingTimeInterval(-seconds)
            return cache.filter { $0.timestamp >= cutoff }
        }
    }

    /// The same serial queue orders samples, compaction, reads and deletes.
    /// Live polls can enqueue disk work without blocking the main actor.
    public func enqueue(_ sample: PerformanceSample) {
        queue.async { [self] in appendOnQueue(sample) }
    }

    public func flush() { queue.sync {} }

    public func append(_ sample: PerformanceSample) {
        queue.sync { appendOnQueue(sample) }
    }

    private func appendOnQueue(_ sample: PerformanceSample) {
        cache.append(sample)
        guard let data = try? encoder.encode(sample) else { return }
        var line = data; line.append(0x0A)
        ensureDirectory()
        if !fm.fileExists(atPath: metricsURL.path) {
            fm.createFile(atPath: metricsURL.path, contents: line, attributes: [.posixPermissions: 0o600])
        } else if let handle = try? FileHandle(forWritingTo: metricsURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        }
        if Date().timeIntervalSince(lastCompaction) > 3600 { compact() }
    }

    // MARK: Small JSON documents (catalog cache, pricing, tuning profiles…)

    public func write<T: Encodable>(_ value: T, named name: String) {
        queue.async { [self] in
            ensureDirectory()
            guard let data = try? encoder.encode(value) else { return }
            let url = directory.appendingPathComponent(name)
            let temp = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
            guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            if fm.fileExists(atPath: url.path) { _ = try? fm.replaceItemAt(url, withItemAt: temp) }
            else { try? fm.moveItem(at: temp, to: url) }
            try? fm.removeItem(at: temp)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    public func delete(named name: String) {
        queue.sync { try? fm.removeItem(at: directory.appendingPathComponent(name)) }
    }

    public func read<T: Decodable>(_ type: T.Type, named name: String) -> T? {
        queue.sync {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
            return try? decoder.decode(type, from: data)
        }
    }

    // MARK: Internals

    private func ensureDirectory() {
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func loadFromDisk() -> [PerformanceSample] {
        guard let data = try? Data(contentsOf: metricsURL) else { return [] }
        let cutoff = Date().addingTimeInterval(-Self.retention)
        return data.split(separator: 0x0A).compactMap { line in
            guard let sample = try? decoder.decode(PerformanceSample.self, from: Data(line)),
                  sample.timestamp >= cutoff else { return nil }
            return sample
        }
    }

    /// Rewrites the file from memory when expired samples exist.
    private func compact() {
        lastCompaction = Date()
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let before = cache.count
        cache.removeAll { $0.timestamp < cutoff }
        guard fm.fileExists(atPath: metricsURL.path) else { return }
        let onDisk = (try? Data(contentsOf: metricsURL))?.split(separator: 0x0A).count ?? 0
        guard cache.count < onDisk || cache.count != before else { return }
        var out = Data()
        for sample in cache { if let data = try? encoder.encode(sample) { out.append(data); out.append(0x0A) } }
        try? out.write(to: metricsURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metricsURL.path)
    }
}
