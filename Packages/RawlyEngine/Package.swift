// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RawlyEngine",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [.library(name: "RawlyEngine", targets: ["RawlyEngine"])],
    targets: [
        .target(name: "RawlyEngine"),
        .testTarget(name: "RawlyEngineTests", dependencies: ["RawlyEngine"]),
    ]
)
