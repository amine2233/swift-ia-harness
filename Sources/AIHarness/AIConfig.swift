import Foundation

/// Which wire protocol a provider speaks. Open set: an app can declare its own
/// kinds (`AIProviderKind("my_gateway")`) and register an implementation for them.
public struct AIProviderKind: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // pre-0.2 spelling used by kanban-harness config files
        self.rawValue = raw == "openai_compatible" ? Self.openai.rawValue : raw
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// Apple's on-device Foundation Model (iOS/macOS 26+): free, private, no key.
    public static let apple: Self = "apple"
    public static let anthropic: Self = "anthropic"
    /// OpenAI and every OpenAI-compatible endpoint (Mistral, Groq, LM Studio, OpenRouter, HF router…) via `base_url`.
    public static let openai: Self = "openai"
    public static let gemini: Self = "gemini"
    public static let ollama: Self = "ollama"
    /// Hugging Face Inference Providers (OpenAI-compatible router, `https://router.huggingface.co/v1`):
    /// free monthly credits; HF token as the key. Set `pricing` if you pay.
    public static let huggingface: Self = "huggingface"
    /// OpenRouter (OpenAI-compatible, `https://openrouter.ai/api/v1`): hundreds of models, `:free` ones cost nothing.
    public static let openrouter: Self = "openrouter"
    /// A LiteLLM proxy (OpenAI-compatible, default `http://localhost:4000/v1`): one endpoint in front of
    /// 100+ vendors, with its own keys, budgets and fallbacks. Key = a LiteLLM virtual/master key.
    public static let litellm: Self = "litellm"
    /// The Claude Code CLI in headless mode (macOS/Linux): uses the machine's Claude login, no API key.
    public static let claudeCode: Self = "claude_code"
    /// The OpenAI Codex CLI in non-interactive mode (`codex exec`, macOS/Linux): uses the machine's Codex login.
    public static let codexCLI: Self = "codex_cli"
    /// Google Antigravity's CLI (`agy --print`, macOS/Linux): Gemini models with the machine's Antigravity login.
    public static let antigravity: Self = "antigravity"
    /// Apple Private Cloud Compute (iOS/macOS 27, Swift 6.4+, entitlement). Compiled only where available.
    public static let applePCC: Self = "apple_pcc"
    /// An MLX model run in-process (`model` = Hugging Face id or `options.directory`). Trait `MLX`.
    public static let mlx: Self = "mlx"
    /// A GGUF model run in-process with llama.cpp (`model` = path to the .gguf file). Trait `Llama`.
    public static let llama: Self = "llama"
    /// A compiled Core ML language model (`model` = path to the .mlmodelc). Trait `CoreML`.
    public static let coreML: Self = "coreml"
    /// Scripted provider for tests, previews and demos.
    public static let fake: Self = "fake"

    /// Built-in descriptor's `isFree` (false for unknown kinds). Prefer `AIProviderRegistry.isFree(_:)`.
    public var isFree: Bool {
        AIProviderDescriptor.builtIn(self)?.isFree ?? false
    }

    /// Built-in descriptor's `requiresAPIKey`. Prefer `AIProviderRegistry.requiresAPIKey(_:)`.
    public var requiresAPIKey: Bool {
        AIProviderDescriptor.builtIn(self)?.requiresAPIKey ?? false
    }
}

/// USD per million tokens, used to price a call when the vendor does not report a cost.
public struct AIPricing: Codable, Equatable, Sendable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double

    enum CodingKeys: String, CodingKey {
        case inputPerMillion = "input_per_million"
        case outputPerMillion = "output_per_million"
    }

    public init(inputPerMillion: Double, outputPerMillion: Double) throws {
        guard inputPerMillion >= 0, outputPerMillion >= 0, inputPerMillion.isFinite, outputPerMillion.isFinite
        else { throw AIConfigError.invalidPricing }

        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            inputPerMillion: container.decode(Double.self, forKey: .inputPerMillion),
            outputPerMillion: container.decode(Double.self, forKey: .outputPerMillion)
        )
    }

    public func cost(inputTokens: Int?, outputTokens: Int?) -> Double {
        Double(inputTokens ?? 0) / 1_000_000 * inputPerMillion
            + Double(outputTokens ?? 0) / 1_000_000 * outputPerMillion
    }
}

