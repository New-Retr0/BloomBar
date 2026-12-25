import Foundation

/// Turns the signed catalog response into entries. The vendor feed has used
/// several key spellings; this accepts them all and keeps only known fields.
public enum CatalogParser {
    public static func entries(from output: String) -> [ModelCatalogEntry]? {
        let object = JSONText.object(output)
        let raw: [[String: Any]]
        if let array = object as? [[String: Any]] { raw = array }
        else if let dictionary = object as? [String: Any], let array = dictionary["models"] as? [[String: Any]] { raw = array }
        else { return nil }
        // A model the coordinator marks inactive can't be served; hide it rather than offer a dead download.
        return raw.filter { ($0["active"] as? Bool) ?? true }.map(entry(from:))
    }

    static func entry(from raw: [String: Any]) -> ModelCatalogEntry {
        func pick(_ keys: String...) -> Any? { keys.lazy.compactMap { raw[$0] }.first }
        let id = (pick("id", "model_id", "name") as? String) ?? "unknown"
        let sizeGB = double(pick("size_gb", "sizeGB"))
        let capabilities = (raw["capabilities"] as? [Any])?.compactMap { $0 as? String } ?? []
        var aliases: [String] = []
        if let hf = raw["hugging_face_id"] as? String { aliases.append(hf) }
        if let artifact = raw["hugging_face_artifact"] as? [String: Any], let repo = artifact["repo_id"] as? String { aliases.append(repo) }
        var entry = ModelCatalogEntry(
            id: id,
            displayName: pick("display_name", "displayName") as? String,
            version: pick("version") as? String,
            family: pick("family") as? String,
            quantization: pick("quantization") as? String,
            capabilities: capabilities,
            fileCount: int(pick("file_count", "fileCount")),
            totalSizeBytes: int64(pick("total_size_bytes", "totalSizeBytes", "size_bytes")) ?? sizeGB.map { Int64($0 * 1_073_741_824) },
            estimatedMemoryGB: double(pick("estimated_memory_gb", "estimatedMemoryGB")) ?? sizeGB.map { $0 * 1.12 },
            minRAMGB: double(pick("min_ram_gb", "minRAMGB")),
            maxContextLength: int(pick("max_context_length", "maxContextLength")),
            maxOutputLength: int(pick("max_output_length", "maxOutputLength")),
            summary: pick("description") as? String)
        entry.requiredProviderCapabilities = raw["required_provider_capabilities"] as? [String]
        entry.aliases = aliases.filter { $0.lowercased() != id.lowercased() }
        return entry
    }

    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue ?? (v as? String).flatMap(Int.init) }
    private static func int64(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value ?? (v as? String).flatMap(Int64.init) }
    private static func double(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
}

public enum UpdateParser {
    /// Reads `update-check --json`; falls back to scanning version numbers in
    /// free text if an older controller printed prose.
    public static func release(from output: String, now: Date = Date()) -> ProviderRelease {
        var release = ProviderRelease()
        release.checkedAt = now
        if let object = JSONText.object(output) as? [String: Any] {
            release.installedVersion = (object["current_version"] ?? object["current"]) as? String
            release.latestVersion = (object["latest_version"] ?? object["latest"]) as? String
            release.state = (object["state"] as? String).flatMap(UpdateState.init(rawValue:)) ?? .unknown
            release.notes = object["notes"] as? String
        } else if let regex = try? NSRegularExpression(pattern: "v?[0-9]+\\.[0-9]+\\.[0-9]+") {
            let range = NSRange(output.startIndex..., in: output)
            let versions = regex.matches(in: output, range: range).compactMap { Range($0.range, in: output).map { String(output[$0]) } }
            release.installedVersion = versions.first
            release.latestVersion = versions.last
            release.state = output.localizedCaseInsensitiveContains("up to date") ? .current : .unknown
        }
        return release
    }
}
