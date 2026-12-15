import AIHarness
import AIHarnessClient
import AIHarnessProviders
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

    public init(baseURL: URL, session: URLSession = .shared) {
        self.client = GenerationClient(baseURL: baseURL, session: session)
    }

    public func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error> {
        client.stream("api/tickets/draft", body: request)
    }
}

/// On device: the same `DraftTicketTask` run by a local `StructuredGenerator`
/// (Apple's on-device model by default — free, private, offline).
public struct LocalDraftEngine: DraftEngine {
    let generator: StructuredGenerator

    public init(generator: StructuredGenerator) {
        self.generator = generator
    }

    /// Apple Foundation Models (iOS 26+ with Apple Intelligence).
    public static func appleOnDevice() -> LocalDraftEngine {
        // swiftlint:disable:next force_try
        let config = try! AIConfig(providers: [
            AIProviderConfig(id: "apple", kind: .apple, name: "Apple on-device", model: "system")
        ])
        return LocalDraftEngine(
            generator: StructuredGenerator(config: StaticAIConfigSource(config), registry: .standard())
        )
    }

    /// Calls the vendor directly with the token saved in Settings › Providers (bring your own key).
    /// Settings are read on every draft, so a new token or default applies immediately.
    public static func direct(settings: ProviderSettings) -> LocalDraftEngine {
        LocalDraftEngine(generator: StructuredGenerator(config: settings.configSource, registry: .standard()))
    }

    /// A scripted model, for previews, tests and the simulator without Apple Intelligence.
    public static func demo() -> LocalDraftEngine {
        var registry = AIProviderRegistry()
        registry.register(.fake) { config in
            FakeProvider(config: config, respond: DraftTicketTask.demoAnswer(for:), chunkSize: 6, delay: .milliseconds(20))
        }
        // swiftlint:disable:next force_try
        let config = try! AIConfig(providers: [AIProviderConfig(id: "demo", kind: .fake, name: "Demo", model: "demo")])
        return LocalDraftEngine(generator: StructuredGenerator(config: StaticAIConfigSource(config), registry: registry))
    }

    public func draft(_ request: DraftTicketRequest) -> AsyncThrowingStream<TicketFrame, any Error> {
        let events = generator.stream(DraftTicketTask(request), providerId: request.provider)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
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
