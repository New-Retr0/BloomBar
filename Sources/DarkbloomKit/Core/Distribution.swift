import Foundation

extension AppPaths {
    /// Only DMG builds carry a Control resource. Keep executable code inside
    /// the signed bundle and writable settings in the user's support folder.
    public static func forLaunch(resources: URL? = Bundle.main.resourceURL,
                                 preferredRoot: String? = nil,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AppPaths {
        let fm = FileManager.default
        guard let assets = resources?.appendingPathComponent("Control"),
              fm.fileExists(atPath: assets.path) else {
            return resolve(environment: environment, preferredRoot: preferredRoot)
        }
        // Honor an explicit workspace, but never search ancestors of Applications.
        var paths = resolve(environment: environment, executableURL: nil, preferredRoot: preferredRoot)
        guard paths.root == nil else { return paths }
        let script = assets.appendingPathComponent("bin/darkbloom-provider")
        guard fm.isExecutableFile(atPath: script.path) else { throw CocoaError(.fileReadNoPermission) }
        let root = paths.supportDirectory.appendingPathComponent("Control")
        for folder in ["config", "profiles"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
        for name in ["config/provider.toml", "profiles/gemma-session.toml",
                     "profiles/oss-session.toml", "profiles/qwen-session.toml"] {
            let target = root.appendingPathComponent(name)
            guard !fm.fileExists(atPath: target.path) else { continue }
            let data = try Data(contentsOf: assets.appendingPathComponent(name))
            do {
                try data.write(to: target, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists { continue }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        }
        paths.root = root
        paths.controller = script
        paths.config = root.appendingPathComponent("config/provider.toml")
        return paths
    }
}
