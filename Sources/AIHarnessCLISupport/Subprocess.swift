#if os(macOS) || os(Linux)
import AIHarness
import Foundation
import Synchronization

/// Runs a command and yields its stdout line by line; the stream fails on a
/// non-zero exit (with stderr), on a timeout, or when the consumer cancels.
package enum Subprocess {
    private final class Handle: @unchecked Sendable {
        let process = Process()
        let timedOut = Mutex(false)
    }

    package static func lines(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval,
        workingDirectory: URL? = nil,
        classify: @escaping @Sendable (_ status: Int32, _ stderr: String, _ executable: String) -> AIProviderError
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let handle = Handle()
            let process = handle.process
            if executable.contains("/") {
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [executable] + arguments
            }
            if let workingDirectory { process.currentDirectoryURL = workingDirectory }
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: AIProviderError.notConfigured(
                    "cannot start '\(executable)': \(error.localizedDescription) — install Claude Code or set the provider's `executable` option"
                ))
                return
            }
            let errors = Task.detached { stderr.fileHandleForReading.readDataToEndOfFile() }
            let watchdog = Task.detached {
                try await Task.sleep(for: .seconds(timeout))
                handle.timedOut.withLock { $0 = true }
                handle.process.terminate()
            }
            Task.detached {
                let reader = stdout.fileHandleForReading
                var buffer = Data()
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        continuation.yield(String(
                            decoding: buffer[buffer.startIndex ..< newline],
                            as: UTF8.self
                        ))
                        buffer.removeSubrange(buffer.startIndex ... newline)
                    }
                }
                if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                handle.process.waitUntilExit()
                watchdog.cancel()
                if handle.timedOut.withLock({ $0 }) {
                    continuation.finish(throwing: AIProviderError.timeout("'\(executable)' timed out after \(Int(timeout))s"))
                } else if handle.process.terminationStatus != 0 {
                    let message = await String(decoding: errors.value.prefix(500), as: UTF8.self)
                    continuation.finish(throwing: classify(handle.process.terminationStatus, message, executable))
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                watchdog.cancel()
                if handle.process.isRunning { handle.process.terminate() }
            }
        }
    }
}

/// Shared prompt layout for CLI agents that have no system-prompt flag.
package enum CLIPrompt {
    package static func combined(_ request: CompletionRequest) -> String {
        """
        \(request.system)

        Do not run commands or read files: answer directly with the JSON object.

        \(request.prompt)
        """
    }
}
#endif
