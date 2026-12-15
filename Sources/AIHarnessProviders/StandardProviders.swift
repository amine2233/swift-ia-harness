@_exported import AIHarnessAntigravity
@_exported import AIHarnessAnyLanguageModel
@_exported import AIHarnessClaudeCode
@_exported import AIHarnessCodex
@_exported import AIHarnessMCP
import AIHarness
import AnyLanguageModel
import Foundation

extension AIProviderRegistry {
    /// Every module this package ships: AnyLanguageModel vendors (Apple, Anthropic, OpenAI-compatible,
    /// Gemini, Ollama, Hugging Face, OpenRouter, LiteLLM) + the Claude Code, Codex and Antigravity CLIs.
    ///
    /// Pick modules yourself to keep dependencies small, e.g. a server that only drives CLIs:
    /// `AIProviderRegistry(modules: [ClaudeCodeModule(), CodexModule()])` (no AnyLanguageModel at all).
    public static func standard(
        claudeExecutable: String = "claude",
        codexExecutable: String = "codex",
        antigravityExecutable: String = "agy",
        disabled: Set<AIProviderKind> = [],
        logger: any AILogger = NoopAILogger(),
        httpClient: HTTPSession = HarnessHTTP.client,
        mcp: MCPConfigSource? = nil
    ) -> AIProviderRegistry {
        AIProviderRegistry(
            modules: standardModules(
                claudeExecutable: claudeExecutable, codexExecutable: codexExecutable,
                antigravityExecutable: antigravityExecutable, httpClient: httpClient
            ),
            disabled: disabled,
            logger: logger,
            mcp: mcp
        )
    }

    /// The modules `standard(...)` installs, to extend or filter.
    public static func standardModules(
        claudeExecutable: String = "claude",
        codexExecutable: String = "codex",
        antigravityExecutable: String = "agy",
        httpClient: HTTPSession = HarnessHTTP.client
    ) -> [any AIProviderModule] {
        [
            // MCP tools for HTTP providers that list mcp_servers
            AnyLanguageModelModule(httpClient: httpClient, tools: MCPToolSessionFactory()),
            ClaudeCodeModule(executable: claudeExecutable),
            CodexModule(executable: codexExecutable),
            AntigravityModule(executable: antigravityExecutable)
        ]
    }
}
