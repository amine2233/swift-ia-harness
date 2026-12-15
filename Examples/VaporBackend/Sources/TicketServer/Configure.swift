import AIHarness
import AIHarnessProviders
import Foundation
import TicketDraftKit
import Vapor

/// Composition root: which config, which providers.
enum AISetup {
    /// `AI_CONFIG=/path/config.{yaml,json}` → apple/swift-configuration: the file,
    /// overridden by env vars (`AI_PROVIDERS_<ID>_API_KEY`…), re-read on every call.
    /// Otherwise a config built from the usual env vars, with a `demo` fake provider
    /// so the server works out of the box.
    static func configSource(environment env: [String: String]) throws -> any AIConfigSource {
        if let path = env["AI_CONFIG"], !path.isEmpty {
            return SwiftConfigurationAISource(path: path, environment: env)
        }
        var providers: [AIProviderConfig] = []
        if let key = env["ANTHROPIC_API_KEY"], !key.isEmpty {
            providers.append(try AIProviderConfig(
                id: "anthropic", kind: .anthropic, name: "Anthropic",
                model: env["ANTHROPIC_MODEL"] ?? "claude-sonnet-5-5", apiKey: key,
                pricing: AIPricing(inputPerMillion: 3, outputPerMillion: 15)
            ))
        }
        if let key = env["OPENAI_API_KEY"], !key.isEmpty {
            providers.append(try AIProviderConfig(
                id: "openai", kind: .openai, name: "OpenAI", model: env["OPENAI_MODEL"] ?? "gpt-5-mini",
                baseURL: env["OPENAI_BASE_URL"], apiKey: key
            ))
        }
        if let model = env["OLLAMA_MODEL"], !model.isEmpty {
            providers.append(try AIProviderConfig(id: "ollama", kind: .ollama, name: "Ollama", model: model))
        }
        if env["CLAUDE_CODE"] == "1" {
            providers.append(try AIProviderConfig(
                id: "claude_code", kind: .claudeCode, name: "Claude Code", model: env["CLAUDE_CODE_MODEL"] ?? "sonnet"
            ))
        }
        providers.append(try AIProviderConfig(id: "demo", kind: .fake, name: "Demo (no model)", model: "demo"))
        return StaticAIConfigSource(try AIConfig(providers: providers, defaultProviderId: env["AI_DEFAULT"]))
    }

    /// The standard vendors + a `.fake` kind answering with a canned draft.
    static func registry(environment env: [String: String]) -> AIProviderRegistry {
        let disabled = Set((env["AI_PROVIDERS_DISABLED"] ?? "").split(separator: ",").map { AIProviderKind(String($0)) })
        var demo = AIProviderRegistry(disabled: disabled)
        demo.register(.fake) { config in
            FakeProvider(config: config, respond: DraftTicketTask.demoAnswer(for:), chunkSize: 6, delay: .milliseconds(15))
        }
        return AIProviderRegistry.standard(disabled: disabled).merging(demo)
    }
}

func configure(_ app: Application, environment env: [String: String] = ProcessInfo.processInfo.environment) throws {
    app.http.server.configuration.hostname = env["HOST"] ?? "127.0.0.1"
    app.http.server.configuration.port = env["PORT"].flatMap(Int.init) ?? 8080
    let generator = StructuredGenerator(
        config: try AISetup.configSource(environment: env),
        registry: AISetup.registry(environment: env)
    )
    app.get("health") { _ in "ok" }
    try app.register(collection: AIRoutes(generator: generator))
}
