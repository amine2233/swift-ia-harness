# What AnyLanguageModel brings

The AnyLanguageModel features this package uses, and what the others could bring.

## Used

| AnyLanguageModel feature | How swift-ia-harness uses it |
| --- | --- |
| One API for every model (`LanguageModel`, `LanguageModelSession`) | `AnyLanguageModelProvider` serves all HTTP and Apple kinds |
| Guided generation (`GenerationSchema`) | Each task's JSON Schema is decoded into a `GenerationSchema` — no `@Generable` type; plain text + JSON extraction when a schema cannot be expressed |
| Streaming snapshots | The live partial preview while the model writes |
| Tool calling + `ToolExecutionDelegate` | MCP tools for HTTP providers, a tool-call limit, logging (names/status only) |
| Token usage | Input/output tokens for cost |
| `GenerationOptions.maximumResponseTokens` | `max_tokens` per provider |
| `AsyncHTTPClient` trait, injectable `HTTPClient` | `HarnessHTTP`: refused connections fail in ~1 s instead of 60 s |
| Availability checks | Apple on-device model, Private Cloud Compute |
| Package traits (`MLX`, `Llama`, `CoreML`) | Forwarded by our traits: kinds `mlx`, `llama`, `coreml` |

Providers: `openai` protocol (OpenAI, DeepSeek, LM Studio, vLLM, LiteLLM, Hugging Face, OpenRouter), `anthropic`,
`gemini`, `ollama`, `apple`, `apple_pcc`, and the trait-gated in-process backends.

### Grammar-constrained backends and tools

Ollama and llama.cpp enforce a response schema with a grammar from the first token, so a model could never emit
a tool call while it is active. With tools, those kinds run in two phases on the same session: the model first
calls tools freely, then writes the final answer under the schema (the tool results are in the transcript).
Tested with Ollama and `qwen2.5:3b`: tool called and applied 4/4, valid JSON every time.

## Partly used

- **Token usage**: cached-token counts are not used yet — no cache-discounted pricing.
- **Generation options**: only `max_tokens`; temperature, seed and vendor options (`GenerationOptions[custom:]`:
  OpenAI reasoning effort, Anthropic thinking budget…) are not exposed.

## Not used yet — what they would bring

| AnyLanguageModel feature | What it would bring |
| --- | --- |
| Reasoning in the transcript | A "thinking" stage: slow reasoning models (Bonsai, DeepSeek) visibly working instead of silent; UIs can show it |
| Image inputs | Draft a ticket from a screenshot or a photo (iOS camera/photos) |
| Multi-turn sessions | Refine a draft ("split it", "more formal") instead of starting over |
| Dynamic instructions (Swift 6.4) | Instructions and tools that follow app state per request |
| Open Responses / OpenAI Responses variant | Newer response API of some vendors |
| Session usage accumulation | Total cost of a conversation |
| Foundation Models conformers (OS 27) | Plug any model that conforms to Apple's framework |
| Test models | Not needed: the core's `FakeProvider` covers tests and demos |

Ordered by impact, the first three are reasoning, in-process models in the app (traits) and image input.
