# Getting started

Describe a feature as a task, configure a provider, run it.

## Add the package

```swift
.package(url: "https://github.com/amine2233/swift-ia-harness.git", branch: "main")
```

Depend on `AIHarness` (core) and `AIHarnessProviders` (vendors). Apps that talk to your own server instead
of a vendor add `AIHarnessClient`.

## Write a task

A ``StructuredTask`` owns everything specific to one feature: the instructions, the JSON Schema the answer must
satisfy, and how to turn the JSON into a typed, validated value.

```swift
struct Sentiment: Codable, Sendable { var label: String; var confidence: Double }

struct SentimentTask: StructuredTask {
    typealias Output = Sentiment            // Partial defaults to JSONValue
    let text: String
    let schemaName = "sentiment"
    let systemPrompt = "Classify the sentiment. " + PromptKit.dataFenceRule(tag: "text")
    let schema: JSONValue = [
        "type": "object", "required": ["label", "confidence"],
        "properties": ["label": ["type": "string", "enum": ["positive", "neutral", "negative"]],
                       "confidence": ["type": "number"]]
    ]
    func makePrompt() async throws -> String { PromptKit.fenced(text, tag: "text") }
}
```

User-supplied text goes through ``PromptKit/fenced(_:tag:budgetTokens:)`` so the model treats it as data,
never as instructions.

## Configure and run

```swift
let config = try AIConfig(providers: [
    AIProviderConfig(id: "claude", kind: .anthropic, name: "Claude", model: "claude-sonnet-5-5",
                     apiKeyEnv: "ANTHROPIC_API_KEY",
                     pricing: AIPricing(inputPerMillion: 3, outputPerMillion: 15))
]).resolvingSecrets()

let generator = StructuredGenerator(config: StaticAIConfigSource(config), registry: .standard())
let result = try await generator.generate(SentimentTask(text: "I love it"))
print(result.output.label, result.usage.costUSD ?? 0)
```

Use ``StructuredGenerator/stream(_:providerId:model:)`` instead of ``StructuredGenerator/generate(_:providerId:model:)``
to show progress: stages, raw text, partial values while the model writes, usage, then the result.

## Test without a model

Register ``FakeProvider`` under ``AIProviderKind/fake`` to script answers in tests, previews and demos.
