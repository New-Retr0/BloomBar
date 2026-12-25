import Foundation

/// Unique, human-readable labels for catalog models.
///
/// The vendor's own catalog can give two different models the identical display name (it lists two entries
/// called "Gemma 4 26B": a 4-bit and an 8-bit). A table that prints only the display name then shows what
/// looks like duplicates. This guarantees every label is distinct: duplicates get their variant appended,
/// and if even that ties, the model id.
public enum ModelNaming {
    public static func labels(for entries: [ModelCatalogEntry]) -> [String: String] {
        var result: [String: String] = [:]
        let byName = Dictionary(grouping: entries, by: { $0.displayName.lowercased() })
        for (_, group) in byName {
            if group.count == 1 { result[group[0].id] = group[0].displayName; continue }
            // Same display name: tell them apart by variant.
            let byVariant = Dictionary(grouping: group, by: { variant($0).lowercased() })
            for (_, same) in byVariant {
                for entry in same {
                    let v = variant(entry)
                    var label = v.isEmpty ? entry.displayName : "\(entry.displayName) (\(v))"
                    if same.count > 1 { label += " · \(entry.id)" }          // still tied: the id is always unique
                    result[entry.id] = label
                }
            }
        }
        return result
    }

    /// "4bit" -> "4-bit", "nvfp4" stays "nvfp4"; empty when the catalog doesn't say.
    static func variant(_ entry: ModelCatalogEntry) -> String {
        guard let quant = entry.quantization?.trimmingCharacters(in: .whitespaces), !quant.isEmpty else { return "" }
        if let regex = try? NSRegularExpression(pattern: #"^(\d+)bit$"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: quant, range: NSRange(quant.startIndex..., in: quant)),
           let digits = Range(match.range(at: 1), in: quant) {
            return "\(quant[digits])-bit"
        }
        return quant
    }
}
