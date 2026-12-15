import Foundation

/// One MCP server, as declared in a `.mcp.json` (the format Claude Code uses).
public struct MCPServerSpec: Codable, Equatable, Sendable {
    public enum Transport: String, Codable, Sendable {
        /// A local process speaking MCP over stdin/stdout (macOS, Linux; not iOS).
        case stdio
        /// A remote server (Streamable HTTP).
        case http
        /// A remote server (legacy SSE transport).
        case sse
    }

    public var transport: Transport
    public var command: String?
    public var args: [String]
    public var env: [String: String]
    public var url: String?
    public var headers: [String: String]

    enum CodingKeys: String, CodingKey {
        case type, command, args, env, url, headers
    }

    public init(
        transport: Transport, command: String? = nil, args: [String] = [], env: [String: String] = [:],
        url: String? = nil, headers: [String: String] = [:]
    ) {
        self.transport = transport
        self.command = command
        self.args = args
        self.env = env
        self.url = url
        self.headers = headers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let command = try container.decodeIfPresent(String.self, forKey: .command)
        let type = try container.decodeIfPresent(String.self, forKey: .type)
        self.init(
            transport: type.flatMap(Transport.init(rawValue:)) ?? (command != nil ? .stdio : .http),
            command: command,
            args: try container.decodeIfPresent([String].self, forKey: .args) ?? [],
            env: try container.decodeIfPresent([String: String].self, forKey: .env) ?? [:],
            url: try container.decodeIfPresent(String.self, forKey: .url),
            headers: try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        )
        // (a `where` clause only guards the last pattern of a case: keep these checks separate)
        if transport == .stdio, command?.isEmpty != false {
            throw DecodingError.dataCorruptedError(forKey: .command, in: container, debugDescription: "a stdio server needs a command")
        }
        if transport != .stdio, url?.isEmpty != false {
            throw DecodingError.dataCorruptedError(forKey: .url, in: container, debugDescription: "a remote server needs a url")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if transport != .stdio { try container.encode(transport.rawValue, forKey: .type) }
        try container.encodeIfPresent(command, forKey: .command)
        if !args.isEmpty { try container.encode(args, forKey: .args) }
        if !env.isEmpty { try container.encode(env, forKey: .env) }
        try container.encodeIfPresent(url, forKey: .url)
        if !headers.isEmpty { try container.encode(headers, forKey: .headers) }
    }

    /// `${VAR}` / `${VAR:-default}` expanded in command, args, env, url and headers (secrets stay in the environment).
    public func expanded(with environment: [String: String]) -> MCPServerSpec {
        let expand = { (text: String) in MCPConfig.expand(text, environment: environment) }
        return MCPServerSpec(
            transport: transport, command: command.map(expand), args: args.map(expand), env: env.mapValues(expand),
            url: url.map(expand), headers: headers.mapValues(expand)
        )
    }
}

/// A `.mcp.json`: `{"mcpServers": {"name": {...}}}`.
public struct MCPConfig: Codable, Equatable, Sendable {
    public var servers: [String: MCPServerSpec]

    enum CodingKeys: String, CodingKey {
        case servers = "mcpServers"
    }

    public init(servers: [String: MCPServerSpec] = [:]) {
        self.servers = servers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.servers = try container.decodeIfPresent([String: MCPServerSpec].self, forKey: .servers) ?? [:]
    }

    public static func load(_ url: URL) throws -> MCPConfig {
        do {
            return try JSONDecoder().decode(MCPConfig.self, from: Data(contentsOf: url))
        } catch {
            throw AIConfigError.invalid("\(url.path): \(error.localizedDescription)")
        }
    }

    /// The `servers` named in `names`, expanded. Unknown names throw (a provider config mistake).
    public func resolve(_ names: [String], environment: [String: String]) throws -> [String: MCPServerSpec] {
        var resolved: [String: MCPServerSpec] = [:]
        for name in names {
            guard let spec = servers[name] else { throw AIConfigError.invalid("no MCP server '\(name)' in .mcp.json") }
            resolved[name] = spec.expanded(with: environment)
        }
        return resolved
    }

    /// `${VAR}` and `${VAR:-default}`; unknown variables become empty strings.
    public static func expand(_ text: String, environment: [String: String]) -> String {
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: "${") {
            result += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].firstIndex(of: "}") else {
                result += rest[start.lowerBound...]
                return result
            }
            let expression = rest[start.upperBound ..< end]
            if let separator = expression.range(of: ":-") {
                let name = String(expression[..<separator.lowerBound])
                let value = environment[name] ?? ""
                result += value.isEmpty ? String(expression[separator.upperBound...]) : value
            } else {
                result += environment[String(expression)] ?? ""
            }
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}

/// Where MCP servers are declared, Claude-style scopes: user (`~/.mcp.json`) < project
/// (`<project>/.mcp.json`) < explicit files (later wins on a name clash). Read on every call.
public struct MCPConfigSource: Sendable {
    public let files: [URL]
    /// Configurations held in memory (an app's bundled `mcp.json` already decoded, servers the user
    /// added in settings), merged after the files.
    public let inline: [MCPConfig]
    public let environment: [String: String]

    public init(files: [URL] = [], inline: [MCPConfig] = [], environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.files = files
        self.inline = inline
        self.environment = environment
    }

    /// `~/.mcp.json`, then `<projectDirectory>/.mcp.json`, then `explicit` (missing files are skipped).
    public static func standard(
        projectDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        home: URL = URL(fileURLWithPath: NSHomeDirectory()),
        explicit: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> MCPConfigSource {
        var files = [home.appendingPathComponent(".mcp.json")]
        let project = projectDirectory.appendingPathComponent(".mcp.json")
        if project.standardizedFileURL != files[0].standardizedFileURL { files.append(project) }
        return MCPConfigSource(files: files + explicit, environment: environment)
    }

    /// The merged configuration (a malformed file is an error: MCP servers launch processes).
    public func load() throws -> MCPConfig {
        var merged = MCPConfig()
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            for (name, spec) in try MCPConfig.load(file).servers {
                merged.servers[name] = spec
            }
        }
        for config in inline {
            for (name, spec) in config.servers {
                merged.servers[name] = spec
            }
        }
        return merged
    }

    /// The servers `config` asks for, from the registry's MCP source (an error when it lists servers
    /// but the registry has no MCP source).
    public static func servers(for config: AIProviderConfig, in context: AIProviderContext) throws -> [String: MCPServerSpec] {
        guard !config.mcpServers.isEmpty else { return [:] }
        guard let source = context.mcp else {
            throw AIProviderError.notConfigured(
                "\(config.name) lists MCP servers but no .mcp.json source is configured (AIProviderRegistry(mcp:))"
            )
        }
        return try source.servers(for: config)
    }

    /// The servers a provider asked for (`mcp_servers` in its config), expanded.
    public func servers(for config: AIProviderConfig) throws -> [String: MCPServerSpec] {
        guard !config.mcpServers.isEmpty else { return [:] }

        return try load().resolve(config.mcpServers, environment: environment)
    }
}