public enum AIConfigError: Error, Equatable, Sendable {
    case invalidProviderId(String)
    case emptyName
    case emptyModel(String)
    case invalidBaseURL(String)
    case invalidMaxTokens(Int)
    case invalidPricing
    case providerNotFound(String)
    /// A config document is malformed (missing key, unknown value…).
    case invalid(String)
}

extension AIConfigError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidProviderId(id): "invalid provider id '\(id)': a-z, 0-9 and _, starting with a letter, max 32"
        case .emptyName: "provider name is empty"
        case let .emptyModel(id): "provider '\(id)' has no model"
        case let .invalidBaseURL(url): "invalid base URL '\(url)'"
        case let .invalidMaxTokens(value): "max_tokens must be positive, got \(value)"
        case .invalidPricing: "pricing must be finite and non-negative"
        case let .providerNotFound(id): "no provider '\(id)'"
        case let .invalid(reason): "invalid AI config: \(reason)"
        }
    }
}

/// One configured AI provider. `apiKey` is a secret: never send it to a client as-is.
public struct AIProviderConfig: Codable, Equatable, Sendable {
    public let id: String
    public var kind: AIProviderKind
    public var name: String
    public var model: String
    public var baseURL: String?
    public var apiKey: String?
    /// Name of the environment variable holding the API key (`ANTHROPIC_API_KEY`), so the
    /// config says *where* the secret lives instead of containing it. Resolved by
    /// `AIConfig.resolvingSecrets(environment:)` / the config sources.
    public var apiKeyEnv: String?
    public var maxTokens: Int?
    public var pricing: AIPricing?
    /// Free-form, vendor-specific settings (e.g. an executable path, extra headers).
    public var options: [String: String]
    /// Overrides `GenerationPolicy.timeout` for this provider (slow local models, CLIs), in seconds.
    public var timeoutSeconds: Double?
    /// Overrides `GenerationPolicy.firstTokenTimeout` for this provider, in seconds
    /// (e.g. a reasoning model that thinks for minutes before writing).
    public var firstTokenTimeoutSeconds: Double?
    /// Names of the MCP servers (from `.mcp.json`) this provider may use. Empty = none.
    public var mcpServers: [String]
    /// Models a caller may pick per request (besides `model`). nil = any model the vendor lists; [] = only `model`.
    public var models: [String]?

    enum CodingKeys: String, CodingKey {
        case id, kind, name, model, pricing, options
        case timeoutSeconds = "timeout"
        case firstTokenTimeoutSeconds = "first_token_timeout"
        case mcpServers = "mcp_servers"
        case models
        case baseURL = "base_url"
        case apiKey = "api_key"
        case apiKeyEnv = "api_key_env"
        case maxTokens = "max_tokens"
    }

    public init(
        id: String, kind: AIProviderKind, name: String, model: String,
        baseURL: String? = nil, apiKey: String? = nil, apiKeyEnv: String? = nil, maxTokens: Int? = nil,
        pricing: AIPricing? = nil, options: [String: String] = [:],
        timeoutSeconds: Double? = nil, firstTokenTimeoutSeconds: Double? = nil,
        mcpServers: [String] = [],
        models: [String]? = nil
    ) throws {
        guard Self.isValidId(id) else { throw AIConfigError.invalidProviderId(id) }

        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AIConfigError.emptyName }
        guard !model.isEmpty else { throw AIConfigError.emptyModel(id) }

