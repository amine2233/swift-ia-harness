# Architecture decisions

Why the package is shaped this way. Each entry: the decision, then the reason.

## Principle

**Clean architecture with dependency inversion everywhere it is possible.** The core declares the contracts
(protocols); infrastructure implements them in separate modules; the composition root (an app, a server) injects
the implementations. Every side effect is behind a protocol so it can be replaced and faked in tests:

| Contract (core) | Implementations |
| --- | --- |
| ``AIProvider`` / ``AIProviderModule`` | AnyLanguageModel vendors, Claude Code, Codex, Antigravity, ``FakeProvider`` |
| ``AIConfigSource`` | static, JSON file + `.env`, swift-configuration (Vapor), Settings + Keychain (iOS) |
| ``AIHTTPTransport`` | ``URLSessionHTTPTransport``, `AsyncHTTPClientHTTPTransport`, ``FakeHTTPTransport`` |
| ``AILogger`` | ``PrintAILogger``, ``RecordingAILogger``, swift-log (example), ``NoopAILogger`` |
| `SkillSource` (skills) | `.agents` folders, directories, bundles, in-memory |
| `AIToolSessionFactory` | MCP (`AIHarnessMCP`) |
| `TokenStore` (iOS example) | Keychain, in-memory |

The only exception is AnyLanguageModel's own transport type (`HTTPSession`), fixed by its trait; the harness
wraps the same connection pool behind ``AIHTTPTransport`` for its own calls.

## Core and modules

**The core (`AIHarness`) has no dependency beyond Foundation.** It defines the contracts — tasks, providers,
modules, configuration, errors, logging, `.mcp.json` — so a server, an app or a test can depend on it alone.

**Providers are modules, one product per dependency footprint** (`AIHarnessAnyLanguageModel`,
`AIHarnessClaudeCode`, `AIHarnessCodex`, `AIHarnessAntigravity`, `AIHarnessMCP`); `AIHarnessProviders` re-exports
them. A CLI-only server never builds AnyLanguageModel; an app without MCP never builds the MCP SDK.

**A kind is described, not hard-coded.** ``AIProviderDescriptor`` carries the transport, whether a key is needed
(and whether it becomes optional on a local network), pricing and the default base URL; the registry answers from
the installed modules.

## Generation

**One task = one JSON object.** A ``StructuredTask`` owns its prompt, schema and validation; the generator streams
partial JSON (``JSONCompleter``) so UIs can show a live preview, and validates the final answer.

**Configuration is read on every call.** Editing a file, a `.env` or the Keychain applies to the next request,
without a restart.

**Errors are typed and actionable.** Every failure becomes a ``GenerationError`` with a stable code, retryability
and a suggestion. Transient failures are retried with backoff — only while nothing has been streamed, so a client
never sees two half answers. Billing problems (`AI_QUOTA_EXCEEDED`) are never retried.

**Timeouts are parameters.** Generator defaults (``GenerationPolicy``), overridden per provider (`timeout`,
`first_token_timeout`): local reasoning models can think for minutes, cloud APIs should not.

**Servers keep quiet streams alive.** An SSE comment every few seconds keeps proxies from dropping a stream while
a model thinks, and reveals clients that left (their generation is cancelled).

## Secrets and privacy

**Secrets never live in configuration files.** A provider names its variable (`api_key_env`); values come from the
environment, a `.env`, or the Keychain on Apple platforms. `.mcp.json` uses `${VAR}` the same way.

**Logs never contain content.** Prompts, answers, tool arguments and results, keys: never logged — only ids,
models, sizes, timings, tokens, costs and error codes. Tests check it.

## Skills

**Skills follow the `SKILL.md` convention** (Claude Code, Codex), discovered in `.agents/skills` from `$HOME` down
to the working directory — only those folders, the closest wins.

**The server owns its catalog; clients send names.** Defaults per server/task, an allowlist of requestable names,
limits. A client never sends skill content: it would be an injection channel and would make results depend on
app versions. On iOS without a server, skills ship with the app and the user may add their own.

**Skills are injected in the instructions**, after the task's own rules, so they work with every provider,
CLIs included.

## MCP

**`.mcp.json` follows Claude Code's format and scopes** (user `~/.mcp.json` < project `.mcp.json` < explicit
files). There is no recursive lookup: MCP servers start processes, so where they come from must stay obvious.

**MCP is opt-in per provider** (`mcp_servers`). CLIs use their native support (Claude Code `--mcp-config` with only
those servers' tools allowed; Codex `-c mcp_servers.*` with those tools pre-approved). HTTP providers get the tools
through AnyLanguageModel's tool loop and the MCP Swift SDK, bounded by a tool-call limit. iOS uses remote
servers only.

## Models

**Each module lists its vendor's models; each provider may restrict the choice** (`models`). Clients pick a model
per request among those; anything else is rejected (422) before calling the vendor.

## Toolchain and AnyLanguageModel version

- **AnyLanguageModel 1.x (from 1.5.1), minimum Swift 6.3** (decided 2026-12-16). Every ALM 1.x release declares
  `swift-tools-version: 6.3`, so following ALM's stable line means dropping Swift 6.2. The upgrade from 0.16 needed
  no code change in the harness; tests and a live DeepSeek call were re-run on 1.5.1. Xcode 26.4+ (Swift 6.3) is
  already the norm on Apple platforms; on Linux use Swift 6.3.3 or later. A project stuck on Swift 6.2 must pin a
  harness commit from before this change (`ed79ddb`, AnyLanguageModel 0.16).

## Not adopted

- **The generated LiteLLM OpenAPI client**: its chat-completion request only declares `model` and `messages`
  (no `response_format`, no `stream`), so no structured output and no live preview. LiteLLM is served by the
  OpenAI-protocol `litellm` kind instead.
- **A swift.org toolchain on macOS CI**: it must match the Xcode SDK (FoundationModels), so macOS uses Xcode's Swift
  and mise installs Swift on Linux only.
  The macOS job runs on `macos-26` (Xcode 26.6, Swift 6.3.3): AnyLanguageModel's Swift 6.4 code paths
  (FoundationModels 27) are not compiled yet — **to re-test on macOS with Swift 6.4** when such a runner exists.
