// swift-tools-version: 6.0
import PackageDescription

// The portable, Foundation-only core of art2slop. It builds on Linux
// and Apple platforms with no package dependencies: SQLite comes from the
// system library. Apple framework adapters (AVFoundation, HealthKit, Speech,
// FoundationModels, AlarmKit, UserNotifications) live in Art2SlopModules.
let package = Package(
    name: "Art2SlopCore",
    platforms: [.iOS(.v15), .macCatalyst(.v15), .macOS(.v12)],
    products: [
        .library(name: "Art2SlopCore", targets: ["Art2SlopCore"]),
    ],
    targets: [
        .systemLibrary(
            name: "CArt2SlopSQLite",
            providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite"])]
        ),
        .target(
            name: "Art2SlopCore",
            dependencies: ["CArt2SlopSQLite"],
            resources: [.copy("TelevisionSchema")]
        ),
        .testTarget(
            name: "Art2SlopCoreTests",
            dependencies: ["Art2SlopCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
