import AIHarness
import Foundation
import Logging

/// Where log lines go. Combine as many as you like.
public enum LogDestination: Sendable {
    /// stdout, swift-log's `StreamLogHandler`.
    case console
    /// A rotating file.
    case file(LogFileWriter, format: LogFormat = .text)
    /// Apple unified logging (ignored where `os` is unavailable).
    case osLog(subsystem: String)
    /// An in-memory buffer (in-app viewer, bug reports).
    case memory(LogBuffer)
    /// Anything else: Vapor's `ConsoleLogger`, a remote shipper, a test spy…
    case custom(@Sendable (_ label: String, _ level: Logger.Level) -> any LogHandler)
}

public enum LoggingSetup {
    /// One handler fanning out to every destination, each at `level`.
    public static func handler(label: String, destinations: [LogDestination], level: Logger.Level) -> any LogHandler {
        let handlers: [any LogHandler] = destinations.compactMap { destination in
            switch destination {
            case .console:
                var handler = StreamLogHandler.standardOutput(label: label)
                handler.logLevel = level
                return handler
            case let .file(writer, format):
                return FileLogHandler(label: label, writer: writer, format: format, level: level)
            case let .osLog(subsystem):
#if canImport(os)
                return OSLogHandler(subsystem: subsystem, label: label, level: level)
#else
                _ = subsystem
                return nil
#endif
            case let .memory(buffer):
                return MemoryLogHandler(label: label, buffer: buffer, level: level)
            case let .custom(make):
                var handler = make(label, level)
                handler.logLevel = level
                return handler
            }
        }
        var multiplex = MultiplexLogHandler(handlers)
        multiplex.logLevel = level
        return multiplex
    }

    /// Installs the destinations process-wide (swift-log allows this once per process).
    public static func bootstrap(_ destinations: [LogDestination], level: Logger.Level = .info) {
        LoggingSystem.bootstrap { label in handler(label: label, destinations: destinations, level: level) }
    }

    /// The `AILogger` to hand to `StructuredGenerator`, `AIProviderRegistry.standard`, `GenerationClient`.
    public static func aiLogger(label: String = "ai", level: Logger.Level? = nil) -> SwiftLogAILogger {
        var logger = Logger(label: label)
        if let level { logger.logLevel = level }
        return SwiftLogAILogger(logger)
    }

    /// `LOG_LEVEL=debug` → `.debug`; unknown or missing → `fallback`.
    public static func level(from environment: [String: String] = ProcessInfo.processInfo.environment,
                             key: String = "LOG_LEVEL", fallback: Logger.Level = .info) -> Logger.Level {
        environment[key].flatMap { Logger.Level(rawValue: $0.lowercased()) } ?? fallback
    }
}
