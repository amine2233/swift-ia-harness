import AIHarness
import Foundation
import Testing
@testable import TicketDraftKit

@Suite
struct DraftTicketTaskTests {
    @Test
    func draftsATicketThroughTheGenerator() async throws {
        var registry = AIProviderRegistry()
        registry.register(.fake) { config in FakeProvider(config: config, respond: DraftTicketTask.demoAnswer(for:)) }
        let config = try AIConfig(providers: [AIProviderConfig(id: "demo", kind: .fake, name: "Demo", model: "demo")])
        let generator = StructuredGenerator(config: StaticAIConfigSource(config), registry: registry)

        var partials: [PartialTicketDraft] = []
        var result: Generated<TicketDraft>?
        for try await event in generator.stream(DraftTicketTask(idea: "export the board as CSV", existingTitles: ["Import CSV"])) {
            if case let .partial(partial) = event { partials.append(partial) }
            if case let .result(generated) = event { result = generated }
        }
        let draft = try #require(result).output
        #expect(draft.title == "Export the board as CSV")
        #expect(draft.acceptanceCriteria.count == 2)
        #expect(draft.priority == .medium)
        #expect(partials.contains { $0.title != nil && $0.description == nil })
        #expect(result?.usage.costUSD == 0)
    }

    @Test
    func parseIsLenientButValidates() throws {
        let draft = try TicketDraft.parse(Data(#"{"title":" Fix login ","description":null,"priority":"HIGH","subtasks":[{"title":"API"}]}"#.utf8))
        #expect(draft.title == "Fix login")
        #expect(draft.priority == .high)
        #expect(draft.subtasks.map(\.title) == ["API"])
        #expect(throws: TicketDraftError.emptyTitle) { try TicketDraft.parse(Data(#"{"title":""}"#.utf8)) }
    }

    @Test
    func emptyIdeaIsRejectedBeforeCallingAModel() async {
        await #expect(throws: GenerationError.self) { _ = try await DraftTicketTask(idea: "  ").makePrompt() }
    }

    @Test
    func requestValidationCoversTheLimits() {
        #expect(throws: GenerationError.self) { try DraftTicketRequest(idea: String(repeating: "a", count: 2_001)).validate() }
        #expect(throws: GenerationError.self) {
            try DraftTicketRequest(idea: "ok", existingTitles: Array(repeating: "t", count: 201)).validate()
        }
        #expect(throws: GenerationError.self) {
            try DraftTicketRequest(idea: "ok", existingTitles: [String(repeating: "t", count: 301)]).validate()
        }
        #expect(throws: GenerationError.self) { try DraftTicketRequest(idea: "ok", provider: "Bad Id").validate() }
        #expect(throws: Never.self) { try DraftTicketRequest(idea: "ok", existingTitles: ["a"], provider: "claude").validate() }
    }
}
