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
            path: directory.appendingPathComponent("config.example.json").path, environment: [:]
        ).current()
        #expect(config.defaultProvider?.id == "claude")
        #expect(config.provider("local")?.model == "llama3.2")
    }

    @Test
    func environmentAloneIsEnoughAndBadKindsAreReported() async throws {
        let envOnly = try await SwiftConfigurationAISource(path: "/nonexistent.yaml", environment: [
            "AI_PROVIDER_IDS": "box",
            "AI_PROVIDERS_BOX_KIND": "ollama",
            "AI_PROVIDERS_BOX_MODEL": "qwen3"
        ]).current()
        #expect(envOnly.defaultProvider?.model == "qwen3")

        await #expect(throws: AIConfigError.self) {
            _ = try await SwiftConfigurationAISource(path: "/nonexistent.yaml", environment: [
                "AI_PROVIDER_IDS": "box"
            ]).current()
        }
    }
}
