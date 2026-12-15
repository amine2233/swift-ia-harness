import AIHarness
import AIHarnessMCP
import Foundation
import Testing
@testable import TicketDrafterFeature

@MainActor
@Suite
struct MCPSettingsTests {
    @Test
    func userServersSecretsAndProviderSelection() throws {
        let tokens = InMemoryTokenStore()
        let defaults = UserDefaults(suiteName: "mcp-\(UUID())")!
        let bundled = MCPConfig(servers: ["docs": MCPServerSpec(transport: .http, url: "https://docs.example.com/mcp")])
        let settings = MCPSettings(bundled: bundled, secrets: tokens, defaults: defaults, policy: MCPToolPolicy(allowStdio: false))

        try settings.save(name: "notion", url: "https://mcp.notion.com/mcp", secret: "ntn_secret")
        #expect(settings.names == ["docs", "notion"])
        #expect(settings.spec("notion")?.headers["Authorization"] == "Bearer ${NOTION_TOKEN}")
        let raw = String(decoding: defaults.data(forKey: "mcpServers") ?? Data(), as: UTF8.self)
        #expect(!raw.contains("ntn_secret")) // the secret lives in the token store only

        let provider = try AIProviderConfig(id: "p", kind: .openai, name: "P", model: "m", mcpServers: ["notion", "docs"])
        let resolved = try settings.source.servers(for: provider)
        #expect(resolved["notion"]?.headers["Authorization"] == "Bearer ntn_secret")
        #expect(resolved["docs"]?.url == "https://docs.example.com/mcp")

        #expect(throws: AIConfigError.self) { try settings.save(name: "bad name", url: "https://x") }
        #expect(throws: AIConfigError.self) { try settings.save(name: "local", url: "file:///etc/passwd") }

        settings.remove("notion")
        #expect(settings.names == ["docs"])
        #expect(try tokens.token(for: "mcp.NOTION_TOKEN") == nil)

        // reloaded from defaults
        let reloaded = MCPSettings(bundled: bundled, secrets: tokens, defaults: defaults)
        #expect(reloaded.names == ["docs"])
    }

    @Test
    func olderProviderSettingsStillDecode() throws {
        let old = #"{"id":"anthropic","kind":"anthropic","name":"Anthropic","model":"claude-sonnet-5-5"}"#
        let entry = try JSONDecoder().decode(ProviderEntry.self, from: Data(old.utf8))
        #expect(entry.mcpServers.isEmpty)
        #expect(entry.timeoutSeconds == nil)
    }
}
