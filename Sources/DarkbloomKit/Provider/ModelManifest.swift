import Foundation
import CryptoKit

/// Why a fast download stopped. `unsupported` and `network` are recoverable (the app falls back to the provider's
/// own download); `integrity` means bytes or metadata didn't match what Darkbloom published, and is never retried
/// silently.
public enum FastDownloadError: LocalizedError, Equatable {
    case unsupported(String)
    case integrity(String)
    case network(String)
    case insufficientSpace(needed: Int64, available: Int64)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupported(let why): return why
        case .integrity(let what): return "Download integrity check failed: \(what)"
        case .network(let what): return "Download interrupted: \(what)"
        case .insufficientSpace(let needed, let available):
            return "Not enough free disk space: about \(Self.gb(needed)) GB needed, \(Self.gb(available)) GB available."
        case .cancelled: return "Cancelled."
        }
    }
    private static func gb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1_000_000_000) }
}

/// The three fields of a signed catalog entry that decide where a model's files live and what they must hash to.
public struct CatalogDownloadRecord: Equatable, Sendable {
    public let modelID: String
    public let r2Prefix: String
    public let totalSizeBytes: Int64
    public let aggregateSHA256: String

    public init(modelID: String, r2Prefix: String, totalSizeBytes: Int64, aggregateSHA256: String) {
        self.modelID = modelID; self.r2Prefix = r2Prefix
        self.totalSizeBytes = totalSizeBytes; self.aggregateSHA256 = aggregateSHA256
    }

    /// Reads a provider catalog array or a public catalog envelope and returns the active entry for `modelID`.
    public static func find(modelID: String, in data: Data) throws -> CatalogDownloadRecord {
        let object = try? JSONSerialization.jsonObject(with: data)
        guard let models = object as? [[String: Any]] ?? (object as? [String: Any])?["models"] as? [[String: Any]] else {
            throw FastDownloadError.unsupported("The model catalog couldn't be read.")
        }
        let matches = models.filter { ($0["id"] as? String) == modelID }
        guard matches.count == 1, let entry = matches.first,
              entry["active"] == nil || entry["active"] as? Bool == true else {
            throw FastDownloadError.unsupported("\(modelID) isn't an active model in the catalog.")
        }
        guard let prefix = entry["r2_prefix"] as? String, ModelManifest.isSafePrefix(prefix),
              let total = (entry["total_size_bytes"] as? NSNumber)?.int64Value, total > 0,
              let aggregate = entry["aggregate_sha256"] as? String, ModelManifest.isSHA256Hex(aggregate) else {
            throw FastDownloadError.unsupported("The catalog entry for \(modelID) has no verifiable CDN manifest.")
        }
        return CatalogDownloadRecord(modelID: modelID, r2Prefix: prefix, totalSizeBytes: total, aggregateSHA256: aggregate)
    }
}

/// Darkbloom's published file list for one model version: names, sizes and SHA-256 of every file.
///
/// The manifest is fetched from the CDN, so it is *untrusted until bound to the catalog*: its model, prefix, total
/// size and aggregate hash must all equal the catalog's, and the aggregate (SHA-256 over the raw per-file digests,
/// in manifest order) is recomputed here rather than taken on trust. File names are written to disk, so they are
/// restricted to a plain safe alphabet.
public struct ModelManifest: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let path: String
        public let sha256: String
        public let sizeBytes: Int64
    }
    public let modelID: String
    public let r2Prefix: String
    public let aggregateSHA256: String
    public let totalSizeBytes: Int64
    public let files: [File]

    public static func parse(_ data: Data, matching record: CatalogDownloadRecord) throws -> ModelManifest {
        func bad(_ why: String) -> FastDownloadError { .integrity("manifest \(why)") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw bad("is not valid JSON") }
        guard (object["schema_version"] as? Int) == 1 else { throw bad("has an unknown schema version") }
        guard (object["model_id"] as? String) == record.modelID else { throw bad("is for a different model") }
        guard (object["r2_prefix"] as? String) == record.r2Prefix else { throw bad("is for a different version") }
        guard let rawFiles = object["files"] as? [[String: Any]], !rawFiles.isEmpty, rawFiles.count <= 64 else { throw bad("has no usable file list") }

        var files: [File] = []
        var seen = Set<String>()
        var total: Int64 = 0
        for raw in rawFiles {
            guard let path = raw["path"] as? String, isSafeFileName(path),
                  seen.insert(path.lowercased()).inserted, seen.insert(path.lowercased() + ".part").inserted else {
                throw bad("contains an unsafe or duplicate file name")
            }
            guard let sha = raw["sha256"] as? String, isSHA256Hex(sha) else { throw bad("has a malformed hash for \(path)") }
            guard let size = (raw["size_bytes"] as? NSNumber)?.int64Value, size > 0 else { throw bad("has a bad size for \(path)") }
            guard record.totalSizeBytes >= total, size <= record.totalSizeBytes - total else { throw bad("exceeds the catalog size") }
            total += size
            files.append(File(path: path, sha256: sha, sizeBytes: size))
        }
        guard total == record.totalSizeBytes else { throw bad("file sizes don't add up to the catalog's total") }
        if let declared = (object["total_size_bytes"] as? NSNumber)?.int64Value, declared != total { throw bad("total doesn't match its own files") }
        if let count = object["file_count"] as? Int, count != files.count { throw bad("file count doesn't match its own files") }

        let aggregate = aggregate(of: files)
        guard aggregate == record.aggregateSHA256, (object["aggregate_sha256"] as? String) == aggregate else {
            throw bad("doesn't match the catalog's published hash")
        }
        return ModelManifest(modelID: record.modelID, r2Prefix: record.r2Prefix, aggregateSHA256: aggregate,
                             totalSizeBytes: total, files: files)
    }

    /// SHA-256 over the concatenated raw 32-byte digests of every file, in manifest order.
    public static func aggregate(of files: [File]) -> String {
        var hasher = SHA256()
        for file in files {
            var bytes = [UInt8]()
            var index = file.sha256.startIndex
            while index < file.sha256.endIndex {
                let next = file.sha256.index(index, offsetBy: 2)
                bytes.append(UInt8(file.sha256[index..<next], radix: 16) ?? 0)
                index = next
            }
            hasher.update(data: Data(bytes))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func isSHA256Hex(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// A single path component of letters, digits, `.`, `_`, `-`; no leading dot, no `..`, no separators.
    public static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, !name.contains(".."), let first = name.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first), first.isASCII else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    /// Slash-separated safe components (the CDN prefix, e.g. `v2/<model>--<hash>/<version>`).
    public static func isSafePrefix(_ prefix: String) -> Bool {
        let parts = prefix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return !parts.isEmpty && parts.count <= 6 && parts.allSatisfy(isSafeFileName)
    }
}
