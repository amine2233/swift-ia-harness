import AIHarness
import Foundation
import Observation

/// One provider the app may call directly with the user's own token.
public struct ProviderEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: AIProviderKind
    public var name: String
    public var model: String
    public var baseURL: String?
    /// Max seconds for a draft (nil = app default); raise it for slow local models.
    public var timeoutSeconds: Double?
    /// MCP servers (Settings › MCP servers) this provider may use.
    public var mcpServers: [String] = []

    public init(
        id: String, kind: AIProviderKind, name: String, model: String, baseURL: String? = nil,
        timeoutSeconds: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
        self.baseURL = baseURL
        self.timeoutSeconds = timeoutSeconds
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, name, model, baseURL, timeoutSeconds, mcpServers
    }

    /// Tolerates settings saved by older versions (fields added later are optional).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            kind: try container.decode(AIProviderKind.self, forKey: .kind),
            name: try container.decode(String.self, forKey: .name),
            model: try container.decode(String.self, forKey: .model),
            baseURL: try container.decodeIfPresent(String.self, forKey: .baseURL),
            timeoutSeconds: try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds)
        )
        self.mcpServers = try container.decodeIfPresent([String].self, forKey: .mcpServers) ?? []
    }

    /// A token is required (false for local OpenAI-compatible servers).
    public var needsToken: Bool {
        (try? AIProviderConfig(id: id.isEmpty ? "x" : id, kind: kind, name: name.isEmpty ? "x" : name,
                               model: model.isEmpty ? "x" : model, baseURL: baseURL))?.requiresAPIKey ?? kind.requiresAPIKey
    }

    /// What a fresh install offers; tokens are added in Settings › Providers.
    public static let presets: [ProviderEntry] = [
        ProviderEntry(id: "anthropic", kind: .anthropic, name: "Anthropic", model: "claude-sonnet-5-5"),
        ProviderEntry(id: "openai", kind: .openai, name: "OpenAI", model: "gpt-5-mini"),
        ProviderEntry(id: "gemini", kind: .gemini, name: "Gemini", model: "gemini-3.8-flash")
    ]
}

/// Settings › Providers: the provider list and default live in UserDefaults, the
/// tokens in a `TokenStore` (the Keychain). Saving a token applies to the very next
/// draft: `configSource` reads everything again on each request.
@MainActor
@Observable
public final class ProviderSettings {
    public private(set) var providers: [ProviderEntry]
    public var defaultProviderId: String? {
        didSet { persist() }
    }

    /// Ids that currently have a token (refreshed on every change; the tokens themselves stay in the store).
    public private(set) var idsWithToken: Set<String> = []
    public private(set) var lastError: String?

    @ObservationIgnored let tokens: any TokenStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    public init(
        tokens: any TokenStore = TokenStores.platformDefault,
        defaults: UserDefaults = .standard,
        key: String = "providerSettings"
    ) {
        self.tokens = tokens
        self.defaults = defaults
        self.key = key
        let stored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        self.providers = stored?.providers ?? ProviderEntry.presets
        self.defaultProviderId = stored?.defaultProviderId ?? ProviderEntry.presets.first?.id
        refreshTokenStatus()
    }

    // MARK: Providers

    public func provider(_ id: String) -> ProviderEntry? {
        providers.first { $0.id == id }
    }

    /// Adds or replaces by id; the id must be a valid `AIProviderConfig` id.
    public func save(_ entry: ProviderEntry) throws {
        _ = try AIProviderConfig(
            id: entry.id, kind: entry.kind, name: entry.name, model: entry.model, baseURL: entry.baseURL
        )
        if let index = providers.firstIndex(where: { $0.id == entry.id }) {
            providers[index] = entry
        } else {
            providers.append(entry)
        }
        if defaultProviderId == nil { defaultProviderId = entry.id }
        persist()
    }

    public func remove(_ id: String) {
        providers.removeAll { $0.id == id }
        removeToken(for: id)
        if defaultProviderId == id { defaultProviderId = providers.first?.id }
        persist()
    }

    // MARK: Tokens

    public func hasToken(_ id: String) -> Bool {
        idsWithToken.contains(id)
    }

    /// "sk-a…9f3c": enough to recognise a token without showing it.
    public func maskedToken(for id: String) -> String? {
        guard let token = try? tokens.token(for: id), !token.isEmpty else { return nil }
        guard token.count > 10 else { return String(repeating: "•", count: token.count) }

        return "\(token.prefix(4))…\(token.suffix(4))"
    }

    /// Saves (or, when blank, removes) the token of a provider.
    public func setToken(_ token: String, for id: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return removeToken(for: id) }

        record { try tokens.setToken(token, for: id) }
    }

    public func removeToken(for id: String) {
        record { try tokens.removeToken(for: id) }
    }

    // MARK: Models

    /// The models the provider offers (fetched with its saved token), default first.
    public func availableModels(for id: String) async throws -> [AIModelInfo] {
        // listing never needs tools: no MCP source here
        let generator = StructuredGenerator(config: configSource(for: id), registry: .standard(logger: AppLogging.shared.ai))
        return try await generator.models(providerId: id)
    }

    /// A config source focused on one provider (so listing works even if another one is the default).
    nonisolated func configSource(for id: String) -> any AIConfigSource {
        SettingsAIConfigSource(settings: self, focus: id)
    }

    // MARK: Using it

    /// The config the generator reads on each request: entries + tokens from the store.
    public nonisolated var configSource: any AIConfigSource {
        SettingsAIConfigSource(settings: self)
    }

    func makeConfig(focus: String? = nil) throws -> AIConfig {
        let configs = try providers.map { entry in
            try AIProviderConfig(
                id: entry.id, kind: entry.kind, name: entry.name, model: entry.model, baseURL: entry.baseURL,
                apiKey: try tokens.token(for: entry.id),
                // one setting covers both: a slow model may also be slow to start
                timeoutSeconds: entry.timeoutSeconds, firstTokenTimeoutSeconds: entry.timeoutSeconds,
                mcpServers: entry.mcpServers
            )
        }
        let config = try AIConfig(providers: configs, defaultProviderId: focus ?? defaultProviderId)
        if let chosen = config.defaultProvider, chosen.requiresAPIKey, !chosen.hasAPIKey {
            // a missing token is a credentials problem: the UI offers "Settings", not "Edit idea"
            throw GenerationError.unauthorized(
                "No token for \(chosen.name): add one in Settings › Providers › \(chosen.name) › Token"
            )
        }
        return config
    }

    private func record(_ change: () throws -> Void) {
        do {
            try change()
            lastError = nil
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        refreshTokenStatus()
    }

    private func refreshTokenStatus() {
        idsWithToken = Set(providers.compactMap { entry in
            (try? tokens.token(for: entry.id))?.isEmpty == false ? entry.id : nil
        })
    }

    private struct Stored: Codable {
        var providers: [ProviderEntry]
        var defaultProviderId: String?
    }

    private func persist() {
        let stored = Stored(providers: providers, defaultProviderId: defaultProviderId)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: key) }
    }
}

/// Reads `ProviderSettings` (and the tokens) fresh on every request.
struct SettingsAIConfigSource: AIConfigSource {
    let settings: ProviderSettings
    /// When set, this provider becomes the default and the missing-token check targets it.
    var focus: String?

    func current() async throws -> AIConfig {
        try await settings.makeConfig(focus: focus)
    }
}
