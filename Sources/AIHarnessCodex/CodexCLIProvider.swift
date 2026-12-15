#if os(macOS) || os(Linux)
import AIHarness
import AIHarnessCLISupport
import Foundation

/// The OpenAI Codex CLI in non-interactive mode (`codex exec`): uses the machine's Codex
/// login (ChatGPT plan or API key), so no key in the harness config.
///
/// Each call runs in a fresh empty temporary directory with a read-only sandbox, an ephemeral
/// session and `--output-schema`, so the final message is JSON matching the task's schema.
/// `codex exec --json` reports whole items (no token deltas): the answer arrives at once, so
/// there is no live preview. `model` is passed with `-m` unless it is `default` (Codex's own
/// default model). The CLI reports tokens, not cost: set `pricing` to estimate one.
public struct CodexCLIProvider: AIProvider {
    public let config: AIProviderConfig
    let executable: String
    let timeout: TimeInterval
    /// MCP servers the model may use (resolved from `.mcp.json`), passed as `-c mcp_servers.*` overrides.
    let mcpServers: [String: MCPServerSpec]
    private let log: ScopedAILogger

    public init(
        config: AIProviderConfig,
        executable: String = "codex",
        timeout: TimeInterval = 300,
        mcpServers: [String: MCPServerSpec] = [:],
        logger: any AILogger = NoopAILogger()
    ) {
        self.config = config
        self.executable = executable
        self.timeout = timeout
        self.mcpServers = mcpServers
        self.log = logger.scoped(AILogSource.codexCLI)
    }

