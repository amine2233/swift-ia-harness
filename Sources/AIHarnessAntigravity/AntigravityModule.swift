import AIHarness
#if os(macOS) || os(Linux)
import AIHarnessCLISupport
#endif
import Foundation

/// `antigravity`: Google Antigravity's CLI (`agy --print`, Gemini models), macOS and Linux.
/// No dependency beyond the core.
public struct AntigravityModule: AIProviderModule {
    /// The CLI to run when a config has no `options.executable`.
    public let executable: String

    public init(executable: String = "agy") {
        self.executable = executable
    }

    public var descriptors: [AIProviderDescriptor] {
#if os(macOS) || os(Linux)
        [AIProviderDescriptor(kind: .antigravity, displayName: "Antigravity (Gemini)", transport: .cli)]
#else
        []
#endif
    }

    /// `agy models`: one `id<TAB>name` line per model.
    public func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo] {
#if os(macOS) || os(Linux)
        var models: [AIModelInfo] = []
        for try await line in Subprocess.lines(
            config.options["executable"] ?? executable, arguments: ["models"], timeout: 30,
            classify: AntigravityProvider.classifyExit
        ) {
            let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[0].contains(" ") else { continue }
            models.append(AIModelInfo(id: parts[0], displayName: parts[1]))
        }
        return models
#else
        return []
#endif
    }

    public func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
#if os(macOS) || os(Linux)
        if !config.mcpServers.isEmpty {
            throw AIProviderError.notConfigured("MCP servers are not supported yet with the Antigravity CLI")
        }
        return AntigravityProvider(
            config: config, executable: config.options["executable"] ?? executable,
            timeout: config.timeoutSeconds ?? 300, logger: context.logger
        )
#else
        throw AIProviderError.notConfigured("the Antigravity CLI is only available on macOS and Linux")
#endif
    }
}
