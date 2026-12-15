# ``AIHarnessMCP``

MCP tools for the HTTP providers (Anthropic, OpenAI-compatible, Gemini, Ollama, LiteLLM, Apple on-device…).

## Overview

``MCPToolSessionFactory`` connects to the MCP servers a provider lists (`mcp_servers` in its config, declared in
`.mcp.json`) with the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk), turns every tool
into an AnyLanguageModel tool named `<server>__<tool>`, and lets the model call them during the generation;
the connections are closed when the generation ends.

```swift
let registry = AIProviderRegistry(
    modules: [AnyLanguageModelModule(tools: MCPToolSessionFactory())],
    logger: logger,
    mcp: MCPConfigSource.standard()          // ~/.mcp.json < ./.mcp.json < explicit files
)
// AIProviderRegistry.standard(mcp:) installs it already.
```

``MCPToolPolicy`` (parameters): `allowStdio` (local process servers — off on iOS, where apps cannot spawn
processes), `connectTimeout`, `maxToolsPerServer`. The provider bounds tool calls per generation
(`AnyLanguageModelModule(maxToolCalls:)`, default 8: past the limit the model is told to answer).

Failures: a server that cannot be started or reached fails the run with `AI_TOOL_FAILED` before any token is
spent; an error *result* from a tool is handed back to the model, which can recover. Logs carry server, tool,
status and timings — never arguments or results.

The CLI providers do not need this module: Claude Code and Codex get the same servers through their own MCP
support (see `AIHarnessClaudeCode`, `AIHarnessCodex`).

## Topics

- ``MCPToolSessionFactory``
- ``MCPToolPolicy``
