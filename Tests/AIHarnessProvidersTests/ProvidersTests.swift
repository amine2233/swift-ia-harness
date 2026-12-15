import AIHarness
import Foundation
import Testing
@testable import AIHarnessProviders

@Suite
struct ProvidersTests {
    @Test
    func standardRegistryKnowsTheBuiltInKinds() {
        let kinds = Set(AIProviderRegistry.standard().kinds)
        #expect(kinds.isSuperset(of: [.apple, .anthropic, .openai, .gemini, .ollama]))
        #expect(!AIProviderRegistry.standard(disabled: [.ollama]).kinds.contains(.ollama))
    }

    @Test
    func jsonSchemaBecomesAGenerationSchema() {
        let schema: AIHarness.JSONValue = [
            "type": "object",
            "required": ["title", "tags"],
            "properties": [
                "title": ["type": "string", "description": "Short title"],
                "priority": ["type": "string", "enum": ["low", "high"]],
                "tags": ["type": "array", "items": ["type": "string"]],
                "points": ["type": "integer"]
            ]
        ]
        #expect(AnyLanguageModelProvider.generationSchema(schema) != nil)
    }

    @Test
    func plainFallbackPutsTheSchemaInTheInstructions() {
        let request = CompletionRequest(system: "Be brief.", prompt: "p", schema: ["type": "object"])
        let instructions = AnyLanguageModelProvider.plainInstructions(request)
        #expect(instructions.hasPrefix("Be brief."))
        #expect(instructions.contains(#"{"type":"object"}"#))
    }

    @Test
    func refusedConnectionsFailFastAndAreClassified() async throws {
        let config = try AIProviderConfig(
            id: "down", kind: .ollama, name: "Down", model: "m", baseURL: "http://127.0.0.1:9"
        )
        let provider = try AIProviderRegistry.standard().make(config)
        let started = ContinuousClock.now
        do {
            for try await _ in provider.stream(CompletionRequest(system: "s", prompt: "p", schema: ["type": "object"])) {}
            Issue.record("expected a failure")
        } catch let error as AIProviderError {
            if case .network = error {} else { Issue.record("expected .network, got \(error)") }
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test
    func claudeCodeExitsAreClassified() {
        #expect(ClaudeCodeProvider.classifyExit(status: 1, stderr: "Invalid API key · Please run /login", executable: "claude")
            == .unauthorized("Invalid API key · Please run /login — run `claude` once to sign in"))
        if case .rateLimited = ClaudeCodeProvider.classifyExit(status: 1, stderr: "Claude usage limit reached", executable: "claude") {} else {
            Issue.record("expected rate limit")
        }
    }
}
