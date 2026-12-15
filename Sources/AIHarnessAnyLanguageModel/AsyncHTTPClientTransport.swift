#if AsyncHTTPClient
import AIHarness
import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

/// `AIHTTPTransport` over AsyncHTTPClient (trait `AsyncHTTPClient`): real streaming on Linux too.
public struct AsyncHTTPClientHTTPTransport: AIHTTPTransport {
    public let client: HTTPClient
    /// Max body kept by `send`.
    public let maxBodyBytes: Int

    public init(client: HTTPClient, maxBodyBytes: Int = 16 * 1_024 * 1_024) {
        self.client = client
        self.maxBodyBytes = maxBodyBytes
    }

    private func execute(_ request: AIHTTPRequest) async throws -> HTTPClientResponse {
        var http = HTTPClientRequest(url: request.url.absoluteString)
        http.method = HTTPMethod(rawValue: request.method)
        for (name, value) in request.headers { http.headers.add(name: name, value: value) }
        if let body = request.body { http.body = .bytes(ByteBuffer(bytes: body)) }
        let (seconds, attoseconds) = request.timeout.components
        let millis = seconds * 1_000 + attoseconds / 1_000_000_000_000_000
        return try await client.execute(http, timeout: .milliseconds(millis))
    }

    private static func head(_ response: HTTPClientResponse) -> AIHTTPResponseHead {
        AIHTTPResponseHead(
            status: Int(response.status.code),
            headers: Dictionary(response.headers.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        )
    }

    public func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
        let response = try await execute(request)
        let body = try await response.body.collect(upTo: maxBodyBytes)
        return AIHTTPResponse(head: Self.head(response), body: Data(body.readableBytesView))
    }

    public func stream(_ request: AIHTTPRequest) async throws -> (AIHTTPResponseHead, AsyncThrowingStream<Data, any Error>) {
        let response = try await execute(request)
        let body = AsyncThrowingStream<Data, any Error> { continuation in
            let task = Task {
                do {
                    for try await buffer in response.body { continuation.yield(Data(buffer.readableBytesView)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (Self.head(response), body)
    }
}
#endif
