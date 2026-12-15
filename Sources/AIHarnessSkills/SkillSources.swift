import Foundation

/// Somewhere skills come from. Sources are read again whenever the catalog is refreshed.
public protocol SkillSource: Sendable {
    /// Human-readable description, for logs and diagnostics.
    var label: String { get }
    /// The skills found, plus problems with individual skills (a broken skill never hides the others).
    func load() -> (skills: [Skill], problems: [SkillError])
}

/// `<directory>/<skill>/SKILL.md`, one level deep. A missing directory is an empty source.
public struct DirectorySkillSource: SkillSource {
    public let directory: URL
    public let origin: Skill.Origin

    public init(directory: URL, origin: Skill.Origin) {
        self.directory = directory
        self.origin = origin
    }

    public var label: String { "\(origin.rawValue): \(directory.path)" }

    public func load() -> (skills: [Skill], problems: [SkillError]) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return ([], []) }

        var skills: [Skill] = []
        var problems: [SkillError] = []
        for folder in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let file = folder.appendingPathComponent("SKILL.md")
            guard manager.fileExists(atPath: file.path) else { continue }

            do {
                skills.append(try SkillFile.load(file, origin: origin))
            } catch let error as SkillError {
                problems.append(error)
            } catch {
                problems.append(.malformed(path: file.path, reason: error.localizedDescription))
            }
        }
        return (skills, problems)
    }
}

/// The `.agents/skills` folders from `$HOME` down to a working directory (inclusive):
/// `~/.agents/skills` (home), every intermediate folder (ancestor), the working directory (project).
/// Not a deep scan: only those folders, one skill per subfolder. Outside `$HOME`, only the working
/// directory and `$HOME` itself are read.
public struct AgentsDirectorySkillSource: SkillSource {
    public let workingDirectory: URL
    public let home: URL
    /// The folder looked for in each directory.
    public let relativePath: String

    public init(
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        home: URL = URL(fileURLWithPath: NSHomeDirectory()),
        relativePath: String = ".agents/skills"
    ) {
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.home = home.standardizedFileURL
        self.relativePath = relativePath
    }

    public var label: String { "\(relativePath) from \(home.path) to \(workingDirectory.path)" }

    /// The directories read, outermost first.
    public var directories: [(URL, Skill.Origin)] {
        let homeComponents = home.pathComponents
        let workComponents = workingDirectory.pathComponents
        var result: [(URL, Skill.Origin)] = [(home, .home)]
        if workComponents.starts(with: homeComponents), workComponents.count > homeComponents.count {
            for depth in (homeComponents.count + 1) ... workComponents.count {
                let url = URL(fileURLWithPath: NSString.path(withComponents: Array(workComponents.prefix(depth))))
                result.append((url, depth == workComponents.count ? .project : .ancestor))
            }
        } else if workingDirectory != home {
            result.append((workingDirectory, .project))
        }
        return result.map { ($0.0.appendingPathComponent(relativePath, isDirectory: true), $0.1) }
    }

    public func load() -> (skills: [Skill], problems: [SkillError]) {
        var skills: [Skill] = []
        var problems: [SkillError] = []
        for (directory, origin) in directories {
            let loaded = DirectorySkillSource(directory: directory, origin: origin).load()
            skills += loaded.skills
            problems += loaded.problems
        }
        return (skills, problems)
    }
}

/// Skills shipped in a bundle (an app's or a package's resources): `<bundle>/<subdirectory>/<skill>/SKILL.md`.
public struct BundleSkillSource: SkillSource {
    public let bundle: Bundle
    public let subdirectory: String

    public init(bundle: Bundle = .main, subdirectory: String = "Skills") {
        self.bundle = bundle
        self.subdirectory = subdirectory
    }

    public var label: String { "bundled: \(bundle.bundleURL.lastPathComponent)/\(subdirectory)" }

    public func load() -> (skills: [Skill], problems: [SkillError]) {
        guard let url = bundle.resourceURL?.appendingPathComponent(subdirectory, isDirectory: true) else { return ([], []) }

        return DirectorySkillSource(directory: url, origin: .bundled).load()
    }
}

/// Skills held in memory (built in code, or loaded by an app from its own storage).
public struct StaticSkillSource: SkillSource {
    public let skills: [Skill]
    public let label: String

    public init(_ skills: [Skill], label: String = "static") {
        self.skills = skills
        self.label = label
    }

    public func load() -> (skills: [Skill], problems: [SkillError]) {
        (skills, [])
    }
}
