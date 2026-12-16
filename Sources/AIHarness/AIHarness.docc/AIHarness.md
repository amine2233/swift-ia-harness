# ``AIHarness``

Ask any language model for one typed JSON object, stream a live preview while it writes, validate the
answer, and know what it cost — on a server or in an app.

## Overview

`AIHarness` is the dependency-free core of swift-ia-harness. A feature describes *what* it wants as a
``StructuredTask`` (prompt, JSON Schema, validation); a ``StructuredGenerator`` runs it on whichever
provider the ``AIConfig`` names, streaming ``GenerationEvent``s and ending with a typed ``Generated`` value.

```swift
let generator = StructuredGenerator(config: StaticAIConfigSource(config), registry: .standard())
for try await event in generator.stream(SentimentTask(text: "I love it")) {
    switch event {
    case let .partial(json): print("so far:", json)
    case let .result(done): print(done.output, done.usage.costUSD ?? 0)
    default: break
    }
}
```

Vendors live in provider modules (`AIHarnessAnyLanguageModel`, `AIHarnessClaudeCode`, `AIHarnessCodex`,
`AIHarnessAntigravity`, or all of them via `AIHarnessProviders`); the streaming wire format in `AIHarnessWire`; a URLSession client in
`AIHarnessClient`.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:ArchitectureDecisions>
- <doc:PlatformsAndTraits>
- ``StructuredTask``
- ``StructuredGenerator``
- ``Generated``
- ``GenerationEvent``
- ``GenerationStage``

### Configuration and secrets

- <doc:Configuration>
- ``AIConfig``
- ``AIProviderConfig``
- ``AIProviderKind``
- ``AIPricing``
- ``AIConfigSource``
- ``StaticAIConfigSource``
- ``FileAIConfigSource``
- ``DotEnv``

### Errors and resilience

- <doc:ErrorHandling>
- ``GenerationError``
- ``GenerationPolicy``
- ``AIProviderError``
- ``AIConfigError``

### Logging

- <doc:LoggingGuide>
- ``AILogger``
- ``AILogLevel``
- ``AILogSource``
- ``ScopedAILogger``
- ``NoopAILogger``
- ``PrintAILogger``
- ``RecordingAILogger``

### Providers and modules

- <doc:ProviderModules>
- ``AIProviderModule``
- ``AIProviderDescriptor``
- ``AIProviderContext``
- ``AIModelInfo``
- ``MCPConfig``
- ``MCPServerSpec``
- ``MCPConfigSource``
- ``AIProvider``
- ``AIProviderRegistry``
- ``CompletionRequest``
- ``CompletionEvent``
- ``CompletionResult``
- ``CompletionUsage``
- ``FakeProvider``

### HTTP

- ``AIHTTPTransport``
- ``AIHTTPRequest``
- ``AIHTTPResponse``
- ``AIHTTPResponseHead``
- ``URLSessionHTTPTransport``
- ``FakeHTTPTransport``

### JSON utilities

- ``JSONValue``
- ``JSONCompleter``
- ``JSONExtractor``
- ``PromptKit``
