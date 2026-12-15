#if canImport(os)
import Logging
import os

/// swift-log handler forwarding to Apple's unified logging (Console.app, `log stream`,
/// Xcode's console, sysdiagnose). Category = the swift-log label.
///
/// The harness never logs secrets or prompt content, so messages are marked public;
/// mark them `.private` if your own code logs personal data through the same logger.
public struct OSLogHandler: LogHandler {
    public var logLevel: Logging.Logger.Level
    public var metadata: Logging.Logger.Metadata = [:]
    public var metadataProvider: Logging.Logger.MetadataProvider?
    private let logger: os.Logger

    public init(subsystem: String, label: String, level: Logging.Logger.Level = .info) {
        self.logger = os.Logger(subsystem: subsystem, category: label)
        self.logLevel = level
    }

    public subscript(metadataKey key: String) -> Logging.Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        let merged = metadata.merging(metadataProvider?.get() ?? [:]) { $1 }.merging(event.metadata ?? [:]) { $1 }
        let meta = merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let text = "[\(event.source)] \(event.message)\(meta.isEmpty ? "" : " " + meta)"
        let type: OSLogType = switch event.level {
        case .trace, .debug: .debug
        case .info, .notice: .info
        case .warning, .error: .error
        case .critical: .fault
        }
        logger.log(level: type, "\(text, privacy: .public)")
    }
}
#endif
