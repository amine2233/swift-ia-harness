import AIHarness
import Foundation
import HarnessLogging
import Logging

/// The app's logging: Apple unified logging (Console.app / Xcode), a rotating file in
/// `Library/Logs` (shareable from Settings › Logs) and an in-memory buffer shown in the app.
/// Every harness part logs through `ai`, an `AILogger` backed by swift-log.
public final class AppLogging: @unchecked Sendable {
    public static let shared = AppLogging()

    public let buffer = LogBuffer(capacity: 1_000)
    /// nil when the log file could not be opened (`fileProblem` says why); logging continues elsewhere.
    public let file: LogFileWriter?
    public let fileProblem: String?
    public let ai: any AILogger
    private let lock = NSLock()
    private var bootstrapped = false

    private init() {
        do {
            let directory = try FileManager.default.url(
                for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("Logs/TicketDrafter", isDirectory: true)
            self.file = try LogFileWriter(url: directory.appendingPathComponent("app.log"), maxBytes: 1_024 * 1_024, maxFiles: 2)
            self.fileProblem = nil
        } catch {
            self.file = nil
            self.fileProblem = error.localizedDescription
        }
        self.ai = SwiftLogAILogger(label: "ai")
    }

    /// Call once at launch (swift-log can only be bootstrapped once per process).
    public func bootstrap(level: Logger.Level = .debug) {
        let first = lock.withLock {
            defer { bootstrapped = true }
            return !bootstrapped
        }
        guard first else { return }

        var destinations: [LogDestination] = [
            .osLog(subsystem: Bundle.main.bundleIdentifier ?? "TicketDrafter"),
            .memory(buffer)
        ]
        if let file { destinations.append(.file(file)) }
        LoggingSetup.bootstrap(destinations, level: level)
        if let fileProblem { Logger(label: "app").warning("file logging disabled: \(fileProblem)") }
    }
}

