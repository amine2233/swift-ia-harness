import AIHarness
import AIHarnessSkills
import Foundation
import Observation

/// Settings › Skills. Three layers, all parameters:
/// - **bundled** skills shipped in the app (read-only);
/// - **user** skills the person writes or imports (`SKILL.md` files in Application Support);
/// - which skills are **enabled**, and the `SkillPolicy` (user skills allowed, max count/size).
///
/// Enabled skills are applied by name: on-device/Direct engines resolve them in `catalog`,
/// the Server engine sends the names and the server resolves them in its own catalog.
@MainActor
@Observable
public final class SkillSettings {
    public private(set) var skills: [Skill] = []
    public private(set) var lastError: String?
    public var enabled: Set<String> { didSet { persist() } }
    public var policy: SkillPolicy { didSet { persist() } }

    @ObservationIgnored public let userDirectory: URL?
    @ObservationIgnored private let bundled: any SkillSource
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    public init(
        bundled: (any SkillSource)? = nil,
        userDirectory: URL? = SkillSettings.defaultUserDirectory(),
        defaults: UserDefaults = .standard,
        key: String = "skillSettings"
    ) {
        self.bundled = bundled ?? SkillSettings.bundledSkills
        self.userDirectory = userDirectory
        self.defaults = defaults
        self.key = key
        let stored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        self.enabled = stored?.enabled ?? ["ticket-writing"]
        self.policy = stored?.policy ?? SkillPolicy()
        reload()
    }

    /// The skills shipped in this module's resources (`Resources/Skills`).
    public static var bundledSkills: any SkillSource {
        BundleSkillSource(bundle: .module, subdirectory: "Skills")
    }

    public static func defaultUserDirectory() -> URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Skills", isDirectory: true)
    }

    /// The catalog to resolve names with (bundled < user), under the current policy.
    public var catalog: SkillCatalog {
        var sources: [any SkillSource] = [bundled]
        if let userDirectory { sources.append(DirectorySkillSource(directory: userDirectory, origin: .user)) }
        return SkillCatalog(sources: sources, policy: policy, logger: AppLogging.shared.ai)
    }

    /// Names to apply to the next draft (enabled and still present).
    public var selectedNames: [String] {
        skills.filter { enabled.contains($0.name) && (policy.allowUserSkills || $0.origin != .user) }.map(\.name)
    }

    public func reload() {
        skills = catalog.all()
    }

    /// Creates or replaces a user skill (`<name>/SKILL.md`).
    public func save(name: String, description: String, instructions: String) throws {
        guard let userDirectory else { throw SkillError.malformed(path: "Application Support", reason: "unavailable") }

        let skill = try Skill(name: name, description: description, instructions: instructions, origin: .user)
        let folder = userDirectory.appendingPathComponent(skill.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SkillFile.render(skill).write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        enabled.insert(skill.name)
        reload()
    }

    /// Imports a `SKILL.md` (e.g. from Files) as a user skill.
    public func importSkill(from url: URL) throws {
        let skill = try SkillFile.load(url, origin: .user)
        try save(name: skill.name, description: skill.description, instructions: skill.instructions)
    }

    public func delete(_ name: String) {
        guard let userDirectory, skills.first(where: { $0.name == name })?.origin == .user else { return }

        do {
            try FileManager.default.removeItem(at: userDirectory.appendingPathComponent(name, isDirectory: true))
            enabled.remove(name)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        reload()
    }

    private struct Stored: Codable {
        var enabled: Set<String>
        var policy: SkillPolicy
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Stored(enabled: enabled, policy: policy)) { defaults.set(data, forKey: key) }
    }
}
