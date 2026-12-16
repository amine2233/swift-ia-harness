# Logging guide

One protocol for every part; any backend.

## Overview

The harness never depends on a logging library. Each part — ``StructuredGenerator``, the providers, the
Claude Code CLI provider, `GenerationClient` — takes an ``AILogger`` and logs under its own
``AILogSource`` (`AIHarness.Generator`, `AIHarness.Providers`, `AIHarness.Client`…). The default is
``NoopAILogger``.

```swift
let logger = PrintAILogger(minimumLevel: .debug)          // or your swift-log / OSLog adapter
let generator = StructuredGenerator(config: source, registry: .standard(logger: logger), logger: logger)
```

## What is logged

Ids, models, sizes, durations, token counts, costs, error codes, retries. **Never** prompts, model output or
API keys — tests assert it.

## Backends

- ``PrintAILogger`` — stderr lines, for scripts;
- ``RecordingAILogger`` — in memory, for tests;
- the `HarnessLogging` example package — `SwiftLogAILogger` (swift-log) fanned out to the console, a rotating
  file (text or JSON lines), Apple unified logging and an in-app buffer.

Implement ``AILogger/log(level:message:metadata:source:file:function:line:)`` and
``AILogger/minimumLevel`` for anything else.
