import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An HTTP request, independent of the client library.
public struct AIHTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// Time to the response head (status and headers); streams may then run longer.
    public var timeout: Duration

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: Duration = .seconds(30)) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

/// The status line and headers of a response.
public struct AIHTTPResponseHead: Sendable, Equatable {
    public var status: Int
    /// Header names lowercased.
    public var headers: [String: String]

    public init(status: Int, headers: [String: String] = [:]) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
    }

    public var isSuccess: Bool { (200 ..< 300).contains(status) }
}

/// A complete response.
public struct AIHTTPResponse: Sendable, Equatable {
    public var head: AIHTTPResponseHead
    public var body: Data

    public init(head: AIHTTPResponseHead, body: Data) {
        self.head = head
        self.body = body
    }

    public var status: Int { head.status }
    public var text: String { String(decoding: body, as: UTF8.self) }
}

/// What the harness needs from an HTTP client: one call, or a streamed body. Implemented with
/// URLSession (``URLSessionHTTPTransport``, everywhere) and AsyncHTTPClient
/// (`AsyncHTTPClientHTTPTransport` in `AIHarnessAnyLanguageModel`, trait `AsyncHTTPClient`).
/// Inject a fake in tests.
public protocol AIHTTPTransport: Sendable {
    func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse
    /// The head, then the body as it arrives. Cancelling the consumer cancels the request.
    func stream(_ request: AIHTTPRequest) async throws -> (AIHTTPResponseHead, AsyncThrowingStream<Data, any Error>)
}

extension AIHTTPTransport {
    /// Default: one `send`, the whole body as a single chunk.
    public func stream(_ request: AIHTTPRequest) async throws -> (AIHTTPResponseHead, AsyncThrowingStream<Data, any Error>) {
        let response = try await send(request)
        return (response.head, AsyncThrowingStream { $0.yield(response.body); $0.finish() })
    }
}

/// URLSession. Streams for real on Apple platforms; on Linux (swift-corelibs-foundation has no
/// `bytes(for:)`) the body arrives in one chunk.
public struct URLSessionHTTPTransport: AIHTTPTransport {
    public let session: URLSession

    public init(session: URLSession = URLSessionHTTPTransport.defaultSession) {
        self.session = session
    }

    /// No waiting for connectivity: a refused connection fails at once.
    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
#if !canImport(FoundationNetworking)
        configuration.waitsForConnectivity = false
#endif
        configuration.timeoutIntervalForResource = 3_600
        return URLSession(configuration: configuration)
    }()

    func urlRequest(_ request: AIHTTPRequest) -> URLRequest {
        let (seconds, attoseconds) = request.timeout.components
        var urlRequest = URLRequest(url: request.url, timeoutInterval: Double(seconds) + Double(attoseconds) / 1e18)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        return urlRequest
    }

    static func head(_ response: URLResponse) -> AIHTTPResponseHead {
        guard let http = response as? HTTPURLResponse else { return AIHTTPResponseHead(status: 0) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String { headers[key] = "\(value)" }
        }
        return AIHTTPResponseHead(status: http.statusCode, headers: headers)
    }

    public func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
        let (data, response) = try await session.data(for: urlRequest(request))
        return AIHTTPResponse(head: Self.head(response), body: data)
    }

#if !canImport(FoundationNetworking)
    public func stream(_ request: AIHTTPRequest) async throws -> (AIHTTPResponseHead, AsyncThrowingStream<Data, any Error>) {
        let (bytes, response) = try await session.bytes(for: urlRequest(request))
        let body = AsyncThrowingStream<Data, any Error> { continuation in
            let task = Task {
                do {
                    var chunk = Data()
                    for try await byte in bytes {
                        chunk.append(byte)
                        // flush on newlines (SSE/JSON lines) or every 4 KB
                        if byte == UInt8(ascii: "\n") || chunk.count >= 4_096 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (Self.head(response), body)
    }
#endif
}
