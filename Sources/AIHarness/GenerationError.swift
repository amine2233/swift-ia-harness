import Foundation

/// Errors of a run, with a stable `code` for APIs and UIs, whether retrying can help,
/// and a suggestion a person can act on.
public enum GenerationError: Error, Equatable, Sendable {
    /// No provider configured at all.
    case notConfigured
    /// The requested provider id does not exist.
    case providerNotFound(String)
    /// The configuration could not be read or is invalid (file, env, Keychain…).
    case configuration(String)
    /// The input given to the task is not acceptable (empty, too long…).
    case invalidInput(String)
    /// The provider's credentials were rejected.
    case unauthorized(String)
    /// Rate limit; `retryAfter` seconds when the vendor said so.
    case rateLimited(retryAfter: TimeInterval?, String)
    /// No credits left / billing problem at the vendor: retrying will not help.
    case quotaExceeded(String)
    /// The configured model does not exist (or no longer).
    case modelNotFound(String)
    /// The vendor rejected the request (too long, bad parameter).
    case invalidRequest(String)
    /// No answer (or no first token) in time.
    case timeout(String)
    /// The vendor could not be reached.
    case network(String)
    /// Any other provider failure.
    case provider(String)
    /// The model answered, but the answer failed the task's validation.
    case badOutput(String)
    /// A tool the model relies on (an MCP server) could not be reached or failed.
    case toolFailed(String)

    public var code: String {
        switch self {
        case .notConfigured: "AI_NOT_CONFIGURED"
        case .providerNotFound: "AI_PROVIDER_NOT_FOUND"
        case .configuration: "AI_CONFIG_INVALID"
        case .invalidInput: "AI_INVALID_INPUT"
        case .unauthorized: "AI_UNAUTHORIZED"
        case .rateLimited: "AI_RATE_LIMITED"
        case .quotaExceeded: "AI_QUOTA_EXCEEDED"
        case .modelNotFound: "AI_MODEL_NOT_FOUND"
        case .invalidRequest: "AI_INVALID_REQUEST"
        case .timeout: "AI_TIMEOUT"
        case .network: "AI_NETWORK"
        case .provider: "AI_PROVIDER"
        case .badOutput: "AI_BAD_OUTPUT"
        case .toolFailed: "AI_TOOL_FAILED"
        }
    }

    /// Trying again unchanged may succeed.
    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .timeout, .network, .provider, .badOutput: true
        default: false
        }
    }

    public var retryAfter: TimeInterval? {
        if case let .rateLimited(retryAfter, _) = self { return retryAfter }
        return nil
    }

    /// What a person can do about it.
    public var recoverySuggestion: String? {
        switch self {
        case .notConfigured: "Add an AI provider to the configuration."
        case .providerNotFound: "Pick one of the configured providers."
        case .configuration: "Fix the AI configuration (file, environment variables or settings)."
        case .invalidInput: "Change the input and try again."
        case .unauthorized: "Check the provider's API key: missing, mistyped, revoked or without access to this model."
        case .rateLimited: "Wait a moment and try again."
        case .quotaExceeded: "Add credits or check billing at the provider, or switch to another provider."
        case .modelNotFound: "Configure a model name the provider currently offers."
        case .invalidRequest: "Shorten the input or adjust the provider settings (max tokens, model)."
        case .timeout: "Try again; if it keeps happening, use a faster model or raise the timeout."
        case .network: "Check the network connection and the provider's base URL."
        case .provider: "Try again in a moment."
        case .badOutput: "Try again, or use a more capable model."
        case .toolFailed: "Check that the MCP server is reachable and configured (.mcp.json, token, URL)."
        }
    }

    /// Maps a provider failure onto the run's error.
    public init(_ error: AIProviderError) {
        switch error {
        case let .notConfigured(message): self = .configuration(message)
        case let .unauthorized(message): self = .unauthorized(message)
        case let .rateLimited(retryAfter, message): self = .rateLimited(retryAfter: retryAfter, message)
        case let .quotaExceeded(message): self = .quotaExceeded(message)
        case let .modelNotFound(message): self = .modelNotFound(message)
        case let .invalidRequest(message): self = .invalidRequest(message)
        case let .timeout(message): self = .timeout(message)
        case let .network(message): self = .network(message)
        case let .badResponse(message): self = .badOutput(message)
        case let .toolFailed(message): self = .toolFailed(message)
        case .unavailable, .request, .server: self = .provider(error.localizedDescription)
        }
    }

    /// Any error → `GenerationError` (cancellation must be handled before calling this).
    public static func wrap(_ error: any Error) -> GenerationError {
        if let error = error as? GenerationError { return error }
        if let error = error as? AIProviderError { return GenerationError(error) }
        if let error = error as? AIConfigError { return .configuration(error.localizedDescription) }
        return GenerationError(AIProviderError.classify(error))
    }
}

extension GenerationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConfigured: "no AI provider configured"
        case let .providerNotFound(id): "no AI provider '\(id)'"
        case let .configuration(message), let .invalidInput(message), let .unauthorized(message), let .quotaExceeded(message),
             let .modelNotFound(message), let .invalidRequest(message), let .timeout(message),
             let .network(message), let .provider(message), let .badOutput(message), let .toolFailed(message):
            message
        case let .rateLimited(retryAfter, message):
            retryAfter.map { "\(message) (retry in \(Int($0.rounded(.up)))s)" } ?? message
        }
    }
}

/// Limits and retries of a run.
public struct GenerationPolicy: Sendable, Equatable {
    /// Whole run, from the request to the validated result. nil = no limit.
    public var timeout: Duration?
    /// Until the model starts answering (first text or snapshot). nil = no limit.
    public var firstTokenTimeout: Duration?
    /// Attempts for retryable failures *before any output was streamed* (1 = no retry).
    public var maxAttempts: Int
    /// First retry delay; doubles each time, ±20 % jitter, capped by `maxBackoff`.
    public var backoff: Duration
    public var maxBackoff: Duration
    /// Prompts longer than this are refused before calling a model (cost/abuse guard).
    public var maxPromptCharacters: Int

    public init(
        timeout: Duration? = .seconds(180),
        firstTokenTimeout: Duration? = .seconds(90),
        maxAttempts: Int = 2,
        backoff: Duration = .seconds(1),
        maxBackoff: Duration = .seconds(30),
        maxPromptCharacters: Int = 200_000
    ) {
        self.timeout = timeout
        self.firstTokenTimeout = firstTokenTimeout
        self.maxAttempts = max(1, maxAttempts)
        self.backoff = backoff
        self.maxBackoff = maxBackoff
        self.maxPromptCharacters = maxPromptCharacters
    }

    public static let `default` = GenerationPolicy()

    /// This policy with a provider's own timeouts applied (`timeout`, `first_token_timeout` in its config).
    public func applying(_ config: AIProviderConfig) -> GenerationPolicy {
        var copy = self
        if let seconds = config.timeoutSeconds { copy.timeout = .seconds(seconds) }
        if let seconds = config.firstTokenTimeoutSeconds { copy.firstTokenTimeout = .seconds(seconds) }
        return copy
    }

    /// Delay before attempt `attempt + 1`.
    func delay(after attempt: Int, error: GenerationError) -> Duration {
        if let retryAfter = error.retryAfter { return min(.seconds(retryAfter), maxBackoff) }
        let exponential = backoff * (1 << min(attempt - 1, 16))
        let jitter = Double.random(in: 0.8 ... 1.2)
        return min(exponential * jitter, maxBackoff)
    }
}
