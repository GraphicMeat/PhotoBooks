// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FocusRingProbe",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../Packages/AppSupport")],
    targets: [.executableTarget(name: "FocusRingProbe",
                                dependencies: [.product(name: "AppSupport", package: "AppSupport")],
                                swiftSettings: [.swiftLanguageMode(.v5)])]
)
