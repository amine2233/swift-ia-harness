import AIHarness
import AIHarnessMCP
import Foundation
import Observation

/// Settings › MCP servers. Parametrable like everything else:
/// - servers **bundled** with the app (`Resources/mcp.json`, same format as Claude's `.mcp.json`);
/// - servers the **user** adds (remote HTTP/SSE; local `command` servers only where the platform allows it);
/// - secrets referenced as `${NAME}` in URLs/headers, stored in the Keychain (`TokenStore`), never in UserDefaults;
/// - which servers each provider uses: `ProviderEntry.mcpServers` (Settings › Providers).
@MainActor
@Observable
public final class MCPSettings {
    public private(set) var bundled: MCPConfig
    public private(set) var user: MCPConfig
    public private(set) var lastError: String?
    /// Whether local process servers may be used (off on iOS).
    public let policy: MCPToolPolicy

    @ObservationIgnored private let secrets: any TokenStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    public init(
        bundled: MCPConfig? = nil,
        secrets: any TokenStore = TokenStores.platformDefault,
        defaults: UserDefaults = .standard,
        key: String = "mcpServers",
        policy: MCPToolPolicy = MCPToolPolicy()
    ) {
        self.bundled = bundled ?? MCPSettings.bundledConfig()
        self.secrets = secrets
        self.defaults = defaults
        self.key = key
        self.policy = policy
        self.user = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MCPConfig.self, from: $0) } ?? MCPConfig()
    }

    /// `Resources/mcp.json` of this module (empty when missing or invalid).
    public static func bundledConfig() -> MCPConfig {
        Bundle.module.url(forResource: "mcp", withExtension: "json").flatMap { try? MCPConfig.load($0) } ?? MCPConfig()
    }

    /// Every server name, bundled first; a user server overrides a bundled one with the same name.
    public var names: [String] {
        Array(Set(bundled.servers.keys).union(user.servers.keys)).sorted()
    }

    public func spec(_ name: String) -> MCPServerSpec? {
        user.servers[name] ?? bundled.servers[name]
    }

    public func isUserServer(_ name: String) -> Bool {
        user.servers[name] != nil
    }

    /// Adds or replaces a user server. `secret`, when given, is stored in the Keychain as `${<NAME>_TOKEN}`
    /// and sent as `Authorization: Bearer …`.
    public func save(name: String, url: String, transport: MCPServerSpec.Transport = .http, secret: String? = nil) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Skill.isValidServerName(name) else { throw AIConfigError.invalid("invalid MCP server name '\(name)'") }
        guard let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host != nil else {
            throw AIConfigError.invalid("'\(url)' is not an http(s) URL")
        }
        var headers: [String: String] = [:]
        let variable = name.uppercased().replacingOccurrences(of: "-", with: "_") + "_TOKEN"
        if let secret, !secret.isEmpty {
            try secrets.setToken(secret, for: "mcp.\(variable)")
            headers["Authorization"] = "Bearer ${\(variable)}"
        } else if let existing = user.servers[name]?.headers["Authorization"] {
            headers["Authorization"] = existing
        }
        user.servers[name] = MCPServerSpec(transport: transport, url: url, headers: headers)
        persist()
    }

    public func remove(_ name: String) {
        user.servers.removeValue(forKey: name)
        let variable = name.uppercased().replacingOccurrences(of: "-", with: "_") + "_TOKEN"
        try? secrets.removeToken(for: "mcp.\(variable)")
        persist()
    }

    /// The source the provider registry reads (bundled < user; `${NAME}` from the Keychain).
    public var source: MCPConfigSource {
        var environment: [String: String] = [:]
        for spec in Array(bundled.servers.values) + Array(user.servers.values) {
            for value in Array(spec.headers.values) + [spec.url ?? ""] {
                for variable in Self.variables(in: value) {
                    if let secret = try? secrets.token(for: "mcp.\(variable)") { environment[variable] = secret }
                }
            }
        }
        return MCPConfigSource(inline: [bundled, user], environment: environment)
    }

    static func variables(in text: String) -> [String] {
        var names: [String] = []
        var rest = Substring(text)
        while let start = rest.range(of: "${"), let end = rest[start.upperBound...].firstIndex(of: "}") {
            let expression = rest[start.upperBound ..< end]
            names.append(String(expression.split(separator: ":", maxSplits: 1).first ?? expression))
            rest = rest[rest.index(after: end)...]
        }
        return names
    }

    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(user), forKey: key)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}

private enum Skill {
    static func isValidServerName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter, name.count <= 40 else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

extension AIProviderKind {
    /// HTTP vendors get MCP tools through AnyLanguageModel (Apple's on-device model too).
    var supportsMCPTools: Bool { [.openai, .anthropic, .gemini, .ollama, .huggingface, .openrouter, .litellm, .apple].contains(self) }
}
