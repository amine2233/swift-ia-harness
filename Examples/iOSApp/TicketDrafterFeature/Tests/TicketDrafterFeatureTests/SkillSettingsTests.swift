import AIHarness
import AIHarnessSkills
import Foundation
import Testing
import TicketDraftKit
@testable import TicketDrafterFeature

@MainActor
@Suite
struct SkillSettingsTests {
    func makeSettings() -> (SkillSettings, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("user-skills-\(UUID())", isDirectory: true)
        return (SkillSettings(userDirectory: dir, defaults: UserDefaults(suiteName: "skills-\(UUID())")!), dir)
    }

    @Test
    func bundledSkillsShipWithTheAppAndUsersAddTheirOwn() throws {
        let (settings, dir) = makeSettings()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(settings.skills.map(\.name) == ["plain-language", "ticket-writing"])
        #expect(settings.skills.allSatisfy { $0.origin == .bundled })
        #expect(settings.selectedNames == ["ticket-writing"])

        try settings.save(name: "emoji-titles", description: "Fun", instructions: "Start titles with an emoji.")
        #expect(settings.skills.first { $0.name == "emoji-titles" }?.origin == .user)
        #expect(settings.selectedNames.contains("emoji-titles"))
        // a user skill overrides an app skill of the same name
        try settings.save(name: "ticket-writing", description: "Mine", instructions: "My own style.")
        #expect(settings.skills.first { $0.name == "ticket-writing" }?.origin == .user)

        settings.policy.allowUserSkills = false
        #expect(settings.selectedNames.isEmpty) // both enabled skills are now user skills
        #expect(throws: SkillError.self) { try settings.catalog.select(["emoji-titles"]) }

        settings.policy.allowUserSkills = true
        settings.delete("ticket-writing")
        #expect(settings.skills.first { $0.name == "ticket-writing" }?.origin == .bundled)
    }

    @Test
    func localEnginesApplySelectedSkills() async throws {
        let (settings, dir) = makeSettings()
        defer { try? FileManager.default.removeItem(at: dir) }
        let catalog = settings.catalog
        let engine = LocalDraftEngine.demo().with { catalog }
        var result: TicketDraft?
        for try await frame in engine.draft(DraftTicketRequest(idea: "export csv", skills: ["plain-language"])) {
            if case let .result(dto) = frame { result = dto.output }
        }
        #expect(result != nil)

        do {
            for try await _ in engine.draft(DraftTicketRequest(idea: "export csv", skills: ["nope"])) {}
            Issue.record("expected an unknown-skill error")
        } catch let error as GenerationError {
            #expect(error.code == "AI_INVALID_INPUT")
            #expect(DraftFailure(error).actions == [.editInput])
        }
    }
}