        if let baseURL {
            guard let url = URL(string: baseURL), let scheme = url.scheme, ["http", "https"].contains(scheme),
                  url.host != nil
            else { throw AIConfigError.invalidBaseURL(baseURL) }
        }
        if let maxTokens, maxTokens <= 0 { throw AIConfigError.invalidMaxTokens(maxTokens) }
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
        self.baseURL = baseURL
        self.apiKey = apiKey?.isEmpty == true ? nil : apiKey
        self.apiKeyEnv = apiKeyEnv?.isEmpty == true ? nil : apiKeyEnv
        self.maxTokens = maxTokens
        self.pricing = pricing
        self.options = options
        for value in [timeoutSeconds, firstTokenTimeoutSeconds].compactMap({ $0 }) where !(value > 0 && value.isFinite) {
            throw AIConfigError.invalid("timeouts must be positive seconds, got \(value)")
        }
        self.timeoutSeconds = timeoutSeconds
        self.firstTokenTimeoutSeconds = firstTokenTimeoutSeconds
        self.mcpServers = mcpServers
        self.models = models
    }

    /// Whether a caller may ask for `model` (the default always; an allowlist when `models` is set).
    public func allows(model: String) -> Bool {
        model == self.model || (models?.contains(model) ?? true)
    }

    /// This config with another model (for one request).
    public func with(model: String) -> AIProviderConfig {
        var copy = self
        copy.model = model
        return copy
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: container.decode(String.self, forKey: .id),
            kind: container.decode(AIProviderKind.self, forKey: .kind),
            name: container.decodeIfPresent(String.self, forKey: .name)
                ?? container.decode(String.self, forKey: .id),
            model: container.decode(String.self, forKey: .model),
            baseURL: container.decodeIfPresent(String.self, forKey: .baseURL),
            apiKey: container.decodeIfPresent(String.self, forKey: .apiKey),
            apiKeyEnv: container.decodeIfPresent(String.self, forKey: .apiKeyEnv),
            maxTokens: container.decodeIfPresent(Int.self, forKey: .maxTokens),
            pricing: container.decodeIfPresent(AIPricing.self, forKey: .pricing),
            options: container.decodeIfPresent([String: String].self, forKey: .options) ?? [:],
            timeoutSeconds: container.decodeIfPresent(Double.self, forKey: .timeoutSeconds),
            firstTokenTimeoutSeconds: container.decodeIfPresent(Double.self, forKey: .firstTokenTimeoutSeconds),
            mcpServers: container.decodeIfPresent([String].self, forKey: .mcpServers) ?? [],
            models: container.decodeIfPresent([String].self, forKey: .models)
        )
    }

    public var hasAPIKey: Bool { apiKey?.isEmpty == false }

    /// Whether this provider needs a key, per its kind's built-in descriptor: e.g. an `openai` or
    /// `litellm` provider whose `base_url` is local or private (LM Studio, llama.cpp, vLLM…) does not.
    /// A registry with custom modules answers with `AIProviderRegistry.requiresAPIKey(_:)`.
    public var requiresAPIKey: Bool {
        AIProviderDescriptor.builtIn(kind)?.requiresAPIKey(for: self) ?? false
    }

    /// localhost, loopback, `.local` and private IPv4 ranges.
    static func isLocal(host: String) -> Bool {
        if ["localhost", "127.0.0.1", "::1", "0.0.0.0", "host.docker.internal"].contains(host) || host.hasSuffix(".local") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16 ... 31).contains(parts[1]))
    }

    /// a-z, 0-9 and _, starting with a letter, max 32 chars: safe as a config key and an env var segment.
    public static func isValidId(_ id: String) -> Bool {
        guard let first = id.first, first.isLetter, first.isLowercase, id.count <= 32 else { return false }

        return id.allSatisfy { ($0.isLetter && $0.isLowercase) || $0.isNumber || $0 == "_" }
    }
}

/// The set of configured providers and which one is used by default.
/// File shape: `{"default": "claude", "providers": [{...}]}`.
public struct AIConfig: Codable, Equatable, Sendable {
    public private(set) var providers: [AIProviderConfig]
    public private(set) var defaultProviderId: String?

    public static let empty = AIConfig(validated: [], defaultId: nil)

    enum CodingKeys: String, CodingKey {
        case providers
        case defaultProviderId = "default"
    }

