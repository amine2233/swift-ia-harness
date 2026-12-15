import AIHarness
import AIHarnessWire
import Foundation
import Vapor

/// Turns every error into an `ErrorDTO` body with the right status, logs it once with
/// the request id, and never leaks internals for unexpected errors (500 + generic message).
struct ApiErrorMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            let (status, dto) = Self.classify(error)
            let metadata: Logger.Metadata = [
                "code": "\(dto.code)", "status": "\(status.code)", "path": "\(request.url.path)"
            ]
            switch status.code {
            case 500...: request.logger.error("request failed: \(String(describing: error))", metadata: metadata)
            case 429, 408: request.logger.notice("request throttled: \(dto.message)", metadata: metadata)
            default: request.logger.info("request rejected: \(dto.message)", metadata: metadata)
            }
            let response = Response(status: status)
            try response.content.encode(dto, as: .json)
            if let retryAfter = dto.retryAfter {
                response.headers.replaceOrAdd(name: .retryAfter, value: String(Int(retryAfter.rounded(.up))))
            }
            return response
        }
    }

    static func classify(_ error: any Error) -> (HTTPStatus, ErrorDTO) {
        switch error {
        case let error as GenerationError:
            let dto = ErrorDTO(error)
            return (HTTPStatus(errorCode: dto.code), dto)
        case let error as ErrorDTO:
            return (HTTPStatus(errorCode: error.code), error)
        case is DecodingError:
            return (.badRequest, ErrorDTO(code: "INVALID_REQUEST", message: AIRoutes.describe(error)))
        case let abort as any AbortError:
            let code = switch abort.status {
            case .badRequest: "INVALID_REQUEST"
            case .notFound: "NOT_FOUND"
            case .methodNotAllowed: "METHOD_NOT_ALLOWED"
            case .payloadTooLarge: "PAYLOAD_TOO_LARGE"
            case .unsupportedMediaType: "UNSUPPORTED_MEDIA_TYPE"
            default: "HTTP_\(abort.status.code)"
            }
            let message = abort.status == .payloadTooLarge
                ? "the request body is larger than \(AIRoutes.maxBodySize)"
                : abort.reason
            return (abort.status, ErrorDTO(code: code, message: message))
        case is CancellationError:
            return (HTTPStatus(statusCode: 499, reasonPhrase: "Client Closed Request"), ErrorDTO(code: "CANCELLED", message: "cancelled"))
        default:
            return (.internalServerError, ErrorDTO(code: "INTERNAL", message: "internal server error", retryable: true))
        }
    }
}

extension HTTPStatus {
    /// The status a JSON client gets for an error code.
    init(errorCode code: String) {
        self = switch code {
        case "AI_INVALID_INPUT": .unprocessableEntity
        case "AI_PROVIDER_NOT_FOUND", "NOT_FOUND": .notFound
        case "AI_NOT_CONFIGURED": .serviceUnavailable
        case "AI_RATE_LIMITED": .tooManyRequests
        case "AI_TIMEOUT": .gatewayTimeout
        // the server's own provider setup is wrong: not the caller's fault
        case "AI_CONFIG_INVALID": .internalServerError
        case "AI_UNAUTHORIZED", "AI_QUOTA_EXCEEDED", "AI_MODEL_NOT_FOUND", "AI_INVALID_REQUEST", "AI_NETWORK", "AI_PROVIDER", "AI_BAD_OUTPUT":
            .badGateway
        case "INVALID_REQUEST": .badRequest
        case "CANCELLED": HTTPStatus(statusCode: 499, reasonPhrase: "Client Closed Request")
        default: .internalServerError
        }
    }
}
