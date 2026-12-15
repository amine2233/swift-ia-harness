import Foundation

/// What every vendor implements: a stream of events ending with `.done`.
public protocol AIProvider: Sendable {
    var config: AIProviderConfig { get }
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error>
}

extension AIProvider {
    /// Folds the stream into its final result.
    public func complete(_ request: CompletionRequest) async throws -> CompletionResult {
        var usage = CompletionUsage()
        for try await event in stream(request) {
            switch event {
            case .text, .snapshot: continue
            case let .usage(reported): usage = reported
            case let .done(json, model): return CompletionResult(json: json, usage: usage, model: model)
            }
        }
        throw AIProviderError.badResponse("stream ended without a result")
    }
}

/// What a provider kind is, independently of any configured instance: used to validate
/// configs, decide whether a key is needed, price calls and list choices in a UI.
public struct AIProviderDescriptor: Sendable, Equatable {
    /// How the kind talks to its model.
    public enum Transport: String, Sendable, Equatable {
        /// An HTTP API (cloud or local server).
        case http
        /// A command-line tool spawned per call (macOS/Linux).
        case cli
        /// A model running in-process on the device.
        case onDevice
        /// Scripted (tests, demos).
        case scripted
    }

    public let kind: AIProviderKind
    public var displayName: String
    public var transport: Transport
    /// Calls fail fast with `AI_UNAUTHORIZED` when no key is configured.
    public var requiresAPIKey: Bool
    /// …except when `base_url` points at localhost or a private network (LM Studio, LiteLLM, vLLM…).
    public var keyOptionalOnLocalNetwork: Bool
    /// No bill per call: priced at 0 unless the config sets `pricing`.
    public var isFree: Bool
    /// Used when the config has no `base_url`.
    public var defaultBaseURL: String?

    public init(
        kind: AIProviderKind,
        displayName: String,
        transport: Transport,
        requiresAPIKey: Bool = false,
        keyOptionalOnLocalNetwork: Bool = false,
        isFree: Bool = false,
        defaultBaseURL: String? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.transport = transport
        self.requiresAPIKey = requiresAPIKey
        self.keyOptionalOnLocalNetwork = keyOptionalOnLocalNetwork
        self.isFree = isFree
        self.defaultBaseURL = defaultBaseURL
    }

    /// Whether `config` needs a key under this descriptor.
    public func requiresAPIKey(for config: AIProviderConfig) -> Bool {
        guard requiresAPIKey else { return false }
        guard keyOptionalOnLocalNetwork, let baseURL = config.baseURL ?? defaultBaseURL,
              let host = URL(string: baseURL)?.host?.lowercased() else { return true }

        return !AIProviderConfig.isLocal(host: host)
    }
}

/// What every provider gets when it is created.
public struct AIProviderContext: Sendable {
    public let logger: any AILogger
    /// Where MCP servers are declared; providers resolve their `mcp_servers` from it per call.
    public let mcp: MCPConfigSource?

    public init(logger: any AILogger = NoopAILogger(), mcp: MCPConfigSource? = nil) {
        self.logger = logger
        self.mcp = mcp
    }
}

/// A model a provider can use.
public struct AIModelInfo: Sendable, Equatable, Codable, Identifiable {
    /// The value to put in `model` (config or request).
    public let id: String
    public var displayName: String?
    /// Max context, in tokens, when the vendor says.
    public var contextWindow: Int?
    /// The provider's configured default.
    public var isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case id, displayName = "display_name", contextWindow = "context_window", isDefault = "default"
    }

    public init(id: String, displayName: String? = nil, contextWindow: Int? = nil, isDefault: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.contextWindow = contextWindow
        self.isDefault = isDefault
    }
}

/// A pluggable family of providers: the kinds it serves and how to build them.
///
/// Ship one module per dependency footprint (`AnyLanguageModelModule`, `ClaudeCodeModule`,
/// `CodexModule`, `AntigravityModule`…) and compose the ones an app wants:
///
/// ```swift
/// let registry = AIProviderRegistry(modules: [AnyLanguageModelModule(), CodexModule()], logger: logger)
/// ```
public protocol AIProviderModule: Sendable {
    /// The kinds this module implements (empty on platforms it does not support).
    var descriptors: [AIProviderDescriptor] { get }
    /// Builds a provider for one of `descriptors`' kinds.
    func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider
    /// The models the vendor offers for this configuration (default: only the configured one).
    func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo]
}

