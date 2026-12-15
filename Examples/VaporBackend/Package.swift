// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VaporBackend",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "swift-ia-harness", path: "../.."),
        .package(name: "TicketDraftKit", path: "../TicketDraftKit"),
        .package(name: "HarnessLogging", path: "../HarnessLogging"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.115.0"),
        .package(url: "https://github.com/apple/swift-configuration.git", from: "1.2.0", traits: ["JSON", "YAML"])
    ],
    targets: [
        .executableTarget(
            name: "TicketServer",
            dependencies: [
                "TicketDraftKit",
                "HarnessLogging",
                .product(name: "AIHarness", package: "swift-ia-harness"),
                .product(name: "AIHarnessProviders", package: "swift-ia-harness"),
                .product(name: "AIHarnessWire", package: "swift-ia-harness"),
                .product(name: "AIHarnessSkills", package: "swift-ia-harness"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Configuration", package: "swift-configuration")
            ]
        ),
        .testTarget(
            name: "TicketServerTests",
            dependencies: ["TicketServer", .product(name: "VaporTesting", package: "vapor")]
        )
    ],
    swiftLanguageModes: [.v6]
)
