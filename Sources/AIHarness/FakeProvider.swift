import Foundation

/// Scripted provider for tests, previews and demos: streams canned JSON in
/// chunks and records requests. Register it under `.fake` to run an app with no model.
public actor FakeProvider: AIProvider {
    public nonisolated let config: AIProviderConfig
    private var responses: [String]
    private let respond: (@Sendable (CompletionRequest) -> String)?
    public private(set) var requests: [CompletionRequest] = []
    private let failure: AIProviderError?
    private let chunkSize: Int
    private let delay: Duration

    /// `responses` are consumed in order; `respond`, when set, answers every request instead.
    public init(
        config: AIProviderConfig? = nil,
        responses: [String] = [],
        respond: (@Sendable (CompletionRequest) -> String)? = nil,
        failure: AIProviderError? = nil,
        chunkSize: Int = 12,
        delay: Duration = .zero
    ) {
        // swiftlint:disable:next force_try
        self.config = config ?? (try! AIProviderConfig(id: "fake", kind: .fake, name: "Fake", model: "fake"))
        self.responses = responses
        self.respond = respond
        self.failure = failure
        self.chunkSize = chunkSize
        self.delay = delay
    }

    private func next(_ request: CompletionRequest) throws -> String {
        requests.append(request)
        if let failure { throw failure }
        if let respond { return respond(request) }
        guard !responses.isEmpty else { throw AIProviderError.badResponse("fake provider has no scripted response") }

        return responses.removeFirst()
    }

    public nonisolated func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let text = try await self.next(request)
                    var buffer = ""
                    for chunk in text.chunked(self.chunkSize) {
                        if self.delay > .zero { try await Task.sleep(for: self.delay) }
                        buffer += chunk
                        continuation.yield(.text(chunk))
                        if let snapshot = JSONCompleter.complete(buffer) { continuation.yield(.snapshot(snapshot)) }
                    }
                    guard let json = JSONExtractor.firstObject(in: text)
                    else { throw AIProviderError.badResponse("no JSON in scripted response") }

                    continuation.yield(.usage(CompletionUsage(inputTokens: request.prompt.count / 4, outputTokens: text.count / 4)))
                    continuation.yield(.done(json: json, model: self.config.model))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension String {
    func chunked(_ size: Int) -> [String] {
        var chunks: [String] = []
        var index = startIndex
        while index < endIndex {
            let end = self.index(index, offsetBy: size, limitedBy: endIndex) ?? endIndex
            chunks.append(String(self[index ..< end]))
            index = end
        }
        return chunks
    }
}
