import Foundation
import Logging

/// How a destination renders a line.
public enum LogFormat: Sendable {
    /// `2026-12-15T16:05:14.123Z INFO ai [AIHarness.Generator] generation finished cost_usd=0.001 provider=claude`
    case text
    /// One JSON object per line (for log shippers: Loki, Datadog, `jq`).
    case jsonLines

    public func render(_ event: LogEvent, label: String, handlerMetadata: Logger.Metadata, date: Date = Date()) -> String {
        let metadata = handlerMetadata.merging(event.metadata ?? [:]) { $1 }
        let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
        switch self {
        case .text:
            // one entry = one line: newlines in messages (multi-line vendor errors) are escaped
            let meta = metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.oneLine("\($0.value)"))" }
                .joined(separator: " ")
            var line = "\(timestamp) \(event.level.rawValue.uppercased()) \(label) [\(event.source)] "
                + Self.oneLine("\(event.message)")
            if !meta.isEmpty { line += " " + meta }
            if let error = event.error { line += " error=" + Self.oneLine(String(describing: error)) }
            return line
        case .jsonLines:
            var object: [String: Any] = [
                "ts": timestamp, "level": event.level.rawValue, "label": label,
                "source": event.source, "message": "\(event.message)"
            ]
            if !metadata.isEmpty { object["metadata"] = metadata.mapValues { "\($0)" } }
            if let error = event.error { object["error"] = String(describing: error) }
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
                ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "\\n")
    }
}
