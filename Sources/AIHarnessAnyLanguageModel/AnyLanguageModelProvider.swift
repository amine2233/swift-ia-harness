import AIHarness
import AnyLanguageModel
import Foundation

/// One adapter for every AnyLanguageModel backend (Apple on-device, Anthropic,
/// OpenAI-compatible, Gemini, Ollama…).
///
/// The request's JSON Schema is decoded into a `GenerationSchema`, so any
/// `StructuredTask` gets guided generation without a `@Generable` type. When
/// the schema uses something ALM cannot express, it falls back to plain text
/// with the schema in the instructions and extracts the JSON object.
public struct AnyLanguageModelProvider: AIProvider {
    public let config: AIProviderConfig
    private let make: @Sendable () async throws -> any LanguageModel
    private let log: ScopedAILogger
    /// Opens the tools (MCP servers) for one call; nil = no tools.
    private let openTools: (@Sendable () async throws -> any AIToolSession)?
    /// Max tool calls in one generation (then the model is told to answer).
    private let maxToolCalls: Int
    /// Whether guided generation (a response schema) can be combined with tools. False for backends
    /// that enforce the schema with a grammar from the first token (Ollama, llama.cpp): the model could
    /// never emit a tool call, so with tools the schema goes into the instructions instead.
    private let schemaWithTools: Bool

    public init(
        config: AIProviderConfig,
        logger: any AILogger = NoopAILogger(),
        tools: (@Sendable () async throws -> any AIToolSession)? = nil,
        maxToolCalls: Int = 8,
        schemaWithTools: Bool = true,
        model: @escaping @Sendable () async throws -> any LanguageModel
    ) {
        self.schemaWithTools = schemaWithTools
        self.config = config
        self.make = model
        self.log = logger.scoped(AILogSource.providers)
        self.openTools = tools
        self.maxToolCalls = maxToolCalls
    }

