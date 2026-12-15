import Foundation
import Logging

/// Appends lines to a file, rotating it at `maxBytes` (`app.log` → `app.log.1` … `app.log.<maxFiles>`).
/// One writer is shared by every handler writing to that file; writes are serialised.
public final class LogFileWriter: @unchecked Sendable {
    public let url: URL
    public let maxBytes: Int
    public let maxFiles: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size = 0

    public init(url: URL, maxBytes: Int = 5 * 1_024 * 1_024, maxFiles: Int = 3) throws {
        self.url = url
        self.maxBytes = maxBytes
        self.maxFiles = max(0, maxFiles)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try open()
    }

    deinit {
        try? handle?.close()
    }

    public func write(_ line: String) {
        let data = Data((line + "\n").utf8)
        lock.withLock {
            if size + data.count > maxBytes, size > 0 { rotate() }
            guard let handle else { return }

            do {
                try handle.write(contentsOf: data)
                size += data.count
            } catch {
                FileHandle.standardError.write(Data("log file write failed: \(error)\n".utf8))
            }
        }
    }

    /// Every file of the set, newest first (for "share logs").
    public var files: [URL] {
        [url] + (0 ..< maxFiles).map { url.appendingPathExtension(String($0 + 1)) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func flush() {
        lock.withLock { try? handle?.synchronize() }
    }

    /// Empties the current file and drops the rotated ones.
    public func clear() {
        lock.withLock {
            try? handle?.close()
            for file in files { try? FileManager.default.removeItem(at: file) }
            try? open()
        }
    }

    private func open() throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: url)
        size = Int(try handle.seekToEnd())
        self.handle = handle
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        if maxFiles > 0 {
            try? manager.removeItem(at: url.appendingPathExtension(String(maxFiles)))
            for index in stride(from: maxFiles - 1, through: 1, by: -1) {
                let from = url.appendingPathExtension(String(index))
                if manager.fileExists(atPath: from.path) {
                    try? manager.moveItem(at: from, to: url.appendingPathExtension(String(index + 1)))
                }
            }
            try? manager.moveItem(at: url, to: url.appendingPathExtension("1"))
        } else {
            try? manager.removeItem(at: url)
        }
        try? open()
    }
}

/// swift-log handler writing to a `LogFileWriter`.
public struct FileLogHandler: LogHandler {
    public var logLevel: Logger.Level
    public var metadata: Logger.Metadata = [:]
    public var metadataProvider: Logger.MetadataProvider?
    public let label: String
    private let writer: LogFileWriter
    private let format: LogFormat

    public init(label: String, writer: LogFileWriter, format: LogFormat = .text, level: Logger.Level = .info) {
        self.label = label
        self.writer = writer
        self.format = format
        self.logLevel = level
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        let provided = metadataProvider?.get() ?? [:]
        writer.write(format.render(event, label: label, handlerMetadata: metadata.merging(provided) { $1 }))
    }
}
