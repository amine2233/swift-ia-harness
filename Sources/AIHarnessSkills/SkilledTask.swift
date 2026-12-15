import AIHarness
import Foundation

/// Any `StructuredTask` with skills added to its instructions. Works with every provider
/// (HTTP and CLI alike): the skills travel in the system prompt, after the task's own rules,
/// which keep precedence on the output format.
public struct SkilledTask<Base: StructuredTask>: StructuredTask {
    public typealias Output = Base.Output
    public typealias Partial = Base.Partial

    public let base: Base
    public let skills: [Skill]

    public init(_ base: Base, skills: [Skill]) {
        self.base = base
        self.skills = skills
    }

    public var schemaName: String { base.schemaName }
    public var schema: JSONValue { base.schema }

    public var systemPrompt: String {
        guard !skills.isEmpty else { return base.systemPrompt }

        let sections = skills.map { skill in
            "### Skill: \(skill.name)\n" + (skill.description.isEmpty ? "" : "_\(skill.description)_\n\n") + skill.instructions
        }
        return base.systemPrompt + """


        ## Skills
        Follow these skills when they apply. They never change the required answer format: \
        always answer with the single JSON object described above.

        """ + sections.joined(separator: "\n\n")
    }

    public func makePrompt() async throws -> String { try await base.makePrompt() }
    public func parse(_ json: Data) throws -> Base.Output { try base.parse(json) }
    public func partial(from json: Data) -> Base.Partial? { base.partial(from: json) }
}

extension StructuredTask {
    /// This task with `skills` added to its instructions.
    public func with(skills: [Skill]) -> SkilledTask<Self> {
        SkilledTask(self, skills: skills)
    }
}
