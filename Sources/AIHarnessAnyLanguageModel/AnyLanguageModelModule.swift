import AIHarness
import AnyLanguageModel
#if AsyncHTTPClient
import AsyncHTTPClient
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Every HTTP/on-device vendor served through [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel):
/// Apple on-device, Anthropic, Gemini, Ollama, and the OpenAI protocol family — OpenAI itself and any
/// compatible endpoint (LM Studio, llama.cpp, vLLM, Groq, Mistral, DeepSeek…), Hugging Face Inference
/// Providers, OpenRouter and a LiteLLM proxy.
public struct AnyLanguageModelModule: AIProviderModule {
    /// AnyLanguageModel's transport: `HTTPClient` with the `AsyncHTTPClient` trait (default), `URLSession` without.
    public let httpClient: HTTPSession
    /// Transport for the module's own calls (model listing). Defaults to `httpClient` behind the protocol.
    public let transport: any AIHTTPTransport
    /// Restrict to some kinds (nil = all).
    public let only: Set<AIProviderKind>?
    /// Opens MCP tools for providers listing `mcp_servers` (`AIHarnessMCP.MCPToolSessionFactory`);
    /// nil = such providers fail with a clear configuration error.
    public let tools: (any AIToolSessionFactory)?
    /// Max tool calls per generation.
    public let maxToolCalls: Int

    public init(
        httpClient: HTTPSession = HarnessHTTP.client,
        only: Set<AIProviderKind>? = nil,
        tools: (any AIToolSessionFactory)? = nil,
        maxToolCalls: Int = 8,
        transport: (any AIHTTPTransport)? = nil
    ) {
        self.httpClient = httpClient
#if AsyncHTTPClient
        self.transport = transport ?? AsyncHTTPClientHTTPTransport(client: httpClient)
#else
        self.transport = transport ?? URLSessionHTTPTransport(session: httpClient)
#endif
        self.only = only
        self.tools = tools
        self.maxToolCalls = maxToolCalls
    }

    /// The OpenAI-protocol kinds (one implementation, different defaults).
    static let openAICompatible: [AIProviderKind] = [.openai, .huggingface, .openrouter, .litellm]

    public var descriptors: [AIProviderDescriptor] {
        ([.apple, .anthropic, .gemini, .ollama] + Self.openAICompatible + AIHarnessFeatures.optionalKinds)
            .filter { only?.contains($0) ?? true }
            .compactMap(AIProviderDescriptor.builtIn)
    }

