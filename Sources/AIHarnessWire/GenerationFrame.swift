import AIHarness
import Foundation

/// The final payload of a run on the wire.
public struct GeneratedDTO<Output: Codable & Sendable>: Codable, Sendable {
    public let output: Output
    public let provider: String
    public let model: String
    public let usage: CompletionUsage

    public init(output: Output, provider: String, model: String, usage: CompletionUsage) {
        self.output = output
        self.provider = provider
        self.model = model
        self.usage = usage
    }

    public init(_ generated: Generated<Output>) {
        self.init(output: generated.output, provider: generated.providerId, model: generated.model, usage: generated.usage)
    }
}

extension GeneratedDTO: Equatable where Output: Equatable {}

/// An error on the wire: a stable `code`, a human message, and what the caller can do.
///
/// Codes: the `GenerationError` ones (`AI_*`), plus `INVALID_REQUEST`, `PAYLOAD_TOO_LARGE`,
/// `NOT_FOUND`, `INTERNAL` from servers, and client-side `NETWORK_OFFLINE`, `NETWORK_TIMEOUT`,
/// `SERVER_UNREACHABLE`, `TLS_ERROR`, `HTTP_<status>`, `PROTOCOL_ERROR`, `INCOMPLETE_STREAM`, `CANCELLED`.
public struct ErrorDTO: Codable, Sendable, Equatable, Error, LocalizedError {
    public let code: String
    public let message: String
    /// Trying again unchanged may succeed.
    public let retryable: Bool
    /// Seconds to wait before retrying, when known.
    public let retryAfter: Double?
    /// What a person can do about it.
    public let suggestion: String?

    enum CodingKeys: String, CodingKey {
        case code, message, retryable, suggestion
        case retryAfter = "retry_after"
    }

    public init(code: String, message: String, retryable: Bool = false, retryAfter: Double? = nil, suggestion: String? = nil) {
        self.code = code
        self.message = message
        self.retryable = retryable
        self.retryAfter = retryAfter
        self.suggestion = suggestion
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try container.decodeIfPresent(String.self, forKey: .code) ?? "UNKNOWN"
        self.message = try container.decodeIfPresent(String.self, forKey: .message) ?? "unknown error"
        self.retryable = try container.decodeIfPresent(Bool.self, forKey: .retryable) ?? false
        self.retryAfter = try container.decodeIfPresent(Double.self, forKey: .retryAfter)
        self.suggestion = try container.decodeIfPresent(String.self, forKey: .suggestion)
    }

    public init(_ error: any Error) {
        if let error = error as? ErrorDTO {
            self = error
        } else if let error = error as? GenerationError {
            self.init(
                code: error.code, message: error.localizedDescription, retryable: error.isRetryable,
                retryAfter: error.retryAfter, suggestion: error.recoverySuggestion
            )
        } else if error is CancellationError {
            self.init(code: "CANCELLED", message: "cancelled")
        } else if let error = error as? AIProviderError {
            self.init(GenerationError(error))
        } else if let error = error as? DecodingError {
            self.init(code: "PROTOCOL_ERROR", message: "unexpected data: \(Self.describe(error))",
                      suggestion: "Client and server versions may not match.")
        } else {
            self.init(code: "INTERNAL", message: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { suggestion }

    static func describe(_ error: DecodingError) -> String {
        switch error {
        case let .keyNotFound(key, context): "missing '\(key.stringValue)' at \(path(context))"
        case let .typeMismatch(_, context), let .valueNotFound(_, context): "\(context.debugDescription) at \(path(context))"
        case let .dataCorrupted(context): context.debugDescription
        @unknown default: String(describing: error)
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? "root" : path
    }
}

public struct TextDTO: Codable, Sendable, Equatable {
    public let delta: String
    public init(delta: String) { self.delta = delta }
}

/// One server-sent event of a streamed run. The SSE `event:` name selects the
/// `data:` shape; server and clients share this type so the frames are the contract.
///
///     event: stage   data: {"step":"wait","detail":null,"elapsed_ms":12}
///     event: text    data: {"delta":"{\"title\": \"Add"}
///     event: partial data: <Partial>
///     event: usage   data: {"input_tokens":120,"output_tokens":80,"cost_usd":0.001,"estimated":true}
///     event: result  data: {"output":<Output>,"provider":"claude","model":"sonnet","usage":{…}}
///     event: error   data: {"code":"AI_PROVIDER","message":"…"}
public enum GenerationFrame<Output: Codable & Sendable, Partial: Codable & Sendable & Equatable>: Sendable {
    case stage(GenerationStage)
    case text(TextDTO)
    case partial(Partial)
    case usage(CompletionUsage)
    case result(GeneratedDTO<Output>)
    case error(ErrorDTO)

    public init(_ event: GenerationEvent<Output, Partial>) {
        switch event {
        case let .stage(stage): self = .stage(stage)
        case let .text(delta): self = .text(TextDTO(delta: delta))
        case let .partial(partial): self = .partial(partial)
        case let .usage(usage): self = .usage(usage)
        case let .result(generated): self = .result(GeneratedDTO(generated))
        }
    }

    public var event: String {
        switch self {
        case .stage: "stage"
        case .text: "text"
        case .partial: "partial"
        case .usage: "usage"
        case .result: "result"
        case .error: "error"
        }
    }

    /// `event: <name>\ndata: <json>\n\n`
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data = switch self {
        case let .stage(value): try encoder.encode(value)
        case let .text(value): try encoder.encode(value)
        case let .partial(value): try encoder.encode(value)
        case let .usage(value): try encoder.encode(value)
        case let .result(value): try encoder.encode(value)
        case let .error(value): try encoder.encode(value)
        }
        return SSE.encode(event: event, data: String(decoding: data, as: UTF8.self))
    }

    /// Decodes one SSE message; nil for an unknown event name (forward compatibility).
    public static func decode(_ message: SSE.Message) throws -> Self? {
        let decoder = JSONDecoder()
        let data = Data(message.data.utf8)
        switch message.event {
        case "stage": return try .stage(decoder.decode(GenerationStage.self, from: data))
        case "text": return try .text(decoder.decode(TextDTO.self, from: data))
        case "partial": return try .partial(decoder.decode(Partial.self, from: data))
        case "usage": return try .usage(decoder.decode(CompletionUsage.self, from: data))
        case "result": return try .result(decoder.decode(GeneratedDTO<Output>.self, from: data))
        case "error": return try .error(decoder.decode(ErrorDTO.self, from: data))
        default: return nil
        }
    }
}

extension GenerationFrame: Equatable where Output: Equatable {}
