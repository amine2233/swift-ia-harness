import AIHarness
import AIHarnessSkills
import Foundation

/// The server's skills: everything is a parameter (environment variables, all optional).
///
/// - `SKILLS_DISCOVER` (default `1`): read `.agents/skills` in every folder from `$HOME` down to
///   `SKILLS_WORKDIR` (default: the current directory); the closest wins on a name clash.
/// - `SKILLS_DIRS`: extra folders (comma-separated) of `<skill>/SKILL.md`, highest precedence.
/// - `SKILLS_DEFAULTS` (default `ticket-writing`): applied to every draft.
/// - `SKILLS_REQUESTABLE`: names clients may add per request (comma-separated); unset = any; empty = none.
/// - `SKILLS_MAX` (8), `SKILLS_MAX_CHARS` (40000): limits on one selection.
enum SkillsSetup {
    static func catalog(environment env: [String: String], logger: any AILogger = NoopAILogger()) -> SkillCatalog {
        func list(_ key: String) -> [String]? {
            env[key].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        }
        var sources: [any SkillSource] = []
        if env["SKILLS_DISCOVER"] != "0" {
            let workdir = env["SKILLS_WORKDIR"].map { URL(fileURLWithPath: $0) }
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let home = env["HOME"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: NSHomeDirectory())
            sources.append(AgentsDirectorySkillSource(workingDirectory: workdir, home: home))
        }
        for path in list("SKILLS_DIRS") ?? [] {
            sources.append(DirectorySkillSource(directory: URL(fileURLWithPath: path), origin: .project))
        }
        let policy = SkillPolicy(
            defaults: list("SKILLS_DEFAULTS") ?? ["ticket-writing"],
            requestable: list("SKILLS_REQUESTABLE").map(Set.init),
            allowUserSkills: false, // a server has no end-user skills
            maxSkills: env["SKILLS_MAX"].flatMap(Int.init) ?? 8,
            maxCharacters: env["SKILLS_MAX_CHARS"].flatMap(Int.init) ?? 40_000
        )
        return SkillCatalog(sources: sources, policy: policy, logger: logger)
    }
}
