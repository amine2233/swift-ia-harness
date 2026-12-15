import AIHarness
import Logging

/// `AILogger` implemented with swift-log: every harness part logs through one
/// `Logging.Logger`, the part's name travelling as swift-log's `source`.
public struct SwiftLogAILogger: AILogger {
    public let logger: Logger

    public init(_ logger: Logger) {
        self.logger = logger
    }

    public init(label: String = "ai") {
        self.init(Logger(label: label))
    }

    public var minimumLevel: AILogLevel { AILogLevel(logger.logLevel) }

    public func log(
        level: AILogLevel,
        message: String,
        metadata: AILogMetadata,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        logger.log(
            level: Logger.Level(level),
            "\(message)",
            metadata: metadata.mapValues { .string($0) },
            source: source,
            file: file,
            function: function,
            line: line
        )
    }
}

extension Logger.Level {
    public init(_ level: AILogLevel) {
        self = switch level {
        case .trace: .trace
        case .debug: .debug
        case .info: .info
        case .notice: .notice
        case .warning: .warning
        case .error: .error
        case .critical: .critical
        }
    }
}

extension AILogLevel {
    public init(_ level: Logger.Level) {
        self = switch level {
        case .trace: .trace
        case .debug: .debug
        case .info: .info
        case .notice: .notice
        case .warning: .warning
        case .error: .error
        case .critical: .critical
        }
    }
}
