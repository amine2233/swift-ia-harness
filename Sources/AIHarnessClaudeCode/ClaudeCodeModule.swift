import AIHarness
import Foundation

/// `claude_code`: the Claude Code CLI (`claude -p`), macOS and Linux. No dependency beyond the core.
public struct ClaudeCodeModule: AIProviderModule {
    /// The CLI to run when a config has no `options.executable`.
    public let executable: String

    public init(executable: String = "claude") {
        self.executable = executable
    }

    public var descriptors: [AIProviderDescriptor] {
#if os(macOS) || os(Linux)
        [AIProviderDescriptor(kind: .claudeCode, displayName: "Claude Code", transport: .cli)]
#else
        []
#endif
    }

    /// Claude Code accepts aliases (`sonnet`, `opus`, `haiku`) or a full model id.
    public func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo] {
        [
            AIModelInfo(id: "sonnet", displayName: "Claude Sonnet (latest)"),
            AIModelInfo(id: "opus", displayName: "Claude Opus (latest)"),
            AIModelInfo(id: "haiku", displayName: "Claude Haiku (latest)")
        ]
    }

    public func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
#if os(macOS) || os(Linux)
        ClaudeCodeProvider(
            config: config, executable: config.options["executable"] ?? executable,
            timeout: config.timeoutSeconds ?? 180,
            mcpServers: try MCPConfigSource.servers(for: config, in: context),
            logger: context.logger
        )
#else
        throw AIProviderError.notConfigured("the Claude Code CLI is only available on macOS and Linux")
#endif
    }
}
