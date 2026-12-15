import Foundation
import Logging

/// The last `capacity` lines, for an in-app log viewer or a bug report.
public final class LogBuffer: @unchecked Sendable {
    public struct Entry: Sendable, Identifiable, Equatable {
        public let id: Int
        public let date: Date
        public let level: Logger.Level
        public let label: String
        public let source: String
        public let message: String
        public let metadata: [String: String]
    }

    public let capacity: Int
    private let lock = NSLock()
    private var storage: [Entry] = []
    private var nextId = 0

    public init(capacity: Int = 500) {
        self.capacity = max(1, capacity)
    }

    public var entries: [Entry] { lock.withLock { storage } }

    /// Increases on every append: cheap change detection for a UI.
    public var version: Int { lock.withLock { nextId } }

    public func append(level: Logger.Level, label: String, source: String, message: String, metadata: [String: String]) {
        lock.withLock {
            storage.append(Entry(
                id: nextId, date: Date(), level: level, label: label, source: source, message: message, metadata: metadata
            ))
            nextId += 1
            if storage.count > capacity { storage.removeFirst(storage.count - capacity) }
        }
    }

    public func clear() {
        lock.withLock { storage.removeAll() }
    }

    /// All entries as text, oldest first (to share or attach).
    public func export() -> String {
        entries.map { entry in
            let meta = entry.metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            return "\(entry.date.formatted(.iso8601)) \(entry.level.rawValue.uppercased()) [\(entry.source)] \(entry.message) \(meta)"
        }.joined(separator: "\n")
    }
}

/// swift-log handler appending to a `LogBuffer`.
public struct MemoryLogHandler: LogHandler {
    public var logLevel: Logger.Level
    public var metadata: Logger.Metadata = [:]
    public var metadataProvider: Logger.MetadataProvider?
    public let label: String
    private let buffer: LogBuffer

    public init(label: String, buffer: LogBuffer, level: Logger.Level = .debug) {
        self.label = label
        self.buffer = buffer
        self.logLevel = level
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        let merged = metadata.merging(metadataProvider?.get() ?? [:]) { $1 }.merging(event.metadata ?? [:]) { $1 }
        buffer.append(
            level: event.level, label: label, source: event.source, message: "\(event.message)",
            metadata: merged.mapValues { "\($0)" }
        )
    }
}
