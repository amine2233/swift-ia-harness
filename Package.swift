// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "swift-ia-harness",
    platforms: [.macOS(.v15), .iOS(.v17), .visionOS(.v1)],
    products: [
        /// Provider protocol, structured tasks, streaming partial JSON, registry, config, pricing. Foundation only.
        .library(name: "AIHarness", targets: ["AIHarness"]),
        /// Vendors: Apple on-device, Anthropic, OpenAI-compatible, Gemini, Ollama (AnyLanguageModel) + Claude Code CLI.
        .library(name: "AIHarnessProviders", targets: ["AIHarnessProviders"]),
        /// SSE frames shared by a server and its clients.
        .library(name: "AIHarnessWire", targets: ["AIHarnessWire"]),
        /// URLSession client that consumes those frames (iOS/macOS apps, CLIs).
        .library(name: "AIHarnessClient", targets: ["AIHarnessClient"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/mattt/AnyLanguageModel.git",
            from: "0.13.0",
            traits: ["AsyncHTTPClient"]
        ),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.24.0"),
        // `swift package generate-documentation` (DocC → GitHub Pages, see mise.toml)
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.4.0")
    ],
    targets: [
        .target(name: "AIHarness"),
        .target(
            name: "AIHarnessProviders",
            dependencies: [
                "AIHarness",
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
                .product(name: "AsyncHTTPClient", package: "async-http-client")
            ]
        ),
        .target(name: "AIHarnessWire", dependencies: ["AIHarness"]),
        .target(name: "AIHarnessClient", dependencies: ["AIHarness", "AIHarnessWire"]),
        .testTarget(name: "AIHarnessTests", dependencies: ["AIHarness"]),
        .testTarget(name: "AIHarnessWireTests", dependencies: ["AIHarnessWire"]),
        .testTarget(name: "AIHarnessProvidersTests", dependencies: ["AIHarnessProviders"])
    ],
    swiftLanguageModes: [.v6]
)
