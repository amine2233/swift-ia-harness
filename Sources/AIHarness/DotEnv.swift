import Foundation

/// A small `.env` reader: `KEY=value` lines, `#` comments, optional `export `,
/// single/double quotes (double quotes honour `\n`, `\"`, `\\`). No interpolation.
public enum DotEnv {
    /// Parses `.env` text into a dictionary; malformed lines are skipped.
    public static func parse(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "=") else { continue }

            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }

            values[key] = value(String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces))
        }
        return values
    }

    /// Reads a `.env` file; a missing file is an empty dictionary.
    public static func load(_ url: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }

        return try parse(String(contentsOf: url, encoding: .utf8))
    }

    /// `file`'s values overlaid by the process environment (a real env var always wins over `.env`).
    public static func merged(
        file: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [String: String] {
        guard let file else { return environment }

        return try load(file).merging(environment) { _, process in process }
    }

    private static func value(_ raw: String) -> String {
        if raw.count >= 2, raw.hasPrefix("'"), raw.hasSuffix("'") { return String(raw.dropFirst().dropLast()) }
        if raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") {
            var result = ""
            var escaped = false
            for char in raw.dropFirst().dropLast() {
                if escaped {
                    result.append(char == "n" ? "\n" : char)
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else {
                    result.append(char)
                }
            }
            return result
        }
        // unquoted: an inline comment starts at " #"
        if let comment = raw.range(of: " #") { return raw[..<comment.lowerBound].trimmingCharacters(in: .whitespaces) }
        return raw
    }
}
