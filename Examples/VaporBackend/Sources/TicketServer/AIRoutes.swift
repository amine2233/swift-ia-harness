import AIHarness
import AIHarnessWire
import Foundation
import TicketDraftKit
import Vapor

/// The AI endpoints. Nothing here writes anything: the client reviews the
/// draft and decides what to do with it.
struct AIRoutes: RouteCollection {
    let generator: StructuredGenerator

    func boot(routes: any RoutesBuilder) throws {
        let api = routes.grouped("api")
        api.get("ai", "providers", use: providers)
        api.post("tickets", "draft", use: draftTicket)
    }

    struct ProviderDTO: Content {
        let id: String
        let kind: String
        let name: String
        let model: String
        let isDefault: Bool

        enum CodingKeys: String, CodingKey {
            case id, kind, name, model
            case isDefault = "default"
        }
    }

    /// `GET /api/ai/providers`: what a client may pick from. Never returns keys.
    func providers(req: Request) async throws -> [ProviderDTO] {
        let (providers, defaultId) = try await generator.providers()
        return providers.map {
            ProviderDTO(id: $0.id, kind: $0.kind.rawValue, name: $0.name, model: $0.model, isDefault: $0.id == defaultId)
        }
    }

    /// `POST /api/tickets/draft` `{"idea": "...", "existing_titles": [...], "provider": "id"?}`.
    /// JSON by default; with `Accept: text/event-stream` it streams `GenerationFrame`s,
    /// failures arriving as an `error` frame on a 200.
    func draftTicket(req: Request) async throws -> Response {
        let body = try req.content.decode(DraftTicketRequest.self)
        return try await respond(to: req, task: DraftTicketTask(body), providerId: body.provider)
    }

    /// Generic: any `StructuredTask` with Codable output/partial is served the same way.
    func respond<Task: StructuredTask>(
        to req: Request,
        task: Task,
        providerId: String?
    ) async throws -> Response where Task.Output: Codable, Task.Partial: Codable {
        guard req.headers.accept.contains(where: { $0.mediaType == .eventStream }) else {
            do {
                let generated = try await generator.generate(task, providerId: providerId)
                return try await GeneratedDTO(generated).encodeResponse(for: req)
            } catch {
                return try Self.errorResponse(error)
            }
        }

        let events = generator.stream(task, providerId: providerId)
        let response = Response(status: .ok)
        response.headers.contentType = .eventStream
        response.headers.cacheControl = .init(noCache: true)
        response.headers.add(name: "X-Accel-Buffering", value: "no")
        response.body = .init(asyncStream: { writer in
            do {
                for try await event in events {
                    try await writer.write(.buffer(ByteBuffer(data: GenerationFrame(event).encoded())))
                }
            } catch {
                let frame = GenerationFrame<Task.Output, Task.Partial>.error(ErrorDTO(error))
                try await writer.write(.buffer(ByteBuffer(data: frame.encoded())))
            }
            try await writer.write(.end)
        })
        return response
    }

    static func errorResponse(_ error: any Error) throws -> Response {
        let dto = ErrorDTO(error)
        let status: HTTPResponseStatus = switch dto.code {
        case "AI_INVALID_INPUT": .badRequest
        case "AI_PROVIDER_NOT_FOUND": .notFound
        case "AI_NOT_CONFIGURED": .serviceUnavailable
        default: .badGateway
        }
        let response = Response(status: status)
        try response.content.encode(dto, as: .json)
        return response
    }
}

extension GeneratedDTO: @retroactive AsyncResponseEncodable, @retroactive ResponseEncodable,
    @retroactive AsyncRequestDecodable, @retroactive RequestDecodable, @retroactive Content {}

extension HTTPMediaType {
    static let eventStream = HTTPMediaType(type: "text", subType: "event-stream")
}
