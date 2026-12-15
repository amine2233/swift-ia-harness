import Foundation

/// Minimal Server-Sent Events codec (the subset this protocol uses).
public enum SSE {
    public struct Message: Sendable, Equatable {
        public var event: String
        public var data: String

        public init(event: String = "message", data: String) {
            self.event = event
            self.data = data
        }
    }

    /// One message; multi-line data becomes several `data:` lines.
    public static func encode(event: String, data: String) -> Data {
        var text = "event: \(event)\n"
        for line in data.split(separator: "\n", omittingEmptySubsequences: false) {
            text += "data: \(line)\n"
        }
        return Data((text + "\n").utf8)
    }

    /// Incremental parser: feed lines (without the newline) as they arrive.
    public struct Parser: Sendable {
        private var event: String?
        private var data: [String] = []

        public init() {}

        /// Returns a message when `line` is the blank line that ends one.
        public mutating func feed(line rawLine: some StringProtocol) -> Message? {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            if line.isEmpty {
                defer { event = nil; data = [] }
                guard !data.isEmpty else { return nil }

                return Message(event: event ?? "message", data: data.joined(separator: "\n"))
            }
            if line.hasPrefix(":") { return nil } // comment / keep-alive
            let (field, value) = Self.split(line)
            switch field {
            case "event": event = value
            case "data": data.append(value)
            default: break // id, retry: unused here
            }
            return nil
        }

        /// The message still buffered when the stream ends without a trailing blank line.
        public mutating func finish() -> Message? {
            feed(line: "")
        }

        /// Parses a whole body at once.
        public static func messages(in text: String) -> [Message] {
            var parser = Parser()
            // `isNewline` covers "\n", "\r" and the single-Character "\r\n"
            var messages = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .compactMap { parser.feed(line: $0) }
            if let last = parser.finish() { messages.append(last) }
            return messages
        }

        private static func split(_ line: String) -> (String, String) {
            guard let colon = line.firstIndex(of: ":") else { return (line, "") }

            var value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
            return (String(line[..<colon]), String(value))
        }
    }
}
