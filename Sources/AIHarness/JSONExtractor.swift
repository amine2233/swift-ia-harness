import Foundation

/// Pulls the first JSON object out of model text: tolerates prose and ``` fences.
public enum JSONExtractor {
    /// The first balanced `{…}` in `text` (strings and escapes respected), or nil.
    public static func firstObject(in text: String) -> Data? {
        guard let start = text.firstIndex(of: "{") else { return nil }

        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return Data(text[start ... index].utf8) }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
