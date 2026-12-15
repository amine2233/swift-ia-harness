import AIHarness
import Foundation
import Testing
@testable import AIHarnessWire

struct Echo: Codable, Equatable, Sendable { var text: String }

@Suite
struct WireTests {
    typealias Frame = GenerationFrame<Echo, JSONValue>

    @Test
    func framesRoundTripThroughSSE() throws {
        let frames: [Frame] = [
            .stage(GenerationStage(.wait, detail: "x", elapsedMs: 3)),
            .text(TextDTO(delta: "line1\nline2")),
            .partial(["text": "he"]),
            .usage(CompletionUsage(inputTokens: 1, outputTokens: 2, costUSD: 0.5, estimated: true)),
            .result(GeneratedDTO(output: Echo(text: "hello"), provider: "p", model: "m", usage: .init())),
            .error(ErrorDTO(code: "AI_PROVIDER", message: "boom"))
        ]
        var body = Data()
        for frame in frames { body.append(try frame.encoded()) }
        let decoded = try SSE.Parser.messages(in: String(decoding: body, as: UTF8.self)).compactMap(Frame.decode)
        #expect(decoded == frames)
    }

    @Test
    func parserHandlesCommentsCRLFAndMultilineData() throws {
        let text = ": keep-alive\r\nevent: text\r\ndata: a\r\ndata: b\r\n\r\nevent: unknown\ndata: {}\n\ndata: tail"
        let messages = SSE.Parser.messages(in: text)
        #expect(messages == [
            SSE.Message(event: "text", data: "a\nb"),
            SSE.Message(event: "unknown", data: "{}"),
            SSE.Message(event: "message", data: "tail")
        ])
        #expect(try Frame.decode(messages[1]) == nil)
    }

    @Test
    func errorsMapToStableCodes() {
        #expect(ErrorDTO(GenerationError.notConfigured).code == "AI_NOT_CONFIGURED")
        #expect(ErrorDTO(CancellationError()).code == "CANCELLED")
    }
}
