# ``AIHarnessProviders``

The vendors: Apple on-device, Anthropic, OpenAI-compatible, Gemini, Ollama and the Claude Code CLI.

## Overview

``AIHarness/AIProviderRegistry/standard(claudeExecutable:disabled:logger:)`` registers every vendor this module
ships. Cloud and local backends go through [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel):
``AnyLanguageModelProvider`` decodes the task's JSON Schema into a guided-generation schema (no `@Generable`
type needed) and falls back to plain text + JSON extraction when a schema cannot be expressed.
``ClaudeCodeProvider`` (macOS, Linux) runs `claude -p` with the machine's Claude login.

```swift
let registry = AIProviderRegistry.standard(disabled: ["claude_code"], logger: logger)
    .merging(myOwnKinds)
```

Transport failures are classified into `AIProviderError` (unauthorized, rate limited, model not found,
timeout, network…), so the generator can retry what is transient and explain the rest.

| Kind | Needs | Notes |
| --- | --- | --- |
| `apple` | iOS/macOS 26 + Apple Intelligence | free, on device |
| `anthropic` | API key | |
| `openai` | API key (or none for local servers) | any OpenAI-compatible `base_url` |
| `gemini` | API key | |
| `ollama` | a running Ollama | free, local |
| `claude_code` | `claude` CLI signed in | macOS/Linux; `options.executable` overrides the path |

## Topics

- ``AnyLanguageModelProvider``
- ``ClaudeCodeProvider``
