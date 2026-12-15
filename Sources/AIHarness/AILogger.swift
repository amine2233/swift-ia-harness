import Foundation

/// Severity, same scale as swift-log so adapters map one to one.
public enum AILogLevel: Int, Comparable, Sendable, CaseIterable, Codable {
    case trace, debug, info, notice, warning, error, critical

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Structured key/values attached to a log line. Values are strings: no prompt, no token,
/// no model output is ever logged by the harness — only sizes, ids, timings and errors.
public typealias AILogMetadata = [String: String]

/// What every part of the harness logs through. The library ships no logging
/// backend: an app adapts this to swift-log, OSLog, a file, a test recorder…
/// (see `Examples/HarnessLogging`). The default everywhere is `NoopAILogger`.
///
/// `source` names the part that logged (`AILogSource`), so a backend can route or filter per part.
public protocol AILogger: Sendable {
    /// Lines below this level are skipped before their message is built.
    var minimumLevel: AILogLevel { get }

    // swiftlint:disable:next function_parameter_count
    func log(
        level: AILogLevel,
        message: String,
        metadata: AILogMetadata,
        source: String,
        file: String,
        function: String,
        line: UInt
    )
}

/// The parts of the harness, used as `source`.
public enum AILogSource {
    /// `StructuredGenerator`: runs, retries, deadlines, costs.
    public static let generator = "AIHarness.Generator"
    /// AnyLanguageModel-backed vendors.
    public static let providers = "AIHarness.Providers"
    /// The Claude Code CLI provider.
    public static let claudeCode = "AIHarness.Providers.ClaudeCode"
    /// The Codex CLI provider.
    public static let codexCLI = "AIHarness.Providers.CodexCLI"
    /// The Antigravity (`agy`) CLI provider.
    public static let antigravity = "AIHarness.Providers.Antigravity"
    /// Wire encoding/decoding (servers may use it for frame errors).
    public static let wire = "AIHarness.Wire"
    /// `GenerationClient`.
    public static let client = "AIHarness.Client"
    /// The skill catalog.
    public static let skills = "AIHarness.Skills"
    /// MCP connections and tool calls (HTTP providers).
    public static let mcp = "AIHarness.MCP"
}

extension AILogger {
    /// Everything passes by default.
    public var minimumLevel: AILogLevel { .trace }

    /// Builds `message` only when `level` passes `minimumLevel`.
    @inlinable
    public func log(
        _ level: AILogLevel,
        _ message: @autoclosure () -> String,
        metadata: @autoclosure () -> AILogMetadata = [:],
        source: String,
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        guard level >= minimumLevel else { return }

        log(level: level, message: message(), metadata: metadata(), source: source, file: file, function: function, line: line)
    }

    /// A logger that stamps every line with `source` (one per part).
    public func scoped(_ source: String) -> ScopedAILogger {
        ScopedAILogger(base: self, source: source)
    }
}

/// An `AILogger` bound to one part: `logger.info("…")` without repeating the source.
public struct ScopedAILogger: Sendable {
    public let base: any AILogger
    public let source: String

    public init(base: any AILogger, source: String) {
        self.base = base
        self.source = source
    }

    @inlinable
    public func callAsFunction(
        _ level: AILogLevel,
        _ message: @autoclosure () -> String,
        _ metadata: @autoclosure () -> AILogMetadata = [:],
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) {
        base.log(level, message(), metadata: metadata(), source: source, file: file, function: function, line: line)
    }

    @inlinable public func trace(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                 file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.trace, message(), metadata(), file: file, function: function, line: line)
    }

    @inlinable public func debug(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                 file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.debug, message(), metadata(), file: file, function: function, line: line)
    }

    @inlinable public func info(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.info, message(), metadata(), file: file, function: function, line: line)
    }

    @inlinable public func notice(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                  file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.notice, message(), metadata(), file: file, function: function, line: line)
    }

    @inlinable public func warning(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                   file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.warning, message(), metadata(), file: file, function: function, line: line)
    }

    @inlinable public func error(_ message: @autoclosure () -> String, _ metadata: @autoclosure () -> AILogMetadata = [:],
                                 file: String = #fileID, function: String = #function, line: UInt = #line) {
        self(.error, message(), metadata(), file: file, function: function, line: line)
    }
}

/// Discards everything (the default).
public struct NoopAILogger: AILogger {
    public init() {}
    public var minimumLevel: AILogLevel { .critical }
    public func log(level: AILogLevel, message: String, metadata: AILogMetadata, source: String,
                    file: String, function: String, line: UInt) {}
}

/// Writes `LEVEL [source] message key=value` lines to stderr; handy for scripts and debugging.
public struct PrintAILogger: AILogger {
    public let minimumLevel: AILogLevel

    public init(minimumLevel: AILogLevel = .info) {
        self.minimumLevel = minimumLevel
    }

    public func log(level: AILogLevel, message: String, metadata: AILogMetadata, source: String,
                    file: String, function: String, line: UInt) {
        let meta = metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let text = "\(String(describing: level).uppercased()) [\(source)] \(message)\(meta.isEmpty ? "" : " " + meta)\n"
        FileHandle.standardError.write(Data(text.utf8))
    }
}

/// Keeps every line in memory: for tests and in-app log viewers.
public final class RecordingAILogger: AILogger, @unchecked Sendable {
    public struct Entry: Sendable, Equatable {
        public let level: AILogLevel
        public let message: String
        public let metadata: AILogMetadata
        public let source: String
    }

    private let lock = NSLock()
    private var storage: [Entry] = []
    public let minimumLevel: AILogLevel

    public init(minimumLevel: AILogLevel = .trace) {
        self.minimumLevel = minimumLevel
    }

    public var entries: [Entry] { lock.withLock { storage } }

    public func log(level: AILogLevel, message: String, metadata: AILogMetadata, source: String,
                    file: String, function: String, line: UInt) {
        lock.withLock { storage.append(Entry(level: level, message: message, metadata: metadata, source: source)) }
    }
}
