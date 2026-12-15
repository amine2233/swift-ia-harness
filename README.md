# swift-ia-harness

[![CI](https://github.com/amine2233/swift-ia-harness/actions/workflows/ci.yml/badge.svg)](https://github.com/amine2233/swift-ia-harness/actions/workflows/ci.yml)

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
   AIProvider (registry by kind)         Apple on-device · Anthropic · OpenAI-compatible · Gemini · Ollama · Claude Code · Fake
```

| Product | Depends on | What |
| --- | --- | --- |
| `AIHarness` | Foundation | `StructuredTask`, `StructuredGenerator`, `AIProvider`, `AIProviderRegistry`, `AIConfig` (+ file/env sources), pricing, `JSONCompleter` (partial JSON), `JSONExtractor`, `FakeProvider`, `PromptKit` |
| `AIHarnessProviders` | [AnyLanguageModel](https://github.com/mattt/AnyLanguageModel) | `AIProviderRegistry.standard()`; any JSON Schema becomes a `GenerationSchema` (guided generation, no `@Generable` type needed), plain-text fallback otherwise; Claude Code CLI (macOS/Linux) |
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

## Examples

| Folder | What |
| --- | --- |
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

Env: `HOST`, `PORT`, `AI_CONFIG`, `DOTENV_PATH`, `AI_DEFAULT`, `ANTHROPIC_API_KEY`/`ANTHROPIC_MODEL`,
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

Toolchain and tasks come from [`mise.toml`](mise.toml) (Swift 6.4.3, executor, assay):

```sh
mise install
mise run test            # = test-core + test-examples (TicketDraftKit, Vapor backend, iOS feature module)
mise run test-core       # the package only
mise run lint            # assay: code + documentation
mise run format
mise run serve-example   # the Vapor backend on :8080
```

The iOS feature module's view model builds and is tested on Linux too; its SwiftUI views need an Apple platform.

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) is a thin caller of the shared
[`amine2233/ci-shared`](https://github.com/amine2233/ci-shared) reusable workflow (`ci.yml@1.3.2`): it installs
mise and runs `mise run test` on macOS and Linux (Ubuntu 26.04), plus `mise run lint` and the PR-title check on
pull requests. Change what CI does by editing the mise tasks, not the workflow. Releases can be added the same
way with `semantic-release.yml` (the `release` task is already in `mise.toml`).
