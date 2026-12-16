# swift-ia-harness

[![CI](https://github.com/amine2233/swift-ia-harness/actions/workflows/ci.yml/badge.svg)](https://github.com/amine2233/swift-ia-harness/actions/workflows/ci.yml)
[![Docs](https://github.com/amine2233/swift-ia-harness/actions/workflows/pages.yml/badge.svg)](https://amine2233.github.io/swift-ia-harness/documentation/)

📖 **Documentation (DocC):** https://amine2233.github.io/swift-ia-harness/documentation/

The AI layer of [kanban-harness](https://github.com/amine2233/kanban-harness), extracted into a
reusable Swift package: ask **any** model for **one typed JSON object**, stream a live preview while it
types, validate the result, and know what it cost. Works on a server (Linux/macOS) and in an iOS app.

```
┌──────────── your feature ────────────┐
│ struct MyTask: StructuredTask        │  prompt + JSON Schema + parse()
└──────────────────┬───────────────────┘
                   ▼
        StructuredGenerator              resolve provider → build prompt → stream → validate → price
                   ▼
   AIProviderRegistry ← modules          AnyLanguageModel (Apple, Anthropic, Gemini, Ollama, OpenAI-compatible, HF,
                                         OpenRouter, LiteLLM) · Claude Code CLI · Codex CLI · Antigravity CLI · yours
```

| Product | Depends on | What |
| --- | --- | --- |
| `AIHarness` | Foundation | `StructuredTask`, `StructuredGenerator`, `AIProvider`, `AIProviderModule`/`AIProviderDescriptor`, `AIProviderRegistry`, `AIConfig` (+ file/env/`.env` sources), pricing, `GenerationError`/`GenerationPolicy` (typed errors, retries, deadlines), `AILogger` (logging protocol), `JSONCompleter` (partial JSON), `JSONExtractor`, `FakeProvider`, `PromptKit` |
| `AIHarnessAnyLanguageModel` | [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel), AsyncHTTPClient | `AnyLanguageModelModule`: `apple`, `anthropic`, `gemini`, `ollama`, `openai` (+ any compatible server: LM Studio, llama.cpp, vLLM, Groq, DeepSeek…; keyless on localhost/LAN), `huggingface`, `openrouter`, `litellm`. JSON Schema → guided generation, plain-text fallback |
| `AIHarnessClaudeCode` | core only | `ClaudeCodeModule`: `claude_code` (`claude -p`, macOS/Linux) |
| `AIHarnessCodex` | core only | `CodexModule`: `codex_cli` (`codex exec`, macOS/Linux) |
| `AIHarnessAntigravity` | core only | `AntigravityModule`: `antigravity` (Gemini via `agy --print`, macOS/Linux) |
| `AIHarnessProviders` | all of the above | re-exports them + `AIProviderRegistry.standard()` |
| `AIHarnessMCP` | MCP Swift SDK, `AIHarnessAnyLanguageModel` | `MCPToolSessionFactory`: MCP tools for the HTTP providers (stdio on macOS/Linux, HTTP everywhere), `MCPToolPolicy` |
| `AIHarnessSkills` | core only | `SKILL.md` skills: sources (`.agents/skills` from `$HOME` to the project, folders, app bundle, memory), `SkillCatalog` + parametrable `SkillPolicy`, `task.with(skills:)` |
| `AIHarnessWire` | `AIHarness` | `GenerationFrame` SSE contract (`stage`/`text`/`partial`/`usage`/`result`/`error`) + SSE codec |
| `AIHarnessClient` | `AIHarnessWire` | `GenerationClient`: URLSession client that streams those frames (iOS/macOS; buffered on Linux) |

## What changed vs. kanban-harness

- **Domain-free.** `AssistantService.streamTicket(project:boardId:…)` became the generic
  `StructuredGenerator.stream(_ task: some StructuredTask)`. The ticket use case now lives in
  [`Examples/TicketDraftKit`](Examples/TicketDraftKit) as one `StructuredTask`.
- **Generic providers.** `AnyLanguageModelProvider` used to hard-code the ticket `@Generable` type; it now
  decodes the request's JSON Schema into a `GenerationSchema`, so every task gets guided generation.
- **Open provider kinds.** `AIProviderKind` is an extensible string type: register your own gateway with
  `registry.register("my_gateway") { … }`. `.fake` is built in for demos and tests.
- **Config** is `Codable` (`{"default": …, "providers": […]}`), read through an `AIConfigSource` on
  every call (static, or a file re-read live) with `AI_PROVIDERS_<ID>_API_KEY` env overrides.
- **Stable error codes** (`AI_NOT_CONFIGURED`, `AI_PROVIDER_NOT_FOUND`, `AI_PROVIDER`, `AI_BAD_OUTPUT`,
  `AI_INVALID_INPUT`) instead of the dashboard's `ServiceError`.
- Not extracted (yet): the OAuth/PKCE browser sign-in (HF/OpenRouter). The hook is there:
  `StructuredGenerator(…, refreshCredential:)` renews a credential before each call.

## Use it

```swift
.package(url: "https://github.com/amine2233/swift-ia-harness.git", branch: "main")
```

```swift
import AIHarness
import AIHarnessProviders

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
    // parse(_:) comes for free when Output is Decodable — override it to validate
}

let config = try AIConfig(providers: [
    AIProviderConfig(id: "claude", kind: .anthropic, name: "Claude", model: "claude-sonnet-5-5",
                     apiKey: ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"],
                     pricing: AIPricing(inputPerMillion: 3, outputPerMillion: 15))
])
let generator = StructuredGenerator(config: StaticAIConfigSource(config), registry: .standard())

for try await event in generator.stream(SentimentTask(text: "I love it")) {
    switch event {
    case let .stage(stage): print(stage.step, stage.detail ?? "")
    case let .partial(json): print("so far:", json)          // live preview
    case let .result(done): print(done.output, done.usage.costUSD ?? 0)
    case .text, .usage: break
    }
}
// or: let done = try await generator.generate(SentimentTask(text: "…"))
```

## Providers are modules

Each provider family is its own product and an `AIProviderModule` (its kinds are described by
`AIProviderDescriptor`s: transport, whether a key is needed — and whether it becomes optional on a local
network —, free or not, default base URL). Compose what you need, or take everything:

```swift
let all = AIProviderRegistry.standard(logger: logger)                               // AIHarnessProviders
let cliOnly = AIProviderRegistry(modules: [ClaudeCodeModule(), CodexModule()])      // no AnyLanguageModel
let custom = AIProviderRegistry(modules: [AnyLanguageModelModule(), MyGatewayModule()], logger: logger)
```

| Kind | Example config | Tested here |
| --- | --- | --- |
| `openai` (cloud) | `model: gpt-5.4-mini`, `api_key_env: OPENAI_API_KEY` | error paths (no credits → `AI_QUOTA_EXCEEDED`, bad key, bad model) |
| `openai` (compatible) | `base_url: https://api.deepseek.com/v1`, `model: deepseek-flash` | ✅ JSON + streaming |
| `openai` (local, no key) | `base_url: http://localhost:1234/v1` (LM Studio), `timeout: 1500`, `first_token_timeout: 900` | ✅ (LM Studio-compatible server; Bonsai 2.5 in LM Studio) |
| `litellm` | `model: <proxy model name>`, key = LiteLLM virtual/master key (optional on localhost) | ✅ real proxy in front of DeepSeek |
| `claude_code` | `model: sonnet` | ✅ (cost reported by the CLI) |
| `codex_cli` | `model: default` | ✅ (no live preview: `codex exec` returns whole messages) |
| `antigravity` | `model: gemini-4-neon-low` (`agy models`) | ✅ |
| `anthropic`, `gemini`, `huggingface`, `openrouter` | `api_key_env: …` | missing-key path only (no keys on the test machine) |
| `ollama` | `model: llama3.2` | refused-connection path (fails in ~1 s) |

Timeouts are parameters: per provider (`timeout`, `first_token_timeout`, seconds) and as generator defaults
(`GenerationPolicy`; the Vapor example reads `AI_TIMEOUT`, `AI_FIRST_TOKEN_TIMEOUT`, `AI_MAX_ATTEMPTS`,
`AI_MAX_PROMPT_CHARS`, `0` = no limit). CLI providers use the provider `timeout` for their process too.

## Skills

Skills are `SKILL.md` folders (the Claude Code / Codex convention). The server owns its catalog; clients only
send **names**:

- **Server** (Vapor example): `.agents/skills` from `$HOME` down to the working directory (closest wins), plus
  `SKILLS_DIRS`; `SKILLS_DEFAULTS` (default `ticket-writing`) apply to every draft, `SKILLS_REQUESTABLE` lists
  what a client may add (`{"idea": "...", "skills": ["given-when-then"]}`), `SKILLS_MAX` / `SKILLS_MAX_CHARS`
  bound a selection. `GET /api/ai/skills` lists them. Unknown or forbidden names → 422.
- **iOS**: skills shipped in the app (`Resources/Skills`), plus the user's own (Settings › Skills: write, import a
  `SKILL.md`, enable/disable; rules: allow my own skills, max per draft). In Server mode the same screen lists the
  server's skills and sends the enabled names.

`task.with(skills:)` puts them in the instructions, so they work with every provider, CLIs included.

## Models: list and pick

Every module lists its vendor's models (`AIProviderModule.listModels`): `GET /models` for the OpenAI protocol
(OpenAI — text models only —, DeepSeek, LM Studio, vLLM, LiteLLM, OpenRouter, Hugging Face), `/api/tags` for
Ollama, the Anthropic and Gemini model APIs, `agy models` for Antigravity, aliases for Claude Code
(`sonnet`, `opus`, `haiku`), `default` (+ your list) for Codex.

```swift
let models = try await generator.models(providerId: "deepseek")          // default first
let draft = try await generator.generate(task, providerId: "deepseek", model: "deepseek-v4-pro")
```

A provider's `models: [...]` restricts what callers may pick (unset = anything the vendor lists, `[]` = only
its `model`); anything else → `AI_INVALID_INPUT` (422). Vapor: `GET /api/ai/providers/{id}/models` and
`{"provider": "deepseek", "model": "deepseek-v4-pro", ...}` in the draft request. iOS: the provider settings
fetch the list (Direct mode), Settings › Server model picks the server's provider and model (Server mode).

## MCP servers

MCP servers are declared in `.mcp.json`, the Claude Code format, with Claude-like scopes: `~/.mcp.json` (user) <
`<project>/.mcp.json` (project) < explicit files (`MCPConfigSource`, Vapor: `MCP_CONFIG`, `MCP_PROJECT_DIR`).
`${VAR}` / `${VAR:-default}` are expanded from the environment, so secrets stay out of the file.

```json
{ "mcpServers": {
    "board":  { "command": "python3", "args": ["board_mcp.py"], "env": { "TOKEN": "${BOARD_TOKEN}" } },
    "notion": { "type": "http", "url": "https://mcp.notion.com/mcp", "headers": { "Authorization": "Bearer ${NOTION_TOKEN}" } } } }
```

A provider opts in with `mcp_servers: [board]` (none by default). Status:

| Provider | MCP | How |
| --- | --- | --- |
| `claude_code` | ✅ tested | temporary `--mcp-config` + `--strict-mcp-config`, only `mcp__<server>` tools allowed, built-in tools stay off |
| `codex_cli` | ✅ tested | `-c mcp_servers.<name>.*`, that server's tools pre-approved, read-only sandbox |
| `antigravity` | not yet (clear error) | |
| HTTP providers (Anthropic, OpenAI-compatible, Gemini, Ollama, LiteLLM, Apple…) | ✅ tested with DeepSeek | `AIHarnessMCP`: MCP Swift SDK + AnyLanguageModel tool loop, tools named `<server>__<tool>`, max tool calls per generation (8) |

Unreachable servers fail fast with `AI_TOOL_FAILED`; a tool's error result goes back to the model. On iOS,
Settings › MCP servers lists the app's bundled `mcp.json` and the user's own remote servers (token in the
Keychain); each provider enables the servers it may use.

Logs show which server/tool was called and its status, never arguments or results.

## Error handling

Every failure ends as a `GenerationError` with a stable `code`, `isRetryable`, `retryAfter` and a
`recoverySuggestion`:

| Code | When | Vapor status |
| --- | --- | --- |
| `AI_INVALID_INPUT` | empty/oversized input, rejected by the task | 422 |
| `AI_NOT_CONFIGURED` / `AI_PROVIDER_NOT_FOUND` / `AI_CONFIG_INVALID` | setup problems | 503 / 404 / 500 |
| `AI_UNAUTHORIZED` | missing/invalid key (checked before calling when the kind needs one) | 502 |
| `AI_RATE_LIMITED` | 429 throttling, with `retry_after` | 429 + `Retry-After` |
| `AI_QUOTA_EXCEEDED` | no credits / billing (402, `insufficient_quota`): never retried | 502 |
| `AI_MODEL_NOT_FOUND` / `AI_INVALID_REQUEST` | unknown/retired model, request refused by the vendor | 502 |
| `AI_TIMEOUT` / `AI_NETWORK` | no first token / no answer in time, vendor unreachable | 504 / 502 |
| `AI_BAD_OUTPUT` / `AI_PROVIDER` | answer failed validation, other vendor failure | 502 |

`GenerationPolicy` sets the first-token and total deadlines, the prompt-size limit, and retries transient
failures with exponential backoff + jitter (honouring `Retry-After`) — only while nothing has been streamed.
Providers classify HTTP/`URLError`/CLI failures (`AIProviderError.classify`); vendor JSON error bodies are
reduced to their message. Clients add `NETWORK_OFFLINE`, `NETWORK_TIMEOUT`, `SERVER_UNREACHABLE`, `TLS_ERROR`,
`HTTP_<status>`, `PROTOCOL_ERROR`, `INCOMPLETE_STREAM`. The Vapor example validates bodies (400/413/422) and
returns an `ErrorDTO` for every failure; the iOS example shows the message, the suggestion and Retry /
Settings / Server URL / Edit buttons.

## Logging

Each part logs through the `AILogger` protocol (no logging dependency in the library) under its own source:
`AIHarness.Generator`, `AIHarness.Providers`, `AIHarness.Providers.ClaudeCode`, `AIHarness.Client`. Only ids,
models, sizes, timings, tokens, costs and error codes are logged — never prompts, answers or keys.

[`Examples/HarnessLogging`](Examples/HarnessLogging) implements it with **swift-log** and fans out to several
destinations at once:

| Destination | Type |
| --- | --- |
| console | `StreamLogHandler` (or Vapor's `ConsoleLogger` via `.custom`) |
| file | `FileLogHandler` + `LogFileWriter`: rotation by size, text or JSON lines, one entry per line |
| Apple unified logging | `OSLogHandler` (Console.app, Xcode, `log stream`) |
| memory | `MemoryLogHandler` + `LogBuffer` (in-app viewer, bug reports) |
| anything | `.custom { label, level in … }` |

```swift
LoggingSetup.bootstrap([.console, .file(try LogFileWriter(url: logURL), format: .jsonLines)], level: .info)
let ai = SwiftLogAILogger(label: "ai")
let generator = StructuredGenerator(config: source, registry: .standard(logger: ai), logger: ai)
```

- **Vapor:** console + `logs/ticket-server.log` (`LOG_FILE`, `LOG_FORMAT=json`, `LOG_MAX_BYTES`, `LOG_MAX_FILES`,
  level from `LOG_LEVEL` / `--log`). A file that cannot be opened falls back to the console with a warning.
- **iOS:** OSLog + `Library/Logs/TicketDrafter/app.log` + memory; **Settings › Logs** shows them live, filters by
  level, shares the file, clears.

## Swift versions, platforms and traits

Optional features are gated like AnyLanguageModel: by compiler version, SDK and package traits — everything else
compiles everywhere (Swift 6.3+, Linux, macOS, iOS, visionOS). `AIHarnessFeatures.compiled` tells what a build has.

| Kind / feature | Compiled when |
| --- | --- |
| everything not listed below | always |
| `apple` (on-device) | `canImport(FoundationModels)` — Apple SDK 26+ |
| `apple_pcc` (Private Cloud Compute) | `canImport(FoundationModels) && compiler(>=6.4) && !os(tvOS)` |
| `mlx`, `llama`, `coreml` (in-process models) | traits `MLX`, `Llama`, `CoreML` (off by default, Apple only) |
| HTTP transport | trait `AsyncHTTPClient` (**on by default** — keep it when listing traits: `["AsyncHTTPClient", "MLX"]`, otherwise SwiftPM fails to resolve, SPM#9286) |

```sh
swift build --traits MLX,Llama          # or .package(..., traits: ["MLX"])
mise run build-swift 6.1                # build with another Swift toolchain (Linux)
mise run build-ios                      # iOS Simulator build (macOS + Xcode)
```

**Xcode app projects cannot enable traits** on a package: use a local package as a shim (the iOS example's
`TicketDrafterFeature` does it — set `defaultHarnessTraits` in its `Package.swift`, or `HARNESS_TRAITS=Llama,MLX`
for command-line builds). Step by step in DocC › Swift versions, platforms and traits.

Minimum toolchain: **Swift 6.3 everywhere** (`swift-tools-version: 6.3`; Xcode 26.4+ on Apple platforms), because
AnyLanguageModel 1.x — which the harness uses since 2026-12-16 — requires it. Swift 6.2 and older are not supported
(the last harness commit for Swift 6.2 is `ed79ddb`, on AnyLanguageModel 0.16; see DocC › Architecture decisions).

CI: `ci.yml` (tests, Linux Swift 6.3.3 + macOS Xcode 26.6 / Swift 6.3.3) and `compat.yml` (Swift 6.4.3 on Linux, traits on macOS,
iOS Simulator with and without traits). Details: DocC › Swift versions, platforms and traits.

## Known limitations / TODO

- **Re-test on macOS with Swift 6.4 (Xcode with the iOS/macOS 27 SDK).** CI's macOS job runs on `macos-26`
  (Xcode 26.6, Swift 6.3.3), so AnyLanguageModel's `compiler(>=6.4)` code — FoundationModels 27 APIs such as
  `DynamicInstructions`, Apple Private Cloud Compute, Foundation Models conformers — is not compiled there.
  Switch `macos-runner` in `.github/workflows/ci.yml` (and run `mise run test` locally) once a runner/Xcode with
  Swift 6.4 is available. Note: with a swift.org 6.4 toolchain on an older Xcode SDK the build fails
  (these APIs are missing from the SDK) — the Xcode toolchain and SDK must match.
- The SwiftUI views of the iOS example are only compiled by the macOS CI job (not on Linux).
- GitHub Pages needs a public repository or a paid plan.

## AnyLanguageModel: used today

| Feature | Use here |
| --- | --- |
| one API for every model | all HTTP/Apple kinds go through `AnyLanguageModelProvider` |
| guided generation | task JSON Schema → `GenerationSchema` (no `@Generable` type), plain-text fallback |
| streaming snapshots | live partial preview |
| tool calling + execution delegate | MCP tools, tool-call limit, logging; two phases (tools, then schema) for grammar backends (Ollama, llama.cpp) |
| token usage, `maximumResponseTokens` | cost, `max_tokens` |
| `AsyncHTTPClient`, injectable client | fast failures on refused connections |
| traits `MLX` / `Llama` / `CoreML` | forwarded: kinds `mlx`, `llama`, `coreml` |

Partly: cached tokens (no cache-discounted pricing), generation options beyond `max_tokens`. Details:
DocC › AIHarnessAnyLanguageModel › What AnyLanguageModel brings.

## Roadmap: what AnyLanguageModel offers that is not used yet

Ordered by impact (1–3 first):

1. **Visible reasoning** — stream the model's reasoning as a "thinking" stage: shows that slow reasoning models
   (Bonsai, DeepSeek) are working instead of staying silent, and lets UIs display it. Upstream, only the
   Anthropic provider surfaces reasoning so far.
2. **In-app local models, no LM Studio** — AnyLanguageModel's `Llama` (GGUF, e.g. Bonsai), `MLX` (Apple
   silicon, Mac and recent iPhones) and `CoreML` traits, as separate products (`AIHarnessLlama`,
   `AIHarnessMLX`…) because their dependencies are heavy.
3. **Image input** — draft a ticket from a screenshot or a photo (iOS camera/photos) with vendors that accept
   images (OpenAI, Anthropic, Gemini…).
4. **Multi-turn sessions** — keep the transcript to refine a draft ("split it", "more formal") instead of
   starting over.
5. **Native Swift tools** — expose app functions (read the current board, search existing tickets) as tools,
   without an MCP server.
6. **Dynamic instructions** — change instructions and tools per request from app state (active board, enabled
   skills) without rebuilding the session.
7. **Vendor-specific options** — OpenAI reasoning effort, Anthropic thinking budget, temperature, seed… exposed
   per provider in the config (`GenerationOptions[custom:]`).
8. **Exact cost with caching** — use cached-token counts for cache-discounted pricing (Anthropic, OpenAI).
9. **Apple Private Cloud Compute** — Apple's larger server model with on-device-grade privacy (iOS/macOS 27 and
   an entitlement; needs the Swift 6.4 toolchain, see Known limitations).
10. **Open Responses API** — the newer response format some vendors expose (OpenAI, OpenRouter…).

Also pending: MCP for the Antigravity CLI, OAuth sign-in (Hugging Face, OpenRouter), publishing the DocC site.

## Design decisions

Clean architecture with dependency inversion: the core declares protocols (providers and modules, config sources,
HTTP transport, logger, skill sources, tool sessions…), modules implement them, apps/servers inject them — every
side effect can be replaced or faked in tests. For HTTP, `AIHTTPTransport` has a URLSession implementation (core),
an AsyncHTTPClient one (trait) and a fake; `GenerationClient` and model listing depend only on the protocol.

The reasons behind the structure — dependency-free core, provider modules, typed errors and retries, secrets and
logging rules, skills ownership, MCP scopes, what was not adopted — are recorded in the DocC article
[Architecture decisions](Sources/AIHarness/AIHarness.docc/ArchitectureDecisions.md).

## Documentation

DocC catalogs live next to each module (`Sources/*/*.docc`: getting started, configuration & secrets, error
handling, logging, wire format). `mise run build_documentations` builds the combined docs of the four modules
into `./public`; [`.github/workflows/pages.yml`](.github/workflows/pages.yml) (shared `ci-shared` Pages workflow)
publishes them on every push to `main`: https://amine2233.github.io/swift-ia-harness/documentation/

Locally: `mise run build_documentations --serve`, then http://localhost:8000/swift-ia-harness/documentation/.

## Examples

| Folder | What |
| --- | --- |
| [`Examples/HarnessLogging`](Examples/HarnessLogging) | `AILogger` → swift-log, with console, rotating file, OSLog and in-memory destinations. Used by the backend and the app. |
| [`Examples/TicketDraftKit`](Examples/TicketDraftKit) | The shared use case: `DraftTicketTask` (prompt, schema, lenient parse, partial preview) + `DraftTicketRequest`. Core-only dependency. |
| [`Examples/VaporBackend`](Examples/VaporBackend) | Vapor 4 server. `GET /api/ai/providers`, `POST /api/tickets/draft` (JSON, or SSE with `Accept: text/event-stream`). Generic `respond(to:task:)` serves any task. |
| [`Examples/iOSApp`](Examples/iOSApp) | SwiftUI app. Same screen, four engines: **Server** (SSE via `GenerationClient`), **Direct** (your token from Settings › Providers, stored in the Keychain), **On device** (Apple Foundation Models through the same `DraftTicketTask`), **Demo** (fake provider, works in the simulator). |

### Backend

```sh
cd Examples/VaporBackend
swift run TicketServer                                   # demo provider only, :8080
ANTHROPIC_API_KEY=… swift run TicketServer               # + Anthropic (becomes default unless AI_DEFAULT=…)
AI_CONFIG=$PWD/config.example.yaml \
  AI_PROVIDERS_CLAUDE_API_KEY=… swift run TicketServer   # swift-configuration: YAML/JSON file + env overrides

curl -N -H 'Accept: text/event-stream' -H 'Content-Type: application/json' \
     -d '{"idea":"export the board as CSV"}' http://127.0.0.1:8080/api/tickets/draft
```

#### Tokens: `.env` or environment variables

Tokens never go in a config file. Put them in the environment or in a git-ignored `.env`
([`.env.example`](Examples/VaporBackend/.env.example)); a real environment variable always wins over `.env`:

```sh
cd Examples/VaporBackend
cp .env.example .env          # ANTHROPIC_API_KEY=sk-ant-…
swift run TicketServer        # anthropic provider appears, its token read from .env
```

The config says **which variable** holds a provider's token with `api_key_env`:

```yaml
claude:
  kind: anthropic
  model: claude-sonnet-5-5
  api_key_env: ANTHROPIC_API_KEY   # the name of the variable, not the token
```

Resolution, highest priority first: `AI_PROVIDERS_<ID>_API_KEY` (explicit per-provider override) → the variable named by
`api_key_env` → `api_key` in the file (discouraged). The lookup happens on every request, so editing `.env` or
exporting a new value rotates a key without a restart. `DOTENV_PATH` points at another file (default `.env`).

In code it is the same mechanism, outside Vapor too:

```swift
let config = try AIConfig(providers: [
    AIProviderConfig(id: "claude", kind: .anthropic, name: "Claude", model: "claude-sonnet-5-5",
                     apiKeyEnv: "ANTHROPIC_API_KEY")
])
// resolve now, from the process env layered over .env …
let resolved = config.resolvingSecrets(environment: try DotEnv.merged(file: URL(fileURLWithPath: ".env")))
// … or on every call:
let source = FileAIConfigSource(url: configURL, dotEnv: URL(fileURLWithPath: ".env"))
```

To point a provider at another variable, change `api_key_env` (config) or `apiKeyEnv:` (code); to use another
token for one run, export `AI_PROVIDERS_<ID>_API_KEY`.

#### Config with apple/swift-configuration

[`SwiftConfigurationAISource`](Examples/VaporBackend/Sources/TicketServer/SwiftConfigurationAISource.swift) is an
`AIConfigSource` built on [swift-configuration](https://github.com/apple/swift-configuration): a JSON or YAML file
([`config.example.yaml`](Examples/VaporBackend/config.example.yaml), [`config.example.json`](Examples/VaporBackend/config.example.json))
layered under `.env` and the environment variables, re-read on every request (edits apply live). Keys are flattened, so every
value can come from the environment and secrets never touch the file:

| Key | Env override |
| --- | --- |
| `ai.default_provider` | `AI_DEFAULT_PROVIDER` |
| `ai.provider_ids` (list) | `AI_PROVIDER_IDS=claude,local` |
| `ai.providers.claude.api_key` | `AI_PROVIDERS_CLAUDE_API_KEY` |
| `ai.providers.claude.api_key_env` | `AI_PROVIDERS_CLAUDE_API_KEY_ENV` |
| `ai.providers.claude.model` | `AI_PROVIDERS_CLAUDE_MODEL` |

A file is optional: `AI_CONFIG=/nonexistent.yaml AI_PROVIDER_IDS=box AI_PROVIDERS_BOX_KIND=ollama AI_PROVIDERS_BOX_MODEL=qwen3`
is a complete setup. Copy the file into your own server to reuse it — the core package stays free of the dependency.

Env: `HOST`, `PORT`, `AI_CONFIG`, `DOTENV_PATH`, `AI_TIMEOUT`, `AI_FIRST_TOKEN_TIMEOUT`, `AI_MAX_ATTEMPTS`, `SSE_KEEPALIVE` (seconds, default 15: a `: keep-alive` comment keeps quiet streams open — slow or reasoning models — and detects clients that left), `AI_DEFAULT`, `ANTHROPIC_API_KEY`/`ANTHROPIC_MODEL`,
`OPENAI_API_KEY`/`OPENAI_MODEL`/`OPENAI_BASE_URL`, `OLLAMA_MODEL`, `CLAUDE_CODE=1`, `AI_PROVIDERS_DISABLED=ollama,claude_code`.

### iOS app

```sh
cd Examples/iOSApp
xcodegen            # brew install xcodegen
open TicketDrafter.xcodeproj
```

**Settings › Providers › Token** (gear icon): each provider (Anthropic, OpenAI, Gemini preset; add others, e.g.
an OpenAI-compatible base URL or a local Ollama) has a **Token** field. Paste the key and tap **Save**: it goes to the
Keychain (this device only, never UserDefaults/iCloud); the row shows a key icon and the field a mask like `sk-a…9f3c`.
To change it, paste a new one and Save; **Remove token** deletes it. Pick the provider under **Default**, then choose
**Direct (your token)** in the model menu: the app calls the vendor itself with that token. Settings and Keychain are
read again on every draft, so a new token or default applies to the next one, no restart. A missing token gives
“No token for Anthropic: add one in Settings › Providers › Anthropic › Token”.

In code: `ProviderSettings` (list + default in UserDefaults, tokens in a `TokenStore` — `KeychainTokenStore` or
`InMemoryTokenStore`), and `LocalDraftEngine.direct(settings:)`, which builds a `StructuredGenerator` on
`settings.configSource`.

Or skip XcodeGen: new iOS App in Xcode → add local package `Examples/iOSApp/TicketDrafterFeature` →
replace the app file with `App/TicketDrafterApp.swift`. Pick the engine from the toolbar (cpu icon): Server, Direct, On device, Demo;
for **Server**, run the backend and use `http://127.0.0.1:8080` in the simulator (your Mac's LAN IP on a device,
with `HOST=0.0.0.0`). **On device** needs iOS 26 with Apple Intelligence enabled.

## Develop

Toolchain and tasks come from [`mise.toml`](mise.toml) (Swift 6.3.3 on Linux, executor, assay):

```sh
mise install
mise run test            # = test-core + test-examples (HarnessLogging, TicketDraftKit, Vapor backend, iOS feature module)
mise run test-core       # the package only
mise run lint            # assay: code + documentation
mise run format
mise run serve-example   # the Vapor backend on :8080
```

The iOS feature module's view model builds and is tested on Linux too; its SwiftUI views need an Apple platform.

Live tests (opt-in, never in CI) run the app's code paths against real services:

```sh
# 1. a server with real providers (tokens from .env, see Examples/VaporBackend)
cd Examples/VaporBackend && AI_CONFIG=config.example.yaml swift run TicketServer serve
# 2. Server mode + Direct mode (token set through ProviderSettings, like Settings › Providers › Token)
cd Examples/iOSApp/TicketDrafterFeature
TICKET_SERVER_URL=http://127.0.0.1:8080 \
LIVE_DIRECT_API_KEY=sk-… LIVE_DIRECT_BASE_URL=https://api.deepseek.com/v1 LIVE_DIRECT_MODEL=deepseek-flash \
swift test --filter LiveIntegrationTests
```

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) is a thin caller of the shared
[`amine2233/ci-shared`](https://github.com/amine2233/ci-shared) reusable workflow (`ci.yml@1.3.2`): it installs
mise and runs `mise run test` on macOS and Linux (Ubuntu 26.04), plus `mise run lint` and the PR-title check on
pull requests. Change what CI does by editing the mise tasks, not the workflow. Releases can be added the same
way with `semantic-release.yml` (the `release` task is already in `mise.toml`).
