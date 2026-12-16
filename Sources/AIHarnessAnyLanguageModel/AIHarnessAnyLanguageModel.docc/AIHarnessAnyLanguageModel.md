# ``AIHarnessAnyLanguageModel``

HTTP and on-device vendors through [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel).

## Overview

``AnyLanguageModelModule`` serves these kinds:

| Kind | Backend | Key | Default `base_url` |
| --- | --- | --- | --- |
| `apple` | Apple Foundation Models (iOS/macOS 26 + Apple Intelligence) | — | — |
| `anthropic` | Anthropic Messages API | required | `https://api.anthropic.com/v1` |
| `gemini` | Gemini API | required | `https://generativelanguage.googleapis.com/v1beta` |
| `ollama` | Ollama | — | `http://127.0.0.1:11434` |
| `openai` | OpenAI and any compatible server: LM Studio, llama.cpp, vLLM, LocalAI, Jan, Groq, Mistral, DeepSeek… | required, **optional on localhost/private networks** | `https://api.openai.com/v1` |
| `huggingface` | Hugging Face Inference Providers (router) | HF token | `https://router.huggingface.co/v1` |
| `openrouter` | OpenRouter | required | `https://openrouter.ai/api/v1` |
| `litellm` | a LiteLLM proxy | virtual/master key, optional when local | `http://localhost:4000/v1` |
| `apple_pcc` | Apple Private Cloud Compute (Swift 6.4+, FoundationModels 27) | — | — |
| `mlx` | MLX in-process (trait `MLX`) — `model`: Hugging Face id, `options.directory` | — | — |
| `llama` | llama.cpp in-process (trait `Llama`) — `model`: path to the `.gguf` | — | — |
| `coreml` | Core ML (trait `CoreML`) — `model`: path to the `.mlmodelc` | — | — |

Optional kinds are compiled only where possible — see ``AIHarnessFeatures``.

```swift
let registry = AIProviderRegistry(modules: [AnyLanguageModelModule()], logger: logger)
```

The task's JSON Schema is decoded into a guided-generation schema, so every `StructuredTask` gets structured
output and a live preview while the model streams; a schema ALM cannot express falls back to plain text +
JSON extraction.

``HarnessHTTP/client`` is the shared `HTTPClient`: a refused connection (Ollama not running, wrong `base_url`)
fails in about a second instead of the transport's 60-second connection retry loop. Pass your own with
``AnyLanguageModelModule/init(httpClient:only:tools:maxToolCalls:transport:)``; `only:` restricts the kinds.

HTTP failures are classified by `AIProviderError.classify`: 401/403 → unauthorized, 402/`insufficient_quota` →
quota exceeded (never retried), 429 → rate limited, unknown/retired model → model not found, refused/DNS/TLS →
network.

## Topics

### Articles

- <doc:AnyLanguageModelFeatures>

### Types

- ``AnyLanguageModelModule``
- ``AnyLanguageModelProvider``
- ``HarnessHTTP``
- ``AIHarnessFeatures``
