import AIHarness
import Foundation
import Testing
@testable import AIHarnessAntigravity
@testable import AIHarnessAnyLanguageModel
@testable import AIHarnessClaudeCode
@testable import AIHarnessCodex
import AIHarnessProviders

@Suite
struct ProvidersTests {
    @Test
    func standardRegistryKnowsTheBuiltInKinds() {
        let kinds = Set(AIProviderRegistry.standard().kinds)
        #expect(kinds.isSuperset(of: [.apple, .anthropic, .openai, .gemini, .ollama, .huggingface, .openrouter]))
#if os(macOS) || os(Linux)
        #expect(kinds.isSuperset(of: [.claudeCode, .codexCLI, .antigravity]))
#endif
        #expect(AIProviderKind.huggingface.requiresAPIKey && AIProviderKind.huggingface.isFree)
        #expect(!AIProviderRegistry.standard(disabled: [.ollama]).kinds.contains(.ollama))
    }

    @Test
    func jsonSchemaBecomesAGenerationSchema() {
        let schema: AIHarness.JSONValue = [
            "type": "object",
            "required": ["title", "tags"],
            "properties": [
                "title": ["type": "string", "description": "Short title"],
                "priority": ["type": "string", "enum": ["low", "high"]],
                "tags": ["type": "array", "items": ["type": "string"]],
                "points": ["type": "integer"]
            ]
        ]
        #expect(AnyLanguageModelProvider.generationSchema(schema) != nil)
    }

    @Test
    func plainFallbackPutsTheSchemaInTheInstructions() {
        let request = CompletionRequest(system: "Be brief.", prompt: "p", schema: ["type": "object"])
        let instructions = AnyLanguageModelProvider.plainInstructions(request)
        #expect(instructions.hasPrefix("Be brief."))
        #expect(instructions.contains(#"{"type":"object"}"#))
        #expect(!instructions.contains("tools"))
        #expect(AnyLanguageModelProvider.plainInstructions(request, withTools: true).contains("call the available tools"))
    }

