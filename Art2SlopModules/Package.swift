// swift-tools-version: 6.4
import PackageDescription

// The application keeps only its entry points, signing and app-bundle assets.
// Share-extension code depends solely on the extension-safe sharing product.
let package = Package(
    name: "Art2SlopModules",
    platforms: [.iOS(.v17), .macCatalyst(.v17)],
    products: [
        .library(name: "Art2SlopFeature", targets: ["Art2SlopFeature"]),
        .library(name: "Art2SlopSharing", targets: ["Art2SlopSharing"]),
    ],
    dependencies: [
        .package(name: "Muttniks", path: ".."),
        .package(path: "../Art2SlopDefinitions"),
        .package(path: "../Art2SlopCore"),
    ],
    targets: [
        .target(
            name: "Art2SlopFeature",
            dependencies: [
                "Art2SlopSharing",
                "Art2SlopWrapped",
                .product(name: "ConcurrencySupport", package: "Muttniks"),
                .product(name: "LocalAnalytics", package: "Muttniks"),
                .product(name: "ShareInbox", package: "Muttniks"),
                .product(name: "StateBlaster", package: "Muttniks"),
                .product(name: "Art2SlopModel", package: "Art2SlopDefinitions"),
                .product(name: "Art2SlopScreens", package: "Art2SlopDefinitions"),
                .product(name: "Art2SlopCore", package: "Art2SlopCore"),
            ]
        ),
        .target(
            name: "Art2SlopSharing",
            dependencies: [.product(name: "ShareInbox", package: "Muttniks")]
        ),
        // Wrapped's SQL over the analytics log, and the reports it produces.
        // Foundation and LocalAnalytics only: no SwiftUI, SwiftData or UIKit.
        .target(
            name: "Art2SlopWrapped",
            dependencies: [.product(name: "LocalAnalytics", package: "Muttniks")],
            resources: [.copy("Resources/Wrapped")]
        ),
        .testTarget(
            name: "Art2SlopFeatureTests",
            dependencies: [
                "Art2SlopFeature",
                "Art2SlopWrapped",
                .product(name: "ConcurrencySupport", package: "Muttniks"),
                .product(name: "LocalAnalytics", package: "Muttniks"),
                .product(name: "ShareInbox", package: "Muttniks"),
                .product(name: "Art2SlopModel", package: "Art2SlopDefinitions"),
                .product(name: "Art2SlopCore", package: "Art2SlopCore"),
            ]
        ),
        .testTarget(
            name: "Art2SlopWrappedTests",
            dependencies: [
                "Art2SlopWrapped",
                .product(name: "LocalAnalytics", package: "Muttniks"),
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "Art2SlopSharingTests",
            dependencies: [
                "Art2SlopSharing",
                .product(name: "ShareInbox", package: "Muttniks"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
