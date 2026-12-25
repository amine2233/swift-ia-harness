# [2.0.0](https://github.com/amine2233/swift-ia-harness/compare/1.0.1...2.0.0) (2026-12-25)


## Breaking Changes


* require the MCP Swift SDK 1.0 ([1eb51aa](https://github.com/amine2233/swift-ia-harness/commit/1eb51aab14646a96060bba4b9386e479533df75b))


# [1.0.1](https://github.com/amine2233/swift-ia-harness/compare/1.0.0...1.0.1) (2026-12-17)


## Bug Fixes


* require AnyLanguageModel 1.5.1 (#2) ([09c8d52](https://github.com/amine2233/swift-ia-harness/commit/09c8d522bd2590fe0e8b2b56b4243f0704f1166f))


# 1.0.0 (2026-12-16)


## Features


* AsyncHTTPClient becomes a default trait ([f37f322323da6f6727453be2ab48748799c9eb18](https://github.com/amine2233/swift-ia-harness/commit/ URLSession transport on Apple without it))
* enable traits in Xcode apps through the local shim package ([4629f990f5a3f82079441f75658e2f7dda85c242](https://github.com/amine2233/swift-ia-harness/commit/ docs for every way to enable them))
* compile-time feature gating (Swift version, SDK, traits) and a compatibility matrix ([21504aa](https://github.com/amine2233/swift-ia-harness/commit/21504aa410af30f18a543bab791c64df9fbd2993))
* MCP tools for HTTP providers, MCP settings on iOS, architecture decisions ([da00caf](https://github.com/amine2233/swift-ia-harness/commit/da00caf389d6e08b522ea04ca3c5d2dfcad5f8db))
* list a provider's models and pick one per request ([db5cc1a](https://github.com/amine2233/swift-ia-harness/commit/db5cc1a341e374e0ed2bc0f127e6075fdda16898))
* MCP servers for CLI providers (.mcp.json, Claude-style scopes) ([735f798](https://github.com/amine2233/swift-ia-harness/commit/735f798760b19f66262e768857928d1f160087b5))
* skills (SKILL.md) with sources, catalog and parametrable policy ([93e9cc8](https://github.com/amine2233/swift-ia-harness/commit/93e9cc8063fd0bb0c938026246eb6b81edaea3e0))
* SSE keep-alive while a stream is quiet ([d97a54b](https://github.com/amine2233/swift-ia-harness/commit/d97a54bf1f91a9c93cc32b86ef89b2d0182524ac))
* modular provider architecture, LiteLLM, per-provider timeouts ([9227faf](https://github.com/amine2233/swift-ia-harness/commit/9227faf0dab9647f6a9112fb726e1b19d9200b2e))
* Codex CLI and Antigravity (Gemini) providers, huggingface/openrouter kinds, keyless local OpenAI-compatible servers ([6f0d78c](https://github.com/amine2233/swift-ia-harness/commit/6f0d78c49a23f7a6802111861609502e486b6945))
* logging protocol per part, resilient error handling, DocC on GitHub Pages ([7691e5d](https://github.com/amine2233/swift-ia-harness/commit/7691e5dd57bfb83960d34da651776e422a4564af))
* tokens from .env/api_key_env, iOS Settings › Providers › Token ([5f8b3c1](https://github.com/amine2233/swift-ia-harness/commit/5f8b3c15a2f97fa68f7d84c09d8e718e4f639f92))
* extract the kanban-harness AI layer into a reusable package ([8e3680c](https://github.com/amine2233/swift-ia-harness/commit/8e3680c7bb3bdee01ed5fd500e8e7b44a2893f62))


## Bug Fixes


* guard CoreMLLanguageModel with #available (iOS 18 / macOS 15), found by the iOS traits build ([ed79ddb](https://github.com/amine2233/swift-ia-harness/commit/ed79ddb53a48bfbc5d173cee62da8a76847aad5e))
* no direct trait backend deps in the shim ([e3ad93db4dedef79c5a87367e9da3135500d7fe7](https://github.com/amine2233/swift-ia-harness/commit/ also build the package itself with traits for iOS))
* DocC builds without in-process traits (HARNESS_DOCS), on Linux ([16d29fe6fc8c5ca39f8371b976479da2037e517e](https://github.com/amine2233/swift-ia-harness/commit/ fix doc link warnings))
* drop the direct async-http-client declaration from the traits shim (root trait builds resolve without it) ([20f2367](https://github.com/amine2233/swift-ia-harness/commit/20f2367de33fbaac6595323e76fba66d8bb587c5))
* keep the AsyncHTTPClient trait in the shim (disabling it breaks SwiftPM resolution, SPM#9286) ([9c1e7e5](https://github.com/amine2233/swift-ia-harness/commit/9c1e7e57bff0bab8f5642bc6679e4499346648e3))
* build for the iOS Simulator with SwiftPM + Xcode SDK (Xcode's resolver fails on trait graphs, SPM#9286) ([24510bd](https://github.com/amine2233/swift-ia-harness/commit/24510bdb49f565c20d41dce20398b3e79984a094))
* guard Process on iOS in MCP ([5353894be98a01c32bcd8342f007f5a36e8620fd](https://github.com/amine2233/swift-ia-harness/commit/ keep default traits on Linux in the iOS example))
* tools work with grammar-constrained backends ([5547d2dde008d3699503c1fdb002a5677cda43dc](https://github.com/amine2233/swift-ia-harness/commit/ docs: what AnyLanguageModel brings))
* findings from the first real macOS/iOS runs ([4ba97d9](https://github.com/amine2233/swift-ia-harness/commit/4ba97d9f7945cb8a734022981806f3997e77e584))
* close the SSE writer when the client disconnects ([5b76101](https://github.com/amine2233/swift-ia-harness/commit/5b76101cd581e032e50c5153cd0b4c559abe6dc9))
* findings from functional tests against real providers ([99fd475](https://github.com/amine2233/swift-ia-harness/commit/99fd47585dc8ac672f11874907704fba8296efaa))
* disambiguate os.Logger on macOS, run test suites sequentially and report every failing example ([307a4a4](https://github.com/amine2233/swift-ia-harness/commit/307a4a43a9e6129ed0605dc35af262bd25efffc4))


