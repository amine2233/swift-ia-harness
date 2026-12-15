import AIHarness
import Configuration
import Foundation
import SystemPackage

/// An `AIConfigSource` backed by Apple's swift-configuration: a JSON or YAML
/// file, under a `.env` file, under the process environment — re-read on every
/// call, so editing the file, the `.env` or rotating a key needs no restart.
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
///       api_key_env: ANTHROPIC_API_KEY   # where the token lives, not the token
///     local: { kind: ollama, name: Llama, model: llama3.2 }
/// ```
///
/// The token of a provider is, highest priority first:
/// 1. `AI_PROVIDERS_<ID>_API_KEY` (flattened key `ai.providers.<id>.api_key`) from the process env or `.env`;
/// 2. the variable named by `api_key_env` (`ANTHROPIC_API_KEY`), from the process env or `.env`;
/// 3. `api_key` written in the file (discouraged).
/// Every other key can be overridden the same way (`ai.default_provider` ← `AI_DEFAULT_PROVIDER`).
struct SwiftConfigurationAISource: AIConfigSource {
    let path: String
    /// A `.env` file layered under the process environment; nil = none. A missing file is fine.
    let dotEnvPath: String?
    private let environment: [String: String]

    init(
        path: String,
        dotEnvPath: String? = ".env",
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.path = path
        self.dotEnvPath = dotEnvPath
        self.environment = environment
    }

    var isYAML: Bool {
        ["yaml", "yml"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    func current() async throws -> AIConfig {
        let environments = try await environmentProviders()
        let file: any ConfigProvider = if isYAML {
            try await FileProvider<YAMLSnapshot>(filePath: FilePath(path), allowMissing: true)
        } else {
            try await FileProvider<JSONSnapshot>(filePath: FilePath(path), allowMissing: true)
        }
        return try Self.config(
            from: ConfigReader(providers: environments + [file]),
            environmentOnly: ConfigReader(providers: environments),
            variable: { name in
                try environments.lazy.compactMap { try $0.environmentValue(forName: name) }.first
            }
        )
    }

    /// The process environment first, then the `.env` file (`allowMissing`: env alone is a valid setup).
    private func environmentProviders() async throws -> [EnvironmentVariablesProvider] {
        var providers = [EnvironmentVariablesProvider(environmentVariables: environment)]
        if let dotEnvPath {
            providers.append(try await EnvironmentVariablesProvider(
                environmentFilePath: FilePath(dotEnvPath),
                allowMissing: true
            ))
        }
        return providers
    }

    /// - Parameters:
    ///   - reader: environment + file.
    ///   - environmentOnly: environment (+ `.env`), to tell an explicit override from a value in the file.
    ///   - variable: reads a raw variable by name (for `api_key_env`).
    static func config(
        from reader: ConfigReader,
        environmentOnly: ConfigReader,
        variable: (String) throws -> String?
    ) throws -> AIConfig {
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
                apiKey: apiKey(
                    id: id,
                    scope: scope,
                    environmentOnly: environmentOnly.scoped(to: ConfigKey(["ai", "providers", id])),
                    variable: variable
                ),
                apiKeyEnv: scope.string(forKey: "api_key_env"),
                maxTokens: scope.int(forKey: "max_tokens"),
                pricing: pricing(scope.scoped(to: "pricing")),
                options: options,
                timeoutSeconds: scope.double(forKey: "timeout"),
                firstTokenTimeoutSeconds: scope.double(forKey: "first_token_timeout"),
                mcpServers: scope.stringArray(forKey: "mcp_servers", default: []),
                models: scope.stringArray(forKey: "models")
            ))
        }
        return try AIConfig(providers: providers, defaultProviderId: ai.string(forKey: "default_provider"))
    }

    /// Override > `api_key_env` > `api_key` in the file. Empty values count as missing.
    private static func apiKey(
        id: String,
        scope: ConfigReader,
        environmentOnly: ConfigReader,
        variable: (String) throws -> String?
    ) throws -> String? {
        let candidates: [String?] = [
            environmentOnly.string(forKey: "api_key", isSecret: true),
            try scope.string(forKey: "api_key_env").flatMap(variable),
            scope.string(forKey: "api_key", isSecret: true)
        ]
        return candidates.compactMap { $0 }.first { !$0.isEmpty }
    }

    private static func pricing(_ scope: ConfigReader) throws -> AIPricing? {
        let input = scope.double(forKey: "input_per_million")
        let output = scope.double(forKey: "output_per_million")
        guard input != nil || output != nil else { return nil }

        return try AIPricing(inputPerMillion: input ?? 0, outputPerMillion: output ?? 0)
    }
}
