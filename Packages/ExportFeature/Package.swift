// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ExportFeature",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ExportFeature", targets: ["ExportFeature"])
    ],
    dependencies: [
        .package(path: "../ModelLayer"),
        .package(path: "../AppSupport"),
        .package(path: "../Credits")
    ],
    targets: [
        .target(
            name: "ExportFeature",
            dependencies: ["ModelLayer", "AppSupport", .product(name: "Credits", package: "Credits")],
            resources: [.process("Localizable.xcstrings"), .process("Packs.xcassets")]
        ),
        .testTarget(
            name: "ExportFeatureTests",
            dependencies: ["ExportFeature", "ModelLayer", .product(name: "Credits", package: "Credits")]
        )
    ]
)
