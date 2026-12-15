import AIHarness
import Foundation
import Testing
@testable import AIHarnessSkills

@Suite
struct SkillsTests {
    func tree() throws -> (home: URL, project: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID())", isDirectory: true)
        let project = home.appendingPathComponent("work/app", isDirectory: true)
        func write(_ dir: URL, _ name: String, _ description: String, _ body: String) throws {
            let folder = dir.appendingPathComponent(".agents/skills/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: \(description)\nallowed-tools: Read\nmetadata:\n  hint: x\n---\n\n\(body)\n"
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try write(home, "tone", "Home tone", "Be friendly.")
        try write(home, "estimates", "Story points", "Use Fibonacci points.")
        try write(home.appendingPathComponent("work"), "tone", "Work tone", "Be formal.")
        try write(project, "tone", "Project tone", "Be concise and formal.")
        try write(project, "acceptance", "Criteria style", "Write Given/When/Then criteria.")
        // a broken skill must not hide the others
        let broken = project.appendingPathComponent(".agents/skills/Bad Name", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "---\nname: Bad Name\n---\nx".write(to: broken.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        return (home, project)
    }

    @Test
    func agentsFoldersFromHomeToProjectClosestWins() throws {
        let (home, project) = try tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let source = AgentsDirectorySkillSource(workingDirectory: project, home: home)
        #expect(source.directories.map(\.1) == [.home, .ancestor, .project])

        let logger = RecordingAILogger()
        let catalog = SkillCatalog(sources: [source], logger: logger)
        let all = catalog.all()
        #expect(all.map(\.name) == ["acceptance", "estimates", "tone"])
        let tone = try #require(all.first { $0.name == "tone" })
        #expect(tone.instructions == "Be concise and formal.")
        #expect(tone.origin == .project)
        #expect(tone.metadata["allowed-tools"] == "Read")
        #expect(logger.entries.contains { $0.message == "skill skipped" })
    }

    @Test
    func policyControlsDefaultsRequestsAndLimits() throws {
        let (home, project) = try tree()
        defer { try? FileManager.default.removeItem(at: home) }
        let user = try Skill(name: "mine", description: "User skill", instructions: "Add emojis.", origin: .user)
        let sources: [any SkillSource] = [AgentsDirectorySkillSource(workingDirectory: project, home: home), StaticSkillSource([user])]

        let catalog = SkillCatalog(sources: sources, policy: SkillPolicy(defaults: ["tone"], requestable: ["acceptance", "mine"]))
        #expect(try catalog.select().map(\.name) == ["tone"])
        #expect(try catalog.select(["Acceptance", "tone"]).map(\.name) == ["tone", "acceptance"])
        #expect(throws: SkillError.unknown("nope")) { try catalog.select(["nope"]) }
        #expect(throws: SkillError.notAllowed("estimates")) { try catalog.select(["estimates"]) }
        #expect(catalog.requestable().map(\.name) == ["acceptance", "mine"])

        let noUser = SkillCatalog(sources: sources, policy: SkillPolicy(allowUserSkills: false))
        #expect(throws: SkillError.notAllowed("mine")) { try noUser.select(["mine"]) }
        #expect(!noUser.requestable().contains { $0.name == "mine" })

        let tight = SkillCatalog(sources: sources, policy: SkillPolicy(maxSkills: 1))
        #expect(throws: SkillError.tooMany(requested: 2, max: 1)) { try tight.select(["tone", "acceptance"]) }
        #expect(SkillError.unknown("x").generationError.code == "AI_INVALID_INPUT")
    }

    @Test
    func skillsGoIntoTheInstructionsOfAnyTask() throws {
        struct Echo: StructuredTask {
            typealias Output = JSONValue
            let schemaName = "echo"
            let systemPrompt = "Answer with JSON."
            let schema: JSONValue = ["type": "object"]
            func makePrompt() async throws -> String { "hi" }
            func parse(_ json: Data) throws -> JSONValue { JSONValue(data: json) ?? .null }
        }
        let skill = try Skill(name: "tone", description: "Formal", instructions: "Be formal.", origin: .bundled)
        let task = Echo().with(skills: [skill])
        #expect(task.systemPrompt.hasPrefix("Answer with JSON."))
        #expect(task.systemPrompt.contains("### Skill: tone\n_Formal_\n\nBe formal."))
        #expect(Echo().with(skills: []).systemPrompt == "Answer with JSON.")
    }

    @Test
    func skillFilesRoundTrip() throws {
        let skill = try Skill(name: "tone", description: "Formal", instructions: "Be formal.", origin: .user,
                              metadata: ["license": "MIT"])
        let parsed = SkillFile.parse(SkillFile.render(skill))
        #expect(parsed.frontMatter == ["name": "tone", "description": "Formal", "license": "MIT"])
        #expect(parsed.body.trimmingCharacters(in: .whitespacesAndNewlines) == "Be formal.")
        #expect(SkillFile.parse("no front matter").body == "no front matter")
        #expect(throws: SkillError.self) { try Skill(name: "Bad Name", description: "", instructions: "x", origin: .user) }
    }
}
