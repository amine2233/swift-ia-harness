import AIHarness
import AIHarnessAnyLanguageModel
import AnyLanguageModel
import Foundation
import MCP
#if canImport(System)
import System
#else
@preconcurrency import SystemPackage
#endif

/// What MCP may do, per app or server. Every field is a parameter.
public struct MCPToolPolicy: Sendable, Equatable {
    /// Local processes (`command` servers). Off on iOS, where apps cannot spawn processes.
    public var allowStdio: Bool
    /// Max time to connect to one server and list its tools.
    public var connectTimeout: Duration
    /// Max tools exposed per server (a server with hundreds of tools would flood the prompt).
    public var maxToolsPerServer: Int

    public init(allowStdio: Bool = MCPToolPolicy.platformAllowsStdio, connectTimeout: Duration = .seconds(20), maxToolsPerServer: Int = 64) {
        self.allowStdio = allowStdio
        self.connectTimeout = connectTimeout
        self.maxToolsPerServer = maxToolsPerServer
    }

    public static var platformAllowsStdio: Bool {
#if os(macOS) || os(Linux)
        true
#else
        false
#endif
    }
}

/// Connects to the MCP servers a provider lists and exposes their tools to AnyLanguageModel providers.
/// Each generation opens its own connections and closes them at the end.
///
/// ```swift
/// let registry = AIProviderRegistry(
///     modules: [AnyLanguageModelModule(tools: MCPToolSessionFactory())],
///     mcp: MCPConfigSource.standard()
/// )
/// ```
public struct MCPToolSessionFactory: AIToolSessionFactory {
    public let policy: MCPToolPolicy

    public init(policy: MCPToolPolicy = MCPToolPolicy()) {
        self.policy = policy
    }

    public func open(servers: [String: MCPServerSpec], context: AIProviderContext) async throws -> any AIToolSession {
        let log = context.logger.scoped(AILogSource.mcp)
        var connections: [MCPConnection] = []
        var tools: [any AnyLanguageModel.Tool] = []
        do {
            for (name, spec) in servers.sorted(by: { $0.key < $1.key }) {
                let started = ContinuousClock.now
                let connection = try await withTimeout(policy.connectTimeout, server: name) {
                    try await MCPConnection.connect(name: name, spec: spec, policy: policy)
                }
                connections.append(connection)
                let serverTools = try await connection.listTools(limit: policy.maxToolsPerServer)
                tools += serverTools.map { MCPTool(server: name, tool: $0, connection: connection) }
                log.info("mcp server connected", [
                    "server": name, "transport": spec.transport.rawValue, "tools": String(serverTools.count),
                    "ms": String(Int((ContinuousClock.now - started).components.seconds * 1_000))
                ])
            }
        } catch {
            for connection in connections { await connection.close() }
            let failure = (error as? AIProviderError) ?? .toolFailed(String(describing: error))
            log.error("mcp server unavailable", ["error": failure.localizedDescription])
            throw failure
        }
        return MCPToolSession(tools: tools, connections: connections)
    }

