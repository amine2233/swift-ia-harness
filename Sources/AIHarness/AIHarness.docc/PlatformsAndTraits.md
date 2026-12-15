# Swift versions, platforms and traits

What compiles where, and how optional features are switched on.

## Overview

Like AnyLanguageModel, optional features depend on the compiler, the SDK and package traits; the rest
compiles everywhere. `AIHarnessFeatures.compiled` (in `AIHarnessAnyLanguageModel`) reports what a build has, and
kinds whose feature is missing are not served (a config using one fails with "not available in this build").

| | Swift 6.1–6.3 | Swift 6.4+ |
| --- | --- | --- |
| Core, skills, wire, client, CLI providers, MCP | ✅ Linux, macOS, iOS, visionOS | ✅ |
| HTTP providers (Anthropic, OpenAI-compatible, Gemini, Ollama, LiteLLM…) | ✅ everywhere | ✅ |
| `apple` — Apple on-device (FoundationModels) | Apple SDK 26+ | Apple SDK 26+ |
| `apple_pcc` — Private Cloud Compute | — | Apple SDK with FoundationModels 27 (iOS/macOS 27) |
| `mlx` — MLX in-process | trait `MLX`, Apple only | trait `MLX`, Apple only |
| `llama` — llama.cpp GGUF in-process | trait `Llama`, Apple only | trait `Llama`, Apple only |
| `coreml` — Core ML language model | trait `CoreML`, Apple only | trait `CoreML`, Apple only |

## Traits

Traits are off by default (their dependencies are heavy):

```swift
.package(url: "https://github.com/amine2233/swift-ia-harness.git", branch: "main", traits: ["MLX", "Llama"])
```

or `swift build --traits MLX,Llama,CoreML`. They are forwarded to AnyLanguageModel's traits of the same names.

## Compile guards

Code depending on a newer compiler or SDK uses the same guards as AnyLanguageModel, so it is compiled out
where unsupported instead of breaking the build:

```swift
#if canImport(FoundationModels) && compiler(>=6.4) && !os(tvOS)   // Private Cloud Compute
#if canImport(FoundationModels)                                    // Apple on-device model
#if MLX / #if Llama / #if CoreML                                   // package traits
```

The Xcode toolchain must match its SDK: a swift.org 6.4 compiler with an older Xcode SDK fails, because the guard
says "compiler ≥ 6.4" while the SDK lacks the FoundationModels 27 APIs. CI therefore uses Xcode's Swift on macOS.

## Continuous integration

- `ci.yml`: tests on Linux (Swift 6.4) and macOS (Xcode on `macos-26`).
- `compat.yml`: builds with Swift 6.1, 6.2, 6.3 on Linux; with traits `MLX,Llama,CoreML` on macOS; for the iOS
  Simulator (package and the iOS example's feature module).
