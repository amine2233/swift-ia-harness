import AIHarness
import AnyLanguageModel
import AsyncHTTPClient
import Foundation

/// Every HTTP/on-device vendor served through [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel):
/// Apple on-device, Anthropic, Gemini, Ollama, and the OpenAI protocol family — OpenAI itself and any
/// compatible endpoint (LM Studio, llama.cpp, vLLM, Groq, Mistral, DeepSeek…), Hugging Face Inference
/// Providers, OpenRouter and a LiteLLM proxy.
public struct AnyLanguageModelModule: AIProviderModule {
    public let httpClient: HTTPClient
    /// Restrict to some kinds (nil = all).
    public let only: Set<AIProviderKind>?
    /// Opens MCP tools for providers listing `mcp_servers` (`AIHarnessMCP.MCPToolSessionFactory`);
    /// nil = such providers fail with a clear configuration error.
    public let tools: (any AIToolSessionFactory)?
    /// Max tool calls per generation.
    public let maxToolCalls: Int

    public init(
        httpClient: HTTPClient = HarnessHTTP.client,
        only: Set<AIProviderKind>? = nil,
        tools: (any AIToolSessionFactory)? = nil,
        maxToolCalls: Int = 8
    ) {
        self.httpClient = httpClient
        self.only = only
        self.tools = tools
        self.maxToolCalls = maxToolCalls
    }

    /// The OpenAI-protocol kinds (one implementation, different defaults).
    static let openAICompatible: [AIProviderKind] = [.openai, .huggingface, .openrouter, .litellm]

    public var descriptors: [AIProviderDescriptor] {
        ([.apple, .anthropic, .gemini, .ollama] + Self.openAICompatible)
            .filter { only?.contains($0) ?? true }
            .compactMap(AIProviderDescriptor.builtIn)
    }

    public func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
        let http = httpClient
        let descriptor = AIProviderDescriptor.builtIn(config.kind)
        let base: @Sendable (String) -> URL = { fallback in url(config.baseURL ?? descriptor?.defaultBaseURL, default: fallback) }
        let model: @Sendable () throws -> any LanguageModel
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
            config: config, logger: context.logger, tools: openTools, maxToolCalls: maxToolCalls, model: model
        )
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

/// The HTTP client the AnyLanguageModel vendors use.
public enum HarnessHTTP {
    /// Fails fast when a host refuses connections (Ollama not running, wrong `base_url`) instead of
    /// retrying the connection until the request deadline (60 s): `retryConnectionEstablishment` off,
    /// 10 s connect timeout. Lives for the whole process.
    public static let client: HTTPClient = {
        var configuration = HTTPClient.Configuration()
        configuration.timeout.connect = .seconds(10)
        configuration.connectionPool.retryConnectionEstablishment = false
        return HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup, configuration: configuration)
    }()
}

private func url(_ configured: String?, default fallback: String) -> URL {
    URL(string: configured ?? fallback) ?? URL(string: fallback)!
}
