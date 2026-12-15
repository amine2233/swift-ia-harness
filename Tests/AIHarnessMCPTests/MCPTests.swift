import AIHarness
import AIHarnessAnyLanguageModel
import AnyLanguageModel
import Foundation
import Testing
@testable import AIHarnessMCP

@Suite
struct MCPTests {
    static let server = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/board_mcp.py")

#if os(macOS) || os(Linux)
    @Test
    func stdioServerToolsBecomeModelTools() async throws {
        let spec = MCPServerSpec(transport: .stdio, command: "python3", args: ["-I", Self.server.path])
        let logger = RecordingAILogger()
        let session = try await MCPToolSessionFactory().open(servers: ["board": spec], context: AIProviderContext(logger: logger))
        defer { Task { await session.close() } }

        let tool = try #require(session.tools.first as? MCPTool)
        #expect(tool.name == "board__board_conventions")
        #expect(tool.description.contains("conventions"))
        let output = try await tool.call(arguments: GeneratedContent(properties: [:]))
        #expect(output.contains("KAN: "))
        #expect(logger.entries.contains { $0.message == "mcp server connected" && $0.metadata["tools"] == "1" })
        await session.close()
    }

    @Test
    func unreachableServersAreToolFailures() async throws {
        let missing = MCPServerSpec(transport: .stdio, command: "/nonexistent/mcp-server")
        await #expect(throws: AIProviderError.self) {
            _ = try await MCPToolSessionFactory().open(servers: ["x": missing], context: AIProviderContext())
        }
        let remote = MCPServerSpec(transport: .http, url: "http://127.0.0.1:9/mcp")
        do {
            _ = try await MCPToolSessionFactory(policy: MCPToolPolicy(connectTimeout: .seconds(5)))
                .open(servers: ["remote": remote], context: AIProviderContext())
            Issue.record("expected a failure")
        } catch let error as AIProviderError {
            if case .toolFailed = error {} else { Issue.record("expected toolFailed, got \(error)") }
            #expect(GenerationError(error).code == "AI_TOOL_FAILED")
        }
    }
#endif

    @Test
    func stdioCanBeForbiddenByPolicy() async throws {
        let spec = MCPServerSpec(transport: .stdio, command: "python3")
        await #expect(throws: AIProviderError.self) {
            _ = try await MCPToolSessionFactory(policy: MCPToolPolicy(allowStdio: false))
                .open(servers: ["board": spec], context: AIProviderContext())
        }
        #expect(MCPTool.name(server: "my board", tool: "get.cards") == "my_board__get_cards")
    }
}
