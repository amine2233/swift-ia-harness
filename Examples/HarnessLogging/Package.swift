// swift-tools-version: 6.3
import PackageDescription

/// The examples' logging backend: `AILogger` → swift-log, fanned out to the console,
/// a rotating file, Apple's unified logging (OSLog) and an in-memory buffer for in-app viewers.
let package = Package(
    name: "HarnessLogging",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [.library(name: "HarnessLogging", targets: ["HarnessLogging"])],
    dependencies: [
        .package(name: "swift-ia-harness", path: "../.."),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0")
    ],
    targets: [
        .target(
            name: "HarnessLogging",
            dependencies: [
                .product(name: "AIHarness", package: "swift-ia-harness"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(name: "HarnessLoggingTests", dependencies: ["HarnessLogging"])
    ],
    swiftLanguageModes: [.v6]
)
