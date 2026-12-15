import AIHarness
import Foundation
import Testing
@testable import TicketDrafterFeature

@MainActor
@Suite
struct ProviderSettingsTests {
    func makeSettings(_ tokens: InMemoryTokenStore = InMemoryTokenStore()) -> ProviderSettings {
        let defaults = UserDefaults(suiteName: "tests-\(UUID())")!
        return ProviderSettings(tokens: tokens, defaults: defaults)
    }

    @Test
    func tokensLiveInTheStoreAndApplyToTheNextCall() async throws {
        let store = InMemoryTokenStore()
        let settings = makeSettings(store)
        let source = settings.configSource

        // default = anthropic, which needs a token
        await #expect(throws: GenerationError.self) { _ = try await source.current() }

        settings.setToken("  sk-ant-first-0000  ", for: "anthropic")
        #expect(settings.hasToken("anthropic"))
        #expect(settings.maskedToken(for: "anthropic") == "sk-a…0000")
        #expect(try store.token(for: "anthropic") == "sk-ant-first-0000")
        #expect(try await source.current().provider("anthropic")?.apiKey == "sk-ant-first-0000")

        settings.setToken("sk-ant-second", for: "anthropic")
        #expect(try await source.current().provider("anthropic")?.apiKey == "sk-ant-second")

        settings.setToken("", for: "anthropic")
        #expect(!settings.hasToken("anthropic"))
    }

    @Test
    func providersAndDefaultPersistButTokensDoNot() throws {
        let defaults = UserDefaults(suiteName: "tests-\(UUID())")!
        let store = InMemoryTokenStore()
        let settings = ProviderSettings(tokens: store, defaults: defaults)
        try settings.save(ProviderEntry(id: "local", kind: .ollama, name: "Local", model: "llama3.2"))
        settings.defaultProviderId = "local"
        settings.setToken("secret", for: "openai")

        let reloaded = ProviderSettings(tokens: store, defaults: defaults)
        #expect(reloaded.provider("local")?.model == "llama3.2")
        #expect(reloaded.defaultProviderId == "local")
        #expect(reloaded.hasToken("openai"))
        let raw = String(decoding: defaults.data(forKey: "providerSettings") ?? Data(), as: UTF8.self)
        #expect(!raw.contains("secret"))

        #expect(throws: AIConfigError.self) {
            try settings.save(ProviderEntry(id: "Bad Id", kind: .openai, name: "x", model: "m"))
        }
        settings.remove("openai")
        #expect(try store.token(for: "openai") == nil)
    }

    @Test
    func directEngineUsesTheSavedProvider() async throws {
        let settings = makeSettings()
        try settings.save(ProviderEntry(id: "local", kind: .ollama, name: "Local", model: "llama3.2"))
        settings.defaultProviderId = "local"
        let config = try await settings.configSource.current()
        #expect(config.defaultProvider?.kind == .ollama)
        #expect(config.defaultProvider?.apiKey == nil)
    }
}