extension AIProviderModule {
    public func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo] {
        [AIModelInfo(id: config.model)]
    }
}

/// Maps a provider kind to an implementation; filled by the composition root from modules
/// (`AIProviderRegistry(modules:)`) and/or ad-hoc closures (`register(_:_:)`).
///
/// A kind in `disabled` never registers: modules are installed unconditionally and a disabled
/// provider is simply absent.
public struct AIProviderRegistry: Sendable {
    public typealias Factory = @Sendable (AIProviderConfig) throws -> any AIProvider
    private var factories: [AIProviderKind: Factory] = [:]
    private var descriptorsByKind: [AIProviderKind: AIProviderDescriptor] = [:]
    public typealias ModelLister = @Sendable (AIProviderConfig) async throws -> [AIModelInfo]
    private var listers: [AIProviderKind: ModelLister] = [:]
    private let disabled: Set<AIProviderKind>
    private let context: AIProviderContext

    public init(disabled: Set<AIProviderKind> = [], logger: any AILogger = NoopAILogger(), mcp: MCPConfigSource? = nil) {
        self.disabled = disabled
        self.context = AIProviderContext(logger: logger, mcp: mcp)
    }

    /// A registry made of `modules` (later modules win when two serve the same kind).
    /// `mcp`: where `.mcp.json` files are read for providers that list `mcp_servers`.
    public init(
        modules: [any AIProviderModule],
        disabled: Set<AIProviderKind> = [],
        logger: any AILogger = NoopAILogger(),
        mcp: MCPConfigSource? = nil
    ) {
        self.init(disabled: disabled, logger: logger, mcp: mcp)
        for module in modules {
            install(module)
        }
    }

    /// Adds every kind `module` serves.
    public mutating func install(_ module: any AIProviderModule) {
        let context = context
        for descriptor in module.descriptors {
            register(descriptor) { config in try module.makeProvider(for: config, context: context) }
            guard !disabled.contains(descriptor.kind) else { continue }
            listers[descriptor.kind] = { config in try await module.listModels(for: config, context: context) }
        }
    }

    /// Registers one kind with its descriptor.
    public mutating func register(_ descriptor: AIProviderDescriptor, _ factory: @escaping Factory) {
        guard !disabled.contains(descriptor.kind) else { return }

        factories[descriptor.kind] = factory
        descriptorsByKind[descriptor.kind] = descriptor
    }

    /// Registers a kind ad hoc (descriptor from the built-in table, or a minimal HTTP one).
    public mutating func register(_ kind: AIProviderKind, _ factory: @escaping @Sendable (AIProviderConfig) -> any AIProvider) {
        register(AIProviderDescriptor.builtIn(kind) ?? AIProviderDescriptor(kind: kind, displayName: kind.rawValue, transport: .http)) {
            factory($0)
        }
    }

    /// A copy with `other`'s kinds added (they win on conflicts).
    public func merging(_ other: AIProviderRegistry) -> AIProviderRegistry {
        var copy = self
        for (kind, factory) in other.factories where !disabled.contains(kind) {
            copy.factories[kind] = factory
            copy.descriptorsByKind[kind] = other.descriptorsByKind[kind]
            copy.listers[kind] = other.listers[kind]
        }
        return copy
    }

    public func make(_ config: AIProviderConfig) throws -> any AIProvider {
        guard let factory = factories[config.kind] else {
            throw AIProviderError.notConfigured(
                disabled.contains(config.kind)
                    ? "provider kind '\(config.kind.rawValue)' is disabled"
                    : AIProviderDescriptor.builtIn(config.kind) != nil
                        ? "kind '\(config.kind.rawValue)' is not available in this build (its module is not installed, or it needs a package trait or a newer Swift/SDK — see AIHarnessFeatures)"
                        : "no implementation for kind '\(config.kind.rawValue)' (is its module installed?)"
            )
        }

        return try factory(config)
    }

