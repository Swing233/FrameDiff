// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FrameDiff",
    platforms: [.macOS("15.6")],
    products: [
        .executable(name: "FrameDiff", targets: ["FrameDiff"]),
        .executable(name: "FrameDiffCheck", targets: ["FrameDiffCheck"]),
        .executable(name: "FrameDiffUpdater", targets: ["FrameDiffUpdater"])
    ],
    targets: [
        .target(name: "FrameDiffCore"),
        .executableTarget(name: "FrameDiff", dependencies: ["FrameDiffCore"]),
        .executableTarget(name: "FrameDiffCheck", dependencies: ["FrameDiffCore"]),
        .executableTarget(name: "FrameDiffUpdater")
    ],
    swiftLanguageModes: [.v5]
)
