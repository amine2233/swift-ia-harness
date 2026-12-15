import AIHarness
import AIHarnessProviders
import AIHarnessSkills
import AIHarnessWire
import Foundation
import HarnessLogging
import Logging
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
        // OpenAI renames/retires models often: no silent default, the model must be explicit.
        if initial["OPENAI_API_KEY"]?.isEmpty == false, let model = initial["OPENAI_MODEL"], !model.isEmpty {
            providers.append(try AIProviderConfig(
                id: "openai", kind: .openai, name: "OpenAI", model: model,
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

    /// Defaults for every provider, from the environment (seconds; a provider's own `timeout` /
    /// `first_token_timeout` in the config wins): `AI_TIMEOUT` (180), `AI_FIRST_TOKEN_TIMEOUT` (90),
    /// `AI_MAX_ATTEMPTS` (2), `AI_MAX_PROMPT_CHARS` (200000). `0` disables a timeout.
    static func policy(environment env: [String: String]) -> GenerationPolicy {
        func seconds(_ key: String, _ fallback: Duration?) -> Duration? {
            guard let raw = env[key], let value = Double(raw), value.isFinite, value >= 0 else { return fallback }
            return value == 0 ? nil : .seconds(value)
        }
        let defaults = GenerationPolicy.default
        return GenerationPolicy(
            timeout: seconds("AI_TIMEOUT", defaults.timeout),
            firstTokenTimeout: seconds("AI_FIRST_TOKEN_TIMEOUT", defaults.firstTokenTimeout),
            maxAttempts: env["AI_MAX_ATTEMPTS"].flatMap(Int.init) ?? defaults.maxAttempts,
            maxPromptCharacters: env["AI_MAX_PROMPT_CHARS"].flatMap(Int.init) ?? defaults.maxPromptCharacters
        )
    }

    /// The standard vendors + a `.fake` kind answering with a canned draft.
    /// `.mcp.json` scopes, like Claude Code: `~/.mcp.json` < `<cwd>/.mcp.json` < `MCP_CONFIG` (comma-separated files).
    static func mcp(environment env: [String: String]) -> MCPConfigSource {
        let explicit = (env["MCP_CONFIG"] ?? "").split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        return MCPConfigSource.standard(
            projectDirectory: URL(fileURLWithPath: env["MCP_PROJECT_DIR"] ?? FileManager.default.currentDirectoryPath),
            home: URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory()),
            explicit: explicit,
            environment: env
        )
    }

    static func registry(environment env: [String: String], logger: any AILogger = NoopAILogger()) -> AIProviderRegistry {
        let disabled = Set((env["AI_PROVIDERS_DISABLED"] ?? "").split(separator: ",").map { AIProviderKind(String($0)) })
        var demo = AIProviderRegistry(disabled: disabled)
        demo.register(.fake) { config in
            FakeProvider(config: config, respond: DraftTicketTask.demoAnswer(for:), chunkSize: 6, delay: .milliseconds(15))
        }
        return AIProviderRegistry.standard(disabled: disabled, logger: logger, mcp: mcp(environment: env)).merging(demo)
    }
}

func configure(_ app: Application, environment env: [String: String] = ProcessInfo.processInfo.environment) throws {
    app.http.server.configuration.hostname = env["HOST"] ?? "127.0.0.1"
    app.http.server.configuration.port = env["PORT"].flatMap(Int.init) ?? 8080
    // Every harness part logs through swift-log (console + file, see entrypoint), label "ai".
    var aiLogger = Logger(label: "ai")
    aiLogger.logLevel = app.logger.logLevel
    let ai = SwiftLogAILogger(aiLogger)
    let generator = StructuredGenerator(
        config: try AISetup.configSource(environment: env),
        registry: AISetup.registry(environment: env, logger: ai),
        policy: AISetup.policy(environment: env),
        logger: ai
    )
    // ErrorDTO for every failure (replaces Vapor's default ErrorMiddleware), plus request logging.
    app.middleware = .init()
    app.middleware.use(RouteLoggingMiddleware(logLevel: .info))
    app.middleware.use(ApiErrorMiddleware())

    app.get("health") { _ in "ok" }
    try app.register(collection: AIRoutes(
        generator: generator,
        skills: SkillsSetup.catalog(environment: env, logger: ai),
        keepAlive: .seconds(env["SSE_KEEPALIVE"].flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil } ?? 15)
    ))

    // Report configuration problems at boot instead of on the first request.
    let logger = app.logger
    let openAIWithoutModel = env["OPENAI_API_KEY"]?.isEmpty == false && (env["OPENAI_MODEL"] ?? "").isEmpty
        && (env["AI_CONFIG"] ?? "").isEmpty
    Task {
        if openAIWithoutModel { logger.warning("OPENAI_API_KEY is set but OPENAI_MODEL is not: the OpenAI provider is disabled") }
        do {
            let infos = try await generator.providerInfos()
            if infos.isEmpty { logger.warning("no AI provider configured") }
            for info in infos {
                logger.info("AI provider \(info.id): \(info.kind.rawValue) \(info.model)\(info.isDefault ? " (default)" : "")")
                if !info.isReady { logger.warning("AI provider \(info.id) has no API key: requests to it will fail with AI_UNAUTHORIZED") }
            }
        } catch {
            logger.error("AI configuration cannot be read: \(ErrorDTO(error).message)")
        }
    }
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
