import Foundation

/// One structured-output request: a system prompt, a user prompt and the
/// JSON Schema the answer must satisfy. Vendors map this onto their API.
public struct CompletionRequest: Sendable, Equatable {
    public var system: String
    public var prompt: String
    public var schema: JSONValue
    /// A short identifier for the schema (`ticket_draft`), used by vendors that name their structured output.
    public var schemaName: String
    public var maxTokens: Int

    public init(
        system: String,
        prompt: String,
        schema: JSONValue,
        schemaName: String = "output",
        maxTokens: Int = 2_048
    ) {
        self.system = system
        self.prompt = prompt
        self.schema = schema
        self.schemaName = schemaName
        self.maxTokens = maxTokens
    }
}

/// Tokens and cost of one completion. `estimated` = cost computed from configured pricing, not vendor-reported.
public struct CompletionUsage: Sendable, Equatable, Codable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var costUSD: Double?
    public var estimated: Bool

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case costUSD = "cost_usd"
        case estimated
    }

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, costUSD: Double? = nil, estimated: Bool = false) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
        self.estimated = estimated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
        self.outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)
        self.costUSD = try container.decodeIfPresent(Double.self, forKey: .costUSD)
        self.estimated = try container.decodeIfPresent(Bool.self, forKey: .estimated) ?? false
    }
}

/// What a provider emits while answering, ending with `done`.
public enum CompletionEvent: Sendable, Equatable {
    /// Raw model output appended since the previous `text` event, for logs.
    case text(String)
    /// The JSON produced so far, completed into a parseable object.
    case snapshot(Data)
    case usage(CompletionUsage)
    case done(json: Data, model: String)
}

/// The final answer: the JSON the model produced plus usage.
public struct CompletionResult: Sendable, Equatable {
    public var json: Data
    public var usage: CompletionUsage
    public var model: String

    public init(json: Data, usage: CompletionUsage = .init(), model: String) {
        self.json = json
        self.usage = usage
        self.model = model
    }
}

public enum AIProviderError: Error, Equatable, Sendable {
    case notConfigured(String)
    case unavailable(String)
    case request(String)
    case badResponse(String)
}

extension AIProviderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .notConfigured(reason): "provider not configured: \(reason)"
        case let .unavailable(reason): "provider unavailable: \(reason)"
        case let .request(reason): "provider request failed: \(reason)"
        case let .badResponse(reason): "provider returned an unusable answer: \(reason)"
        }
    }
}
