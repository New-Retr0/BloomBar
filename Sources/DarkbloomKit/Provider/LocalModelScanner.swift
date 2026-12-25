import Foundation

/// Finds runnable model snapshots in Hugging Face cache folders.
///
/// Only first-level `models--*` directories are enumerated (so new catalog
/// models appear without code changes), and a model counts only once a snapshot
/// holds real `.safetensors` weights — cache metadata alone is not runnable.
///
/// The provider finishes a download into a *hidden* `snapshots/.revision-<hash>` folder (verified against provider
/// 0.10.17), so hidden folders count; only its in-progress `.local-staging-*` folder and `.part` / `.incomplete`
/// files are ignored.
public struct LocalModelScanner: Sendable {
    public let roots: [URL]
    public init(roots: [URL]) { self.roots = roots }

    public func scan(now: Date = Date()) -> [LocalModelMeasurement] {
        let fm = FileManager.default
        var found: [String: LocalModelMeasurement] = [:]
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for name in names.sorted() where name.hasPrefix("models--") {
                let id = Self.modelID(fromCacheName: name)
                guard found[id] == nil else { continue }            // first root wins
                let directory = root.appendingPathComponent(name).resolvingSymlinksInPath()
                guard let measurement = measure(directory, id: id, now: now, fm: fm) else { continue }
                found[id] = measurement
            }
        }
        return found.values.sorted { $0.id < $1.id }
    }

    private func measure(_ directory: URL, id: String, now: Date, fm: FileManager) -> LocalModelMeasurement? {
        let snapshots = directory.appendingPathComponent("snapshots", isDirectory: true)
        let hasWeights = fm.enumerator(at: snapshots, includingPropertiesForKeys: nil, options: [])?
            .contains { url in
                guard let url = url as? URL else { return false }
                return Self.isFinished(url) && url.pathExtension.lowercased() == "safetensors"
            } ?? false
        guard hasWeights else { return nil }

        var bytes: Int64 = 0
        var files = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: keys, options: []) {
            for case let url as URL in enumerator {
                guard Self.isFinished(url), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                files += 1
                bytes += Int64(values.fileSize ?? 0)
            }
        }
        guard files > 0 else { return nil }
        return LocalModelMeasurement(id: id, path: directory.path, fileCount: files, sizeBytes: bytes, measuredAt: now,
                                     manifestPresent: Self.hasManifest(snapshots, fm: fm),
                                     estimatedMemoryGB: Double(bytes) / 1_073_741_824 * 1.12)
    }

    /// False for anything still being downloaded (the staging folder and its files) and for Finder litter.
    static func isFinished(_ url: URL) -> Bool {
        if url.pathComponents.contains(where: { $0.hasPrefix(".local-staging-") }) { return false }
        let name = url.lastPathComponent
        return name != ".DS_Store" && !name.hasSuffix(".part") && !name.hasSuffix(".incomplete")
    }

    static func modelID(fromCacheName name: String) -> String {
        name.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
    }

    private static func hasManifest(_ snapshots: URL, fm: FileManager) -> Bool {
        let names = ["manifest.json", "config.json", "model.safetensors.index.json"]
        guard let dirs = try? fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil, options: []) else { return false }
        return dirs.filter(isFinished).contains { dir in names.contains { fm.fileExists(atPath: dir.appendingPathComponent($0).path) } }
    }
}
