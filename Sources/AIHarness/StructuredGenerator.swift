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

/// Runs `StructuredTask`s on the configured providers. The configuration is
/// read on every call, so edits apply immediately.
///
/// Failure handling: every error surfaces as a `GenerationError` (stable `code`,
/// `isRetryable`, `recoverySuggestion`); transient failures are retried with
/// backoff while nothing has been streamed yet; `GenerationPolicy` bounds the
/// time to first token, the whole run and the prompt size; cancelling the
/// consumer cancels the provider call.
public struct StructuredGenerator: Sendable {
    /// Hook to renew a credential (OAuth token…) right before a call.
    public typealias CredentialRefresher = @Sendable (AIProviderConfig) async throws -> AIProviderConfig

    private let configSource: any AIConfigSource
    private let registry: AIProviderRegistry
    private let refresh: CredentialRefresher?
    private let log: ScopedAILogger
    public let policy: GenerationPolicy

    public init(
        config: any AIConfigSource,
        registry: AIProviderRegistry,
        policy: GenerationPolicy = .default,
        refreshCredential: CredentialRefresher? = nil,
        logger: any AILogger = NoopAILogger()
    ) {
        self.configSource = config
        self.registry = registry
        self.policy = policy
        self.refresh = refreshCredential
        self.log = logger.scoped(AILogSource.generator)
    }

