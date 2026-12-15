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

/// What a provider can fail with. Vendors map transport/HTTP failures onto these
/// (see `AIProviderError.classify`) so callers can react: retry, ask for a token, pick a model…
public enum AIProviderError: Error, Equatable, Sendable {
    /// Missing setup on our side (no key, kind not registered…). Not retryable.
    case notConfigured(String)
    /// The backend cannot serve right now (model loading, Apple Intelligence off, CLI missing). Retryable.
    case unavailable(String)
    /// The request failed for a reason we could not classify.
    case request(String)
    /// The answer was not usable (no JSON, empty, truncated).
    case badResponse(String)
    /// 401/403: the key is missing, wrong, revoked or lacks access.
    case unauthorized(String)
    /// 429: too many requests; try again after `retryAfter` seconds when known.
    case rateLimited(retryAfter: TimeInterval?, String)
    /// No credits / billing / hard quota (402, `insufficient_quota`): waiting will not help.
    case quotaExceeded(String)
    /// 404 / model_not_found / deprecated model.
    case modelNotFound(String)
    /// 400/413/422: the vendor rejected the request itself (context too long, bad parameter).
    case invalidRequest(String)
    /// No answer in time.
    case timeout(String)
    /// Could not reach the vendor (DNS, refused, offline, TLS).
    case network(String)
    /// 5xx on the vendor side.
    case server(status: Int, String)
    /// A tool (MCP server) could not be reached or failed in a way the model could not recover from.
    case toolFailed(String)

    /// Worth trying again unchanged (after a delay).
    public var isRetryable: Bool {
        switch self {
        case .unavailable, .rateLimited, .timeout, .network, .server: true
        case .notConfigured, .request, .badResponse, .unauthorized, .modelNotFound, .invalidRequest, .quotaExceeded,
             .toolFailed: false
        }
    }
}

extension AIProviderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .notConfigured(reason): "provider not configured: \(reason)"
        case let .unavailable(reason): "provider unavailable: \(reason)"
        case let .request(reason): "provider request failed: \(reason)"
        case let .badResponse(reason): "provider returned an unusable answer: \(reason)"
        case let .unauthorized(reason): "provider rejected the credentials: \(reason)"
        case let .rateLimited(_, reason): "provider rate limit reached: \(reason)"
        case let .quotaExceeded(reason): "provider quota or credits exhausted: \(reason)"
        case let .modelNotFound(reason): "model not found: \(reason)"
        case let .invalidRequest(reason): "provider rejected the request: \(reason)"
        case let .timeout(reason): "provider timed out: \(reason)"
        case let .network(reason): "cannot reach the provider: \(reason)"
        case let .server(status, reason): "provider server error \(status): \(reason)"
        case let .toolFailed(reason): "tool failed: \(reason)"
        }
    }
}

extension AIProviderError {
    /// Best-effort classification of an HTTP failure. `body` may be a vendor JSON error
    /// (`{"error": {"message": …, "code": …}}`), whose message is extracted.
    public static func http(status: Int, body: String, retryAfter: TimeInterval? = nil) -> AIProviderError {
        let message = vendorMessage(body) ?? String(body.prefix(300))
        let lowered = body.lowercased()
        // "no credits", "insufficient_quota", "Insufficient Balance", "credit balance is too low": billing, not throttling
        if status == 402 || [429, 403, 400].contains(status) && [
            "insufficient_quota", "no credits", "insufficient balance", "credit balance", "billing", "quota exceeded",
            "exceeded your current quota"
        ].contains(where: lowered.contains) {
            return .quotaExceeded(message)
        }
        switch status {
        case 401, 403: return .unauthorized(message)
        case 404 where lowered.contains("model") || lowered.contains("not_found"): return .modelNotFound(message)
        case 404: return .request("HTTP 404: \(message)")
        case 408: return .timeout(message)
        case 429: return .rateLimited(retryAfter: retryAfter, message)
        case 400, 413, 422:
            if lowered.contains("model_not_found") || lowered.contains("does not exist") && lowered.contains("model") {
                return .modelNotFound(message)
            }
            return .invalidRequest(message)
        case 529, 503: return .unavailable(message)
        case 500 ... 599: return .server(status: status, message)
        default: return .request("HTTP \(status): \(message)")
        }
    }

    /// `error.message`, `error` (string) or `message` from a vendor JSON body.
    static func vendorMessage(_ body: String) -> String? {
        guard let start = body.firstIndex(of: "{"),
              let object = try? JSONSerialization.jsonObject(with: Data(body[start...].utf8)) as? [String: Any]
        else { return nil }

        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let error = object["error"] as? String { return error }
        return object["message"] as? String
    }

    /// Maps any error thrown by a transport or SDK onto `AIProviderError`.
    /// Recognises `AIProviderError`, `URLError`, and `HTTP error (Status N): body` descriptions.
    public static func classify(_ error: any Error) -> AIProviderError {
        if let error = error as? AIProviderError { return error }
        if let error = error as? URLError { return classify(urlError: error) }
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        if let status = httpStatus(in: text) {
            let body = text.range(of: "):").map { String(text[$0.upperBound...]) } ?? text
            return http(status: status, body: body.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let lowered = text.lowercased()
        if lowered.contains("timed out") || lowered.contains("timeout") || lowered.contains("deadline") {
            return .timeout(text)
        }
        if ["connection refused", "connect(", "could not connect", "cannot connect", "network is unreachable",
            "no such host", "name resolution", "dns", "connection reset", "ssl", "tls", "handshake"]
            .contains(where: lowered.contains) {
            return .network(text)
        }
        return .request(text)
    }

    static func classify(urlError: URLError) -> AIProviderError {
        let text = urlError.localizedDescription
        switch urlError.code {
        case .timedOut: return .timeout(text)
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .internationalRoamingOff,
             .dataNotAllowed, .cannotLoadFromNetwork:
            return .network(text)
        case .userAuthenticationRequired: return .unauthorized(text)
        case .cancelled: return .request("cancelled")
        default: return .request(text)
        }
    }

    private static func httpStatus(in text: String) -> Int? {
        for marker in ["Status ", "status code ", "HTTP "] {
            guard let range = text.range(of: marker) else { continue }
            let digits = text[range.upperBound...].prefix { $0.isNumber }
            if digits.count == 3, let status = Int(digits) { return status }
        }
        return nil
    }
}