    public init(providers: [AIProviderConfig] = [], defaultProviderId: String? = nil) throws {
        self.providers = []
        self.defaultProviderId = nil
        for provider in providers {
            upsert(provider)
        }
        if let defaultProviderId { try setDefault(defaultProviderId) }
    }

    private init(validated: [AIProviderConfig], defaultId: String?) {
        self.providers = validated
        self.defaultProviderId = defaultId
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            providers: container.decodeIfPresent([AIProviderConfig].self, forKey: .providers) ?? [],
            defaultProviderId: container.decodeIfPresent(String.self, forKey: .defaultProviderId)
        )
    }

    /// Reads a JSON config file.
    public static func load(contentsOf url: URL) throws -> AIConfig {
        try JSONDecoder().decode(AIConfig.self, from: Data(contentsOf: url))
    }

    public func provider(_ id: String) -> AIProviderConfig? {
        providers.first { $0.id == id }
    }

    public var defaultProvider: AIProviderConfig? {
        defaultProviderId.flatMap(provider)
    }

    /// Adds or replaces a provider by id. The first provider becomes the default.
    public mutating func upsert(_ provider: AIProviderConfig) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        if defaultProviderId == nil { defaultProviderId = provider.id }
    }

    public mutating func remove(_ id: String) throws {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { throw AIConfigError.providerNotFound(id) }

        providers.remove(at: index)
        if defaultProviderId == id { defaultProviderId = providers.first?.id }
    }

    public mutating func setDefault(_ id: String) throws {
        guard provider(id) != nil else { throw AIConfigError.providerNotFound(id) }

        defaultProviderId = id
    }

    /// Resolves every provider's API key from the environment. Precedence, highest first:
    /// 1. `<PREFIX>_<ID>_API_KEY` (e.g. `AI_PROVIDERS_CLAUDE_API_KEY`), an explicit per-provider override;
    /// 2. the variable named by the provider's `api_key_env` (e.g. `ANTHROPIC_API_KEY`);
    /// 3. an `api_key` written in the config itself (discouraged: keep secrets out of files).
    ///
    /// Pass a merged dictionary (`DotEnv.merged(...)`) to honour a `.env` file. Nothing is written back.
    public func resolvingSecrets(
        prefix: String = "AI_PROVIDERS",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AIConfig {
        var copy = self
        copy.providers = providers.map { provider in
            var provider = provider
            let override = environment["\(prefix)_\(provider.id.uppercased())_API_KEY"]
            let named = provider.apiKeyEnv.flatMap { environment[$0] }
            if let key = [override, named].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                provider.apiKey = key
            }
            return provider
        }
        return copy
    }

    @available(*, deprecated, renamed: "resolvingSecrets(prefix:environment:)")
    public func applyingEnvironmentKeys(
        prefix: String = "AI_PROVIDERS",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AIConfig {
        resolvingSecrets(prefix: prefix, environment: environment)
    }
}

/// Where a generator reads its configuration from on every call, so edits apply live.
public protocol AIConfigSource: Sendable {
    func current() async throws -> AIConfig
}

/// A fixed configuration.
public struct StaticAIConfigSource: AIConfigSource {
    public let config: AIConfig
    public init(_ config: AIConfig) { self.config = config }
    public func current() async throws -> AIConfig { config }
}

/// A JSON file re-read on every call (cheap, and edits apply without restart).
/// Secrets are resolved on every call from the process environment, layered over an
/// optional `.env` file (the process wins), so rotating a key needs no restart.
public struct FileAIConfigSource: AIConfigSource {
    public let url: URL
    public let dotEnv: URL?
    public let environmentPrefix: String

    public init(url: URL, dotEnv: URL? = nil, environmentPrefix: String = "AI_PROVIDERS") {
        self.url = url
        self.dotEnv = dotEnv
        self.environmentPrefix = environmentPrefix
    }

    public func current() async throws -> AIConfig {
        let environment = try DotEnv.merged(file: dotEnv)
        return try AIConfig.load(contentsOf: url).resolvingSecrets(prefix: environmentPrefix, environment: environment)
    }
}
