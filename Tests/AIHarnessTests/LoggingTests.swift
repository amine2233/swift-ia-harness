import Foundation
import Testing
@testable import AIHarness

@Suite
struct LoggingTests {
    func generator(_ provider: FakeProvider, logger: any AILogger) throws -> StructuredGenerator {
        let config = try AIConfig(providers: [AIProviderConfig(id: "main", kind: .fake, name: "Main", model: "m1")])
        var registry = AIProviderRegistry()
        registry.register(.fake) { _ in provider }
        return StructuredGenerator(config: StaticAIConfigSource(config), registry: registry, logger: logger)
    }

    @Test
    func generatorLogsStartAndFinishWithoutContent() async throws {
        let logger = RecordingAILogger()
        let provider = FakeProvider(responses: [#"{"label":"positive","confidence":0.9}"#])
        _ = try await generator(provider, logger: logger).generate(SentimentTask(sentence: "secret sentence"))

        let messages = logger.entries.map(\.message)
        #expect(messages.contains("generation started"))
        #expect(messages.contains("generation finished"))
        #expect(logger.entries.allSatisfy { $0.source == AILogSource.generator })
        let finished = try #require(logger.entries.first { $0.message == "generation finished" })
        #expect(finished.metadata["provider"] == "main")
        #expect(finished.metadata["task"] == "sentiment")
        #expect(finished.metadata["cost_usd"] == "0.000000")
        // never the prompt or the answer
        #expect(!logger.entries.contains { entry in
            entry.message.contains("secret") || entry.metadata.values.contains { $0.contains("secret") || $0.contains("positive") }
        })
    }

    @Test
    func failuresAreLoggedAsErrorsAndLevelsAreFiltered() async throws {
        let logger = RecordingAILogger(minimumLevel: .warning)
        let provider = FakeProvider(failure: .unavailable("down"))
        await #expect(throws: GenerationError.self) {
            _ = try await generator(provider, logger: logger).generate(SentimentTask(sentence: "x"))
        }
        // one retry (warning), then the failure (error); nothing below .warning
        #expect(logger.entries.map(\.level) == [.warning, .error])
        #expect(logger.entries.last?.metadata["code"] == "AI_PROVIDER")
    }

    @Test
    func scopedLoggerSkipsMessagesBelowTheMinimum() {
        let logger = RecordingAILogger(minimumLevel: .info)
        let log = logger.scoped("Test")
        var built = false
        log.debug({ built = true; return "expensive" }())
        log.info("kept", ["k": "v"])
        #expect(!built)
        #expect(logger.entries == [.init(level: .info, message: "kept", metadata: ["k": "v"], source: "Test")])
    }
}
