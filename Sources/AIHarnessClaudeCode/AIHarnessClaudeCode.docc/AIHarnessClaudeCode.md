# ``AIHarnessClaudeCode``

The Claude Code CLI as a provider (`claude_code`), macOS and Linux. Depends on the core only.

## Overview

``ClaudeCodeProvider`` runs `claude -p` headless with the machine's Claude login — no API key in the harness —
tools disabled, MCP isolated and `--json-schema` for validated structured output. `stream-json` with partial
messages gives a live preview; the CLI reports the real cost.

```swift
let registry = AIProviderRegistry(modules: [ClaudeCodeModule()])
// config: { "id": "cli", "kind": "claude_code", "model": "sonnet" }   // or opus, or a full model id
```

`options.executable` points at another binary. Failures are classified from the CLI's output: not logged in →
`unauthorized` ("run `claude` once to sign in"), usage limit → `rateLimited`, unknown model → `modelNotFound`.
Cancelling the run terminates the process; a run longer than the provider's timeout (180 s) is killed and
reported as `timeout`.

## Topics

- ``ClaudeCodeModule``
- ``ClaudeCodeProvider``
