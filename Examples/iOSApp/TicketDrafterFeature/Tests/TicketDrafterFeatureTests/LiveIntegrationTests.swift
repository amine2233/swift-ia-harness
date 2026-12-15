import AIHarness
import Foundation
import Testing
import TicketDraftKit
@testable import TicketDrafterFeature

/// Opt-in tests against real services (never run in CI):
/// - `TICKET_SERVER_URL=http://127.0.0.1:8080` → the app's Server mode against a running TicketServer;
/// - `LIVE_DIRECT_API_KEY=… LIVE_DIRECT_BASE_URL=… LIVE_DIRECT_MODEL=…` → Direct mode (token from Settings).
@MainActor
@Suite(.serialized)
struct LiveIntegrationTests {
    nonisolated static let env = ProcessInfo.processInfo.environment

    func run(_ model: DraftModel, idea: String) async throws {
        model.idea = idea
        model.start()
        for _ in 0 ..< 1_800 where model.isRunning { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test(.enabled(if: env["TICKET_SERVER_URL"] != nil))
    func serverModeStreamsADraft() async throws {
        let url = try #require(URL(string: Self.env["TICKET_SERVER_URL"] ?? ""))
        let logger = RecordingAILogger()
        let model = DraftModel(engine: RemoteDraftEngine(baseURL: url, logger: logger), logger: logger)
        try await run(model, idea: "Let users export a board as CSV")
        #expect(model.failure == nil, "\(String(describing: model.failure))")
        #expect(model.draft?.title.isEmpty == false)
        #expect(!model.preview.isEmpty)
        #expect(model.stages.map(\.step).contains(.done))
        #expect(logger.entries.contains { $0.message == "stream finished" })
        print("server mode:", model.draft?.title ?? "-", "|", model.provider ?? "-", "|", model.usage?.summary ?? "-")
    }

    @Test(.enabled(if: env["TICKET_SERVER_URL"] != nil))
    func serverModeSurfacesProviderErrorsAsActions() async throws {
        let url = try #require(URL(string: Self.env["TICKET_SERVER_URL"] ?? ""))
        // a provider id the server does not know → error frame → Settings action
        let engine = RemoteDraftEngine(baseURL: url)
        var failure: DraftFailure?
        do {
            for try await _ in engine.draft(DraftTicketRequest(idea: "x", provider: "nope")) {}
        } catch {
            failure = DraftFailure(error)
        }
        #expect(failure?.code == "AI_PROVIDER_NOT_FOUND")
        #expect(failure?.actions == [.openSettings])
    }

    @Test(.enabled(if: env["LIVE_DIRECT_API_KEY"] != nil))
    func directModeUsesTheTokenFromSettings() async throws {
        let settings = ProviderSettings(tokens: InMemoryTokenStore(), defaults: UserDefaults(suiteName: "live-\(UUID())")!)
        try settings.save(ProviderEntry(
            id: "live", kind: .openai, name: "Live", model: Self.env["LIVE_DIRECT_MODEL"] ?? "deepseek-flash",
            baseURL: Self.env["LIVE_DIRECT_BASE_URL"] ?? "https://api.deepseek.com/v1"
        ))
        settings.defaultProviderId = "live"
        let model = DraftModel(engine: LocalDraftEngine.direct(settings: settings))

        // no token yet → actionable failure, no network call
        try await run(model, idea: "Add dark mode to the settings screen")
        #expect(model.failure?.code == "AI_UNAUTHORIZED")
        #expect(model.failure?.actions == [.openSettings])

        // wrong token → the vendor rejects it
        settings.setToken("sk-wrong-0000", for: "live")
        model.retry()
        for _ in 0 ..< 600 where model.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(model.failure?.code == "AI_UNAUTHORIZED")

        // the right token, changed in Settings, applies to the next draft
        settings.setToken(Self.env["LIVE_DIRECT_API_KEY"] ?? "", for: "live")
        model.retry()
        for _ in 0 ..< 1_800 where model.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(model.failure == nil, "\(String(describing: model.failure))")
        #expect(model.draft?.title.isEmpty == false)
        print("direct mode:", model.draft?.title ?? "-", "|", model.provider ?? "-", "|", model.usage?.summary ?? "-")
    }
}
