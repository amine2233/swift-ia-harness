# Configuration and secrets

Where providers are declared and where their API keys come from.

## Overview

An ``AIConfig`` lists ``AIProviderConfig``s and names a default. A generator reads it through an
``AIConfigSource`` on **every** call, so editing a file, rotating a key or changing the default applies to the
next request without a restart.

| Source | Use |
| --- | --- |
| ``StaticAIConfigSource`` | A fixed config built in code. |
| ``FileAIConfigSource`` | A JSON file (`{"default": …, "providers": [ … ]}`) + an optional `.env`. |
| Your own | Anything: a database, the Keychain (see the iOS example), apple/swift-configuration (see the Vapor example). |

## Keep tokens out of config files

A provider says **which environment variable** holds its key with `api_key_env` / ``AIProviderConfig/apiKeyEnv``:

```json
{ "id": "claude", "kind": "anthropic", "model": "claude-sonnet-5-5", "api_key_env": "ANTHROPIC_API_KEY" }
```

``AIConfig/resolvingSecrets(prefix:environment:)`` fills ``AIProviderConfig/apiKey``, highest priority first:

1. `AI_PROVIDERS_<ID>_API_KEY` — an explicit per-provider override;
2. the variable named by `api_key_env`;
3. `api_key` written in the config (discouraged).

``DotEnv`` reads a `.env` file; ``DotEnv/merged(file:environment:)`` layers the process environment over it
(a real variable always wins). ``FileAIConfigSource`` does both on every call.

A provider whose kind requires a key (``AIProviderKind/requiresAPIKey``) but has none fails fast with
``GenerationError/unauthorized(_:)`` naming the expected variable — no request is sent.
