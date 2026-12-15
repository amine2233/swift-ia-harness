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

    enum CodingKeys: String, CodingKey {
        case idea, provider
        case existingTitles = "existing_titles"
    }

    public init(idea: String, existingTitles: [String] = [], provider: String? = nil) {
        self.idea = idea
        self.existingTitles = existingTitles
        self.provider = provider
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.idea = try container.decode(String.self, forKey: .idea)
        self.existingTitles = try container.decodeIfPresent([String].self, forKey: .existingTitles) ?? []
        self.provider = try container.decodeIfPresent(String.self, forKey: .provider)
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
        guard !idea.isEmpty else { throw GenerationError.invalidInput("describe the ticket in a sentence") }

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