    /// `-c mcp_servers.<name>.<key>=<TOML>` for each server. The servers' tools are pre-approved
    /// (`default_tools_approval_mode="approve"`: `codex exec` cannot ask) — only these servers', the
    /// shell sandbox stays read-only.
    static func mcpArguments(_ servers: [String: MCPServerSpec]) -> [String] {
        guard !servers.isEmpty else { return [] }

        func toml(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        func table(_ values: [String: String]) -> String {
            "{" + values.sorted { $0.key < $1.key }.map { "\(toml($0.key)) = \(toml($0.value))" }.joined(separator: ", ") + "}"
        }
        var arguments: [String] = []
        for (name, spec) in servers.sorted(by: { $0.key < $1.key }) {
            let prefix = "mcp_servers.\(name)"
            arguments += ["-c", "\(prefix).default_tools_approval_mode=\"approve\""]
            if let command = spec.command { arguments += ["-c", "\(prefix).command=\(toml(command))"] }
            if !spec.args.isEmpty { arguments += ["-c", "\(prefix).args=[\(spec.args.map(toml).joined(separator: ", "))]"] }
            if !spec.env.isEmpty { arguments += ["-c", "\(prefix).env=\(table(spec.env))"] }
            if let url = spec.url { arguments += ["-c", "\(prefix).url=\(toml(url))"] }
            if !spec.headers.isEmpty { arguments += ["-c", "\(prefix).http_headers=\(table(spec.headers))"] }
        }
        return arguments
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("aiharness-codex-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let schemaFile = directory.appendingPathComponent("schema.json")
                    try Self.strictSchema(request.schema).encoded().write(to: schemaFile)

                    var arguments = [
                        "exec", "--json", "--ephemeral", "--skip-git-repo-check",
                        "--sandbox", "read-only", "-C", directory.path,
                        "--output-schema", schemaFile.path
                    ]
                    if config.model != "default" { arguments += ["-m", config.model] }
                    arguments += Self.mcpArguments(mcpServers)
                    arguments.append(CLIPrompt.combined(request))

                    let started = Date()
                    log.debug("spawning codex", ["executable": executable, "model": config.model, "timeout_s": String(Int(timeout))])
                    var answer: String?
                    var usage = CompletionUsage()
                    for try await line in Subprocess.lines(
                        executable, arguments: arguments, timeout: timeout,
                        workingDirectory: directory, classify: Self.classifyExit
                    ) {
                        try Task.checkCancellation()
                        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                        else { continue }

                        switch event["type"] as? String {
                        case "item.completed":
                            if let item = event["item"] as? [String: Any], item["type"] as? String == "mcp_tool_call" {
                                // names and status only: arguments and results may hold user data
                                log.info("mcp tool call", [
                                    "server": item["server"] as? String ?? "", "tool": item["tool"] as? String ?? "",
                                    "status": item["status"] as? String ?? "",
                                    "error": (item["error"] as? [String: Any])?["message"] as? String ?? ""
                                ])
                                continue
                            }
                            guard let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
                                  let text = item["text"] as? String else { continue }
                            answer = text
                            continuation.yield(.text(text))
                            if let snapshot = JSONCompleter.complete(text) { continuation.yield(.snapshot(snapshot)) }
                        case "turn.completed":
                            if let reported = event["usage"] as? [String: Any] {
                                usage = CompletionUsage(
                                    inputTokens: reported["input_tokens"] as? Int,
                                    outputTokens: (reported["output_tokens"] as? Int).map {
                                        $0 + (reported["reasoning_output_tokens"] as? Int ?? 0)
                                    }
                                )
                            }
                        case "turn.failed", "error":
                            let message = ((event["error"] as? [String: Any])?["message"] as? String)
                                ?? event["message"] as? String ?? line
                            throw Self.classifyExit(status: 1, stderr: message, executable: executable)
                        default:
                            continue
                        }
                    }
                    try Task.checkCancellation()
                    guard let answer, let json = JSONExtractor.firstObject(in: answer) else {
                        throw AIProviderError.badResponse("codex ended without a JSON answer")
                    }

                    log.debug("codex finished", ["duration_ms": String(Int(Date().timeIntervalSince(started) * 1_000))])
                    continuation.yield(.usage(usage))
                    continuation.yield(.done(json: json, model: config.model))
                    continuation.finish()
                } catch {
                    if !(error is CancellationError) {
                        log.error("codex failed", ["executable": executable, "error": String(describing: error)])
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// OpenAI structured outputs are strict: every object lists all its properties in `required`
    /// and forbids extra ones. Optional properties become nullable instead.
    static func strictSchema(_ schema: JSONValue) -> JSONValue {
        switch schema {
        case var .object(object):
            if object["type"]?.stringValue == "object", let properties = object["properties"]?.objectValue {
                let required = Set(object["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                var strict: [String: JSONValue] = [:]
                for (name, property) in properties {
                    let converted = strictSchema(property)
                    strict[name] = required.contains(name) ? converted : nullable(converted)
                }
                object["properties"] = .object(strict)
                object["required"] = .array(properties.keys.sorted().map(JSONValue.string))
                object["additionalProperties"] = false
            }
            if let items = object["items"] { object["items"] = strictSchema(items) }
            return .object(object)
        case let .array(values):
            return .array(values.map(strictSchema))
        default:
            return schema
        }
    }

    private static func nullable(_ schema: JSONValue) -> JSONValue {
        guard case var .object(object) = schema else { return schema }

        switch object["type"] {
        case let .string(type)?: object["type"] = .array([.string(type), "null"])
        case let .array(types)? where !types.contains("null"): object["type"] = .array(types + ["null"])
        default: break
        }
        if let values = object["enum"]?.arrayValue, !values.contains(.null) { object["enum"] = .array(values + [.null]) }
        return .object(object)
    }

    /// Maps a failed `codex` run onto a typed error.
    static func classifyExit(status: Int32, stderr: String, executable: String) -> AIProviderError {
        let lowered = stderr.lowercased()
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["not logged in", "login", "unauthorized", "401", "authentication"].contains(where: lowered.contains) {
            return .unauthorized("\(detail) — run `codex login`")
        }
        if ["usage limit", "rate limit", "429"].contains(where: lowered.contains) { return .rateLimited(retryAfter: nil, detail) }
        if ["insufficient_quota", "quota", "credits"].contains(where: lowered.contains) { return .quotaExceeded(detail) }
        if lowered.contains("model") && (lowered.contains("not found") || lowered.contains("not supported")
            || lowered.contains("does not exist")) {
            return .modelNotFound(detail)
        }
        if lowered.contains("invalid_json_schema") || lowered.contains("schema") { return .invalidRequest(detail) }
        if ["stream disconnected", "network", "connection", "timed out"].contains(where: lowered.contains) {
            return .network(detail)
        }
        return .request("'\(executable)' failed (\(status)): \(detail.prefix(500))")
    }
}
#endif
