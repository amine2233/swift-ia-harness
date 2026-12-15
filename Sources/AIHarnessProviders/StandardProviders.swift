import AIHarness
import AnyLanguageModel
import Foundation

extension AIProviderRegistry {
    /// Every vendor this module ships. Cloud/local backends go through
    /// AnyLanguageModel; Claude Code (macOS/Linux) is a CLI-backed implementation.
    ///
    /// Compose with your own kinds:
    /// `AIProviderRegistry.standard().merging(myRegistry)`.
    public static func standard(
        claudeExecutable: String = "claude",
        disabled: Set<AIProviderKind> = []
    ) -> AIProviderRegistry {
        var registry = AIProviderRegistry(disabled: disabled)
        registry.register(.apple) { config in
            AnyLanguageModelProvider(config: config) {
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
            AnyLanguageModelProvider(config: config) {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }

                return AnthropicLanguageModel(
                    baseURL: url(config.baseURL, default: "https://api.anthropic.com/v1"),
                    apiKey: key,
                    model: config.model
                )
            }
        }
        registry.register(.openai) { config in
            AnyLanguageModelProvider(config: config) {
                OpenAILanguageModel(
                    baseURL: url(config.baseURL, default: "https://api.openai.com/v1"),
                    apiKey: config.apiKey ?? "",
                    model: config.model
                )
            }
        }
        registry.register(.gemini) { config in
            AnyLanguageModelProvider(config: config) {
                guard let key = config.apiKey else { throw AIProviderError.notConfigured("\(config.name) has no API key") }

                return GeminiLanguageModel(
                    baseURL: url(config.baseURL, default: "https://generativelanguage.googleapis.com/v1beta"),
                    apiKey: key,
                    model: config.model
                )
            }
        }
        registry.register(.ollama) { config in
            AnyLanguageModelProvider(config: config) {
                OllamaLanguageModel(
                    baseURL: url(config.baseURL, default: "http://127.0.0.1:11434"),
                    model: config.model
                )
            }
        }
#if os(macOS) || os(Linux)
        registry.register(.claudeCode) { config in
            ClaudeCodeProvider(config: config, executable: config.options["executable"] ?? claudeExecutable)
        }
#endif
        return registry
    }
}

private func url(_ configured: String?, default fallback: String) -> URL {
    URL(string: configured ?? fallback) ?? URL(string: fallback)!
}