    public func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
        let http = httpClient
        let descriptor = AIProviderDescriptor.builtIn(config.kind)
        let base: @Sendable (String) -> URL = { fallback in url(config.baseURL ?? descriptor?.defaultBaseURL, default: fallback) }
        let model: @Sendable () async throws -> any LanguageModel
        switch config.kind {
        case .apple:
            model = { try Self.appleModel() }
        case .anthropic:
            model = {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }
                return AnthropicLanguageModel(baseURL: base("https://api.anthropic.com/v1"), apiKey: key,
                                              model: config.model, session: http)
            }
        case .gemini:
            model = {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }
                return GeminiLanguageModel(baseURL: base("https://generativelanguage.googleapis.com/v1beta"),
                                           apiKey: key, model: config.model, session: http)
            }
        case .ollama:
            model = { OllamaLanguageModel(baseURL: base("http://127.0.0.1:11434"), model: config.model, session: http) }
        case let kind where Self.openAICompatible.contains(kind):
            model = {
                // keyless local servers (LM Studio, LiteLLM on localhost…) get an empty bearer
                OpenAILanguageModel(baseURL: base("https://api.openai.com/v1"), apiKey: config.apiKey ?? "",
                                    model: config.model, session: http)
            }
        case .applePCC, .mlx, .llama, .coreML:
            model = try Self.optionalModel(for: config)
        default:
            throw AIProviderError.notConfigured("AnyLanguageModelModule does not serve kind '\(config.kind.rawValue)'")
        }
        let servers = try MCPConfigSource.servers(for: config, in: context)
        var openTools: (@Sendable () async throws -> any AIToolSession)?
        if !servers.isEmpty {
            guard let tools else {
                throw AIProviderError.notConfigured(
                    "\(config.name) lists MCP servers: install the MCP module (AnyLanguageModelModule(tools: MCPToolSessionFactory()))"
                )
            }
            openTools = { try await tools.open(servers: servers, context: context) }
        }
        return AnyLanguageModelProvider(
            config: config, logger: context.logger, tools: openTools, maxToolCalls: maxToolCalls,
            // grammar-constrained backends cannot call a tool while a response schema is enforced
            schemaWithTools: ![.ollama, .llama].contains(config.kind),
            model: model
        )
    }

    /// Kinds that exist only in some builds (Swift 6.4 SDK, package traits). Each branch compiles only
    /// where its backend exists; elsewhere the kind reports which feature is missing.
    static func optionalModel(for config: AIProviderConfig) throws -> @Sendable () async throws -> any LanguageModel {
        func missing(_ what: String) -> AIProviderError {
            .notConfigured("kind '\(config.kind.rawValue)' is not compiled in this build: \(what)")
        }
        switch config.kind {
        case .applePCC:
#if canImport(FoundationModels) && compiler(>=6.4) && !os(tvOS)
            return {
                if #available(macOS 27.0, iOS 27.0, visionOS 27.0, *) {
                    let model = PrivateCloudComputeLanguageModel()
                    if case let .unavailable(reason) = model.availability {
                        throw AIProviderError.unavailable("Private Cloud Compute: \(reason)")
                    }
                    return model
                }
                throw AIProviderError.unavailable("Private Cloud Compute needs iOS/macOS 27 or later")
            }
#else
            throw missing("needs an Apple SDK with FoundationModels and Swift 6.4+")
#endif
        case .mlx:
#if MLX
            let directory = config.options["directory"].map { URL(fileURLWithPath: $0) }
            return { MLXLanguageModel(modelId: config.model, directory: directory) }
#else
            throw missing("enable the `MLX` package trait (Apple platforms)")
#endif
        case .llama:
#if Llama
            return { LlamaLanguageModel(modelPath: config.model) }
#else
            throw missing("enable the `Llama` package trait (Apple platforms)")
#endif
        case .coreML:
#if CoreML
            return {
                guard #available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, watchOS 11.0, *) else {
                    throw AIProviderError.unavailable("Core ML language models need iOS 18 / macOS 15 or later")
                }
                return try await CoreMLLanguageModel(url: URL(fileURLWithPath: config.model))
            }
#else
            throw missing("enable the `CoreML` package trait (Apple platforms)")
#endif
        default:
            throw missing("unknown optional kind")
        }
    }

    static func appleModel() throws -> any LanguageModel {
#if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) {
            let model = SystemLanguageModel.default
            if case let .unavailable(reason) = model.availability {
                throw AIProviderError.unavailable("Apple Intelligence model: \(reason)")
            }
            return model
        }
        throw AIProviderError.unavailable("Apple's on-device model needs iOS/macOS 26 or later")
#else
        throw AIProviderError.unavailable("Apple's on-device model is only available on Apple platforms (26+)")
#endif
    }
}

/// HTTP for the AnyLanguageModel vendors: `client` is AnyLanguageModel's own session type (`HTTPSession`:
/// AsyncHTTPClient with the trait, URLSession without); `transport` is the same connection pool behind the
/// harness's `AIHTTPTransport` protocol, used for everything else (model listing…).
public enum HarnessHTTP {
    /// The harness's transport over `client`.
    public static var transport: any AIHTTPTransport {
#if AsyncHTTPClient
        AsyncHTTPClientHTTPTransport(client: client)
#else
        URLSessionHTTPTransport(session: client)
#endif
    }

#if AsyncHTTPClient
    /// Fails fast when a host refuses connections (Ollama not running, wrong `base_url`) instead of
    /// retrying the connection until the request deadline (60 s): `retryConnectionEstablishment` off,
    /// no Network.framework wait-for-connectivity, 10 s connect timeout. Lives for the whole process.
    public static let client: HTTPSession = {
        var configuration = HTTPClient.Configuration()
        configuration.timeout.connect = .seconds(10)
        configuration.connectionPool.retryConnectionEstablishment = false
        // on Apple platforms Network.framework otherwise waits for connectivity until the connect timeout
        configuration.networkFrameworkWaitForConnectivity = false
        return HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup, configuration: configuration)
    }()
#else
    /// URLSession (trait `AsyncHTTPClient` off — Apple platforms): no waiting for connectivity,
    /// 10 s to get a first response byte… then streams may run as long as the generation policy allows.
    public static let client: HTTPSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 3_600
        return URLSession(configuration: configuration)
    }()
#endif
}

private func url(_ configured: String?, default fallback: String) -> URL {
    URL(string: configured ?? fallback) ?? URL(string: fallback)!
}
