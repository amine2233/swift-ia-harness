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
    private let make: @Sendable () throws -> any LanguageModel
    private let log: ScopedAILogger

    public init(
        config: AIProviderConfig,
        logger: any AILogger = NoopAILogger(),
        model: @escaping @Sendable () throws -> any LanguageModel
    ) {
        self.config = config
        self.make = model
        self.log = logger.scoped(AILogSource.providers)
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let meta: AILogMetadata = ["provider": config.id, "kind": config.kind.rawValue, "model": config.model]
                let started = Date()
                do {
                    let model = try make()
                    var options = GenerationOptions()
                    options.maximumResponseTokens = request.maxTokens
                    let final: GeneratedContent?
                    let usage: CompletionUsage
                    if let schema = Self.generationSchema(request.schema) {
                        log.debug("request (guided generation)", meta)
                        let session = LanguageModelSession(model: model, instructions: request.system)
                        (final, usage) = try await Self.pump(
                            session.streamResponse(to: Prompt(request.prompt), schema: schema, options: options),
                            into: continuation
                        )
                    } else {
                        log.notice("schema not expressible as a GenerationSchema: plain text + JSON extraction", meta)
                        let session = LanguageModelSession(
                            model: model,
                            instructions: Self.plainInstructions(request)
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
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as AIProviderError {
                    log.error("provider error", meta.merging(["error": error.localizedDescription]) { $1 })
                    continuation.finish(throwing: error)
                } catch {
                    // HTTP status, URLError, timeouts… → typed AIProviderError (unauthorized, rateLimited, …)
                    let classified = AIProviderError.classify(error)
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

    static func plainInstructions(_ request: CompletionRequest) -> String {
        let schema = (try? request.schema.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return request.system + "\n\nAnswer with one JSON object matching this JSON Schema, and nothing else:\n" + schema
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