    @Test
    func refusedConnectionsFailFastAndAreClassified() async throws {
        let config = try AIProviderConfig(
            id: "down", kind: .ollama, name: "Down", model: "m", baseURL: "http://127.0.0.1:9"
        )
        let provider = try AIProviderRegistry.standard().make(config)
        let started = ContinuousClock.now
        do {
            for try await _ in provider.stream(CompletionRequest(system: "s", prompt: "p", schema: ["type": "object"])) {}
            Issue.record("expected a failure")
        } catch let error as AIProviderError {
            if case .network = error {} else { Issue.record("expected .network, got \(error)") }
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test
    func claudeCodeExitsAreClassified() {
        #expect(ClaudeCodeProvider.classifyExit(status: 1, stderr: "Invalid API key · Please run /login", executable: "claude")
            == .unauthorized("Invalid API key · Please run /login — run `claude` once to sign in"))
        if case .rateLimited = ClaudeCodeProvider.classifyExit(status: 1, stderr: "Claude usage limit reached", executable: "claude") {} else {
            Issue.record("expected rate limit")
        }
    }

#if os(macOS) || os(Linux)
    @Test
    func codexSchemaIsMadeStrictForOpenAI() {
        let schema: AIHarness.JSONValue = [
            "type": "object",
            "required": ["title"],
            "properties": [
                "title": ["type": "string"],
                "points": ["type": "integer"],
                "subtasks": ["type": "array", "items": ["type": "object", "required": ["title"],
                                                        "properties": ["title": ["type": "string"], "points": ["type": "integer"]]]]
            ]
        ]
        let strict = CodexCLIProvider.strictSchema(schema)
        #expect(strict.objectValue?["required"] == ["points", "subtasks", "title"])
        #expect(strict.objectValue?["additionalProperties"] == false)
        #expect(strict.objectValue?["properties"]?.objectValue?["points"]?.objectValue?["type"] == ["integer", "null"])
        let item = strict.objectValue?["properties"]?.objectValue?["subtasks"]?.objectValue?["items"]?.objectValue
        #expect(item?["required"] == ["points", "title"])
        #expect(item?["properties"]?.objectValue?["title"]?.objectValue?["type"] == "string")
        if case .unauthorized = CodexCLIProvider.classifyExit(status: 1, stderr: "Error: Not logged in", executable: "codex") {} else {
            Issue.record("expected unauthorized")
        }
    }
#endif

    @Test
    func modulesComposeAndDescribeTheirKinds() throws {
        let cliOnly = AIProviderRegistry(modules: [ClaudeCodeModule(), CodexModule()])
#if os(macOS) || os(Linux)
        #expect(cliOnly.kinds == [.claudeCode, .codexCLI])
#endif
        #expect(throws: AIProviderError.self) {
            _ = try cliOnly.make(AIProviderConfig(id: "a", kind: .anthropic, name: "A", model: "m"))
        }
        let standard = AIProviderRegistry.standard()
        let litellm = try #require(standard.descriptor(for: .litellm))
        #expect(litellm.defaultBaseURL == "http://localhost:4000/v1")
        #expect(!standard.requiresAPIKey(try AIProviderConfig(id: "l", kind: .litellm, name: "L", model: "m")))
        #expect(standard.requiresAPIKey(try AIProviderConfig(
            id: "l", kind: .litellm, name: "L", model: "m", baseURL: "https://litellm.example.com/v1"
        )))
        #expect(standard.descriptors.contains { $0.kind == .apple && $0.transport == .onDevice })

        // a custom module: a kind of your own
        struct EchoModule: AIProviderModule {
            var descriptors: [AIProviderDescriptor] {
                [AIProviderDescriptor(kind: "echo", displayName: "Echo", transport: .scripted, isFree: true)]
            }
            func makeProvider(for config: AIProviderConfig, context: AIProviderContext) throws -> any AIProvider {
                FakeProvider(config: config, respond: { _ in #"{"ok":true}"# })
            }
        }
        let custom = AIProviderRegistry(modules: [EchoModule()])
        #expect(custom.isFree("echo"))
        _ = try custom.make(AIProviderConfig(id: "e", kind: "echo", name: "E", model: "m"))
    }

#if os(macOS) || os(Linux)
    @Test
    func mcpServersBecomeCLIArguments() throws {
        let spec = MCPServerSpec(transport: .stdio, command: "python3", args: ["-I", "srv.py"], env: ["TOKEN": "a\"b"])
        let claude = ClaudeCodeProvider.arguments(
            model: "sonnet", request: CompletionRequest(system: "s", prompt: "p", schema: ["type": "object"]),
            schema: "{}", mcpConfigFile: URL(fileURLWithPath: "/tmp/m.json"), servers: ["board"]
        )
        #expect(claude.contains("--strict-mcp-config"))
        #expect(claude.contains("/tmp/m.json"))
        #expect(claude.contains("mcp__board"))
        #expect(claude[claude.firstIndex(of: "--tools")! + 1] == "") // built-in tools stay off

        let codex = CodexCLIProvider.mcpArguments(["board": spec])
        #expect(codex.contains(#"mcp_servers.board.command="python3""#))
        #expect(codex.contains(#"mcp_servers.board.args=["-I", "srv.py"]"#))
        #expect(codex.contains(#"mcp_servers.board.env={"TOKEN" = "a\"b"}"#))
        #expect(codex.contains(#"mcp_servers.board.default_tools_approval_mode="approve""#))
        #expect(CodexCLIProvider.mcpArguments([:]).isEmpty)
    }

    @Test
    func providersWithMCPServersNeedAnMCPSource() throws {
        let config = try AIProviderConfig(id: "c", kind: .claudeCode, name: "C", model: "sonnet", mcpServers: ["board"])
        #expect(throws: AIProviderError.self) { _ = try AIProviderRegistry(modules: [ClaudeCodeModule()]).make(config) }
        #expect(throws: AIProviderError.self) { _ = try AIProviderRegistry(modules: [AntigravityModule()]).make(
            try AIProviderConfig(id: "g", kind: .antigravity, name: "G", model: "m", mcpServers: ["board"])) }
    }
