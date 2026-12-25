import Foundation

/// Every filesystem location the app touches, resolved once from the environment.
///
/// Nothing in the app hardcodes a user name or a checkout location. Resolution
/// order for the control workspace (the folder holding `bin/`, `config/`,
/// `profiles/`):
///
/// 1. `DARKBLOOM_CONTROL_ROOT`
/// 2. the folder that contains the running `.app` bundle's `app/` directory
/// 3. walking upward from the executable (covers `swift run` and `.build/`)
///
/// If none of those contain `bin/darkbloom-provider`, `controller` is `nil` and
/// the UI shows a first-run setup state instead of failing silently.
public struct AppPaths: Sendable, Equatable {
    public var home: URL
    /// Control workspace root, if one was found.
    public var root: URL?
    /// `bin/darkbloom-provider`, if present and executable.
    public var controller: URL?
    public var config: URL?
    /// Owner-only directory for metrics, catalog cache and tuning profiles.
    public var supportDirectory: URL
    /// Folders that may hold Hugging Face model snapshots, in priority order.
    public var modelRoots: [URL]
    public var logsDirectory: URL
    /// Optional local MLX.fast challenge checkout (lab feature).
    public var mlxfastCheckout: URL?
    /// The signed vendor `darkbloom` executable, wherever it is installed.
    public var vendorBinary: URL?

    public init(home: URL, root: URL?, controller: URL?, config: URL?, supportDirectory: URL,
                modelRoots: [URL], logsDirectory: URL, mlxfastCheckout: URL?, vendorBinary: URL? = nil) {
        self.vendorBinary = vendorBinary
        self.home = home
        self.root = root
        self.controller = controller
        self.config = config
        self.supportDirectory = supportDirectory
        self.modelRoots = modelRoots
        self.logsDirectory = logsDirectory
        self.mlxfastCheckout = mlxfastCheckout
    }

    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment,
                               executableURL: URL? = Bundle.main.executableURL,
                               preferredRoot: String? = nil,
                               fileManager: FileManager = .default) -> AppPaths {
        let home = URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)

        func isRoot(_ url: URL) -> Bool {
            fileManager.isExecutableFile(atPath: url.appendingPathComponent("bin/darkbloom-provider").path)
        }

        var root: URL?
        if let override = environment["DARKBLOOM_CONTROL_ROOT"], !override.isEmpty {
            let candidate = URL(fileURLWithPath: override, isDirectory: true)
            if isRoot(candidate) { root = candidate }
        }
        if root == nil, let preferred = preferredRoot, !preferred.isEmpty {
            let candidate = URL(fileURLWithPath: preferred, isDirectory: true)
            if isRoot(candidate) { root = candidate }
        }
        if root == nil, var cursor = executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            for _ in 0..<8 {
                if isRoot(cursor) { root = cursor; break }
                let parent = cursor.deletingLastPathComponent()
                if parent == cursor { break }
                cursor = parent
            }
        }

        let support: URL
        if let override = environment["DARKBLOOM_CONTROL_SUPPORT_DIR"], !override.isEmpty {
            support = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            support = home.appendingPathComponent("Library/Application Support/Darkbloom Control", isDirectory: true)
        }

        var modelRoots: [URL] = []
        func add(_ path: String?) {
            guard let path, !path.isEmpty else { return }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if !modelRoots.contains(url) { modelRoots.append(url) }
        }
        add(environment["DARKBLOOM_MODELS_ROOT"])
        add(environment["HF_HUB_CACHE"])
        if let hfHome = environment["HF_HOME"] { add(hfHome + "/hub") }
        add(home.appendingPathComponent(".cache/huggingface/hub").path)
        add(home.appendingPathComponent("Developer/Models/huggingface").path)

        let mlxfast = root.map { $0.appendingPathComponent("mlxfast-gemma4-26b-a4b-engine", isDirectory: true) }
            .flatMap { fileManager.fileExists(atPath: $0.path) ? $0 : nil }

        return AppPaths(
            home: home,
            root: root,
            controller: root.map { $0.appendingPathComponent("bin/darkbloom-provider") },
            config: root.map { $0.appendingPathComponent("config/provider.toml") },
            supportDirectory: support,
            modelRoots: modelRoots,
            logsDirectory: home.appendingPathComponent("Library/Logs/Darkbloom", isDirectory: true),
            mlxfastCheckout: mlxfast,
            vendorBinary: VendorLocator.binary(home: home, environment: environment, fileManager: fileManager)
        )
    }
}

/// Locations where the signed vendor provider app is commonly installed.
public enum VendorLocator {
    /// `DARKBLOOM_BIN`, else the binary inside the first installed app bundle.
    public static func binary(home: URL, environment: [String: String] = [:],
                              fileManager: FileManager = .default) -> URL? {
        if let override = environment["DARKBLOOM_BIN"], fileManager.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        guard let app = installedApp(home: home, fileManager: fileManager) else { return nil }
        let binary = app.appendingPathComponent("Contents/MacOS/darkbloom")
        return fileManager.isExecutableFile(atPath: binary.path) ? binary : nil
    }

    public static func installedApp(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    fileManager: FileManager = .default) -> URL? {
        let candidates = [
            home.appendingPathComponent(".darkbloom/Darkbloom.app"),
            home.appendingPathComponent("Applications/Darkbloom.app"),
            URL(fileURLWithPath: "/Applications/Darkbloom.app"),
        ]
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Asks the binary itself. The bundle's Info.plist is NOT trustworthy here: the provider
    /// self-updates its executable and leaves the plist behind (it read 0.9.8 while the binary was 0.10.17).
    public static func version(binary: URL) async -> String? {
        let result = await ProcessRunner().run(executable: binary, arguments: ["--version"], timeout: 6)
        guard result.succeeded else { return nil }
        return parseVersion(result.output)
    }

    public static func parseVersion(_ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "[0-9]+\\.[0-9]+\\.[0-9]+"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }
}
