import AIHarness
import Foundation

public enum TicketPriority: String, Codable, Sendable, CaseIterable {
    case low, medium, high, critical
}

public enum TicketDraftError: Error, Equatable, LocalizedError {
    case emptyTitle
    case titleTooLong(Int)
    case invalidPoints(Int)

    public var errorDescription: String? {
        switch self {
        case .emptyTitle: "the title is empty"
        case let .titleTooLong(max): "the title is longer than \(max) characters"
        case let .invalidPoints(points): "story points must be 0-255, got \(points)"
        }
    }
}

/// A proposed child ticket, only when the idea is too big for one.
public struct SubtaskDraft: Codable, Equatable, Sendable {
    public var title: String
    public var description: String?
    public var points: Int?

    public init(title: String, description: String? = nil, points: Int? = nil) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TicketDraftError.emptyTitle }
        guard title.count <= TicketDraft.maxTitleLength else { throw TicketDraftError.titleTooLong(TicketDraft.maxTitleLength) }
        if let points, !(0 ... 255).contains(points) { throw TicketDraftError.invalidPoints(points) }

        self.title = title
        self.description = description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.points = points
    }
}

/// A proposed ticket: produced by a model, reviewed by a person.
public struct TicketDraft: Codable, Equatable, Sendable {
    public static let maxTitleLength = 200
    public static let maxCriteria = 12
    public static let maxSubtasks = 8

    public var title: String
    public var description: String?
    public var acceptanceCriteria: [String]
    public var priority: TicketPriority
    public var points: Int?
    public var subtasks: [SubtaskDraft]

    enum CodingKeys: String, CodingKey {
        case title, description, priority, points, subtasks
        case acceptanceCriteria = "acceptance_criteria"
    }

    public init(
        title: String,
        description: String? = nil,
        acceptanceCriteria: [String] = [],
        priority: TicketPriority = .medium,
        points: Int? = nil,
        subtasks: [SubtaskDraft] = []
    ) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TicketDraftError.emptyTitle }
        guard title.count <= Self.maxTitleLength else { throw TicketDraftError.titleTooLong(Self.maxTitleLength) }
        if let points, !(0 ... 255).contains(points) { throw TicketDraftError.invalidPoints(points) }

        self.title = title
        self.description = description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.acceptanceCriteria = Array(
            acceptanceCriteria.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .prefix(Self.maxCriteria)
        )
        self.priority = priority
        self.points = points
        self.subtasks = Array(subtasks.prefix(Self.maxSubtasks))
    }

    /// Decodes a model's JSON leniently (nulls, missing optionals) into a validated draft.
    public static func parse(_ data: Data) throws -> TicketDraft {
        struct Wire: Decodable {
            var title: String?
            var description: String?
            var acceptance_criteria: [String]?
            var priority: String?
            var points: Int?
            var subtasks: [WireSubtask]?
        }
        struct WireSubtask: Decodable {
            var title: String?
            var description: String?
            var points: Int?
        }
        let raw = try JSONDecoder().decode(Wire.self, from: data)
        return try TicketDraft(
            title: raw.title ?? "",
            description: raw.description,
            acceptanceCriteria: raw.acceptance_criteria ?? [],
            priority: raw.priority.flatMap { TicketPriority(rawValue: $0.lowercased()) } ?? .medium,
            points: raw.points,
            subtasks: (raw.subtasks ?? []).map { try SubtaskDraft(title: $0.title ?? "", description: $0.description, points: $0.points) }
        )
    }

    /// Description plus acceptance criteria as a markdown checklist.
    public var markdown: String {
        var parts: [String] = []
        if let description { parts.append(description) }
        if !acceptanceCriteria.isEmpty {
            parts.append("**Acceptance criteria**\n" + acceptanceCriteria.map { "- [ ] \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The JSON Schema every provider is asked to satisfy.
    public static var jsonSchema: JSONValue {
        let points: JSONValue = [
            "type": "integer", "minimum": 0, "maximum": 255, "description": "Story points, omit when unsure"
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["title", "description", "acceptance_criteria", "priority", "subtasks"],
            "properties": [
                "title": ["type": "string", "description": .string("Short imperative title, max \(maxTitleLength) characters")],
                "description": ["type": "string", "description": "What and why, in markdown, 1-3 paragraphs"],
                "acceptance_criteria": [
                    "type": "array", "items": ["type": "string"], "description": "Verifiable statements, 2-6 items"
                ],
                "priority": ["type": "string", "enum": .array(TicketPriority.allCases.map { .string($0.rawValue) })],
                "points": points,
                "subtasks": [
                    "type": "array",
                    "maxItems": .number(Double(maxSubtasks)),
                    "description": "Child tickets, only when the idea clearly needs several independent pieces of work; otherwise empty",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["title"],
                        "properties": [
                            "title": ["type": "string", "description": "Short imperative title"],
                            "description": ["type": "string", "description": "One or two sentences: what exactly to do"],
                            "points": points
                        ]
                    ]
                ]
            ]
        ]
    }
}

/// A draft while the model is still writing it: every field optional. Never fails on shape.
public struct PartialTicketDraft: Codable, Equatable, Sendable {
    public var title: String?
    public var description: String?
    public var acceptanceCriteria: [String]
    public var priority: TicketPriority?
    public var points: Int?
    /// Sub-tasks with at least a title so far.
    public var subtaskTitles: [String]

    enum CodingKeys: String, CodingKey {
        case title, description, priority, points
        case acceptanceCriteria = "acceptance_criteria"
        case subtaskTitles = "subtask_titles"
    }

    public init(
        title: String? = nil, description: String? = nil, acceptanceCriteria: [String] = [],
        priority: TicketPriority? = nil, points: Int? = nil, subtaskTitles: [String] = []
    ) {
        self.title = title
        self.description = description
        self.acceptanceCriteria = acceptanceCriteria
        self.priority = priority
        self.points = points
        self.subtaskTitles = subtaskTitles
    }

    public static func parse(_ data: Data) -> PartialTicketDraft {
        guard let object = JSONValue(data: data)?.objectValue else { return PartialTicketDraft() }

        func number(_ value: JSONValue?) -> Int? {
            if case let .number(number) = value, number.rounded() == number { return Int(number) }
            return nil
        }
        return PartialTicketDraft(
            title: object["title"]?.stringValue,
            description: object["description"]?.stringValue,
            acceptanceCriteria: object["acceptance_criteria"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            priority: object["priority"]?.stringValue.flatMap(TicketPriority.init(rawValue:)),
            points: number(object["points"]),
            subtaskTitles: object["subtasks"]?.arrayValue?
                .compactMap { $0.objectValue?["title"]?.stringValue?.nilIfEmpty } ?? []
        )
    }

    public var isEmpty: Bool {
        self == PartialTicketDraft()
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
