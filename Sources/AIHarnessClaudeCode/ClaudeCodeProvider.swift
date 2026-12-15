#if os(macOS) || os(Linux)
import AIHarness
import Foundation
import AIHarnessCLISupport

/// Claude Code CLI in headless mode (`claude -p`): uses the machine's Claude
/// login, so no API key. Tools are disabled and `--json-schema` makes the
/// CLI return validated structured output. `stream-json` with partial
/// messages lets us render the draft as it is typed. `baseURL` is unused;
/// `model` is passed through (`sonnet`, `opus`, or a full model id).
public struct ClaudeCodeProvider: AIProvider {
    public let config: AIProviderConfig
    let executable: String
    let timeout: TimeInterval
    /// MCP servers the model may use (resolved from `.mcp.json`); their tools are allowed, nothing else.
    let mcpServers: [String: MCPServerSpec]
    private let log: ScopedAILogger

    public init(
        config: AIProviderConfig,
        executable: String,
        timeout: TimeInterval = 180,
        mcpServers: [String: MCPServerSpec] = [:],
        logger: any AILogger = NoopAILogger()
    ) {
        self.config = config
        self.executable = executable
        self.timeout = timeout
        self.mcpServers = mcpServers
        self.log = logger.scoped(AILogSource.claudeCode)
    }

    /// Built-in tools stay off; MCP servers come only from our own file (`--strict-mcp-config`)
    /// and only their tools are pre-approved (`mcp__<server>`).
    static func arguments(
        model: String, request: CompletionRequest, schema: String, mcpConfigFile: URL?, servers: [String]
    ) -> [String] {
        var arguments = [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--no-session-persistence", "--tools", "", "--strict-mcp-config"
        ]
        if let mcpConfigFile, !servers.isEmpty {
            arguments += ["--mcp-config", mcpConfigFile.path, "--allowedTools"] + servers.sorted().map { "mcp__\($0)" }
        }
        return arguments + [
            "--model", model, "--system-prompt", request.system, "--json-schema", schema, request.prompt
        ]
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var mcpFile: URL?
                defer { if let mcpFile { try? FileManager.default.removeItem(at: mcpFile) } }
                do {
                    let schema = try String(decoding: JSONEncoder().encode(request.schema), as: UTF8.self)
                    if !mcpServers.isEmpty {
                        let file = FileManager.default.temporaryDirectory
                            .appendingPathComponent("aiharness-mcp-\(UUID().uuidString).json")
                        try JSONEncoder().encode(MCPConfig(servers: mcpServers)).write(to: file, options: .atomic)
                        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                        mcpFile = file
                        log.debug("mcp servers enabled", ["servers": mcpServers.keys.sorted().joined(separator: ",")])
                    }
                    let arguments = Self.arguments(
                        model: config.model, request: request, schema: schema,
                        mcpConfigFile: mcpFile, servers: Array(mcpServers.keys)
                    )
                    var typed = ""
                    var finished = false
                    let started = Date()
                    log.debug("spawning claude", ["executable": executable, "model": config.model, "timeout_s": String(Int(timeout))])
                    for try await line in Subprocess.lines(
                        executable,
                        arguments: arguments,
                        timeout: timeout,
                        classify: Self.classifyExit
                    ) {
                        try Task.checkCancellation()
                        guard let object = try? JSONSerialization
                            .jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }

                        if object["is_error"] != nil {
                            let (json, usage) = try Self.finalOutput(object)
                            continuation.yield(.usage(usage))
                            continuation.yield(.done(json: json, model: config.model))
                            finished = true
                        } else if let delta = Self.delta(in: object) {
                            typed += delta
                            continuation.yield(.text(delta))
                            if let partial = Self
                                .partialSnapshot(typed) { continuation.yield(.snapshot(partial)) }
                        }
                    }
                    try Task.checkCancellation() // a cancelled run is not a failure
                    guard finished else { throw AIProviderError.badResponse("claude ended without a result") }

                    log.debug("claude finished", ["duration_ms": String(Int(Date().timeIntervalSince(started) * 1_000))])

                    continuation.finish()
                } catch {
                    if !(error is CancellationError) {
                        log.error("claude failed", ["executable": executable, "error": String(describing: error)])
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Maps a failed `claude` run (exit status + stderr) onto a typed error.
    static func classifyExit(status: Int32, stderr: String, executable: String) -> AIProviderError {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = text.lowercased()
        let detail = text.isEmpty ? "'\(executable)' exited with \(status)" : text
        if ["not logged in", "login", "authenticat", "unauthorized", "invalid api key", "oauth"].contains(where: lowered.contains) {
            return .unauthorized("\(detail) — run `claude` once to sign in")
        }
        if ["rate limit", "usage limit", "quota", "429"].contains(where: lowered.contains) {
            return .rateLimited(retryAfter: nil, detail)
        }
        if ["overloaded", "529", "503", "temporarily"].contains(where: lowered.contains) { return .unavailable(detail) }
        if lowered.contains("model") && (lowered.contains("not found") || lowered.contains("invalid")) {
            return .modelNotFound(detail)
        }
        if ["network", "enotfound", "econnrefused", "etimedout", "connection"].contains(where: lowered.contains) {
            return .network(detail)
        }
        return .request("'\(executable)' exited with \(status): \(detail)")
    }

    /// Text or tool-input fragments from `--include-partial-messages` events.
    private static func delta(in object: [String: Any]) -> String? {
        guard object["type"] as? String == "stream_event",
              let delta = (object["event"] as? [String: Any])?["delta"] as? [String: Any]
        else { return nil }

        return delta["text"] as? String ?? delta["partial_json"] as? String
    }

    /// The CLI sometimes streams the structured output as one escaped JSON
    /// string under a placeholder key (`{"$PARAMETER_NAME": "{\"title\": …`);
    /// unwrap that so partial drafts still render.
    static func partialSnapshot(_ typed: String) -> Data? {
        guard let completed = JSONCompleter.complete(typed) else { return nil }

        if let object = try? JSONSerialization.jsonObject(with: completed) as? [String: Any],
           object.count == 1, let inner = object.values.first as? String, inner.contains("{") {
            return JSONCompleter.complete(inner)
        }
        return completed
    }

    private static func finalOutput(_ object: [String: Any]) throws -> (Data, CompletionUsage) {
        if object["is_error"] as? Bool == true {
            throw classifyExit(status: 1, stderr: object["result"] as? String ?? "claude reported an error", executable: "claude")
        }
        let structured = object["structured_output"]
        let json: Data
        if let structured, !(structured is NSNull), JSONSerialization.isValidJSONObject(structured) {
            json = try JSONSerialization.data(withJSONObject: structured)
        } else if let text = object["result"] as? String,
                  let extracted = JSONExtractor.firstObject(in: text) {
            json = extracted
        } else {
            throw AIProviderError.badResponse("claude returned no structured output")
        }
        let usage = object["usage"] as? [String: Any]
        return (
            json,
            CompletionUsage(
                // the CLI reports cached prompt tokens separately: count them as input
                inputTokens: usage.map { usage in
                    ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                        .compactMap { usage[$0] as? Int }.reduce(0, +)
                },
                outputTokens: usage?["output_tokens"] as? Int,
                costUSD: object["total_cost_usd"] as? Double
            )
        )
    }
}
#endif
