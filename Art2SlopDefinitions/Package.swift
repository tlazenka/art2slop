// swift-tools-version: 6.0
import PackageDescription

// art2slop's definitions and the tooling that turns them into Swift.
//
// - Definitions/library.schema.json is the library's data model. art2slop-codegen
//   writes its Codable values and SwiftData models into Art2SlopModel.
// - Sources/LibraryXUI is the x-ui DSL: business rules and screens, written in
//   Swift. art2slop-xui exports it to Definitions/library.x-ui.json, and
//   art2slop-codegen writes the rules into Art2SlopModel and the SwiftUI
//   screens and previews into Art2SlopScreens.
// - Definitions/analytics.csv describes local events and their parameters.
//   art2slop-codegen writes TrackingEvent into Art2SlopModel.
// - `art2slop-codegen watch` regenerates whenever a definition is saved.
//
// The app links Art2SlopModel and Art2SlopScreens. Everything except the
// SwiftData models and SwiftUI screens also builds on Linux.
let package = Package(
    name: "Art2SlopDefinitions",
    platforms: [.iOS(.v17), .macCatalyst(.v17), .macOS(.v14)],
    products: [
        .library(name: "Art2SlopModel", targets: ["Art2SlopModel"]),
        .library(name: "Art2SlopScreens", targets: ["Art2SlopScreens"]),
        .library(name: "XUI", targets: ["XUI"]),
        .library(name: "XUIStudio", targets: ["XUIStudio", "SchemaCodegen", "XUI"]),
        .executable(name: "art2slop-codegen", targets: ["art2slop-codegen"]),
        .executable(name: "art2slop-xui", targets: ["art2slop-xui"]),
    ],
    targets: [
        // Generated/ in these three targets is written by art2slop-codegen; do not edit it.
        .target(name: "Art2SlopModel"),
        .target(name: "Art2SlopScreens", dependencies: ["Art2SlopModel"]),
        .target(name: "LibraryXUI", dependencies: ["XUI", "Art2SlopModel"]),

        .target(name: "XUI"),
        .target(name: "SchemaCodegen", dependencies: ["XUI"]),
        .target(name: "FigExport", dependencies: ["XUI"]),
        .target(name: "XUIStudio", dependencies: ["SchemaCodegen", "XUI", "Art2SlopModel", "FigExport"]),
        .executableTarget(name: "art2slop-codegen", dependencies: ["SchemaCodegen"]),
        .executableTarget(name: "art2slop-xui", dependencies: ["LibraryXUI", "SchemaCodegen", "XUI"]),

        .testTarget(name: "SchemaCodegenTests", dependencies: ["SchemaCodegen", "XUI"]),
        .testTarget(name: "FigExportTests", dependencies: ["FigExport", "XUI"]),
        .testTarget(name: "XUIStudioTests", dependencies: ["XUIStudio", "SchemaCodegen", "XUI"]),
        .testTarget(name: "Art2SlopModelTests", dependencies: ["Art2SlopModel"]),
        .testTarget(name: "XUITests", dependencies: ["XUI", "LibraryXUI", "SchemaCodegen", "Art2SlopModel"]),
    ],
    swiftLanguageModes: [.v5]
)
