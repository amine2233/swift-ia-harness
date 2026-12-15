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

/// An error on the wire: a stable `code` plus a human message.
public struct ErrorDTO: Codable, Sendable, Equatable, Error, LocalizedError {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public init(_ error: any Error) {
        if let error = error as? GenerationError {
            self.init(code: error.code, message: error.localizedDescription)
        } else if let error = error as? ErrorDTO {
            self = error
        } else if error is CancellationError {
            self.init(code: "CANCELLED", message: "cancelled")
        } else {
            self.init(code: "INTERNAL", message: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    public var errorDescription: String? { message }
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
