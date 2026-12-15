import AIHarness
import Foundation
import Logging
import Testing
@testable import HarnessLogging

@Suite
struct HarnessLoggingTests {
    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("harness-logging-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test
    func aiLoggerGoesThroughSwiftLogToEveryDestination() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try LogFileWriter(url: dir.appendingPathComponent("app.log"))
        let buffer = LogBuffer()
        let handler = LoggingSetup.handler(
            label: "ai", destinations: [.file(writer), .memory(buffer)], level: .debug
        )
        let ai = SwiftLogAILogger(Logger(label: "ai", factory: { _ in handler }))
        #expect(ai.minimumLevel == .debug)

        ai.scoped(AILogSource.generator).info("generation finished", ["provider": "claude", "cost_usd": "0.001"])
        ai.scoped(AILogSource.client).trace("dropped: below debug")
        writer.flush()

        let entry = try #require(buffer.entries.first)
        #expect(buffer.entries.count == 1)
        #expect(entry.source == AILogSource.generator)
        #expect(entry.metadata == ["provider": "claude", "cost_usd": "0.001"])
        let text = try String(contentsOf: writer.url, encoding: .utf8)
        #expect(text.contains("INFO ai [AIHarness.Generator] generation finished cost_usd=0.001 provider=claude"))
        #expect(!text.contains("dropped"))
    }

    @Test
    func fileRotatesAndKeepsMaxFiles() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try LogFileWriter(url: dir.appendingPathComponent("app.log"), maxBytes: 100, maxFiles: 2)
        for index in 0 ..< 20 { writer.write("line \(index) " + String(repeating: "x", count: 30)) }
        writer.flush()
        #expect(writer.files.map(\.lastPathComponent) == ["app.log", "app.log.1", "app.log.2"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("app.log.3").path))
        let current = try String(contentsOf: writer.url, encoding: .utf8)
        #expect(current.contains("line 19"))
        writer.clear()
        #expect(writer.files == [writer.url])
    }

    @Test
    func jsonLinesAreParseable() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try LogFileWriter(url: dir.appendingPathComponent("app.jsonl"))
        var logger = Logger(label: "server") { label in FileLogHandler(label: label, writer: writer, format: .jsonLines) }
        logger[metadataKey: "request_id"] = "r1"
        logger.warning("slow", metadata: ["ms": "1200"], source: "Test")
        writer.flush()
        let line = try String(contentsOf: writer.url, encoding: .utf8).split(separator: "\n").first.map(String.init) ?? ""
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["level"] as? String == "warning")
        #expect(object["source"] as? String == "Test")
        #expect((object["metadata"] as? [String: String]) == ["ms": "1200", "request_id": "r1"])
    }

    @Test
    func bufferKeepsTheLastEntriesAndLevelParsing() {
        let buffer = LogBuffer(capacity: 3)
        for index in 0 ..< 5 { buffer.append(level: .info, label: "l", source: "s", message: "m\(index)", metadata: [:]) }
        #expect(buffer.entries.map(\.message) == ["m2", "m3", "m4"])
        #expect(buffer.version == 5)
        #expect(buffer.export().contains("INFO [s] m4"))
        #expect(LoggingSetup.level(from: ["LOG_LEVEL": "DEBUG"]) == .debug)
        #expect(LoggingSetup.level(from: ["LOG_LEVEL": "nope"]) == .info)
    }

    @Test
    func textLinesStayOnOneLine() {
        var event = LogEvent(level: .error, message: "HTTP 404:\n{\"error\": 1}", metadata: ["body": "a\nb"],
                             source: "S", file: "", function: "", line: 0)
        event.error = nil
        let line = LogFormat.text.render(event, label: "ai", handlerMetadata: [:], date: Date(timeIntervalSince1970: 0))
        #expect(!line.contains("\n"))
        #expect(line.hasPrefix("1970-01-01T00:00:00.000Z ERROR ai [S] HTTP 404:\\n{"))
        #expect(line.hasSuffix("body=a\\nb"))
    }
}
