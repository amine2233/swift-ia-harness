import Foundation
import HarnessLogging
import Logging
import Vapor

@main
enum Entrypoint {
    static func main() async throws {
        var env = try Environment.detect()
        // Vapor's coloured console + a rotating file, at the level from `--log` / `LOG_LEVEL`.
        let file = ServerLogging.fileDestination(environment: ProcessInfo.processInfo.environment)
        try LoggingSystem.bootstrap(from: &env) { level in
            let console = Terminal()
            let destinations: [LogDestination] = [
                .custom { label, level in ConsoleLogger(label: label, console: console, level: level) }
            ] + (file.destination.map { [$0] } ?? [])
            return { label in LoggingSetup.handler(label: label, destinations: destinations, level: level) }
        }
        let app = try await Application.make(env)
        if let problem = file.problem { app.logger.warning("file logging disabled: \(problem)") }
        do {
            try configure(app)
            try await app.execute()
        } catch {
            app.logger.report(error: error)
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}

enum ServerLogging {
    /// `LOG_FILE` (default `logs/ticket-server.log`, empty = off), `LOG_FORMAT=json` for JSON lines,
    /// `LOG_MAX_BYTES` / `LOG_MAX_FILES` for rotation. A file that cannot be opened never stops
    /// the server: logging falls back to the console and the reason is reported.
    static func fileDestination(environment env: [String: String]) -> (destination: LogDestination?, problem: String?) {
        let path = env["LOG_FILE"] ?? "logs/ticket-server.log"
        guard !path.isEmpty else { return (nil, nil) }

        do {
            let writer = try LogFileWriter(
                url: URL(fileURLWithPath: path),
                maxBytes: env["LOG_MAX_BYTES"].flatMap(Int.init) ?? 5 * 1_024 * 1_024,
                maxFiles: env["LOG_MAX_FILES"].flatMap(Int.init) ?? 3
            )
            return (.file(writer, format: env["LOG_FORMAT"] == "json" ? .jsonLines : .text), nil)
        } catch {
            return (nil, "\(path): \(error.localizedDescription)")
        }
    }
}
