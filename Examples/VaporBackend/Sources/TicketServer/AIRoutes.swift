import AIHarness
import AIHarnessWire
import Foundation
import TicketDraftKit
import Vapor

/// The AI endpoints. Nothing here writes anything: the client reviews the
/// draft and decides what to do with it.
///
/// Errors: every failure is an `ErrorDTO` (`code`, `message`, `retryable`, `retry_after`,
/// `suggestion`). JSON requests get it as the body with a matching status (see
/// `HTTPStatus(errorCode:)`); streamed requests get it as a final `error` frame on a 200,
/// since the status line is already sent.
struct AIRoutes: RouteCollection {
    let generator: StructuredGenerator
    /// SSE comment sent while a stream is quiet (`SSE_KEEPALIVE` seconds in the environment, default 15).
    var keepAlive: Duration = .seconds(15)
    /// Larger bodies are refused with 413 before decoding.
    static let maxBodySize: ByteCount = "64kb"

    func boot(routes: any RoutesBuilder) throws {
        let api = routes.grouped("api")
        api.get("ai", "providers", use: providers)
        api.on(.POST, "tickets", "draft", body: .collect(maxSize: Self.maxBodySize), use: draftTicket)
    }

    struct ProviderDTO: Content {
        let id: String
        let kind: String
        let name: String
        let model: String
        let isDefault: Bool
        /// False when the provider needs a key and none is configured: clients can hide or flag it.
        let ready: Bool

        enum CodingKeys: String, CodingKey {
            case id, kind, name, model, ready
            case isDefault = "default"
        }
    }

    /// `GET /api/ai/providers`: what a client may pick from. Never returns keys.
    func providers(req: Request) async throws -> [ProviderDTO] {
        try await generator.providerInfos().map {
            ProviderDTO(id: $0.id, kind: $0.kind.rawValue, name: $0.name, model: $0.model, isDefault: $0.isDefault, ready: $0.isReady)
        }
    }

    /// `POST /api/tickets/draft` `{"idea": "...", "existing_titles": [...], "provider": "id"?}`.
    func draftTicket(req: Request) async throws -> Response {
        // `.collect(maxSize:)` stops streamed bodies; this also covers bodies collected upstream
        if let size = req.body.data?.readableBytes, size > Self.maxBodySize.value {
            throw Abort(.payloadTooLarge)
        }
        let body: DraftTicketRequest
        do {
            body = try req.content.decode(DraftTicketRequest.self)
        } catch {
            throw Abort(.badRequest, reason: "invalid JSON body: \(Self.describe(error))")
        }
        try body.validate() // 422 before any token is spent
        return try await respond(to: req, task: DraftTicketTask(body), providerId: body.provider)
    }

    /// Generic: any `StructuredTask` with Codable output/partial is served the same way.
    func respond<Task: StructuredTask>(
        to req: Request,
        task: Task,
        providerId: String?
    ) async throws -> Response where Task.Output: Codable, Task.Partial: Codable {
        guard Self.wantsEventStream(req) else {
            // errors go to ApiErrorMiddleware → ErrorDTO + status
            let generated = try await generator.generate(task, providerId: providerId)
            return try await GeneratedDTO(generated).encodeResponse(for: req)
        }

        let events = generator.stream(task, providerId: providerId)
        let logger = req.logger
        let heartbeat = keepAlive
        let response = Response(status: .ok)
        response.headers.contentType = .eventStream
        response.headers.cacheControl = .init(noCache: true)
        response.headers.add(name: "X-Accel-Buffering", value: "no")
        response.body = .init(asyncStream: { writer in
            // One consumer writes; two producers feed it: the generation's frames and a keep-alive
            // comment every `keepAlive` while nothing else is sent. The keep-alive stops proxies and
            // clients from dropping a quiet connection (slow local models, reasoning models) and lets
            // a write fail early when the client left, which cancels the generation.
            let (chunks, sink) = AsyncStream<Data>.makeStream()
            let producer = _Concurrency.Task {
                do {
                    for try await event in events {
                        sink.yield(try GenerationFrame(event).encoded())
                    }
                } catch {
                    let dto = ErrorDTO(error)
                    if dto.code != "CANCELLED" {
                        logger.warning("stream ended with an error", metadata: ["code": "\(dto.code)"])
                    }
                    if let frame = try? GenerationFrame<Task.Output, Task.Partial>.error(dto).encoded() {
                        sink.yield(frame)
                    }
                }
                sink.finish()
            }
            let pinger = _Concurrency.Task {
                while !_Concurrency.Task.isCancelled {
                    try await _Concurrency.Task.sleep(for: heartbeat)
                    sink.yield(Data(": keep-alive\n\n".utf8))
                }
            }
            defer {
                pinger.cancel()
                producer.cancel()
            }
            for await chunk in chunks {
                do {
                    try await writer.write(.buffer(ByteBuffer(data: chunk)))
                } catch {
                    // the client went away: cancelling the producer drops `events`, which cancels the generation.
                    // The writer must still be closed (Vapor asserts if it is dropped without .end/.error).
                    logger.notice("client disconnected during a stream", metadata: ["error": "\(error)"])
                    try? await writer.write(.error(error))
                    return
                }
            }
            try? await writer.write(.end)
        })
        return response
    }

    /// Only an explicit `text/event-stream` (Vapor's media-type equality treats `*/*` as a match).
    static func wantsEventStream(_ req: Request) -> Bool {
        req.headers[.accept].contains { header in
            header.lowercased().split(separator: ",").contains {
                $0.trimmingCharacters(in: .whitespaces).hasPrefix("text/event-stream")
            }
        }
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? DecodingError {
            switch error {
            case let .keyNotFound(key, _): return "missing '\(key.stringValue)'"
            case let .typeMismatch(_, context), let .valueNotFound(_, context):
                return "wrong type at '\(context.codingPath.map(\.stringValue).joined(separator: "."))'"
            case let .dataCorrupted(context): return context.debugDescription
            @unknown default: break
            }
        }
        return (error as? any AbortError)?.reason ?? String(describing: error)
    }
}

extension GeneratedDTO: @retroactive AsyncResponseEncodable, @retroactive ResponseEncodable,
    @retroactive AsyncRequestDecodable, @retroactive RequestDecodable, @retroactive Content {}

extension ErrorDTO: @retroactive AsyncResponseEncodable, @retroactive ResponseEncodable,
    @retroactive AsyncRequestDecodable, @retroactive RequestDecodable, @retroactive Content {}

extension HTTPMediaType {
    static let eventStream = HTTPMediaType(type: "text", subType: "event-stream")
}
