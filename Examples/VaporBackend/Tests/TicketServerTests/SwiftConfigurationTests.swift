import AIHarness
import Foundation
import Testing
@testable import TicketServer

@Suite
struct SwiftConfigurationTests {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test
    func readsTheYAMLExampleWithEnvironmentOverrides() async throws {
        let source = SwiftConfigurationAISource(
            path: directory.appendingPathComponent("config.example.yaml").path,
            dotEnvPath: nil,
            environment: ["AI_PROVIDERS_CLAUDE_API_KEY": "sk-test", "AI_DEFAULT_PROVIDER": "local"]
        )
        let config = try await source.current()
        #expect(config.providers.map(\.id) == ["claude", "local", "groq", "cli"])
        #expect(config.defaultProviderId == "local")
        let claude = try #require(config.provider("claude"))
        #expect(claude.kind == .anthropic)
        #expect(claude.apiKey == "sk-test")
        #expect(claude.pricing?.outputPerMillion == 15)
        #expect(config.provider("groq")?.baseURL == "https://api.groq.com/openai/v1")
        #expect(config.provider("cli")?.kind == .claudeCode)
    }

    @Test
    func readsTheJSONExample() async throws {
        let config = try await SwiftConfigurationAISource(
            path: directory.appendingPathComponent("config.example.json").path, dotEnvPath: nil, environment: [:]
        ).current()
        #expect(config.defaultProvider?.id == "claude")
        #expect(config.provider("local")?.model == "llama3.2")
    }

    @Test
    func environmentAloneIsEnoughAndBadKindsAreReported() async throws {
        let envOnly = try await SwiftConfigurationAISource(path: "/nonexistent.yaml", dotEnvPath: nil, environment: [
            "AI_PROVIDER_IDS": "box",
            "AI_PROVIDERS_BOX_KIND": "ollama",
            "AI_PROVIDERS_BOX_MODEL": "qwen3"
        ]).current()
        #expect(envOnly.defaultProvider?.model == "qwen3")

        await #expect(throws: AIConfigError.self) {
            _ = try await SwiftConfigurationAISource(path: "/nonexistent.yaml", dotEnvPath: nil, environment: [
                "AI_PROVIDER_IDS": "box"
            ]).current()
        }
    }

    @Test
    func tokenComesFromDotEnvThroughApiKeyEnvAndTheProcessWins() async throws {
        let dotEnv = FileManager.default.temporaryDirectory.appendingPathComponent("ticket-\(UUID()).env")
        try "ANTHROPIC_API_KEY=from-dotenv\nGROQ_API_KEY=groq-dotenv\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dotEnv) }
        let yaml = directory.appendingPathComponent("config.example.yaml").path

        let fromFile = try await SwiftConfigurationAISource(path: yaml, dotEnvPath: dotEnv.path, environment: [:]).current()
        #expect(fromFile.provider("claude")?.apiKey == "from-dotenv")
        #expect(fromFile.provider("claude")?.apiKeyEnv == "ANTHROPIC_API_KEY")
        #expect(fromFile.provider("groq")?.apiKey == "groq-dotenv")
        #expect(fromFile.provider("local")?.apiKey == nil)

        let processWins = try await SwiftConfigurationAISource(
            path: yaml, dotEnvPath: dotEnv.path, environment: ["ANTHROPIC_API_KEY": "from-process"]
        ).current()
        #expect(processWins.provider("claude")?.apiKey == "from-process")

        let overrideWins = try await SwiftConfigurationAISource(
            path: yaml, dotEnvPath: dotEnv.path, environment: ["AI_PROVIDERS_CLAUDE_API_KEY": "override"]
        ).current()
        #expect(overrideWins.provider("claude")?.apiKey == "override")

        // rotating the key in .env applies on the next call, no restart
        try "ANTHROPIC_API_KEY=rotated\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        let rotated = try await SwiftConfigurationAISource(path: yaml, dotEnvPath: dotEnv.path, environment: [:]).current()
        #expect(rotated.provider("claude")?.apiKey == "rotated")
    }

    @Test
    func envOnlySetupResolvesTokensFromDotEnvOnEveryCall() async throws {
        let dotEnv = FileManager.default.temporaryDirectory.appendingPathComponent("ticket-\(UUID()).env")
        try "ANTHROPIC_API_KEY=first\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dotEnv) }
        let source = try AISetup.configSource(environment: ["DOTENV_PATH": dotEnv.path])
        #expect(try await source.current().provider("anthropic")?.apiKey == "first")
        try "ANTHROPIC_API_KEY=second\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        #expect(try await source.current().provider("anthropic")?.apiKey == "second")
        #expect(try await source.current().defaultProvider?.id == "anthropic")
    }

    @Test
    func timeoutsAreParameters() async throws {
        let policy = AISetup.policy(environment: ["AI_TIMEOUT": "600", "AI_FIRST_TOKEN_TIMEOUT": "0", "AI_MAX_ATTEMPTS": "3"])
        #expect(policy.timeout == .seconds(600))
        #expect(policy.firstTokenTimeout == nil)
        #expect(policy.maxAttempts == 3)
        #expect(AISetup.policy(environment: ["AI_TIMEOUT": "nope"]).timeout == GenerationPolicy.default.timeout)

        let yaml = FileManager.default.temporaryDirectory.appendingPathComponent("timeouts-\(UUID()).yaml")
        try """
        ai:
          provider_ids: [local]
          providers:
            local: { kind: openai, model: bonsai, base_url: "http://localhost:1234/v1", timeout: 1500, first_token_timeout: 900 }
        """.write(to: yaml, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: yaml) }
        let local = try #require(try await SwiftConfigurationAISource(path: yaml.path, dotEnvPath: nil, environment: [:]).current().provider("local"))
        #expect(local.timeoutSeconds == 1500)
        #expect(local.firstTokenTimeoutSeconds == 900)
        #expect(GenerationPolicy.default.applying(local).timeout == .seconds(1500))
    }
}
