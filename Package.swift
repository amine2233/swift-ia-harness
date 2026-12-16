// swift-tools-version: 6.3
import PackageDescription

/// In-process model traits (heavy, Apple-only). Left out when `HARNESS_DOCS=1`: the DocC plugin builds with
/// every trait enabled, which would pull MLX/llama.cpp (no Linux binaries) into the documentation build.
let inProcessModelTraits: [(name: String, description: String)] = Context.environment["HARNESS_DOCS"] == "1" ? [] : [
    ("MLX", "Run MLX models in-process (Apple silicon) — kind `mlx`"),
    ("Llama", "Run GGUF models with llama.cpp in-process — kind `llama`"),
    ("CoreML", "Run Core ML language models — kind `coreml`")
]

let package = Package(
    name: "swift-ia-harness",
    platforms: [.macOS(.v15), .iOS(.v17), .visionOS(.v1)],
    products: [
        /// Provider protocol and modules, structured tasks, streaming partial JSON, registry, config, pricing,
        /// errors, logging protocol. Foundation only.
        .library(name: "AIHarness", targets: ["AIHarness"]),
        /// Every provider module below in one import, plus `AIProviderRegistry.standard()`.
        .library(name: "AIHarnessProviders", targets: ["AIHarnessProviders"]),
        /// Apple on-device, Anthropic, Gemini, Ollama, OpenAI-compatible (LM Studio, vLLM…), Hugging Face,
        /// OpenRouter, LiteLLM — through AnyLanguageModel.
        .library(name: "AIHarnessAnyLanguageModel", targets: ["AIHarnessAnyLanguageModel"]),
        /// The Claude Code CLI (macOS/Linux). Core only.
        .library(name: "AIHarnessClaudeCode", targets: ["AIHarnessClaudeCode"]),
        /// The Codex CLI (macOS/Linux). Core only.
        .library(name: "AIHarnessCodex", targets: ["AIHarnessCodex"]),
        /// The Antigravity CLI, Gemini models (macOS/Linux). Core only.
        .library(name: "AIHarnessAntigravity", targets: ["AIHarnessAntigravity"]),
        /// Skills (`SKILL.md`): sources (directories, `.agents/skills` from $HOME to the project, bundles,
        /// in-memory), a catalog with a selection policy, and `SkilledTask`. Core only.
        .library(name: "AIHarnessSkills", targets: ["AIHarnessSkills"]),
        /// MCP tools for the AnyLanguageModel providers (stdio on macOS/Linux, HTTP everywhere).
        .library(name: "AIHarnessMCP", targets: ["AIHarnessMCP"]),
        /// SSE frames shared by a server and its clients.
        .library(name: "AIHarnessWire", targets: ["AIHarnessWire"]),
        /// URLSession client that consumes those frames (iOS/macOS apps, CLIs).
        .library(name: "AIHarnessClient", targets: ["AIHarnessClient"])
    ],
    // Optional in-process model backends, off by default (heavy, Apple platforms only).
    // Enable with `swift build --traits MLX,Llama` or `.package(..., traits: ["MLX"])`.
    traits: Set(inProcessModelTraits.map { Trait(name: $0.name, description: $0.description) }).union([
        .trait(
            name: "AsyncHTTPClient",
            description: "HTTP through AsyncHTTPClient (required on Linux). Off: URLSession (Apple platforms only)."
        ),
        .default(enabledTraits: ["AsyncHTTPClient"])
    ]),
    dependencies: [
        .package(
            url: "https://github.com/huggingface/AnyLanguageModel.git",
            from: "0.13.0",
            traits: Set(
                [Package.Dependency.Trait(name: "AsyncHTTPClient", condition: .when(traits: ["AsyncHTTPClient"]))]
                    + inProcessModelTraits.map { Package.Dependency.Trait(name: $0.name, condition: .when(traits: [$0.name])) }
            )
        ),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.24.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", "0.12.1" ..< "0.13.0"),
        // `swift package generate-documentation` (DocC → GitHub Pages, see mise.toml)
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.4.0")
    ],
    targets: [
        .target(name: "AIHarness"),
        .target(name: "AIHarnessCLISupport", dependencies: ["AIHarness"]),
        .target(
            name: "AIHarnessAnyLanguageModel",
            dependencies: [
                "AIHarness",
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
                .product(name: "AsyncHTTPClient", package: "async-http-client", condition: .when(traits: ["AsyncHTTPClient"])),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(traits: ["AsyncHTTPClient"])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(traits: ["AsyncHTTPClient"]))
            ]
        ),
        .target(name: "AIHarnessClaudeCode", dependencies: ["AIHarness", "AIHarnessCLISupport"]),
        .target(name: "AIHarnessCodex", dependencies: ["AIHarness", "AIHarnessCLISupport"]),
        .target(name: "AIHarnessAntigravity", dependencies: ["AIHarness", "AIHarnessCLISupport"]),
        .target(
            name: "AIHarnessProviders",
            dependencies: [
                "AIHarness", "AIHarnessAnyLanguageModel", "AIHarnessClaudeCode", "AIHarnessCodex", "AIHarnessAntigravity",
                "AIHarnessMCP",
            ]
        ),
        .target(name: "AIHarnessSkills", dependencies: ["AIHarness"]),
        .target(
            name: "AIHarnessMCP",
            dependencies: [
                "AIHarness", "AIHarnessAnyLanguageModel",
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
                .product(name: "MCP", package: "swift-sdk")
            ]
        ),
        .target(name: "AIHarnessWire", dependencies: ["AIHarness"]),
        .target(name: "AIHarnessClient", dependencies: ["AIHarness", "AIHarnessWire"]),
        .testTarget(name: "AIHarnessTests", dependencies: ["AIHarness"]),
        .testTarget(name: "AIHarnessWireTests", dependencies: ["AIHarnessWire"]),
        .testTarget(name: "AIHarnessSkillsTests", dependencies: ["AIHarnessSkills"]),
        .testTarget(name: "AIHarnessClientTests", dependencies: ["AIHarnessClient"]),
        .testTarget(name: "AIHarnessMCPTests", dependencies: ["AIHarnessMCP"], exclude: ["Fixtures"]),
        .testTarget(
            name: "AIHarnessProvidersTests",
            dependencies: [
                "AIHarnessProviders", "AIHarnessAnyLanguageModel", "AIHarnessClaudeCode", "AIHarnessCodex",
                "AIHarnessAntigravity"
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
