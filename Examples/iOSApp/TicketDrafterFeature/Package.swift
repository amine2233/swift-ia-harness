// swift-tools-version: 6.2
import PackageDescription

// MARK: - Traits (Xcode projects cannot enable package traits: this local package does it for the app)
//
// Optional in-process model backends of swift-ia-harness, forwarded to AnyLanguageModel.
// Edit the default list, or override it without editing: `HARNESS_TRAITS=MLX,Llama xed .`
// (or set the variable in CI). Empty = HTTP providers, CLIs and Apple's on-device model only.
let defaultHarnessTraits: [String] = []   // e.g. ["Llama"] (GGUF in the app), ["MLX"], ["CoreML"]

let harnessTraits: [String] = Context.environment["HARNESS_TRAITS"].map {
    $0.split(separator: ",").map { String($0.filter { $0 != " " }) }.filter { !$0.isEmpty }
} ?? defaultHarnessTraits

// SwiftPM may fail to resolve trait-enabled graphs ("exhausted attempts to resolve the dependencies graph",
// swift-package-manager#9286): declaring each trait's underlying package directly works around it.
let traitWorkaroundDependencies: [Package.Dependency] = (harnessTraits.isEmpty ? [] : [
    .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.24.0")
]) + harnessTraits.flatMap { trait -> [Package.Dependency] in
    switch trait {
    case "MLX": [.package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.32.3"))]
    case "Llama": [.package(url: "https://github.com/mattt/llama.swift", .upToNextMajor(from: "2.10549.0"))]
    case "CoreML": [.package(url: "https://github.com/huggingface/swift-transformers", from: "1.0.0")]
    default: []
    }
}

// The default trait `AsyncHTTPClient` is always kept: disabling it from a dependent package makes SwiftPM fail to
// resolve AnyLanguageModel's trait-conditional EventSource → AsyncHTTPClient product ("exhausted attempts to
// resolve the dependencies graph", swift-package-manager#9286) — seen on macOS with both SwiftPM and Xcode.
// The in-process traits are added on top of it.
let rootHarnessDependency: Package.Dependency = harnessTraits.isEmpty
    ? .package(name: "swift-ia-harness", path: "../../..")
    : .package(
        name: "swift-ia-harness",
        path: "../../..",
        traits: Set((["AsyncHTTPClient"] + harnessTraits).map { Package.Dependency.Trait(name: $0) })
    )

/// The iOS app's feature module: a SwiftUI screen that drafts a ticket either
/// through the Vapor backend (SSE) or directly on device (Apple Foundation Models).
let package = Package(
    name: "TicketDrafterFeature",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [.library(name: "TicketDrafterFeature", targets: ["TicketDrafterFeature"])],
    dependencies: [
        rootHarnessDependency,
        .package(name: "TicketDraftKit", path: "../../TicketDraftKit"),
        .package(name: "HarnessLogging", path: "../../HarnessLogging")
    ] + traitWorkaroundDependencies,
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
