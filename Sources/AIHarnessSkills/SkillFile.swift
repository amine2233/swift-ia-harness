import Foundation

/// Reads and writes `SKILL.md`: `---` front matter (flat `key: value` lines; nested blocks are kept
/// as raw text), then the markdown body.
public enum SkillFile {
    public struct Parsed: Sendable, Equatable {
        public var frontMatter: [String: String]
        public var body: String
    }

    public static func parse(_ text: String) -> Parsed {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n"),
              let end = normalized.range(of: "\n---", range: normalized.index(normalized.startIndex, offsetBy: 4) ..< normalized.endIndex)
        else { return Parsed(frontMatter: [:], body: normalized) }

        let header = normalized[normalized.index(normalized.startIndex, offsetBy: 4) ..< end.lowerBound]
        var body = normalized[end.upperBound...]
        if body.hasPrefix("\n") { body = body.dropFirst() }
        var values: [String: String] = [:]
        for line in header.split(separator: "\n", omittingEmptySubsequences: true) {
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else { continue }

            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty, !value.isEmpty { values[key] = value }
        }
        return Parsed(frontMatter: values, body: String(body))
    }

    /// Reads `<folder>/SKILL.md`; the folder name is the fallback name.
    public static func load(_ url: URL, origin: Skill.Origin) throws -> Skill {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SkillError.malformed(path: url.path, reason: error.localizedDescription)
        }
        let parsed = parse(text)
        let folderName = url.deletingLastPathComponent().lastPathComponent
        var metadata = parsed.frontMatter
        let name = metadata.removeValue(forKey: "name") ?? folderName
        let description = metadata.removeValue(forKey: "description") ?? ""
        do {
            return try Skill(name: name, description: description, instructions: parsed.body, origin: origin,
                             location: url, metadata: metadata)
        } catch let error as SkillError {
            throw SkillError.malformed(path: url.path, reason: error.localizedDescription)
        }
    }

    /// The `SKILL.md` text of a skill (for saving user skills).
    public static func render(_ skill: Skill) -> String {
        var header = "name: \(skill.name)\n"
        if !skill.description.isEmpty { header += "description: \(skill.description.replacingOccurrences(of: "\n", with: " "))\n" }
        for (key, value) in skill.metadata.sorted(by: { $0.key < $1.key }) {
            header += "\(key): \(value)\n"
        }
        return "---\n\(header)---\n\n\(skill.instructions)\n"
    }
}
