// swift-tools-version:5.9
import PackageDescription

// The brain of the app. Pure Swift + Foundation, so it builds and tests anywhere.
let package = Package(
    name: "NabraCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NabraCore", targets: ["NabraCore"])],
    targets: [
        .target(name: "NabraCore", swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]),
        .testTarget(name: "NabraCoreTests", dependencies: ["NabraCore"]),
    ]
)
