import XCTest
import DarkbloomKit

final class DistributionTests: XCTestCase {
    func testStandaloneLaunchAndUpgrade() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let assets = dir.appendingPathComponent("Control")
        for folder in ["bin", "config", "profiles"] {
            try fm.createDirectory(at: assets.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let script = assets.appendingPathComponent("bin/darkbloom-provider")
        try Data("#!/bin/zsh\n".utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        for name in ["config/provider.toml", "profiles/gemma-session.toml",
                     "profiles/oss-session.toml", "profiles/qwen-session.toml"] {
            try Data("default".utf8).write(to: assets.appendingPathComponent(name))
        }
        let env = ["HOME": dir.appendingPathComponent("Clean Home").path]
        let paths = try AppPaths.forLaunch(resources: dir, environment: env)
        XCTAssertEqual(paths.controller, script)
        let config = try XCTUnwrap(paths.config)
        XCTAssertTrue(config.path.hasPrefix(paths.supportDirectory.path + "/"))
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "default")
        XCTAssertEqual(try fm.attributesOfItem(atPath: config.path)[.posixPermissions] as? Int, 0o600)
        try Data("custom".utf8).write(to: config)
        let upgrade = try AppPaths.forLaunch(resources: dir, environment: env)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(upgrade.config)), Data("custom".utf8))
        let custom = try AppPaths.forLaunch(resources: dir, preferredRoot: assets.path, environment: env)
        XCTAssertEqual(custom.root?.path, assets.path)
        try fm.removeItem(at: script)
        XCTAssertThrowsError(try AppPaths.forLaunch(resources: dir, environment: env))
    }
}
