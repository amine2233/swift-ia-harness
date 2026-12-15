import AIHarness
import AIHarnessProviders
import Foundation
import TicketDraftKit
import Vapor

/// Composition root: which config, which providers.
enum AISetup {
    /// Two setups, both reading tokens from the process environment or a `.env` file
    /// (`DOTENV_PATH`, default `.env`; the process environment wins):
    ///
    /// - `AI_CONFIG=/path/config.{yaml,json}` → apple/swift-configuration. Each provider
    ///   names its token variable with `api_key_env`; `AI_PROVIDERS_<ID>_API_KEY` overrides it.
    /// - otherwise providers come from well-known variables (`ANTHROPIC_API_KEY`,
    ///   `OPENAI_API_KEY`, `OLLAMA_MODEL`, `CLAUDE_CODE=1`), plus a `demo` fake provider
    ///   so the server works out of the box.
    ///
    /// Either way the token is looked up again on every request: edit `.env`, no restart.
    static func configSource(environment env: [String: String]) throws -> any AIConfigSource {
        let dotEnvPath = env["DOTENV_PATH"] ?? ".env"
        if let path = env["AI_CONFIG"], !path.isEmpty {
            return SwiftConfigurationAISource(path: path, dotEnvPath: dotEnvPath, environment: env)
        }
        let dotEnv = URL(fileURLWithPath: dotEnvPath)
        let initial = try DotEnv.merged(file: dotEnv, environment: env)
        var providers: [AIProviderConfig] = []
        if initial["ANTHROPIC_API_KEY"]?.isEmpty == false {
            providers.append(try AIProviderConfig(
                id: "anthropic", kind: .anthropic, name: "Anthropic",
                model: initial["ANTHROPIC_MODEL"] ?? "claude-sonnet-5-5",
                apiKeyEnv: "ANTHROPIC_API_KEY",
                pricing: AIPricing(inputPerMillion: 3, outputPerMillion: 15)
            ))
        }
        if initial["OPENAI_API_KEY"]?.isEmpty == false {
            providers.append(try AIProviderConfig(
                id: "openai", kind: .openai, name: "OpenAI", model: initial["OPENAI_MODEL"] ?? "gpt-5-mini",
                baseURL: initial["OPENAI_BASE_URL"], apiKeyEnv: "OPENAI_API_KEY"
            ))
        }
        if let model = initial["OLLAMA_MODEL"], !model.isEmpty {
            providers.append(try AIProviderConfig(id: "ollama", kind: .ollama, name: "Ollama", model: model))
        }
        if initial["CLAUDE_CODE"] == "1" {
            providers.append(try AIProviderConfig(
                id: "claude_code", kind: .claudeCode, name: "Claude Code",
                model: initial["CLAUDE_CODE_MODEL"] ?? "sonnet"
            ))
        }
        providers.append(try AIProviderConfig(id: "demo", kind: .fake, name: "Demo (no model)", model: "demo"))
        let config = try AIConfig(providers: providers, defaultProviderId: initial["AI_DEFAULT"])
        return EnvironmentResolvedSource(config: config, dotEnv: dotEnv, environment: env)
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

/// A fixed provider list whose tokens are resolved (`api_key_env`, `AI_PROVIDERS_<ID>_API_KEY`)
/// from the environment + `.env` on every call.
struct EnvironmentResolvedSource: AIConfigSource {
    let config: AIConfig
    let dotEnv: URL?
    let environment: [String: String]

    func current() async throws -> AIConfig {
        config.resolvingSecrets(environment: try DotEnv.merged(file: dotEnv, environment: environment))
    }
}
