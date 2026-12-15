import Foundation

/// The result of a task plus who produced it and what it cost.
public struct Generated<Output: Sendable>: Sendable {
    public let output: Output
    public let providerId: String
    public let model: String
    public let usage: CompletionUsage

    public init(output: Output, providerId: String, model: String, usage: CompletionUsage) {
        self.output = output
        self.providerId = providerId
        self.model = model
        self.usage = usage
    }
}

extension Generated: Equatable where Output: Equatable {}

/// A step of the pipeline. Emitted when the step starts and again when it has
/// something to say (`detail`); `elapsedMs` counts from the request.
public struct GenerationStage: Sendable, Equatable, Codable {
    public enum Step: String, Sendable, CaseIterable, Codable {
        case resolve, context, wait, stream, validate, done
    }

    public let step: Step
    public let detail: String?
    public let elapsedMs: Int

    enum CodingKeys: String, CodingKey {
        case step, detail
        case elapsedMs = "elapsed_ms"
    }

    public init(_ step: Step, detail: String? = nil, elapsedMs: Int) {
        self.step = step
        self.detail = detail
        self.elapsedMs = elapsedMs
    }
}

/// What a caller sees while a task runs.
public enum GenerationEvent<Output: Sendable, Partial: Sendable & Equatable>: Sendable {
    case stage(GenerationStage)
    /// Raw model output as it arrives (append to the previous `text`).
    case text(String)
    case partial(Partial)
    case usage(CompletionUsage)
    case result(Generated<Output>)
}

/// Errors with a stable `code`, suitable for an API response.
public enum GenerationError: Error, Equatable, Sendable {
    case notConfigured
    case providerNotFound(String)
    case provider(String)
    case badOutput(String)
    case invalidInput(String)

    public var code: String {
        switch self {
        case .notConfigured: "AI_NOT_CONFIGURED"
        case .providerNotFound: "AI_PROVIDER_NOT_FOUND"
        case .provider: "AI_PROVIDER"
        case .badOutput: "AI_BAD_OUTPUT"
        case .invalidInput: "AI_INVALID_INPUT"
        }
    }
}

extension GenerationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConfigured: "no AI provider configured"
        case let .providerNotFound(id): "no AI provider '\(id)'"
        case let .provider(message), let .badOutput(message), let .invalidInput(message): message
        }
    }
}

/// Runs `StructuredTask`s on the configured providers. The configuration is
/// read on every call, so edits apply immediately.
public struct StructuredGenerator: Sendable {
    /// Hook to renew a credential (OAuth token…) right before a call.
    public typealias CredentialRefresher = @Sendable (AIProviderConfig) async throws -> AIProviderConfig

    private let configSource: any AIConfigSource
    private let registry: AIProviderRegistry
    private let refresh: CredentialRefresher?

    public init(
        config: any AIConfigSource,
        registry: AIProviderRegistry,
        refreshCredential: CredentialRefresher? = nil
    ) {
        self.configSource = config
        self.registry = registry
        self.refresh = refreshCredential
    }

    /// Streams the run of `task`; `providerId` nil = the configured default.
    public func stream<Task: StructuredTask>(
        _ task: Task,
        providerId: String? = nil
    ) -> AsyncThrowingStream<GenerationEvent<Task.Output, Task.Partial>, any Error> {
        AsyncThrowingStream { continuation in
            let work = _Concurrency.Task {
                do {
                    try await self.run(task, providerId: providerId) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The non-streaming form.
    public func generate<Task: StructuredTask>(
        _ task: Task,
        providerId: String? = nil
    ) async throws -> Generated<Task.Output> {
        for try await event in stream(task, providerId: providerId) {
            if case let .result(generated) = event { return generated }
        }
        throw GenerationError.provider("stream ended without a result")
    }

    /// The providers a client may pick from (no secrets).
    public func providers() async throws -> (providers: [AIProviderConfig], defaultId: String?) {
        let config = try await configSource.current()
        return (config.providers.map { var copy = $0; copy.apiKey = nil; return copy }, config.defaultProviderId)
    }

    private func run<Task: StructuredTask>(
        _ task: Task,
        providerId: String?,
        emit: @Sendable (GenerationEvent<Task.Output, Task.Partial>) -> Void
    ) async throws {
        let started = Date()
        func stage(_ step: GenerationStage.Step, _ detail: String? = nil) {
            emit(.stage(GenerationStage(step, detail: detail, elapsedMs: Int(Date().timeIntervalSince(started) * 1_000))))
        }

        stage(.resolve)
        let (provider, config) = try await resolve(providerId)
        stage(.resolve, "\(config.name) (\(config.model))")

        stage(.context)
        let prompt = try await task.makePrompt()
        let request = CompletionRequest(
            system: task.systemPrompt,
            prompt: prompt,
            schema: task.schema,
            schemaName: task.schemaName,
            maxTokens: config.maxTokens ?? 2_048
        )
        stage(.context, "~\(request.prompt.count / 4) prompt tokens")

        stage(.wait)
        var usage = CompletionUsage()
        var lastPartial: Task.Partial?
        var streaming = false
        do {
            for try await event in provider.stream(request) {
                try _Concurrency.Task.checkCancellation()
                switch event {
                case let .text(delta):
                    if !streaming { stage(.stream); streaming = true }
                    emit(.text(delta))
                case let .snapshot(data):
                    if !streaming { stage(.stream); streaming = true }
                    if let partial = task.partial(from: data), partial != lastPartial {
                        lastPartial = partial
                        emit(.partial(partial))
                    }
                case let .usage(reported):
                    usage = reported
                    emit(.usage(reported))
                case let .done(json, model):
                    stage(.validate)
                    let output: Task.Output
                    do {
                        output = try task.parse(json)
                    } catch {
                        throw GenerationError.badOutput(
                            "\(config.name) returned an unusable answer: \(error.localizedDescription)"
                        )
                    }
                    let priced = Self.priced(usage, for: config)
                    if priced != usage { emit(.usage(priced)) }
                    stage(.done)
                    emit(.result(Generated(output: output, providerId: config.id, model: model, usage: priced)))
                    return
                }
            }
        } catch let error as GenerationError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AIProviderError {
            throw GenerationError.provider(error.localizedDescription)
        } catch {
            throw GenerationError.provider(String(describing: error))
        }
        throw GenerationError.provider("\(config.name) ended the stream without a result")
    }

    /// Vendor-reported cost wins; otherwise the configured pricing, or zero for local models.
    public static func priced(_ usage: CompletionUsage, for config: AIProviderConfig) -> CompletionUsage {
        guard usage.costUSD == nil else { return usage }

        var priced = usage
        if let pricing = config.pricing {
            priced.costUSD = pricing.cost(inputTokens: usage.inputTokens, outputTokens: usage.outputTokens)
            priced.estimated = true
        } else if config.kind.isFree {
            priced.costUSD = 0
        }
        return priced
    }

    private func resolve(_ id: String?) async throws -> (any AIProvider, AIProviderConfig) {
        let config = try await configSource.current()
        var selected: AIProviderConfig
        if let id {
            guard let found = config.provider(id) else { throw GenerationError.providerNotFound(id) }
            selected = found
        } else {
            guard let found = config.defaultProvider else { throw GenerationError.notConfigured }
            selected = found
        }
        if let refresh { selected = try await refresh(selected) }
        do {
            return try (registry.make(selected), selected)
        } catch {
            throw GenerationError.provider((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }
}
