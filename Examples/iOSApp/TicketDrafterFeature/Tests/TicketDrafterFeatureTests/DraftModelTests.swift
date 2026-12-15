import AIHarness
import AIHarnessWire
import Foundation
import Testing
import TicketDraftKit
@testable import TicketDrafterFeature

@MainActor
@Suite
struct DraftModelTests {
    func waitUntilDone(_ model: DraftModel) async throws {
        for _ in 0 ..< 400 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test
    func demoEngineFillsThePreviewThenTheDraft() async throws {
        let model = DraftModel(engine: LocalDraftEngine.demo())
        model.idea = "export the board as CSV"
        model.start()
        #expect(model.isRunning)
        try await waitUntilDone(model)
        #expect(model.phase == .finished)
        #expect(model.draft?.title == "Export the board as CSV")
        #expect(model.preview.title != nil)
        #expect(model.stages.map(\.step).contains(.validate))
        #expect(model.usage?.costUSD == 0)
    }

    @Test
    func errorFrameBecomesAFailure() {
        let model = DraftModel(engine: LocalDraftEngine.demo())
        model.apply(.error(ErrorDTO(code: "AI_PROVIDER", message: "down")))
        #expect(model.failure?.message == "down")
        #expect(model.failure?.actions == [.retry])
    }

    @Test
    func emptyIdeaCannotStart() {
        let model = DraftModel(engine: LocalDraftEngine.demo())
        model.idea = "   "
        #expect(!model.canStart)
    }
}
