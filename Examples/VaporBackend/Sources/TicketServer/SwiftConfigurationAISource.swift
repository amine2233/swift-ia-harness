import AIHarness
import Configuration
import Foundation
import SystemPackage

/// An `AIConfigSource` backed by Apple's swift-configuration: a JSON or YAML
/// file, overridden by environment variables, re-read on every call so edits
/// apply without a restart.
///
/// swift-configuration flattens nested keys and its arrays hold primitives
/// only, so providers are listed by id and described under `ai.providers.<id>`:
///
/// ```yaml
/// ai:
///   default_provider: claude
///   provider_ids: [claude, local]
///   providers:
///     claude:
///       kind: anthropic
///       name: Claude Sonnet
///       model: claude-sonnet-5-5
///       pricing: { input_per_million: 3, output_per_million: 15 }
///     local: { kind: ollama, name: Llama, model: llama3.2 }
/// ```
///
/// Every key can be overridden from the environment: `ai.providers.claude.api_key`
/// ← `AI_PROVIDERS_CLAUDE_API_KEY`, `ai.default_provider` ← `AI_DEFAULT_PROVIDER`.
/// Secrets therefore never have to be written to the file.
struct SwiftConfigurationAISource: AIConfigSource {
    let path: String
    private let environment: [String: String]

    init(path: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.path = path
        self.environment = environment
    }

    var isYAML: Bool {
        ["yaml", "yml"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    func current() async throws -> AIConfig {
        try Self.config(from: try await reader())
    }

    /// Environment first, then the file (`allowMissing`: env alone is a valid setup).
    func reader() async throws -> ConfigReader {
        let env = EnvironmentVariablesProvider(environmentVariables: environment)
        let file: any ConfigProvider = if isYAML {
            try await FileProvider<YAMLSnapshot>(filePath: FilePath(path), allowMissing: true)
        } else {
            try await FileProvider<JSONSnapshot>(filePath: FilePath(path), allowMissing: true)
        }
        return ConfigReader(providers: [env, file])
    }

    static func config(from reader: ConfigReader) throws -> AIConfig {
        let ai = reader.scoped(to: "ai")
        var providers: [AIProviderConfig] = []
        for id in ai.stringArray(forKey: "provider_ids", default: []) {
            let scope = ai.scoped(to: ConfigKey(["providers", id]))
            guard let kind = scope.string(forKey: "kind") else {
                throw AIConfigError.invalid("ai.providers.\(id).kind is missing")
            }
            var options: [String: String] = [:]
            if let executable = scope.string(forKey: "executable") { options["executable"] = executable }
            try providers.append(AIProviderConfig(
                id: id,
                kind: AIProviderKind(kind == "openai_compatible" ? "openai" : kind),
                name: scope.string(forKey: "name", default: id),
                model: scope.string(forKey: "model", default: ""),
                baseURL: scope.string(forKey: "base_url"),
                apiKey: scope.string(forKey: "api_key", isSecret: true),
                maxTokens: scope.int(forKey: "max_tokens"),
                pricing: pricing(scope.scoped(to: "pricing")),
                options: options
            ))
        }
        return try AIConfig(providers: providers, defaultProviderId: ai.string(forKey: "default_provider"))
    }

    private static func pricing(_ scope: ConfigReader) throws -> AIPricing? {
        let input = scope.double(forKey: "input_per_million")
        let output = scope.double(forKey: "output_per_million")
        guard input != nil || output != nil else { return nil }

        return try AIPricing(inputPerMillion: input ?? 0, outputPerMillion: output ?? 0)
    }
}
