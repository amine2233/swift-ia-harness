import AIHarness
import Foundation

/// `codex_cli`: the OpenAI Codex CLI (`codex exec`), macOS and Linux. No dependency beyond the core.
public struct CodexModule: AIProviderModule {
    /// The CLI to run when a config has no `options.executable`.
    public let executable: String

    public init(executable: String = "codex") {
        self.executable = executable
    }

    public var descriptors: [AIProviderDescriptor] {
#if os(macOS) || os(Linux)
        [AIProviderDescriptor(kind: .codexCLI, displayName: "Codex CLI", transport: .cli)]
#else
        []
#endif
    }

    public func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
#if os(macOS) || os(Linux)
        CodexCLIProvider(
            config: config, executable: config.options["executable"] ?? executable,
            timeout: config.timeoutSeconds ?? 300,
            mcpServers: try MCPConfigSource.servers(for: config, in: context),
            logger: context.logger
        )
#else
        throw AIProviderError.notConfigured("the Codex CLI is only available on macOS and Linux")
#endif
    }
}
