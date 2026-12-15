// swift-tools-version: 6.1
import PackageDescription

/// The iOS app's feature module: a SwiftUI screen that drafts a ticket either
/// through the Vapor backend (SSE) or directly on device (Apple Foundation Models).
let package = Package(
    name: "TicketDrafterFeature",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [.library(name: "TicketDrafterFeature", targets: ["TicketDrafterFeature"])],
    dependencies: [
        .package(name: "swift-ia-harness", path: "../../.."),
        .package(name: "TicketDraftKit", path: "../../TicketDraftKit"),
        .package(name: "HarnessLogging", path: "../../HarnessLogging")
    ],
    targets: [
        .target(
            name: "TicketDrafterFeature",
            dependencies: [
                "TicketDraftKit",
                "HarnessLogging",
                .product(name: "AIHarness", package: "swift-ia-harness"),
                .product(name: "AIHarnessWire", package: "swift-ia-harness"),
                .product(name: "AIHarnessClient", package: "swift-ia-harness"),
                .product(name: "AIHarnessProviders", package: "swift-ia-harness"),
                .product(name: "AIHarnessSkills", package: "swift-ia-harness")
            ],
            // skills shipped with the app: Resources/Skills/<name>/SKILL.md
            resources: [.copy("Resources/Skills"), .copy("Resources/mcp.json")]
        ),
        .testTarget(name: "TicketDrafterFeatureTests", dependencies: ["TicketDrafterFeature"])
    ],
    swiftLanguageModes: [.v6]
)
