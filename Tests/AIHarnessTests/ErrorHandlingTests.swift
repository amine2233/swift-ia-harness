import Foundation
import Testing
@testable import AIHarness

/// A provider scripted per attempt: fail, hang, or answer (optionally after streaming some text).
actor ScriptedProvider: AIProvider {
    enum Step: Sendable {
        case fail(AIProviderError)
        case failAfterText(AIProviderError)
        case hang
        case slowText(Duration)
        case answer(String)
    }

    nonisolated let config: AIProviderConfig
    private var steps: [Step]
    private(set) var calls = 0

    init(_ steps: [Step]) {
        // swiftlint:disable:next force_try
        self.config = try! AIProviderConfig(id: "main", kind: .fake, name: "Main", model: "m1")
        self.steps = steps
    }

    private func next() -> Step {
        calls += 1
        return steps.isEmpty ? .fail(.request("no more steps")) : steps.removeFirst()
    }

    nonisolated func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch await self.next() {
                    case let .fail(error): throw error
                    case let .failAfterText(error):
                        continuation.yield(.text("{\"label\":"))
                        throw error
                    case .hang:
                        try await Task.sleep(for: .seconds(60))
                    case let .slowText(every):
                        while true {
                            continuation.yield(.text("."))
                            try await Task.sleep(for: every)
                        }
                    case let .answer(json):
                        continuation.yield(.text(json))
                        continuation.yield(.done(json: Data(json.utf8), model: "m1"))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Suite
struct ErrorHandlingTests {
    let ok = #"{"label":"positive","confidence":0.9}"#

    func generator(
        _ provider: any AIProvider,
        policy: GenerationPolicy = GenerationPolicy(backoff: .milliseconds(10)),
        config: AIConfig? = nil,
        logger: any AILogger = NoopAILogger()
    ) throws -> StructuredGenerator {
        let config = try config ?? AIConfig(providers: [provider.config])
        var registry = AIProviderRegistry()
        registry.register(.fake) { _ in provider }
        return StructuredGenerator(config: StaticAIConfigSource(config), registry: registry, policy: policy, logger: logger)
    }

    @Test
    func transientFailureBeforeOutputIsRetried() async throws {
        let provider = ScriptedProvider([.fail(.server(status: 503, "overloaded")), .answer(ok)])
        let logger = RecordingAILogger()
        var stages: [String] = []
        for try await event in try generator(provider, logger: logger).stream(SentimentTask(sentence: "x")) {
            if case let .stage(stage) = event, let detail = stage.detail { stages.append(detail) }
        }
        #expect(await provider.calls == 2)
        #expect(stages.contains { $0.hasPrefix("retry 2/2") })
        #expect(logger.entries.contains { $0.message == "retrying after a transient failure" })
        #expect(logger.entries.last { $0.message == "generation finished" }?.metadata["attempts"] == "2")
    }

    @Test
    func noRetryOnceOutputWasStreamedOrForPermanentErrors() async throws {
        let streamed = ScriptedProvider([.failAfterText(.network("reset")), .answer(ok)])
        await #expect(throws: GenerationError.network("reset")) {
            _ = try await generator(streamed).generate(SentimentTask(sentence: "x"))
        }
        #expect(await streamed.calls == 1)

        let unauthorized = ScriptedProvider([.fail(.unauthorized("bad key")), .answer(ok)])
        do {
            _ = try await generator(unauthorized).generate(SentimentTask(sentence: "x"))
            Issue.record("expected unauthorized")
        } catch let error as GenerationError {
            #expect(error.code == "AI_UNAUTHORIZED")
            #expect(!error.isRetryable)
            #expect(error.recoverySuggestion?.contains("API key") == true)
        }
        #expect(await unauthorized.calls == 1)
    }

    @Test
    func rateLimitRetryAfterIsHonouredAndCapped() {
        let policy = GenerationPolicy(backoff: .seconds(1), maxBackoff: .seconds(5))
        #expect(policy.delay(after: 1, error: .rateLimited(retryAfter: 2, "slow down")) == .seconds(2))
        #expect(policy.delay(after: 1, error: .rateLimited(retryAfter: 120, "slow down")) == .seconds(5))
        let backoff = policy.delay(after: 3, error: .timeout("t"))
        #expect(backoff >= .seconds(3.2) && backoff <= .seconds(4.8))
    }

    @Test
    func firstTokenAndTotalDeadlines() async throws {
        let silent = ScriptedProvider([.hang])
        let firstToken = GenerationPolicy(timeout: .seconds(5), firstTokenTimeout: .milliseconds(100), maxAttempts: 1)
        do {
            _ = try await generator(silent, policy: firstToken).generate(SentimentTask(sentence: "x"))
            Issue.record("expected a timeout")
        } catch let error as GenerationError {
            #expect(error.code == "AI_TIMEOUT")
            #expect(error.localizedDescription.contains("no answer"))
        }

        let dribbling = ScriptedProvider([.slowText(.milliseconds(20))])
        let total = GenerationPolicy(timeout: .milliseconds(200), firstTokenTimeout: .milliseconds(100), maxAttempts: 1)
        do {
            _ = try await generator(dribbling, policy: total).generate(SentimentTask(sentence: "x"))
            Issue.record("expected a timeout")
        } catch let error as GenerationError {
            #expect(error.code == "AI_TIMEOUT")
            #expect(error.localizedDescription.contains("did not finish"))
        }
    }

    @Test
    func inputAndConfigurationProblemsFailFastWithoutCallingTheModel() async throws {
        let provider = ScriptedProvider([.answer(ok)])
        let tight = GenerationPolicy(maxPromptCharacters: 10)
        await #expect(throws: GenerationError.self) {
            _ = try await generator(provider, policy: tight).generate(SentimentTask(sentence: String(repeating: "a", count: 50)))
        }
        await #expect(throws: GenerationError.invalidInput("empty sentence")) {
            _ = try await generator(provider).generate(SentimentTask(sentence: ""))
        }
        #expect(await provider.calls == 0)

        struct Broken: AIConfigSource {
            func current() async throws -> AIConfig { throw CocoaError(.fileReadCorruptFile) }
        }
        let broken = StructuredGenerator(config: Broken(), registry: AIProviderRegistry())
        do {
            _ = try await broken.generate(SentimentTask(sentence: "x"))
            Issue.record("expected a configuration error")
        } catch let error as GenerationError {
            #expect(error.code == "AI_CONFIG_INVALID")
        }

        let keyless = try AIConfig(providers: [
            AIProviderConfig(id: "claude", kind: .anthropic, name: "Claude", model: "m", apiKeyEnv: "ANTHROPIC_API_KEY")
        ])
        do {
            _ = try await generator(provider, config: keyless).generate(SentimentTask(sentence: "x"))
            Issue.record("expected unauthorized")
        } catch let error as GenerationError {
            #expect(error.code == "AI_UNAUTHORIZED")
            #expect(error.localizedDescription.contains("$ANTHROPIC_API_KEY"))
        }
    }

    @Test
    func cancellingTheConsumerCancelsTheProvider() async throws {
        let provider = ScriptedProvider([.hang])
        let generator = try generator(provider, policy: GenerationPolicy(timeout: nil, firstTokenTimeout: nil))
        let task = Task { try await generator.generate(SentimentTask(sentence: "x")) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test
    func httpAndTransportFailuresAreClassified() {
        let deprecated = #"HTTP error (Status 404): {"error": {"message": "The model `gpt-x` has been deprecated", "code": "model_not_found"}}"#
        struct Opaque: Error, CustomStringConvertible { let description: String }
        #expect(AIProviderError.classify(Opaque(description: deprecated)) == .modelNotFound("The model `gpt-x` has been deprecated"))
        #expect(AIProviderError.http(status: 401, body: #"{"error":{"message":"invalid x-api-key"}}"#) == .unauthorized("invalid x-api-key"))
        #expect(AIProviderError.http(status: 429, body: "slow", retryAfter: 3) == .rateLimited(retryAfter: 3, "slow"))
        #expect(AIProviderError.http(status: 400, body: #"{"error":{"message":"prompt is too long"}}"#) == .invalidRequest("prompt is too long"))
        #expect(AIProviderError.http(status: 502, body: "bad gateway") == .server(status: 502, "bad gateway"))
        #expect(AIProviderError.classify(URLError(.timedOut)).isRetryable)
        if case .network = AIProviderError.classify(URLError(.cannotConnectToHost)) {} else { Issue.record("expected network") }
        if case .timeout = AIProviderError.classify(Opaque(description: "Deadline exceeded")) {} else { Issue.record("expected timeout") }
        #expect(GenerationError(AIProviderError.badResponse("empty")).code == "AI_BAD_OUTPUT")
        #expect(GenerationError.rateLimited(retryAfter: 2.2, "quota").localizedDescription == "quota (retry in 3s)")
    }

    @Test
    func billingProblemsAreNotRetried() {
        let openAI = #"{"error":{"message":"You have no credits remaining.","type":"insufficient_quota","code":"insufficient_quota"}}"#
        #expect(AIProviderError.http(status: 429, body: openAI) == .quotaExceeded("You have no credits remaining."))
        #expect(AIProviderError.http(status: 402, body: #"{"error":{"message":"Insufficient Balance"}}"#) == .quotaExceeded("Insufficient Balance"))
        #expect(!AIProviderError.quotaExceeded("x").isRetryable)
        let failure = GenerationError(AIProviderError.quotaExceeded("no credits"))
        #expect(failure.code == "AI_QUOTA_EXCEEDED")
        #expect(!failure.isRetryable)
        // a plain 429 stays a retryable rate limit
        #expect(AIProviderError.http(status: 429, body: "Too Many Requests").isRetryable)
    }

    @Test
    func localOpenAICompatibleServersNeedNoKey() throws {
        func config(_ baseURL: String?) throws -> AIProviderConfig {
            try AIProviderConfig(id: "x", kind: .openai, name: "x", model: "m", baseURL: baseURL)
        }
        #expect(try config(nil).requiresAPIKey)
        #expect(try config("https://api.groq.com/openai/v1").requiresAPIKey)
        #expect(try !config("http://localhost:1234/v1").requiresAPIKey)      // LM Studio
        #expect(try !config("http://127.0.0.1:8080/v1").requiresAPIKey)      // llama.cpp server
        #expect(try !config("http://192.168.1.20:8000/v1").requiresAPIKey)   // vLLM on the LAN
        #expect(try !config("http://gpu-box.local:8080/v1").requiresAPIKey)
        #expect(try AIProviderConfig(id: "a", kind: .anthropic, name: "a", model: "m", baseURL: "http://localhost:1").requiresAPIKey)
    }

    @Test
    func providersCanExtendTheDeadlines() async throws {
        let slow = ScriptedProvider([.hang])
        let config = try AIConfig(providers: [AIProviderConfig(
            id: "main", kind: .fake, name: "Slow local model", model: "m", firstTokenTimeoutSeconds: 0.05
        )])
        var registry = AIProviderRegistry()
        registry.register(.fake) { _ in slow }
        // the generator's policy allows 60s, the provider's config only 50ms
        let generator = StructuredGenerator(
            config: StaticAIConfigSource(config), registry: registry,
            policy: GenerationPolicy(timeout: .seconds(60), firstTokenTimeout: .seconds(60), maxAttempts: 1)
        )
        let started = ContinuousClock.now
        await #expect(throws: GenerationError.self) { _ = try await generator.generate(SentimentTask(sentence: "x")) }
        #expect(ContinuousClock.now - started < .seconds(5))
        let decoded = try JSONDecoder().decode(AIProviderConfig.self, from: Data(
            #"{"id":"bonsai","kind":"openai","model":"m","timeout":900,"first_token_timeout":600}"#.utf8
        ))
        #expect(decoded.timeoutSeconds == 900)
        #expect(GenerationPolicy.default.applying(decoded).firstTokenTimeout == .seconds(600))
    }

    @Test
    func mcpJSONScopesAndExpansion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID())", isDirectory: true)
        let home = dir.appendingPathComponent("home"), project = dir.appendingPathComponent("home/work")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{"mcpServers":{"board":{"command":"user-board"},"notion":{"type":"http","url":"https://mcp.notion.com/mcp","headers":{"Authorization":"Bearer ${NOTION_TOKEN}"}}}}"#
            .write(to: home.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        try #"{"mcpServers":{"board":{"command":"project-board","args":["--db","${DB:-kanban.db}"]}}}"#
            .write(to: project.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)

        let source = MCPConfigSource.standard(projectDirectory: project, home: home, environment: ["NOTION_TOKEN": "secret"])
        let merged = try source.load()
        #expect(merged.servers["board"]?.command == "project-board") // project wins over user
        let config = try AIProviderConfig(id: "c", kind: .claudeCode, name: "C", model: "m", mcpServers: ["board", "notion"])
        let resolved = try source.servers(for: config)
        #expect(resolved["board"]?.args == ["--db", "kanban.db"])
        #expect(resolved["notion"]?.headers["Authorization"] == "Bearer secret")
        #expect(resolved["notion"]?.transport == .http)
        #expect(throws: AIConfigError.self) {
            try source.servers(for: AIProviderConfig(id: "x", kind: .claudeCode, name: "X", model: "m", mcpServers: ["nope"]))
        }
        #expect(MCPConfig.expand("${A}-${B:-x}-${C}", environment: ["A": "1"]) == "1-x-")
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MCPConfig.self, from: Data(#"{"mcpServers":{"bad":{"type":"http"}}}"#.utf8))
        }
    }

    @Test
    func modelsCanBeListedAndPickedWithinTheAllowlist() async throws {
        struct Lister: AIProviderModule {
            var descriptors: [AIProviderDescriptor] { [AIProviderDescriptor(kind: "lst", displayName: "L", transport: .scripted)] }
            func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
                FakeProvider(config: config, respond: { _ in #"{"label":"positive","confidence":1}"# })
            }
            func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo] {
                ["big", "small", "tiny"].map { AIModelInfo(id: $0) }
            }
        }
        let open = try AIProviderConfig(id: "open", kind: "lst", name: "Open", model: "big")
        let strict = try AIProviderConfig(id: "strict", kind: "lst", name: "Strict", model: "big", models: ["small"])
        let generator = StructuredGenerator(
            config: StaticAIConfigSource(try AIConfig(providers: [open, strict])),
            registry: AIProviderRegistry(modules: [Lister()])
        )
        #expect(try await generator.models(providerId: "open").map(\.id) == ["big", "small", "tiny"])
        #expect(try await generator.models(providerId: "open").first?.isDefault == true)
        #expect(try await generator.models(providerId: "strict").map(\.id) == ["big", "small"])

        #expect(try await generator.generate(SentimentTask(sentence: "x"), providerId: "strict", model: "small").model == "small")
        do {
            _ = try await generator.generate(SentimentTask(sentence: "x"), providerId: "strict", model: "tiny")
            Issue.record("tiny is not allowed")
        } catch let error as GenerationError {
            #expect(error.code == "AI_INVALID_INPUT")
        }
        #expect(try await generator.generate(SentimentTask(sentence: "x"), providerId: "open", model: "tiny").model == "tiny")
    }
}