    /// Streams the run of `task`; `providerId` nil = the configured default, `model` nil = its configured model
    /// (another model must be allowed by the provider's `models`).
    /// The stream finishes with a `.result` or throws a `GenerationError` (or `CancellationError`).
    public func stream<Task: StructuredTask>(
        _ task: Task,
        providerId: String? = nil,
        model: String? = nil
    ) -> AsyncThrowingStream<GenerationEvent<Task.Output, Task.Partial>, any Error> {
        AsyncThrowingStream { continuation in
            let work = _Concurrency.Task {
                do {
                    try await self.run(task, providerId: providerId, model: model) { continuation.yield($0) }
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
        providerId: String? = nil,
        model: String? = nil
    ) async throws -> Generated<Task.Output> {
        for try await event in stream(task, providerId: providerId, model: model) {
            if case let .result(generated) = event { return generated }
        }
        try _Concurrency.Task.checkCancellation() // a cancelled consumer ends the stream early
        throw GenerationError.provider("stream ended without a result")
    }

    /// What a client may know about a configured provider (no secrets).
    public struct ProviderInfo: Sendable, Equatable {
        public let id: String
        public let kind: AIProviderKind
        public let name: String
        public let model: String
        public let isDefault: Bool
        /// False when the kind needs an API key and none is configured.
        public let isReady: Bool
    }

    /// The configured providers with their readiness.
    public func providerInfos() async throws -> [ProviderInfo] {
        let config = try await loadConfig()
        return config.providers.map {
            ProviderInfo(
                id: $0.id, kind: $0.kind, name: $0.name, model: $0.model,
                isDefault: $0.id == config.defaultProviderId,
                isReady: !registry.requiresAPIKey($0) || $0.hasAPIKey
            )
        }
    }

    /// The providers a client may pick from (no secrets).
    public func providers() async throws -> (providers: [AIProviderConfig], defaultId: String?) {
        let config = try await loadConfig()
        return (config.providers.map { var copy = $0; copy.apiKey = nil; return copy }, config.defaultProviderId)
    }

    // MARK: - Run

    private func run<Task: StructuredTask>(
        _ task: Task,
        providerId: String?,
        model: String?,
        emit: @escaping @Sendable (GenerationEvent<Task.Output, Task.Partial>) -> Void
    ) async throws {
        let started = Date()
        let stage: @Sendable (GenerationStage.Step, String?) -> Void = { step, detail in
            emit(.stage(GenerationStage(step, detail: detail, elapsedMs: Int(Date().timeIntervalSince(started) * 1_000))))
        }

        stage(.resolve, nil)
        let (provider, config) = try await resolve(providerId, model: model)
        stage(.resolve, "\(config.name) (\(config.model))")
        var meta: AILogMetadata = ["task": task.schemaName, "provider": config.id, "model": config.model]

        stage(.context, nil)
        let request = try await makeRequest(task, config: config, meta: meta)
        stage(.context, "~\(request.prompt.count / 4) prompt tokens")
        meta["prompt_chars"] = String(request.prompt.count)
        log.info("generation started", meta)

        let policy = policy.applying(config)
        var attempt = 1
        while true {
            let progress = Progress()
            do {
                let generated = try await withDeadlines(policy: policy, progress: progress) {
                    try await self.attempt(task, request: request, provider: provider, config: config,
                                           progress: progress, started: started, stage: stage, emit: emit)
                }
                stage(.done, nil)
                log.info("generation finished", meta.merging(Self.metadata(generated.usage).merging([
                    "duration_ms": Self.ms(since: started), "answer_model": generated.model, "attempts": String(attempt)
                ]) { $1 }) { $1 })
                emit(.result(generated))
                return
            } catch is CancellationError {
                log.notice("generation cancelled", meta.merging(["duration_ms": Self.ms(since: started)]) { $1 })
                throw CancellationError()
            } catch {
                let failure = GenerationError.wrap(error)
                let streamed = await progress.hasOutput
                guard failure.isRetryable, attempt < policy.maxAttempts, !streamed else {
                    log.error("generation failed", meta.merging([
                        "code": failure.code, "error": failure.localizedDescription,
                        "attempts": String(attempt), "duration_ms": Self.ms(since: started)
                    ]) { $1 })
                    throw failure
                }
                let delay = policy.delay(after: attempt, error: failure)
                log.warning("retrying after a transient failure", meta.merging([
                    "code": failure.code, "error": failure.localizedDescription,
                    "attempt": String(attempt), "delay_ms": String(Int(delay.seconds * 1_000))
                ]) { $1 })
                stage(.wait, "retry \(attempt + 1)/\(policy.maxAttempts) in \(String(format: "%.1f", delay.seconds))s: \(failure.code)")
                try await _Concurrency.Task.sleep(for: delay)
                attempt += 1
            }
        }
    }

    /// One call to the provider, consumed until `.done`.
    private func attempt<Task: StructuredTask>(
        _ task: Task,
        request: CompletionRequest,
        provider: any AIProvider,
        config: AIProviderConfig,
        progress: Progress,
        started: Date,
        stage: @escaping @Sendable (GenerationStage.Step, String?) -> Void,
        emit: @escaping @Sendable (GenerationEvent<Task.Output, Task.Partial>) -> Void
    ) async throws -> Generated<Task.Output> {
        stage(.wait, nil)
        var usage = CompletionUsage()
        var lastPartial: Task.Partial?
        do {
            for try await event in provider.stream(request) {
                try _Concurrency.Task.checkCancellation()
                switch event {
                case let .text(delta):
                    if await progress.markOutput() {
                        stage(.stream, nil)
                        log.debug("first token", ["provider": config.id, "ttft_ms": Self.ms(since: started)])
                    }
                    emit(.text(delta))
                case let .snapshot(data):
                    if await progress.markOutput() { stage(.stream, nil) }
                    // a partial that does not decode is simply not shown
                    if let partial = task.partial(from: data), partial != lastPartial {
                        lastPartial = partial
                        emit(.partial(partial))
                    }
                case let .usage(reported):
                    usage = reported
                    emit(.usage(reported))
                case let .done(json, model):
                    stage(.validate, nil)
                    let output: Task.Output
                    do {
                        output = try task.parse(json)
                    } catch let error as GenerationError {
                        throw error
                    } catch {
                        log.warning("answer rejected by the task", [
                            "provider": config.id, "reason": error.localizedDescription, "json_bytes": String(json.count)
                        ])
                        throw GenerationError.badOutput(
                            "\(config.name) returned an unusable answer: \(error.localizedDescription)"
                        )
                    }
                    let priced = Self.priced(usage, for: config, isFree: registry.isFree(config.kind))
                    if priced != usage { emit(.usage(priced)) }
                    return Generated(output: output, providerId: config.id, model: model, usage: priced)
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GenerationError.wrap(error)
        }
        throw GenerationError.provider("\(config.name) ended the stream without a result")
    }

    /// Runs `operation` under the policy's first-token and total deadlines.
    private func withDeadlines<T: Sendable>(
        policy: GenerationPolicy,
        progress: Progress,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard policy.timeout != nil || policy.firstTokenTimeout != nil else { return try await operation() }

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                let clock = ContinuousClock()
                let start = clock.now
                if let firstToken = policy.firstTokenTimeout, firstToken < (policy.timeout ?? .seconds(Int.max)) {
                    try await _Concurrency.Task.sleep(for: firstToken)
                    if await !progress.hasOutput {
                        throw GenerationError.timeout("no answer from the model within \(Int(firstToken.seconds))s")
                    }
                }
                guard let total = policy.timeout else {
                    try await _Concurrency.Task.sleep(for: .seconds(Int.max))
                    throw CancellationError()
                }
                let remaining = total - (clock.now - start)
                if remaining > .zero { try await _Concurrency.Task.sleep(for: remaining) }
                throw GenerationError.timeout("the model did not finish within \(Int(total.seconds))s")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    private func makeRequest<Task: StructuredTask>(
        _ task: Task,
        config: AIProviderConfig,
        meta: AILogMetadata
    ) async throws -> CompletionRequest {
        let prompt: String
        do {
            prompt = try await task.makePrompt()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let failure = (error as? GenerationError) ?? .invalidInput(error.localizedDescription)
            log.warning("prompt rejected", meta.merging(["code": failure.code, "error": failure.localizedDescription]) { $1 })
            throw failure
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GenerationError.invalidInput("the prompt is empty")
        }
        guard prompt.count <= policy.maxPromptCharacters else {
            log.warning("prompt too long", meta.merging(["prompt_chars": String(prompt.count)]) { $1 })
            throw GenerationError.invalidInput(
                "the input is too long (\(prompt.count) characters, max \(policy.maxPromptCharacters))"
            )
        }
        guard task.schema.objectValue != nil else {
            throw GenerationError.configuration("task '\(task.schemaName)' has a schema that is not a JSON object")
        }
        return CompletionRequest(
            system: task.systemPrompt,
            prompt: prompt,
            schema: task.schema,
            schemaName: task.schemaName,
            maxTokens: config.maxTokens ?? 2_048
        )
    }

    // MARK: - Helpers

    static func ms(since start: Date) -> String {
        String(Int(Date().timeIntervalSince(start) * 1_000))
    }

    static func metadata(_ usage: CompletionUsage) -> AILogMetadata {
        var meta: AILogMetadata = [:]
        if let input = usage.inputTokens { meta["input_tokens"] = String(input) }
        if let output = usage.outputTokens { meta["output_tokens"] = String(output) }
        if let cost = usage.costUSD { meta["cost_usd"] = String(format: "%.6f", cost) }
        if usage.estimated { meta["cost_estimated"] = "true" }
        return meta
    }

    /// Vendor-reported cost wins; otherwise the configured pricing, or zero for local models.
    public static func priced(_ usage: CompletionUsage, for config: AIProviderConfig, isFree: Bool? = nil) -> CompletionUsage {
        guard usage.costUSD == nil else { return usage }

        var priced = usage
        if let pricing = config.pricing {
            priced.costUSD = pricing.cost(inputTokens: usage.inputTokens, outputTokens: usage.outputTokens)
            priced.estimated = true
        } else if isFree ?? config.kind.isFree {
            priced.costUSD = 0
        }
        return priced
    }

    private func loadConfig() async throws -> AIConfig {
        do {
            return try await configSource.current()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as GenerationError {
            log.error("cannot read the AI configuration", ["code": error.code, "error": error.localizedDescription])
            throw error
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            log.error("cannot read the AI configuration", ["error": message])
            throw GenerationError.configuration("cannot read the AI configuration: \(message)")
        }
    }

    /// The models a caller may pick for a provider (nil = the default provider): what the vendor lists,
    /// narrowed to the provider's `models` allowlist when set; the configured model is always first.
    public func models(providerId: String? = nil) async throws -> [AIModelInfo] {
        let config = try await providerConfig(providerId)
        var listed: [AIModelInfo]
        do {
            listed = try await registry.listModels(config)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let failure = GenerationError.wrap(error)
            log.warning("cannot list models", ["provider": config.id, "code": failure.code, "error": failure.localizedDescription])
            throw failure
        }
        if let allowed = config.models {
            let byId = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            listed = allowed.map { byId[$0] ?? AIModelInfo(id: $0) }
        }
        listed.removeAll { $0.id == config.model }
        var current = AIModelInfo(id: config.model)
        current.isDefault = true
        return [current] + listed
    }

    private func providerConfig(_ id: String?) async throws -> AIProviderConfig {
        let config = try await loadConfig()
        if let id {
            guard let found = config.provider(id) else { throw GenerationError.providerNotFound(id) }
            return found
        }
        guard let found = config.defaultProvider else { throw GenerationError.notConfigured }
        return found
    }

    private func resolve(_ id: String?, model: String? = nil) async throws -> (any AIProvider, AIProviderConfig) {
        let config = try await loadConfig()
        var selected: AIProviderConfig
        if let id {
            guard let found = config.provider(id) else {
                log.warning("unknown provider requested", ["provider": id])
                throw GenerationError.providerNotFound(id)
            }
            selected = found
        } else {
            guard let found = config.defaultProvider else {
                log.warning("no AI provider configured")
                throw GenerationError.notConfigured
            }
            selected = found
        }
        if let model, model != selected.model {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 200, selected.allows(model: trimmed) else {
                log.warning("model not allowed", ["provider": selected.id, "model": model])
                throw GenerationError.invalidInput("model '\(model)' is not available for \(selected.name)")
            }
            selected = selected.with(model: trimmed)
        }
        if registry.requiresAPIKey(selected), !selected.hasAPIKey {
            let source = selected.apiKeyEnv.map { " (expected in $\($0))" } ?? ""
            log.warning("provider has no API key", ["provider": selected.id, "api_key_env": selected.apiKeyEnv ?? ""])
            throw GenerationError.unauthorized("\(selected.name) has no API key\(source)")
        }
        if let refresh {
            do {
                selected = try await refresh(selected)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let failure = GenerationError.wrap(error)
                log.error("credential refresh failed", ["provider": selected.id, "code": failure.code])
                throw failure
            }
        }
        do {
            return try (registry.make(selected), selected)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            log.error("cannot create provider", ["provider": selected.id, "kind": selected.kind.rawValue, "error": message])
            throw GenerationError.configuration(message)
        }
    }
}

/// Whether the current attempt has streamed anything yet (decides retries and the first-token deadline).
final actor Progress {
    private(set) var hasOutput = false

    /// Returns true the first time.
    func markOutput() -> Bool {
        defer { hasOutput = true }
        return !hasOutput
    }
}

extension Duration {
    var seconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
