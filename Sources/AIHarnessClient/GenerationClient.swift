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
    private let log: ScopedAILogger

    /// Header values are never logged (they may carry a bearer token).
    public init(
        baseURL: URL,
        session: URLSession = .shared,
        headers: [String: String] = [:],
        logger: any AILogger = NoopAILogger()
    ) {
        self.baseURL = baseURL
        self.session = session
        self.headers = headers
        self.log = logger.scoped(AILogSource.client)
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
                let meta: AILogMetadata = ["path": path, "host": baseURL.host ?? ""]
                let started = Date()
                var frames = 0
                var gotResult = false
                do {
                    let request = try makeRequest(path, body: body, accept: "text/event-stream")
                    log.debug("stream request", meta)
                    var parser = SSE.Parser()
                    func handle(_ message: SSE.Message) throws {
                        let decoded: GenerationFrame<Output, Partial>?
                        do {
                            decoded = try GenerationFrame<Output, Partial>.decode(message)
                        } catch {
                            log.error("undecodable frame", meta.merging(["event": message.event, "error": String(describing: error)]) { $1 })
                            throw ErrorDTO(
                                code: "PROTOCOL_ERROR",
                                message: "the server sent an unreadable '\(message.event)' event",
                                suggestion: "Client and server versions may not match."
                            )
                        }
                        guard let frame = decoded else {
                            log.debug("unknown SSE event ignored", meta.merging(["event": message.event]) { $1 })
                            return
                        }
                        if case let .error(error) = frame {
                            log.warning("server sent an error frame", meta.merging(["code": error.code, "error": error.message]) { $1 })
                            throw error
                        }
                        frames += 1
                        if case .result = frame { gotResult = true }
                        continuation.yield(frame)
                    }
#if canImport(FoundationNetworking)
                    // swift-corelibs-foundation has no streaming `bytes(for:)`: read the whole body.
                    let (data, response) = try await session.data(for: request)
                    try check(response, body: data)
                    for message in SSE.Parser.messages(in: String(decoding: data, as: UTF8.self)) {
                        try handle(message)
                    }
#else
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        try check(response, body: body)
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
                    guard gotResult else {
                        log.error("stream ended without a result", meta.merging(["frames": String(frames)]) { $1 })
                        throw ErrorDTO(
                            code: "INCOMPLETE_STREAM",
                            message: "the connection closed before the result arrived",
                            retryable: true,
                            suggestion: "Try again; check the server logs if it keeps happening."
                        )
                    }
                    log.info("stream finished", meta.merging([
                        "frames": String(frames), "duration_ms": String(Int(Date().timeIntervalSince(started) * 1_000))
                    ]) { $1 })
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    let failure = Self.clientError(error)
                    if !(error is ErrorDTO) {
                        log.error("stream failed", meta.merging(["code": failure.code, "error": failure.message]) { $1 })
                    }
                    continuation.finish(throwing: failure)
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
        do {
            let request = try makeRequest(path, body: body, accept: "application/json")
            let (data, response) = try await session.data(for: request)
            try check(response, body: data)
            return try JSONDecoder().decode(GeneratedDTO<Output>.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.clientError(error)
        }
    }

    /// GET returning JSON.
    public func get<Value: Decodable>(_ path: String, as type: Value.Type = Value.self) async throws -> Value {
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent(path))
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await session.data(for: request)
            try check(response, body: data)
            return try JSONDecoder().decode(Value.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.clientError(error)
        }
    }

    /// Any failure → `ErrorDTO` with a client-side code (network, TLS, protocol…).
    static func clientError(_ error: any Error) -> ErrorDTO {
        if let error = error as? ErrorDTO { return error }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .internationalRoamingOff, .dataNotAllowed:
                return ErrorDTO(code: "NETWORK_OFFLINE", message: error.localizedDescription, retryable: true,
                                suggestion: "Check the network connection.")
            case .timedOut:
                return ErrorDTO(code: "NETWORK_TIMEOUT", message: error.localizedDescription, retryable: true,
                                suggestion: "The server did not answer in time; try again.")
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .badURL, .unsupportedURL:
                return ErrorDTO(code: "SERVER_UNREACHABLE", message: error.localizedDescription, retryable: true,
                                suggestion: "Check the server URL and that the server is running.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
                 .appTransportSecurityRequiresSecureConnection:
                return ErrorDTO(code: "TLS_ERROR", message: error.localizedDescription,
                                suggestion: "Use https with a valid certificate, or allow local networking for http.")
            default:
                return ErrorDTO(code: "NETWORK_ERROR", message: error.localizedDescription, retryable: true)
            }
        }
        if error is DecodingError || error is EncodingError { return ErrorDTO(error) }
        return ErrorDTO(code: "CLIENT_ERROR", message: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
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

    private func check(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) else { return }

        log.warning("HTTP error", ["url": http.url?.path ?? "", "status": String(http.statusCode)])
        let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)

        if let error = try? JSONDecoder().decode(ErrorDTO.self, from: body), error.code != "UNKNOWN" { throw error }
        let text = String(decoding: body.prefix(300), as: UTF8.self)
        throw ErrorDTO(
            code: "HTTP_\(http.statusCode)",
            message: text.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : text,
            retryable: [408, 429, 502, 503, 504].contains(http.statusCode),
            retryAfter: retryAfter
        )
    }
}
