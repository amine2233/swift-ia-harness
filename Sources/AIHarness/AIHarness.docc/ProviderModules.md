# Provider modules

Compose the vendors an app needs; add your own.

## Overview

Providers come in modules (``AIProviderModule``). A module declares the kinds it serves with
``AIProviderDescriptor``s — display name, ``AIProviderDescriptor/Transport`` (HTTP, CLI, on device, scripted),
whether a key is required (and whether it becomes optional on localhost or a private network), whether calls
are free, the default base URL — and builds an ``AIProvider`` for a configured instance.

``AIProviderRegistry/init(modules:disabled:logger:mcp:)`` installs modules; the registry then answers what the
generator and UIs need: ``AIProviderRegistry/make(_:)``, ``AIProviderRegistry/descriptors``,
``AIProviderRegistry/requiresAPIKey(_:)``, ``AIProviderRegistry/isFree(_:)``.

| Module (product) | Kinds |
| --- | --- |
| `AnyLanguageModelModule` (`AIHarnessAnyLanguageModel`) | apple, anthropic, gemini, ollama, openai, huggingface, openrouter, litellm |
| `ClaudeCodeModule` (`AIHarnessClaudeCode`) | claude_code |
| `CodexModule` (`AIHarnessCodex`) | codex_cli |
| `AntigravityModule` (`AIHarnessAntigravity`) | antigravity |

## Models

``AIProviderModule/listModels(for:context:)`` returns the vendor's models (the default implementation: only the
configured one). ``StructuredGenerator/models(providerId:)`` narrows them to the provider's ``AIProviderConfig/models``
allowlist and puts the configured model first; ``StructuredGenerator/stream(_:providerId:model:)`` runs a task on
another allowed model.

## A custom module

```swift
struct MyGatewayModule: AIProviderModule {
    var descriptors: [AIProviderDescriptor] {
        [AIProviderDescriptor(kind: "my_gateway", displayName: "My gateway", transport: .http, requiresAPIKey: true)]
    }

    func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
        MyGatewayProvider(config: config, logger: context.logger)   // conforms to AIProvider
    }
}

let registry = AIProviderRegistry(modules: [AnyLanguageModelModule(), MyGatewayModule()], logger: logger)
```

Ad-hoc kinds can also be registered with a closure: ``AIProviderRegistry/register(_:_:)-(AIProviderKind,_)``.
