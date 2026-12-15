#if os(macOS) || os(Linux)
import AIHarness
import AIHarnessCLISupport
import Foundation

/// Google Antigravity's CLI (`agy`) in print mode: Gemini models through the machine's
/// Antigravity login, no API key in the harness config.
///
/// Runs `agy --output-format stream-json --json-schema <file> --sandbox --print <prompt>` in a
/// fresh temporary directory: answer text streams as `text_delta`s (live preview) and the final
/// `result` carries `structured_output` validated against the task's schema. `model` is an
/// Antigravity model id (`agy models`, e.g. `gemini-4-neon-low`) or `default`. Tokens are
/// reported, cost is not: set `pricing` to estimate one.
public struct AntigravityProvider: AIProvider {
    public let config: AIProviderConfig
    let executable: String
    let timeout: TimeInterval
    private let log: ScopedAILogger

    public init(
        config: AIProviderConfig,
        executable: String = "agy",
        timeout: TimeInterval = 300,
        logger: any AILogger = NoopAILogger()
    ) {
        self.config = config
        self.executable = executable
        self.timeout = timeout
        self.log = logger.scoped(AILogSource.antigravity)
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("aiharness-agy-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let schemaFile = directory.appendingPathComponent("schema.json")
                    try request.schema.encoded().write(to: schemaFile)

                    // flags first: `--print` takes the next argument as the prompt
                    var arguments = [
                        "--output-format", "stream-json", "--json-schema", schemaFile.path,
                        "--sandbox", "--disable-slash-commands"
                    ]
                    if config.model != "default" { arguments += ["--model", config.model] }
                    arguments += ["--print", CLIPrompt.combined(request)]

                    let started = Date()
                    log.debug("spawning agy", ["executable": executable, "model": config.model, "timeout_s": String(Int(timeout))])
                    var typed = ""
                    var usage = CompletionUsage()
                    var final: Data?
                    for try await line in Subprocess.lines(
                        executable, arguments: arguments, timeout: timeout,
                        workingDirectory: directory, classify: Self.classifyExit
                    ) {
                        try Task.checkCancellation()
                        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                        else { continue }

                        switch event["event"] as? String {
                        case "step_update":
                            guard let step = event["step_update"] as? [String: Any] else { continue }
                            if step["step_type"] as? String == "agent_response", let delta = step["text_delta"] as? String {
                                typed += delta
                                continuation.yield(.text(delta))
                                if let snapshot = JSONCompleter.complete(typed) { continuation.yield(.snapshot(snapshot)) }
                            }
                            if let reported = step["usage"] as? [String: Any] { usage = Self.usage(reported) }
                        case "result":
                            guard let result = event["result"] as? [String: Any] else { continue }
                            if let reported = result["usage"] as? [String: Any] { usage = Self.usage(reported) }
                            let status = result["status"] as? String ?? ""
                            guard status == "SUCCESS" else {
                                let message = result["error"] as? String ?? result["response"] as? String ?? status
                                throw Self.classifyExit(status: 1, stderr: message, executable: executable)
                            }
                            if let structured = result["structured_output"], !(structured is NSNull),
                               JSONSerialization.isValidJSONObject(structured) {
                                final = try JSONSerialization.data(withJSONObject: structured)
                            } else if let text = result["response"] as? String {
                                final = JSONExtractor.firstObject(in: text)
                            }
                        case "error":
                            let message = (event["error"] as? [String: Any])?["message"] as? String
                                ?? event["message"] as? String ?? line
                            throw Self.classifyExit(status: 1, stderr: message, executable: executable)
                        default:
                            continue
                        }
                    }
                    try Task.checkCancellation()
                    guard let final else { throw AIProviderError.badResponse("agy ended without a JSON answer") }

                    log.debug("agy finished", ["duration_ms": String(Int(Date().timeIntervalSince(started) * 1_000))])
                    continuation.yield(.usage(usage))
                    continuation.yield(.done(json: final, model: config.model))
                    continuation.finish()
                } catch {
                    if !(error is CancellationError) {
                        log.error("agy failed", ["executable": executable, "error": String(describing: error)])
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func usage(_ reported: [String: Any]) -> CompletionUsage {
        CompletionUsage(
            inputTokens: ["input_tokens", "cache_read_tokens"].compactMap { reported[$0] as? Int }.reduce(0, +),
            outputTokens: reported["output_tokens"] as? Int
        )
    }

    /// Maps a failed `agy` run onto a typed error.
    static func classifyExit(status: Int32, stderr: String, executable: String) -> AIProviderError {
        let lowered = stderr.lowercased()
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["sign in", "not logged in", "login", "unauthenticated", "401", "credentials"].contains(where: lowered.contains) {
            return .unauthorized("\(detail) — run `agy login`")
        }
        if ["quota", "exhausted", "usage limit"].contains(where: lowered.contains) { return .quotaExceeded(detail) }
        if ["rate limit", "429", "resource_exhausted"].contains(where: lowered.contains) { return .rateLimited(retryAfter: nil, detail) }
        if lowered.contains("model") && ["not found", "unknown", "invalid", "not available", "unsupported"].contains(where: lowered.contains) {
            return .modelNotFound(detail)
        }
        if ["network", "connection", "timed out", "unavailable"].contains(where: lowered.contains) { return .network(detail) }
        return .request("'\(executable)' failed (\(status)): \(detail.prefix(500))")
    }
}
#endif
