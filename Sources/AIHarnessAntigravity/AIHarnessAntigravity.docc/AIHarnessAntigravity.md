# ``AIHarnessAntigravity``

Gemini models through Google Antigravity's CLI (`antigravity`), macOS and Linux. Depends on the core only.

## Overview

``AntigravityProvider`` runs `agy --print` with the machine's Antigravity login, `--output-format stream-json`,
`--json-schema` and `--sandbox`, in a fresh temporary directory. Answer text streams as deltas (live preview);
the final `result` carries `structured_output` validated against the task's schema.

```swift
let registry = AIProviderRegistry(modules: [AntigravityModule()])
// config: { "id": "gemini", "kind": "antigravity", "model": "gemini-4-neon-low" }   // see `agy models`
```

For the Gemini **API** with a key, use the `gemini` kind of `AIHarnessAnyLanguageModel` instead.
Not signed in → `unauthorized` ("run `agy login`"), an unknown model → `modelNotFound`, exhausted quota →
`quotaExceeded`.

## Topics

- ``AntigravityModule``
- ``AntigravityProvider``
