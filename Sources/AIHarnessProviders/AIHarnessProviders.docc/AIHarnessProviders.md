# ``AIHarnessProviders``

Every provider module of the package in one import.

## Overview

`import AIHarnessProviders` re-exports the four provider modules and adds
``AIHarness/AIProviderRegistry/standard(claudeExecutable:codexExecutable:antigravityExecutable:disabled:logger:httpClient:mcp:)``:

```swift
let registry = AIProviderRegistry.standard(disabled: ["claude_code"], logger: logger)
```

Need less? Depend on the modules you use and compose them — each is its own product:

| Product | Module | Kinds | Pulls in |
| --- | --- | --- | --- |
| `AIHarnessAnyLanguageModel` | `AnyLanguageModelModule` | apple, anthropic, gemini, ollama, openai(-compatible), huggingface, openrouter, litellm | AnyLanguageModel, AsyncHTTPClient |
| `AIHarnessClaudeCode` | `ClaudeCodeModule` | claude_code | core only |
| `AIHarnessCodex` | `CodexModule` | codex_cli | core only |
| `AIHarnessAntigravity` | `AntigravityModule` | antigravity | core only |

```swift
// a server that only drives local CLIs: no AnyLanguageModel in the build
let registry = AIProviderRegistry(modules: [ClaudeCodeModule(), CodexModule(), AntigravityModule()])
```

Write your own module by conforming to `AIProviderModule`: declare `AIProviderDescriptor`s (name, transport,
whether a key is needed, free or not, default base URL) and build providers for them.

## Topics

- ``AIHarness/AIProviderRegistry``