    private func session(_ model: any LanguageModel, instructions: String, tools: [any Tool]) -> LanguageModelSession {
        let session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
        if !tools.isEmpty { session.toolExecutionDelegate = ToolCallGuard(maxCalls: maxToolCalls, log: log) }
        return session
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let meta: AILogMetadata = ["provider": config.id, "kind": config.kind.rawValue, "model": config.model]
                let started = Date()
                var toolSession: (any AIToolSession)?
                do {
                    let model = try await make()
                    if let openTools {
                        do {
                            toolSession = try await openTools()
                        } catch let error as AIProviderError {
                            throw error
                        } catch {
                            throw AIProviderError.toolFailed(Self.describe(error))
                        }
                        log.debug("tools ready", meta.merging(["tools": String(toolSession?.tools.count ?? 0)]) { $1 })
                    }
                    let tools = toolSession?.tools ?? []
                    var options = GenerationOptions()
                    options.maximumResponseTokens = request.maxTokens
                    let final: GeneratedContent?
                    let usage: CompletionUsage
                    if let schema = Self.generationSchema(request.schema), !tools.isEmpty, !schemaWithTools {
                        // Grammar-constrained backend + tools: phase 1 lets the model call tools freely,
                        // phase 2 asks for the final answer under the schema (tool results are in the transcript).
                        log.debug("two-phase generation (tools, then schema)", meta)
                        let session = session(model, instructions: request.system, tools: tools)
                        let gather = try await session.respond(
                            to: Prompt(request.prompt + "\n\n" + Self.gatherInstruction),
                            options: options
                        )
                        try Task.checkCancellation()
                        let (content, answerUsage) = try await Self.pump(
                            session.streamResponse(to: Prompt(Self.answerInstruction), schema: schema, options: options),
                            into: continuation
                        )
                        final = content
                        usage = Self.sum(answerUsage, gather.usage)
                    } else if let schema = Self.generationSchema(request.schema), tools.isEmpty || schemaWithTools {
                        log.debug("request (guided generation)", meta)
                        let session = session(model, instructions: request.system, tools: tools)
                        (final, usage) = try await Self.pump(
                            session.streamResponse(to: Prompt(request.prompt), schema: schema, options: options),
                            into: continuation
                        )
                    } else {
                        log.notice(tools.isEmpty
                            ? "schema not expressible as a GenerationSchema: plain text + JSON extraction"
                            : "tools with a grammar-constrained backend: schema in the instructions, JSON extraction", meta)
                        let session = session(
                            model, instructions: Self.plainInstructions(request, withTools: !tools.isEmpty), tools: tools
                        )
                        (final, usage) = try await Self.pump(
                            session.streamResponse(to: Prompt(request.prompt), options: options),
                            into: continuation
                        )
                    }
                    guard let final, let json = Self.finalJSON(final)
                    else {
                        throw AIProviderError.badResponse(
                            "\(config.name) produced no JSON object (empty or truncated answer; try a larger max_tokens)"
                        )
                    }

                    continuation.yield(.usage(usage))
                    log.debug("response complete", meta.merging([
                        "duration_ms": String(Int(Date().timeIntervalSince(started) * 1_000)),
                        "json_bytes": String(json.count)
                    ]) { $1 })
                    continuation.yield(.done(json: json, model: config.model))
                    await toolSession?.close()
                    continuation.finish()
                } catch is CancellationError {
                    await toolSession?.close()
                    continuation.finish(throwing: CancellationError())
                } catch let error as AIProviderError {
                    await toolSession?.close()
                    log.error("provider error", meta.merging(["error": error.localizedDescription]) { $1 })
                    continuation.finish(throwing: error)
                } catch {
                    await toolSession?.close()
                    // a tool that threw past the model (ALM's ToolCallError) is a tool failure
                    let classified = String(describing: type(of: error)).contains("ToolCallError")
                        ? AIProviderError.toolFailed(Self.describe(error))
                        : AIProviderError.classify(error) // HTTP status, URLError, timeouts… → typed errors
                    log.error("request failed", meta.merging([
                        "error": classified.localizedDescription, "retryable": String(classified.isRetryable)
                    ]) { $1 })
                    continuation.finish(throwing: classified)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Forwards every snapshot as `text` + `snapshot` events; returns the last content and usage.
    private static func pump<Content>(
        _ stream: LanguageModelSession.ResponseStream<Content>,
        into continuation: AsyncThrowingStream<CompletionEvent, any Error>.Continuation
    ) async throws -> (GeneratedContent?, CompletionUsage) {
        var last: GeneratedContent?
        var typed = ""
        var usage = CompletionUsage()
        for try await snapshot in stream {
            try Task.checkCancellation()
            last = snapshot.rawContent
            let text = text(snapshot.rawContent)
            if text != typed {
                continuation.yield(.text(text.hasPrefix(typed) ? String(text.dropFirst(typed.count)) : "\n" + text))
                typed = text
            }
            if let json = partialJSON(snapshot.rawContent) { continuation.yield(.snapshot(json)) }
            let reported = snapshot.usage
            usage = CompletionUsage(
                inputTokens: reported.input.totalTokenCount > 0 ? reported.input.totalTokenCount : nil,
                outputTokens: reported.output.totalTokenCount > 0 ? reported.output.totalTokenCount : nil
            )
        }
        return (last, usage)
    }

    /// nil when ALM cannot represent the schema; the caller then falls back to plain text.
    static func generationSchema(_ schema: AIHarness.JSONValue) -> GenerationSchema? {
        guard let data = try? schema.encoded() else { return nil }

        return try? JSONDecoder().decode(GenerationSchema.self, from: data)
    }

    static let gatherInstruction = "Before answering, call the available tools you need (for example when the "
        + "request asks you to). When you have what you need, reply with a short summary of the tool results."
    static let answerInstruction = "Now write the final answer: one JSON object following the required schema, "
        + "applying everything the tool results said."

    static func sum(_ usage: CompletionUsage, _ more: LanguageModelSession.Usage) -> CompletionUsage {
        var total = usage
        if more.input.totalTokenCount > 0 { total.inputTokens = (total.inputTokens ?? 0) + more.input.totalTokenCount }
        if more.output.totalTokenCount > 0 { total.outputTokens = (total.outputTokens ?? 0) + more.output.totalTokenCount }
        return total
    }

    static func plainInstructions(_ request: CompletionRequest, withTools: Bool = false) -> String {
        let schema = (try? request.schema.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let toolsRule = withTools
            ? "\n\nYou can call the available tools first when they help (for example when the request asks you to). "
                + "After the tool results, write the final answer."
            : ""
        return request.system + toolsRule
            + "\n\nThe final answer is one JSON object matching this JSON Schema, and nothing else:\n" + schema
    }

    /// What the model has typed so far: ALM hands back either the raw string or a parsed object.
    private static func text(_ content: GeneratedContent) -> String {
        if case let .string(text) = content.kind { return text }
        return content.jsonString
    }

    /// ALM falls back to a raw string when the JSON so far does not parse; the completer closes it.
    private static func partialJSON(_ content: GeneratedContent) -> Data? {
        if case let .string(text) = content.kind { return JSONCompleter.complete(text) }
        return Data(content.jsonString.utf8)
    }

    private static func finalJSON(_ content: GeneratedContent) -> Data? {
        if case let .string(text) = content.kind { return JSONExtractor.firstObject(in: text) }
        return Data(content.jsonString.utf8)
    }

    static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
