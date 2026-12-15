import AIHarness
import AnyLanguageModel
import AsyncHTTPClient
import Foundation

extension AIProviderRegistry {
    /// Every vendor this module ships. Cloud/local backends go through
    /// AnyLanguageModel; Claude Code (macOS/Linux) is a CLI-backed implementation.
    ///
    /// Compose with your own kinds:
    /// `AIProviderRegistry.standard().merging(myRegistry)`.
    /// `logger` is handed to every provider it creates (source `AIHarness.Providers…`).
    public static func standard(
        claudeExecutable: String = "claude",
        codexExecutable: String = "codex",
        antigravityExecutable: String = "agy",
        disabled: Set<AIProviderKind> = [],
        logger: any AILogger = NoopAILogger(),
        httpClient: HTTPClient = HarnessHTTP.client
    ) -> AIProviderRegistry {
        var registry = AIProviderRegistry(disabled: disabled)
        registry.register(.apple) { config in
            AnyLanguageModelProvider(config: config, logger: logger) {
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
        registry.register(.anthropic) { config in
            AnyLanguageModelProvider(config: config, logger: logger) {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }

                return AnthropicLanguageModel(
                    baseURL: url(config.baseURL, default: "https://api.anthropic.com/v1"),
                    apiKey: key,
                    model: config.model,
                    session: httpClient
                )
            }
        }
        registry.register(.openai) { config in
            AnyLanguageModelProvider(config: config, logger: logger) {
                OpenAILanguageModel(
                    baseURL: url(config.baseURL, default: "https://api.openai.com/v1"),
                    apiKey: config.apiKey ?? "",
                    model: config.model,
                    session: httpClient
                )
            }
        }
        // OpenAI-compatible routers with their own default base URL
        for (kind, baseURL) in [
            (AIProviderKind.huggingface, "https://router.huggingface.co/v1"),
            (.openrouter, "https://openrouter.ai/api/v1")
        ] {
            registry.register(kind) { config in
                AnyLanguageModelProvider(config: config, logger: logger) {
                    guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }

                    return OpenAILanguageModel(
                        baseURL: url(config.baseURL, default: baseURL),
                        apiKey: key,
                        model: config.model,
                        session: httpClient
                    )
                }
            }
        }
        registry.register(.gemini) { config in
            AnyLanguageModelProvider(config: config, logger: logger) {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }

                return GeminiLanguageModel(
                    baseURL: url(config.baseURL, default: "https://generativelanguage.googleapis.com/v1beta"),
                    apiKey: key,
                    model: config.model,
                    session: httpClient
                )
            }
        }
        registry.register(.ollama) { config in
            AnyLanguageModelProvider(config: config, logger: logger) {
                OllamaLanguageModel(
                    baseURL: url(config.baseURL, default: "http://127.0.0.1:11434"),
                    model: config.model,
                    session: httpClient
                )
            }
        }
#if os(macOS) || os(Linux)
        registry.register(.claudeCode) { config in
            ClaudeCodeProvider(
                config: config,
                executable: config.options["executable"] ?? claudeExecutable,
                logger: logger
            )
        }
        registry.register(.antigravity) { config in
            AntigravityProvider(
                config: config,
                executable: config.options["executable"] ?? antigravityExecutable,
                logger: logger
            )
        }
        registry.register(.codexCLI) { config in
            CodexCLIProvider(
                config: config,
                executable: config.options["executable"] ?? codexExecutable,
                logger: logger
            )
        }
#endif
        return registry
    }
}

private func url(_ configured: String?, default fallback: String) -> URL {
    URL(string: configured ?? fallback) ?? URL(string: fallback)!
}

/// The HTTP client the standard providers use.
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
