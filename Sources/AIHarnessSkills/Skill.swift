import AIHarness
import Foundation

/// One skill: reusable instructions a model follows (the `SKILL.md` convention shared by Claude Code,
/// Codex and others: YAML front matter with `name` and `description`, then markdown instructions).
public struct Skill: Sendable, Equatable, Identifiable, Codable {
    /// Where a skill comes from. Later origins override earlier ones with the same name.
    public enum Origin: String, Sendable, Codable, Comparable, CaseIterable {
        /// Shipped with the app or the server binary.
        case bundled
        /// `$HOME/.agents/skills`.
        case home
        /// An `.agents/skills` between `$HOME` and the working directory.
        case ancestor
        /// The working directory's own `.agents/skills`, or an explicitly configured directory.
        case project
        /// Created or imported by the end user (e.g. in the iOS app's settings).
        case user

        var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    /// Lowercase, digits and dashes (the folder name when the front matter has none).
    public let name: String
    /// When to use it: shown to people picking skills and to models choosing them.
    public var description: String
    /// The markdown instructions (the body of `SKILL.md`).
    public var instructions: String
    public var origin: Origin
    /// The `SKILL.md` it was read from, when it comes from disk.
    public var location: URL?
    /// Other front-matter keys, kept as strings (`allowed-tools`, `license`…).
    public var metadata: [String: String]

    public var id: String { name }

    public init(
        name: String,
        description: String,
        instructions: String,
        origin: Origin,
        location: URL? = nil,
        metadata: [String: String] = [:]
    ) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidName(name) else { throw SkillError.invalidName(name) }
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillError.emptyInstructions(name)
        }

        self.name = name
        self.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        self.instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        self.origin = origin
        self.location = location
        self.metadata = metadata
    }

    /// a-z, 0-9, `-` and `_`, 1-64 characters, starting with a letter or digit.
    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first.isNumber, name.count <= 64 else { return false }

        return name.allSatisfy { ($0.isLetter && $0.isLowercase) || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// Rough token count (≈ 4 characters per token).
    public var estimatedTokens: Int { (instructions.count + description.count) / 4 }
}

public enum SkillError: Error, Equatable, Sendable, LocalizedError {
    case invalidName(String)
    case emptyInstructions(String)
    case malformed(path: String, reason: String)
    case unknown(String)
    case notAllowed(String)
    case tooMany(requested: Int, max: Int)
    case tooLarge(characters: Int, max: Int)

    public var errorDescription: String? {
        switch self {
        case let .invalidName(name): "invalid skill name '\(name)': a-z, 0-9, '-' and '_', max 64"
        case let .emptyInstructions(name): "skill '\(name)' has no instructions"
        case let .malformed(path, reason): "cannot read skill at \(path): \(reason)"
        case let .unknown(name): "no skill named '\(name)'"
        case let .notAllowed(name): "skill '\(name)' cannot be requested by clients"
        case let .tooMany(requested, max): "too many skills (\(requested), max \(max))"
        case let .tooLarge(characters, max): "selected skills are too large (\(characters) characters, max \(max))"
        }
    }
}

extension SkillError {
    /// The run-level error: unknown/forbidden/oversized selections are input problems (HTTP 422).
    public var generationError: GenerationError {
        switch self {
        case .unknown, .notAllowed, .tooMany, .tooLarge, .invalidName: .invalidInput(localizedDescription)
        case .emptyInstructions, .malformed: .configuration(localizedDescription)
        }
    }
}
