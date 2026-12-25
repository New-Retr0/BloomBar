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

    public func scan(now: Date = Date(), matching catalog: [ModelCatalogEntry]? = nil) -> [LocalModelMeasurement] {
        let namesToMeasure = catalog.map { Set($0.flatMap { [$0.id] + $0.aliases }.map { $0.lowercased() }) }
        if namesToMeasure?.isEmpty == true { return [] }
        let fm = FileManager.default
        var found: [String: LocalModelMeasurement] = [:]
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for name in names where name.hasPrefix("models--") {
                let id = Self.modelID(fromCacheName: name)
                // The cache is shared. Avoid walking snapshots for unrelated models.
                if let namesToMeasure, !namesToMeasure.contains(id.lowercased()) { continue }
                guard found[id] == nil else { continue }            // first root wins
                let directory = root.appendingPathComponent(name).resolvingSymlinksInPath()
                guard let measurement = measure(directory, id: id, now: now, fm: fm) else { continue }
                found[id] = measurement
            }
        }
        return found.values.sorted { $0.id < $1.id }
    }

    private func measure(_ directory: URL, id: String, now: Date, fm: FileManager) -> LocalModelMeasurement? {
        // Inspect snapshots and count cache files in the same walk. Hugging Face
        // links snapshot files to blobs, so count each regular file, never its links.
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return nil }
        var inSnapshots = false
        var bytes: Int64 = 0
        var files = 0
        var hasWeights = false
        var hasManifest = false
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if walker.level == 1 { inSnapshots = name == "snapshots" }
            if name.hasPrefix(".local-staging-") {
                walker.skipDescendants()
                continue
            }
            guard name != ".DS_Store", !name.hasSuffix(".part"), !name.hasSuffix(".incomplete"),
                  let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isRegularFile == true {
                files += 1
                bytes += Int64(values.fileSize ?? 0)
            }
            guard inSnapshots else { continue }
            let weight = !hasWeights && url.pathExtension.lowercased() == "safetensors"
            let manifest = !hasManifest && (name == "manifest.json" || name == "config.json" || name == "model.safetensors.index.json")
            guard weight || manifest else { continue }
            // A dangling link, empty placeholder or directory named *.safetensors
            // cannot serve a request. Only resolve candidate links, never all blobs.
            var target = values
            if values.isSymbolicLink == true {
                let resolved = url.resolvingSymlinksInPath()
                guard !resolved.lastPathComponent.hasSuffix(".incomplete"),
                      !resolved.lastPathComponent.hasSuffix(".part"),
                      !resolved.pathComponents.contains(where: { $0.hasPrefix(".local-staging-") }),
                      let linked = try? resolved.resourceValues(forKeys: keys) else { continue }
                target = linked
            }
            guard target.isRegularFile == true else { continue }
            if weight && (target.fileSize ?? 0) > 0 { hasWeights = true }
            if manifest { hasManifest = true }
        }
        guard hasWeights, files > 0 else { return nil }
        return LocalModelMeasurement(id: id, path: directory.path, fileCount: files, sizeBytes: bytes, measuredAt: now,
                                     manifestPresent: hasManifest,
                                     estimatedMemoryGB: Double(bytes) / 1_073_741_824 * 1.12)
    }

    static func modelID(fromCacheName name: String) -> String {
        name.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
    }
}
