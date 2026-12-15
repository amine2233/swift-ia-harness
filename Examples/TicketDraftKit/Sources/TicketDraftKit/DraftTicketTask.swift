import AIHarness
import Foundation

/// What a client sends to draft a ticket.
public struct DraftTicketRequest: Codable, Sendable, Equatable {
    /// One sentence describing the work.
    public var idea: String
    /// Titles of existing tickets, for consistency (optional).
    public var existingTitles: [String]
    /// Provider id; nil = the server's default.
    public var provider: String?
    /// Skill names to apply on top of the server's defaults (names only, never content).
    public var skills: [String]
    /// Model to use instead of the provider's default (must be allowed by the provider's `models`).
    public var model: String?

    enum CodingKeys: String, CodingKey {
        case idea, provider, skills, model
        case existingTitles = "existing_titles"
    }

    public init(
        idea: String, existingTitles: [String] = [], provider: String? = nil, skills: [String] = [], model: String? = nil
    ) {
        self.idea = idea
        self.existingTitles = existingTitles
        self.provider = provider
        self.skills = skills
        self.model = model
    }

    public static let maxIdeaLength = 2_000
    public static let maxExistingTitles = 200
    public static let maxTitleLength = 300

    /// Rejects what a model should never be asked (empty, oversized, malformed ids)
    /// with `GenerationError.invalidInput`, so a server can answer 422 without spending tokens.
    public func validate() throws {
        let idea = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty else { throw GenerationError.invalidInput("describe the ticket in a sentence") }
        guard idea.count <= Self.maxIdeaLength else {
            throw GenerationError.invalidInput("the idea is too long (\(idea.count) characters, max \(Self.maxIdeaLength))")
        }
        guard existingTitles.count <= Self.maxExistingTitles else {
            throw GenerationError.invalidInput("too many existing titles (\(existingTitles.count), max \(Self.maxExistingTitles))")
        }
        if let long = existingTitles.first(where: { $0.count > Self.maxTitleLength }) {
            throw GenerationError.invalidInput("an existing title is longer than \(Self.maxTitleLength) characters: \(long.prefix(40))…")
        }
        guard skills.count <= 16 else { throw GenerationError.invalidInput("too many skills requested (\(skills.count), max 16)") }
        if let provider, !AIProviderConfig.isValidId(provider) {
            throw GenerationError.invalidInput("'\(provider)' is not a valid provider id")
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.idea = try container.decode(String.self, forKey: .idea)
        self.existingTitles = try container.decodeIfPresent([String].self, forKey: .existingTitles) ?? []
        self.provider = try container.decodeIfPresent(String.self, forKey: .provider)
        self.skills = try container.decodeIfPresent([String].self, forKey: .skills) ?? []
        self.model = try container.decodeIfPresent(String.self, forKey: .model)
    }
}

/// The `StructuredTask` behind "Draft with AI": runs unchanged on a server or on device.
public struct DraftTicketTask: StructuredTask {
    public typealias Output = TicketDraft
    public typealias Partial = PartialTicketDraft

    public let idea: String
    public let existingTitles: [String]

    public init(idea: String, existingTitles: [String] = []) {
        self.idea = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        self.existingTitles = existingTitles
    }

    public init(_ request: DraftTicketRequest) {
        self.init(idea: request.idea, existingTitles: request.existingTitles)
    }

    public var schemaName: String { "ticket_draft" }
    public var schema: JSONValue { TicketDraft.jsonSchema }

    public var systemPrompt: String {
        """
        You are a senior product engineer helping a team write clear kanban tickets.
        Answer with a single JSON object that matches the provided schema and nothing else.
        \(PromptKit.dataFenceRule(tag: "board"))
        Write titles in the imperative mood, descriptions as what/why in markdown, and acceptance criteria as \
        verifiable statements.
        Split the work into subtasks only when it clearly needs several independent pieces (more than a day of work, \
        several layers such as API + app + email, or separate deliverables); a small change is one ticket with an \
        empty subtasks array. Each subtask must be doable on its own.
        """
    }

    public func makePrompt() async throws -> String {
        try DraftTicketRequest(idea: idea, existingTitles: existingTitles).validate()

        var prompt = ""
        if !existingTitles.isEmpty {
            let context = "existing tickets:\n" + existingTitles.suffix(20).map { "- \($0)" }.joined(separator: "\n")
            prompt += PromptKit.fenced(context, tag: "board") + "\n\n"
        }
        return prompt + "Draft one ticket for this idea:\n\(idea)"
    }

    public func parse(_ json: Data) throws -> TicketDraft {
        try TicketDraft.parse(json)
    }

    public func partial(from json: Data) -> PartialTicketDraft? {
        let partial = PartialTicketDraft.parse(json)
        return partial.isEmpty ? nil : partial
    }
}

extension DraftTicketTask {
    /// A canned answer for the `.fake` provider, so the demo runs with no model or key.
    public static func demoAnswer(for request: CompletionRequest) -> String {
        let idea = request.prompt.components(separatedBy: "Draft one ticket for this idea:\n").last ?? "the idea"
        let title = idea.prefix(1).uppercased() + idea.dropFirst().prefix(80)
        let escaped = { (text: String) in
            String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
        }
        return """
        {"title": \(escaped(String(title))), "description": \(escaped("Demo answer from the fake provider.\n\nConfigure a real provider to get a real draft for: \(idea)")), \
        "acceptance_criteria": ["The behaviour is covered by a test", "The change is documented"], \
        "priority": "medium", "points": 3, "subtasks": []}
        """
    }
}