    private func withTimeout<T: Sendable>(
        _ timeout: Duration, server: String, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AIProviderError.toolFailed("MCP server '\(server)' did not answer within \(timeout)")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

struct MCPToolSession: AIToolSession {
    let tools: [any AnyLanguageModel.Tool]
    let connections: [MCPConnection]

    func close() async {
        for connection in connections { await connection.close() }
    }
}

/// One connected MCP server (a client, plus the process for stdio servers).
final class MCPConnection: @unchecked Sendable {
    let name: String
    let client: Client
#if os(macOS) || os(Linux)
    private let process: Process?

    private init(name: String, client: Client, process: Process?) {
        self.name = name
        self.client = client
        self.process = process
    }
#else
    private init(name: String, client: Client) {
        self.name = name
        self.client = client
    }
#endif

    static func connect(name: String, spec: MCPServerSpec, policy: MCPToolPolicy) async throws -> MCPConnection {
        let client = Client(name: "swift-ia-harness", version: "1.0")
        switch spec.transport {
        case .stdio:
            guard policy.allowStdio else {
                throw AIProviderError.notConfigured("MCP server '\(name)' runs a local process, which this platform/policy does not allow")
            }
#if os(macOS) || os(Linux)
            guard let command = spec.command else { throw AIProviderError.notConfigured("MCP server '\(name)' has no command") }
            let process = Process()
            if command.contains("/") {
                process.executableURL = URL(fileURLWithPath: command)
                process.arguments = spec.args
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [command] + spec.args
            }
            process.environment = ProcessInfo.processInfo.environment.merging(spec.env) { $1 }
            let toServer = Pipe(), fromServer = Pipe()
            process.standardInput = toServer
            process.standardOutput = fromServer
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                throw AIProviderError.toolFailed("cannot start MCP server '\(name)' (\(command)): \(error.localizedDescription)")
            }
            let transport = StdioTransport(
                input: FileDescriptor(rawValue: fromServer.fileHandleForReading.fileDescriptor),
                output: FileDescriptor(rawValue: toServer.fileHandleForWriting.fileDescriptor)
            )
            do {
                _ = try await client.connect(transport: transport)
            } catch {
                process.terminate()
                throw AIProviderError.toolFailed("MCP server '\(name)' failed to initialize: \(error)")
            }
            return MCPConnection(name: name, client: client, process: process)
#else
            throw AIProviderError.notConfigured("local MCP servers are not available on this platform")
#endif
        case .http, .sse:
            guard let url = spec.url.flatMap(URL.init(string:)) else {
                throw AIProviderError.notConfigured("MCP server '\(name)' has no valid url")
            }
            let headers = spec.headers
            // MCP SDK 1.0: the standalone GET stream replaces the old `streaming` flag; headers are set in place.
            let transport = HTTPClientTransport(
                endpoint: url, opensStandaloneStream: spec.transport == .sse,
                requestModifier: { request in
                    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
                }
            )
            do {
                _ = try await client.connect(transport: transport)
            } catch {
                throw AIProviderError.toolFailed("cannot reach MCP server '\(name)' at \(url.host ?? url.absoluteString): \(error)")
            }
#if os(macOS) || os(Linux)
            return MCPConnection(name: name, client: client, process: nil)
#else
            return MCPConnection(name: name, client: client)
#endif
        }
    }

    func listTools(limit: Int) async throws -> [MCP.Tool] {
        var tools: [MCP.Tool] = []
        var cursor: String?
        repeat {
            let page = try await client.listTools(cursor: cursor)
            tools += page.tools
            cursor = page.nextCursor
        } while cursor != nil && tools.count < limit
        return Array(tools.prefix(limit))
    }

    func close() async {
        await client.disconnect()
#if os(macOS) || os(Linux)
        if let process, process.isRunning { process.terminate() }
#endif
    }
}

/// An MCP tool as an AnyLanguageModel tool. Name: `<server>__<tool>` (unique across servers, safe for
/// every vendor's tool-name rules); the arguments schema is the tool's JSON Schema.
struct MCPTool: AnyLanguageModel.Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let server: String
    let tool: MCP.Tool
    let connection: MCPConnection

    var name: String { MCPTool.name(server: server, tool: tool.name) }
    var description: String { tool.description ?? tool.title ?? tool.name }

    var parameters: GenerationSchema {
        if let data = try? JSONEncoder().encode(tool.inputSchema),
           let schema = try? JSONDecoder().decode(GenerationSchema.self, from: data) {
            return schema
        }
        // a schema ALM cannot express: an empty object (the model still sees the description)
        return (try? JSONDecoder().decode(GenerationSchema.self, from: Data(#"{"type":"object","properties":{}}"#.utf8)))!
    }

    var includesSchemaInInstructions: Bool { true }

    func call(arguments: GeneratedContent) async throws -> String {
        let values = (try? JSONDecoder().decode([String: Value].self, from: Data(arguments.jsonString.utf8))) ?? [:]
        let result = try await connection.client.callTool(name: tool.name, arguments: values)
        let text = result.content.map { content -> String in
            switch content {
            case let .text(text, _, _): text
            default: "[non-text content omitted]"
            }
        }.joined(separator: "\n")
        // an error result goes back to the model, which can recover (retry, other tool, answer anyway)
        return result.isError == true ? "Tool error: \(text)" : text
    }

    static func name(server: String, tool: String) -> String {
        let raw = "\(server)__\(tool)"
        let safe = String(raw.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" })
        return String(safe.prefix(64))
    }
}
