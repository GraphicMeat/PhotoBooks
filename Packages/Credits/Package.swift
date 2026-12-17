// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Credits",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "Credits", targets: ["Credits"])
    ],
    dependencies: [
        .package(path: "../PhotoBookCore")
    ],
    targets: [
        .target(
            name: "Credits",
            dependencies: [.product(name: "PhotoBookCore", package: "PhotoBookCore")]
        ),
        .testTarget(
            name: "CreditsTests",
            dependencies: ["Credits"],
            resources: [.copy("Fixtures")]
        )
    ]
)
