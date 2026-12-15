import AIHarness
import Foundation

/// Which skills apply and what callers may ask for. Every knob is a parameter.
public struct SkillPolicy: Sendable, Equatable, Codable {
    /// Always applied (unless missing from the catalog), whatever the caller asks.
    public var defaults: [String]
    /// Names callers may request on top of the defaults. nil = any skill in the catalog; [] = none.
    public var requestable: Set<String>?
    /// Whether skills of origin `.user` are offered and may be requested.
    public var allowUserSkills: Bool
    /// Upper bounds on one selection (defaults + requested).
    public var maxSkills: Int
    public var maxCharacters: Int

    enum CodingKeys: String, CodingKey {
        case defaults, requestable
        case allowUserSkills = "allow_user_skills"
        case maxSkills = "max_skills"
        case maxCharacters = "max_characters"
    }

    public init(
        defaults: [String] = [],
        requestable: Set<String>? = nil,
        allowUserSkills: Bool = true,
        maxSkills: Int = 8,
        maxCharacters: Int = 40_000
    ) {
        self.defaults = defaults
        self.requestable = requestable
        self.allowUserSkills = allowUserSkills
        self.maxSkills = max(0, maxSkills)
        self.maxCharacters = max(0, maxCharacters)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = SkillPolicy()
        self.init(
            defaults: try container.decodeIfPresent([String].self, forKey: .defaults) ?? fallback.defaults,
            requestable: try container.decodeIfPresent(Set<String>.self, forKey: .requestable),
            allowUserSkills: try container.decodeIfPresent(Bool.self, forKey: .allowUserSkills) ?? fallback.allowUserSkills,
            maxSkills: try container.decodeIfPresent(Int.self, forKey: .maxSkills) ?? fallback.maxSkills,
            maxCharacters: try container.decodeIfPresent(Int.self, forKey: .maxCharacters) ?? fallback.maxCharacters
        )
    }
}

/// The skills available to an app or a server: sources merged by precedence (bundled < home <
/// ancestor < project < user — the closest wins on a name clash), selected under a `SkillPolicy`.
public struct SkillCatalog: Sendable {
    public let sources: [any SkillSource]
    public let policy: SkillPolicy
    private let log: ScopedAILogger

    public init(sources: [any SkillSource], policy: SkillPolicy = SkillPolicy(), logger: any AILogger = NoopAILogger()) {
        self.sources = sources
        self.policy = policy
        self.log = logger.scoped(AILogSource.skills)
    }

    /// Every skill, the winner for each name (sources are read now: edits on disk apply).
    public func all() -> [Skill] {
        var byName: [String: Skill] = [:]
        for source in sources {
            let loaded = source.load()
            for problem in loaded.problems {
                log.warning("skill skipped", ["source": source.label, "error": problem.localizedDescription])
            }
            for skill in loaded.skills {
                if let existing = byName[skill.name], existing.origin > skill.origin { continue }
                byName[skill.name] = skill
            }
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    /// What a caller may pick (for `GET /skills` or a settings screen): requestable and allowed origins.
    public func requestable() -> [Skill] {
        all().filter(isRequestable)
    }

    /// Defaults + `requested`, deduplicated, validated against the policy.
    /// Unknown or forbidden names throw (an API answers 422); missing defaults are logged and skipped.
    public func select(_ requested: [String] = []) throws(SkillError) -> [Skill] {
        let catalog = Dictionary(uniqueKeysWithValues: all().map { ($0.name, $0) })
        var selected: [Skill] = []
        func add(_ skill: Skill) {
            if !selected.contains(where: { $0.name == skill.name }) { selected.append(skill) }
        }
        for name in policy.defaults {
            guard let skill = catalog[name.lowercased()] else {
                log.warning("default skill not found", ["skill": name])
                continue
            }
            add(skill)
        }
        for raw in requested {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let skill = catalog[name] else { throw .unknown(name) }
            guard isRequestable(skill) || policy.defaults.contains(name) else { throw .notAllowed(name) }
            add(skill)
        }
        guard selected.count <= policy.maxSkills else { throw .tooMany(requested: selected.count, max: policy.maxSkills) }
        let characters = selected.reduce(0) { $0 + $1.instructions.count }
        guard characters <= policy.maxCharacters else { throw .tooLarge(characters: characters, max: policy.maxCharacters) }

        if !selected.isEmpty {
            log.debug("skills selected", ["skills": selected.map(\.name).joined(separator: ","), "characters": String(characters)])
        }
        return selected
    }

    private func isRequestable(_ skill: Skill) -> Bool {
        if skill.origin == .user, !policy.allowUserSkills { return false }
        guard let requestable = policy.requestable else { return true }
        return requestable.contains(skill.name)
    }
}