    /// The models `config`'s vendor offers (kinds without a module lister: just the configured model).
    public func listModels(_ config: AIProviderConfig) async throws -> [AIModelInfo] {
        guard factories[config.kind] != nil else {
            throw AIProviderError.notConfigured("no implementation for kind '\(config.kind.rawValue)'")
        }
        return try await listers[config.kind]?(config) ?? [AIModelInfo(id: config.model)]
    }

    public var kinds: [AIProviderKind] {
        factories.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// Every installed kind, for pickers and validation.
    public var descriptors: [AIProviderDescriptor] {
        kinds.compactMap { descriptorsByKind[$0] }
    }

    public func descriptor(for kind: AIProviderKind) -> AIProviderDescriptor? {
        descriptorsByKind[kind] ?? AIProviderDescriptor.builtIn(kind)
    }

    /// Whether `config` needs a key (descriptor-driven; unknown kinds: no).
    public func requiresAPIKey(_ config: AIProviderConfig) -> Bool {
        descriptor(for: config.kind)?.requiresAPIKey(for: config) ?? false
    }

    public func isFree(_ kind: AIProviderKind) -> Bool {
        descriptor(for: kind)?.isFree ?? false
    }
}

extension AIProviderDescriptor {
    /// Descriptors of the kinds the harness knows by name, used when a kind is registered
    /// without one and by `AIProviderConfig.requiresAPIKey` outside a registry.
    public static func builtIn(_ kind: AIProviderKind) -> AIProviderDescriptor? {
        builtInTable[kind]
    }

    static let builtInTable: [AIProviderKind: AIProviderDescriptor] = Dictionary(uniqueKeysWithValues: [
        AIProviderDescriptor(kind: .apple, displayName: "Apple on-device", transport: .onDevice, isFree: true),
        AIProviderDescriptor(kind: .anthropic, displayName: "Anthropic", transport: .http, requiresAPIKey: true,
                             defaultBaseURL: "https://api.anthropic.com/v1"),
        AIProviderDescriptor(kind: .openai, displayName: "OpenAI-compatible", transport: .http, requiresAPIKey: true,
                             keyOptionalOnLocalNetwork: true, defaultBaseURL: "https://api.openai.com/v1"),
        AIProviderDescriptor(kind: .gemini, displayName: "Gemini", transport: .http, requiresAPIKey: true,
                             defaultBaseURL: "https://generativelanguage.googleapis.com/v1beta"),
        AIProviderDescriptor(kind: .ollama, displayName: "Ollama", transport: .http, isFree: true,
                             defaultBaseURL: "http://127.0.0.1:11434"),
        AIProviderDescriptor(kind: .huggingface, displayName: "Hugging Face", transport: .http, requiresAPIKey: true,
                             isFree: true, defaultBaseURL: "https://router.huggingface.co/v1"),
        AIProviderDescriptor(kind: .openrouter, displayName: "OpenRouter", transport: .http, requiresAPIKey: true,
                             defaultBaseURL: "https://openrouter.ai/api/v1"),
        AIProviderDescriptor(kind: .litellm, displayName: "LiteLLM", transport: .http, requiresAPIKey: true,
                             keyOptionalOnLocalNetwork: true, defaultBaseURL: "http://localhost:4000/v1"),
        AIProviderDescriptor(kind: .applePCC, displayName: "Apple Private Cloud Compute", transport: .http, isFree: true),
        AIProviderDescriptor(kind: .mlx, displayName: "MLX (in-process)", transport: .onDevice, isFree: true),
        AIProviderDescriptor(kind: .llama, displayName: "llama.cpp (in-process)", transport: .onDevice, isFree: true),
        AIProviderDescriptor(kind: .coreML, displayName: "Core ML", transport: .onDevice, isFree: true),
        AIProviderDescriptor(kind: .claudeCode, displayName: "Claude Code", transport: .cli),
        AIProviderDescriptor(kind: .codexCLI, displayName: "Codex CLI", transport: .cli),
        AIProviderDescriptor(kind: .antigravity, displayName: "Antigravity (Gemini)", transport: .cli),
        AIProviderDescriptor(kind: .fake, displayName: "Fake", transport: .scripted, isFree: true)
    ].map { ($0.kind, $0) })
}
