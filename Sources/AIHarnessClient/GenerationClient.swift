import AIHarness
import AIHarnessWire
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Calls a server that streams `GenerationFrame`s over SSE (see the Vapor example)
/// and hands back typed frames. Shared by iOS/macOS apps and CLIs.
public struct GenerationClient: Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let headers: [String: String]

    public init(baseURL: URL, session: URLSession = .shared, headers: [String: String] = [:]) {
        self.baseURL = baseURL
        self.session = session
        self.headers = headers
    }

    /// POSTs `body` as JSON to `path` with `Accept: text/event-stream` and streams the frames.
    /// An `error` frame (or a non-2xx answer) ends the stream with an `ErrorDTO`.
    public func stream<Output: Codable & Sendable, Partial: Codable & Sendable & Equatable>(
        _ path: String,
        body: some Encodable & Sendable,
        output: Output.Type = Output.self,
        partial: Partial.Type = Partial.self
    ) -> AsyncThrowingStream<GenerationFrame<Output, Partial>, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(path, body: body, accept: "text/event-stream")
                    var parser = SSE.Parser()
                    func handle(_ message: SSE.Message) throws {
                        guard let frame = try GenerationFrame<Output, Partial>.decode(message) else { return }
                        if case let .error(error) = frame { throw error }
                        continuation.yield(frame)
                    }
#if canImport(FoundationNetworking)
                    // swift-corelibs-foundation has no streaming `bytes(for:)`: read the whole body.
                    let (data, response) = try await session.data(for: request)
                    try Self.check(response, body: data)
                    for message in SSE.Parser.messages(in: String(decoding: data, as: UTF8.self)) {
                        try handle(message)
                    }
#else
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        try Self.check(response, body: body)
                    }
                    // not `bytes.lines`: it drops the blank lines that end SSE messages
                    var line = Data()
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            if let message = parser.feed(line: String(decoding: line, as: UTF8.self)) {
                                try handle(message)
                            }
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(byte)
                        }
                    }
                    if !line.isEmpty, let message = parser.feed(line: String(decoding: line, as: UTF8.self)) {
                        try handle(message)
                    }
#endif
                    if let message = parser.finish() { try handle(message) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The non-streaming form (`Accept: application/json`).
    public func generate<Output: Codable & Sendable>(
        _ path: String,
        body: some Encodable & Sendable,
        output: Output.Type = Output.self
    ) async throws -> GeneratedDTO<Output> {
        let request = try makeRequest(path, body: body, accept: "application/json")
        let (data, response) = try await session.data(for: request)
        try Self.check(response, body: data)
        return try JSONDecoder().decode(GeneratedDTO<Output>.self, from: data)
    }

    /// GET returning JSON.
    public func get<Value: Decodable>(_ path: String, as type: Value.Type = Value.self) async throws -> Value {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        try Self.check(response, body: data)
        return try JSONDecoder().decode(Value.self, from: data)
    }

    private func makeRequest(_ path: String, body: some Encodable, accept: String) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private static func check(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) else { return }

        if let error = try? JSONDecoder().decode(ErrorDTO.self, from: body) { throw error }
        throw ErrorDTO(code: "HTTP_\(http.statusCode)", message: String(decoding: body.prefix(300), as: UTF8.self))
    }
}
