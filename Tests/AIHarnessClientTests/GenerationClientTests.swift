import AIHarness
import AIHarnessWire
import Foundation
import Testing
@testable import AIHarnessClient

struct Echo: Codable, Equatable, Sendable { var text: String }

@Suite
struct GenerationClientTests {
    let base = URL(string: "https://server.example/")!

    func frames(_ list: [GenerationFrame<Echo, JSONValue>]) throws -> [Data] {
        try list.map { try $0.encoded() }
    }

    @Test
    func streamsFramesSplitAcrossChunks() async throws {
        let encoded = try frames([
            .stage(GenerationStage(.wait, elapsedMs: 1)),
            .partial(["text": "he"]),
            .result(GeneratedDTO(output: Echo(text: "hello"), provider: "p", model: "m", usage: .init()))
        ]).reduce(Data(), +)
        // cut the body in odd places: frames must be reassembled across chunks
        let chunks = stride(from: 0, to: encoded.count, by: 7).map { encoded[$0 ..< min($0 + 7, encoded.count)] }.map { Data($0) }
        let fake = FakeHTTPTransport(routes: ["/api/draft": .init(chunks: chunks)])
        let client = GenerationClient(baseURL: base, transport: fake, headers: ["Authorization": "Bearer t"])

        var received: [GenerationFrame<Echo, JSONValue>] = []
        for try await frame in client.stream("api/draft", body: ["idea": "x"], output: Echo.self, partial: JSONValue.self) {
            received.append(frame)
        }
        #expect(received.count == 3)
        guard case let .result(dto) = received.last else { Issue.record("no result"); return }
        #expect(dto.output == Echo(text: "hello"))
        let request = try #require(fake.requests.first)
        #expect(request.method == "POST")
        #expect(request.headers["Accept"] == "text/event-stream")
        #expect(request.headers["Authorization"] == "Bearer t")
    }

    @Test
    func errorsBecomeErrorDTOs() async throws {
        let fake = FakeHTTPTransport(routes: [
            "/api/limited": .init(status: 429, headers: ["Retry-After": "7"], body: "slow down"),
            "/api/cut": .init(body: String(decoding: try frames([.stage(GenerationStage(.wait, elapsedMs: 1))])[0], as: UTF8.self))
        ])
        let client = GenerationClient(baseURL: base, transport: fake)
        do {
            for try await _ in client.stream("api/limited", body: ["x": 1], output: Echo.self, partial: JSONValue.self) {}
            Issue.record("expected 429")
        } catch let error as ErrorDTO {
            #expect(error.code == "HTTP_429")
            #expect(error.retryable)
            #expect(error.retryAfter == 7)
        }
        do {
            for try await _ in client.stream("api/cut", body: ["x": 1], output: Echo.self, partial: JSONValue.self) {}
            Issue.record("expected incomplete stream")
        } catch let error as ErrorDTO {
            #expect(error.code == "INCOMPLETE_STREAM")
        }
        fake.failure = URLError(.cannotConnectToHost)
        await #expect(throws: ErrorDTO.self) { let _: [String] = try await client.get("api/list") }
    }
}
