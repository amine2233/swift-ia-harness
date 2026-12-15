import Foundation

/// A scripted `AIHTTPTransport` for tests and previews: answers by URL path, records requests.
public final class FakeHTTPTransport: AIHTTPTransport, @unchecked Sendable {
    public struct Route: Sendable {
        public var status: Int
        public var headers: [String: String]
        /// Body chunks (several = streamed in pieces).
        public var chunks: [Data]

        public init(status: Int = 200, headers: [String: String] = [:], body: String) {
            self.init(status: status, headers: headers, chunks: [Data(body.utf8)])
        }

        public init(status: Int = 200, headers: [String: String] = [:], chunks: [Data]) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
        }
    }

    private let lock = NSLock()
    private var routes: [String: Route]
    private var recorded: [AIHTTPRequest] = []
    /// Thrown for every request when set (e.g. `URLError(.cannotConnectToHost)`).
    public var failure: (any Error & Sendable)?

    public init(routes: [String: Route] = [:]) {
        self.routes = routes
    }

    public var requests: [AIHTTPRequest] { lock.withLock { recorded } }

    public func route(_ path: String, _ route: Route) {
        lock.withLock { routes[path] = route }
    }

    private func answer(_ request: AIHTTPRequest) throws -> Route {
        try lock.withLock {
            recorded.append(request)
            if let failure { throw failure }
            return routes[request.url.path] ?? Route(status: 404, body: #"{"error":{"message":"no route"}}"#)
        }
    }

    public func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
        let route = try answer(request)
        return AIHTTPResponse(head: AIHTTPResponseHead(status: route.status, headers: route.headers),
                              body: route.chunks.reduce(Data(), +))
    }

    public func stream(_ request: AIHTTPRequest) async throws -> (AIHTTPResponseHead, AsyncThrowingStream<Data, any Error>) {
        let route = try answer(request)
        return (AIHTTPResponseHead(status: route.status, headers: route.headers), AsyncThrowingStream { continuation in
            for chunk in route.chunks { continuation.yield(chunk) }
            continuation.finish()
        })
    }
}
