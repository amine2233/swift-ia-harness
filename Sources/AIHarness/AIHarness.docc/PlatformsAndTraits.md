# Swift versions, platforms and traits

What compiles where, and how optional features are switched on.

## Overview

Like AnyLanguageModel, optional features depend on the compiler, the SDK and package traits; the rest
compiles everywhere. `AIHarnessFeatures.compiled` (in `AIHarnessAnyLanguageModel`) reports what a build has, and
kinds whose feature is missing are not served (a config using one fails with "not available in this build").

Minimum toolchain: **Swift 6.2 on every platform** (`swift-tools-version: 6.2`; Xcode 26 or later on Apple
platforms). Swift 6.1 is not supported: its Linux toolchain cannot link `libswiftObservation` (used by
AnyLanguageModel). On Linux prefer 6.2.1+: the 6.2.0 SwiftPM mis-resolves trait-conditional dependencies
(EventSource → AsyncHTTPClient).

| | Swift 6.2–6.3 | Swift 6.4+ |
| --- | --- | --- |
| Core, skills, wire, client, CLI providers, MCP | ✅ Linux, macOS, iOS, visionOS | ✅ |
| HTTP providers (Anthropic, OpenAI-compatible, Gemini, Ollama, LiteLLM…) | ✅ everywhere | ✅ |
| `apple` — Apple on-device (FoundationModels) | Apple SDK 26+ | Apple SDK 26+ |
| `apple_pcc` — Private Cloud Compute | — | Apple SDK with FoundationModels 27 (iOS/macOS 27) |
| `mlx` — MLX in-process | trait `MLX`, Apple only | trait `MLX`, Apple only |
| `llama` — llama.cpp GGUF in-process | trait `Llama`, Apple only | trait `Llama`, Apple only |
| `coreml` — Core ML language model | trait `CoreML`, Apple only | trait `CoreML`, Apple only |

## The `AsyncHTTPClient` trait (default)

HTTP vendors go through AnyLanguageModel's transport. The `AsyncHTTPClient` trait, **on by default**, uses
AsyncHTTPClient — required on Linux. With it off (`swift build --disable-default-traits`, or any explicit
`traits:` list that does not include it), Apple platforms use `URLSession`: a smaller app, and no
AsyncHTTPClient/SwiftNIO in the graph. `HarnessHTTP.client` is the `HTTPSession` of either kind (fast failure on
refused connections in both).

> Listing traits replaces the default ones, so **always keep `AsyncHTTPClient` in the list**:
> `traits: ["AsyncHTTPClient", "MLX"]`. Disabling it from a dependent package makes SwiftPM fail to resolve
> AnyLanguageModel's trait-conditional dependencies ("exhausted attempts to resolve the dependencies graph",
> swift-package-manager#9286) — on macOS with both SwiftPM and Xcode. The URLSession transport is therefore only
> for building swift-ia-harness itself without default traits (`swift build --disable-default-traits`).

## Enabling traits

Traits are off by default (their dependencies are heavy). They are forwarded to AnyLanguageModel's traits of the
same names. Where you enable them depends on what consumes the package.

### In a Swift package (server, CLI, library)

Declare them on the dependency:

```swift
dependencies: [
    .package(url: "https://github.com/amine2233/swift-ia-harness.git", branch: "main", traits: ["Llama", "MLX"])
]
```

From the command line: `swift build --traits Llama,MLX` (or `mise run build-traits Llama,MLX`).

### In an Xcode app project (iOS, macOS app)

Xcode cannot enable package traits on a dependency. Use a **local package as a shim**: the app depends on a local
Swift package, and that package declares swift-ia-harness with the traits. The iOS example works this way:
`Examples/iOSApp/TicketDrafterFeature` is the app's local package, and its `Package.swift` starts with

```swift
let defaultHarnessTraits: [String] = []   // e.g. ["Llama"] for GGUF models in the app
```

Xcode builds from the command line need `-skipMacroValidation` (AnyLanguageModel ships a macro; in the Xcode UI
you approve it once with *Trust & Enable*).

1. Set the traits there (or export `HARNESS_TRAITS=Llama,MLX` for command-line builds and CI:
   `HARNESS_TRAITS=Llama xcodebuild …` / `mise run build-ios-traits Llama`).
2. In Xcode, *File › Packages › Reset Package Caches* (or reopen the project) so the graph is resolved again.
3. Build. `AIHarnessFeatures.compiled` now contains the feature, and the app's Settings › Providers offers the
   kind (`llama`, `mlx`, `coreml`).

For your own app: create `Packages/MyAppKit` with a manifest like the example's, depend on swift-ia-harness with
`traits:`, re-export what you need (`@_exported import AIHarnessProviders`), and add it to the project with
*Package Dependencies › + › Add Local…*.

### Resolution errors

SwiftPM can fail to resolve trait-enabled graphs ("exhausted attempts to resolve the dependencies graph",
swift-package-manager#9286). Workaround (applied automatically by the example's shim): also declare each trait's
underlying package —

| Trait | Package |
| --- | --- |
| `MLX` | `https://github.com/ml-explore/mlx-swift-lm` (`.upToNextMinor(from: "3.32.3")`) |
| `Llama` | `https://github.com/mattt/llama.swift` (`.upToNextMajor(from: "2.10549.0")`) |
| `CoreML` | `https://github.com/huggingface/swift-transformers` (`from: "1.0.0"`) |

### Using the in-process kinds

```json
{ "id": "bonsai", "kind": "llama",  "name": "Bonsai (on device)", "model": "/path/to/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf",
  "timeout": 1500, "first_token_timeout": 900 }
{ "id": "qwen",   "kind": "mlx",    "name": "Qwen (MLX)", "model": "mlx-community/Qwen3-4B-4bit" }
{ "id": "local",  "kind": "coreml", "name": "Core ML", "model": "/path/to/Model.mlmodelc" }
```

On iOS, *Import model file…* in the provider settings copies a `.gguf` / `.mlmodelc` into the app and fills the
path. Memory is the limit on phones: pick small or heavily quantized models; the simulator runs llama.cpp
without GPU offload.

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

## Known tooling limits

- `swift build --triple <arch>-apple-ios…-simulator` does not use llama.cpp's binary `xcframework` slice
  ("no such module 'llama'"): build the `Llama` trait for iOS with Xcode (app project + local package shim).
- Xcode's package resolver can fail on trait-conditional graphs ("exhausted attempts to resolve the dependencies
  graph", swift-package-manager#9286); keep `AsyncHTTPClient` in explicit trait lists.

## Continuous integration

- `ci.yml`: tests on Linux (Swift 6.4) and macOS (Xcode on `macos-26`).
- `compat.yml`: builds with Swift 6.2.4 and 6.3.3 on Linux; with traits `MLX,Llama,CoreML` on macOS; for the iOS
  Simulator (package and the iOS example's feature module), with and without traits (through the shim).
