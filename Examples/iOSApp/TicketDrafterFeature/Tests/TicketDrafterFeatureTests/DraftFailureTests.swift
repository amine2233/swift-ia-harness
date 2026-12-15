import AIHarness
import AIHarnessWire
import Foundation
import Testing
import TicketDraftKit
@testable import TicketDrafterFeature

@MainActor
@Suite
struct DraftFailureTests {
    @Test
    func errorsMapToActionsAPersonCanTake() {
        #expect(DraftFailure(GenerationError.unauthorized("no key")).actions == [.openSettings])
        #expect(DraftFailure(GenerationError.rateLimited(retryAfter: 3, "quota")).actions == [.retry])
        #expect(DraftFailure(GenerationError.rateLimited(retryAfter: 3, "quota")).retryAfter == 3)
        #expect(DraftFailure(GenerationError.invalidInput("too long")).actions == [.editInput])
        #expect(DraftFailure(ErrorDTO(code: "SERVER_UNREACHABLE", message: "x", retryable: true)).actions == [.retry, .checkServer])
        #expect(DraftFailure(URLError(.timedOut)).code == "INTERNAL" || DraftFailure(URLError(.timedOut)).actions.contains(.retry))
        #expect(DraftFailure(GenerationError.unauthorized("no key")).suggestion?.contains("API key") == true)
    }

    @Test
    func invalidInputFailsBeforeCallingTheEngineAndRetryReplays() async throws {
        let model = DraftModel(engine: LocalDraftEngine.demo())
        model.idea = String(repeating: "a", count: 2_001)
        model.start()
        #expect(model.failure?.code == "AI_INVALID_INPUT")
        #expect(model.failure?.actions == [.editInput])

        model.engine = InvalidEngine(error: ErrorDTO(code: "AI_PROVIDER", message: "down", retryable: true))
        model.idea = "export the board"
        model.start()
        for _ in 0 ..< 100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.failure?.code == "AI_PROVIDER")
        #expect(model.failure?.actions.first == .retry)

        model.engine = LocalDraftEngine.demo()
        model.retry()
        for _ in 0 ..< 400 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.draft?.title == "Export the board")
    }

    @Test
    func serverURLIsValidated() {
        if case .success = RemoteDraftEngine.serverURL("ftp://x") { Issue.record("ftp accepted") }
        if case .success = RemoteDraftEngine.serverURL("not a url") { Issue.record("garbage accepted") }
        if case let .success(url) = RemoteDraftEngine.serverURL(" http://127.0.0.1:8080 ") {
            #expect(url.port == 8080)
        } else {
            Issue.record("valid URL rejected")
        }
    }

    @Test
    func remoteEngineReportsAnUnreachableServer() async throws {
        let engine = RemoteDraftEngine(baseURL: URL(string: "http://127.0.0.1:9")!)
        do {
            for try await _ in engine.draft(DraftTicketRequest(idea: "x")) {}
            Issue.record("expected a failure")
        } catch {
            let failure = DraftFailure(error)
            #expect(["SERVER_UNREACHABLE", "NETWORK_ERROR", "NETWORK_OFFLINE"].contains(failure.code))
            #expect(failure.actions.contains(.retry))
        }
    }
}
