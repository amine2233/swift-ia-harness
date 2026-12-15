import AIHarness
import AIHarnessClient
import AIHarnessProviders
import AIHarnessSkills
import AIHarnessWire
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TicketDraftKit

public typealias TicketFrame = GenerationFrame<TicketDraft, PartialTicketDraft>

/// Where drafts come from. Both produce the same frames, so the UI does not care.
public protocol DraftEngine: Sendable {
    func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error>
}

/// Through the backend: `POST /api/tickets/draft` streamed over SSE.
public struct RemoteDraftEngine: DraftEngine {
    let client: GenerationClient

    public init(baseURL: URL, session: URLSession = .shared, logger: any AILogger = NoopAILogger()) {
        self.client = GenerationClient(baseURL: baseURL, session: session, logger: logger)
    }

    /// Validates a user-typed server URL: http(s) with a host.
    public static func serverURL(_ text: String) -> Result<URL, ErrorDTO> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty
        else {
            return .failure(ErrorDTO(
                code: "SERVER_UNREACHABLE", message: "'\(trimmed)' is not a valid server URL",
                suggestion: "Use http://host:port, e.g. http://127.0.0.1:8080."
            ))
        }
        return .success(url)
    }

    public func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error> {
        client.stream("api/tickets/draft", body: request)
    }
}

/// On device: the same `DraftTicketTask` run by a local `StructuredGenerator`
/// (Apple's on-device model by default — free, private, offline).
public struct LocalDraftEngine: DraftEngine {
    let generator: StructuredGenerator
    /// Resolves `request.skills` (bundled + user skills); nil = skills ignored.
    let skills: (@Sendable () async -> SkillCatalog)?

    public init(generator: StructuredGenerator, skills: (@Sendable () async -> SkillCatalog)? = nil) {
        self.generator = generator
        self.skills = skills
    }

    public func with(skills: @escaping @Sendable () async -> SkillCatalog) -> LocalDraftEngine {
        LocalDraftEngine(generator: generator, skills: skills)
    }

    /// Apple Foundation Models (iOS 26+ with Apple Intelligence).
    public static func appleOnDevice(logger: any AILogger = NoopAILogger()) -> LocalDraftEngine {
        // swiftlint:disable:next force_try
        let config = try! AIConfig(providers: [
            AIProviderConfig(id: "apple", kind: .apple, name: "Apple on-device", model: "system")
        ])
        return LocalDraftEngine(generator: StructuredGenerator(
            config: StaticAIConfigSource(config), registry: .standard(logger: logger), logger: logger
        ))
    }

    /// Calls the vendor directly with the token saved in Settings › Providers (bring your own key).
    /// Settings are read on every draft, so a new token or default applies immediately.
    /// `mcp`: the MCP servers providers may use (Settings › MCP servers); remote servers only on iOS.
    public static func direct(
        settings: ProviderSettings, mcp: MCPConfigSource? = nil, logger: any AILogger = NoopAILogger()
    ) -> LocalDraftEngine {
        LocalDraftEngine(generator: StructuredGenerator(
            config: settings.configSource, registry: .standard(logger: logger, mcp: mcp), logger: logger
        ))
    }

    /// A scripted model, for previews, tests and the simulator without Apple Intelligence.
    public static func demo(logger: any AILogger = NoopAILogger()) -> LocalDraftEngine {
        var registry = AIProviderRegistry()
        registry.register(.fake) { config in
            FakeProvider(config: config, respond: DraftTicketTask.demoAnswer(for:), chunkSize: 6, delay: .milliseconds(20))
        }
        // swiftlint:disable:next force_try
        let config = try! AIConfig(providers: [AIProviderConfig(id: "demo", kind: .fake, name: "Demo", model: "demo")])
        return LocalDraftEngine(generator: StructuredGenerator(
            config: StaticAIConfigSource(config), registry: registry, logger: logger
        ))
    }

    public func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error> {
        let generator = generator
        let skills = skills
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var selected: [Skill] = []
                    if let skills {
                        let catalog = await skills()
                        do throws(SkillError) {
                            selected = try catalog.select(request.skills)
                        } catch {
                            throw error.generationError
                        }
                    }
                    let events = generator.stream(
                        DraftTicketTask(request).with(skills: selected), providerId: request.provider, model: request.model
                    )
                    for try await event in events { continuation.yield(TicketFrame(event)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// An engine that can only fail: used while the configuration (e.g. the server URL) is invalid,
/// so the draft screen shows the problem and its fix instead of a generic error.
public struct InvalidEngine: DraftEngine {
    public let error: ErrorDTO

    public init(error: ErrorDTO) {
        self.error = error
    }

    public func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error> {
        AsyncThrowingStream { $0.finish(throwing: error) }
    }
}
