import AIHarness
import AIHarnessWire
import Foundation

/// A failed draft, explained for a person: what happened, what to do, and which button helps.
public struct DraftFailure: Equatable, Sendable {
    public enum Action: Hashable, Sendable {
        /// Try the same request again.
        case retry
        /// The token or provider setup is the problem.
        case openSettings
        /// The server URL or the server itself is the problem.
        case checkServer
        /// Change the idea.
        case editInput
    }

    public let code: String
    public let message: String
    public let suggestion: String?
    public let actions: [Action]
    public let retryAfter: TimeInterval?

    public init(code: String, message: String, suggestion: String?, actions: [Action], retryAfter: TimeInterval? = nil) {
        self.code = code
        self.message = message
        self.suggestion = suggestion
        self.actions = actions
        self.retryAfter = retryAfter
    }

    /// Any error from an engine (local `GenerationError`, server/client `ErrorDTO`, anything else).
    public init(_ error: any Error) {
        let dto = ErrorDTO(error)
        var actions: [Action] = []
        switch dto.code {
        case "AI_UNAUTHORIZED", "AI_QUOTA_EXCEEDED", "AI_NOT_CONFIGURED", "AI_PROVIDER_NOT_FOUND", "AI_MODEL_NOT_FOUND", "AI_CONFIG_INVALID":
            actions = [.openSettings]
        case "AI_INVALID_INPUT", "AI_INVALID_REQUEST", "PAYLOAD_TOO_LARGE":
            actions = [.editInput]
        case "SERVER_UNREACHABLE", "TLS_ERROR", "HTTP_404", "NOT_FOUND", "PROTOCOL_ERROR":
            actions = [.checkServer]
        default:
            break
        }
        if dto.retryable || ["AI_PROVIDER", "INTERNAL", "INCOMPLETE_STREAM"].contains(dto.code) {
            actions.insert(.retry, at: 0)
        }
        self.init(
            code: dto.code,
            message: dto.message,
            suggestion: dto.suggestion ?? Self.defaultSuggestion(dto.code),
            actions: actions,
            retryAfter: dto.retryAfter
        )
    }

    static func defaultSuggestion(_ code: String) -> String? {
        switch code {
        case "INTERNAL": "The server hit an unexpected error; try again or check its logs."
        case "AI_NOT_CONFIGURED": "Add a provider and its token in Settings › Providers."
        default: nil
        }
    }
}
