# ``AIHarnessCodex``

The OpenAI Codex CLI as a provider (`codex_cli`), macOS and Linux. Depends on the core only.

## Overview

``CodexCLIProvider`` runs `codex exec --json` with the machine's Codex login (ChatGPT plan or API key):
an ephemeral session in an empty temporary directory, a read-only sandbox, and `--output-schema` so the final
message is JSON matching the task's schema.

```swift
let registry = AIProviderRegistry(modules: [CodexModule()])
// config: { "id": "codex", "kind": "codex_cli", "model": "default" }   // or a model your plan offers
```

OpenAI structured outputs are strict, so the task's schema is rewritten: every property is listed in
`required`, optional ones become nullable, extra properties are forbidden.

`codex exec` reports whole messages, not token deltas: the answer arrives at once (no live preview). Tokens are
reported, cost is not — set `pricing` to estimate it. Not logged in → `unauthorized` ("run `codex login`"),
a model your account cannot use → `modelNotFound`.

## Topics

- ``CodexModule``
- ``CodexCLIProvider``
