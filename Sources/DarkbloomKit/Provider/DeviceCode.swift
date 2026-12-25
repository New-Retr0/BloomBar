import Foundation

/// What the vendor's `login` asks the owner to do: open a page and type a short code.
public struct DevicePrompt: Equatable, Sendable {
    public var code: String?
    public var url: URL?
    public init(code: String? = nil, url: URL? = nil) { self.code = code; self.url = url }
    public var isEmpty: Bool { code == nil && url == nil }
}

public enum DeviceCodeParser {
    /// Pulls an `XXXX-XXXX` code and a URL out of terminal output, tolerating ANSI colour,
    /// carriage returns and the control characters a pseudo-terminal echoes.
    public static func parse(_ text: String) -> DevicePrompt {
        let clean = strip(text)
        var prompt = DevicePrompt()
        if let range = clean.range(of: #"\b[A-Z0-9]{4}-[A-Z0-9]{4}\b"#, options: .regularExpression) {
            prompt.code = String(clean[range])
        }
        if let range = clean.range(of: #"https?://[^\s"'<>)\]]+"#, options: .regularExpression) {
            prompt.url = URL(string: String(clean[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;")))
        }
        return prompt
    }

    /// Removes ANSI escapes and non-printing control characters (keeps newlines and tabs).
    public static func strip(_ text: String) -> String {
        // `script` echoes its stdin's EOF as the literal characters "^D" followed by two backspaces.
        let noEcho = text.replacingOccurrences(of: "^D\u{8}\u{8}", with: "")
        let noAnsi = noEcho.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        return String(String.UnicodeScalarView(noAnsi.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F)
        }))
    }
}
