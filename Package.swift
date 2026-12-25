// swift-tools-version:5.9
import PackageDescription

// DarkbloomKit    – UI-free core: models, provider seam, health, earnings, storage.
// DarkbloomControl – the menu-bar app: state stores, app shell, design system, features.
let package = Package(
    name: "DarkbloomControl",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DarkbloomControl", targets: ["DarkbloomControl"]),
        .library(name: "DarkbloomKit", targets: ["DarkbloomKit"]),
    ],
    targets: [
        .target(name: "DarkbloomKit", path: "Sources/DarkbloomKit"),
        .executableTarget(name: "DarkbloomControl",
                          dependencies: ["DarkbloomKit"],
                          path: "Sources/DarkbloomControl"),
        .testTarget(name: "DarkbloomControlTests", dependencies: ["DarkbloomControl", "DarkbloomKit"]),
        .testTarget(name: "DarkbloomKitTests",
                    dependencies: ["DarkbloomKit"],
                    path: "Tests/DarkbloomKitTests",
                    resources: [.copy("Fixtures")]),
    ]
)