#endif

    @Test
    func optionalKindsFollowWhatWasCompiled() throws {
        let kinds = Set(AIProviderRegistry.standard().kinds)
        for (feature, kind) in [(AIHarnessFeatures.Feature.privateCloudCompute, AIProviderKind.applePCC),
                                (.mlx, .mlx), (.llama, .llama), (.coreML, .coreML)] {
            #expect(kinds.contains(kind) == AIHarnessFeatures.isCompiled(feature), "\(kind)")
        }
#if compiler(>=6.4)
        #expect(AIHarnessFeatures.isCompiled(.swift6_4))
#endif
#if !canImport(FoundationModels)
        #expect(!AIHarnessFeatures.isCompiled(.foundationModels))
        #expect(!AIHarnessFeatures.isCompiled(.privateCloudCompute))
#endif
#if !MLX
        do {
            _ = try AIProviderRegistry.standard().make(AIProviderConfig(id: "m", kind: .mlx, name: "M", model: "mlx-community/x"))
            Issue.record("mlx should not be available without the trait")
        } catch let error as AIProviderError {
            #expect(error.localizedDescription.contains("not available in this build"))
        }
#endif
    }

    @Test
    func modelListingParsesEveryVendorThroughTheTransport() async throws {
        let fake = FakeHTTPTransport(routes: [
            "/v1/models": .init(body: #"{"data":[{"id":"gpt-5.4-mini"},{"id":"tts-1"},{"id":"text-embedding-3"}]}"#),
            "/api/tags": .init(body: #"{"models":[{"name":"qwen2.5:3b"},{"name":"llama3.2"}]}"#),
            "/v1beta/models": .init(body: #"{"models":[{"name":"models/gemini-3.8-flash","displayName":"Flash","inputTokenLimit":1000000,"supportedGenerationMethods":["generateContent"]},{"name":"models/embed","supportedGenerationMethods":["embedContent"]}]}"#),
            "/compat/models": .init(body: #"{"data":[{"id":"deepseek-flash","context_length":1048576}]}"#)
        ])
        let module = AnyLanguageModelModule(transport: fake)
        let context = AIProviderContext()
        func ids(_ config: AIProviderConfig) async throws -> [String] {
            try await module.listModels(for: config, context: context).map(\.id)
        }
        // official OpenAI: non-chat models filtered out
        #expect(try await ids(AIProviderConfig(id: "o", kind: .openai, name: "O", model: "m", apiKey: "k")) == ["gpt-5.4-mini"])
        #expect(fake.requests.last?.headers["Authorization"] == "Bearer k")
        #expect(try await ids(AIProviderConfig(id: "l", kind: .ollama, name: "L", model: "m")) == ["qwen2.5:3b", "llama3.2"])
        #expect(try await ids(AIProviderConfig(id: "g", kind: .gemini, name: "G", model: "m", apiKey: "k")) == ["gemini-3.8-flash"])
        #expect(fake.requests.last?.headers["x-goog-api-key"] == "k")
        let compat = try await module.listModels(for: AIProviderConfig(
            id: "d", kind: .openai, name: "D", model: "m", baseURL: "https://api.example.com/compat"
        ), context: context)
        #expect(compat.first?.contextWindow == 1_048_576)

        fake.route("/v1/models", .init(status: 401, body: #"{"error":{"message":"invalid key"}}"#))
        await #expect(throws: AIProviderError.unauthorized("invalid key")) {
            _ = try await module.listModels(for: AIProviderConfig(id: "o", kind: .openai, name: "O", model: "m", apiKey: "k"), context: context)
        }
        await #expect(throws: AIProviderError.self) {
            _ = try await module.listModels(for: AIProviderConfig(id: "a", kind: .anthropic, name: "A", model: "m"), context: context)
        }
    }
}
