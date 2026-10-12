// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tomat",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Tomat", path: "Sources/Tomat")
    ],
    swiftLanguageModes: [.v5]
)
