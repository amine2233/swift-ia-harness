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
}
