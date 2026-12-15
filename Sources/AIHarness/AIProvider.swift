import Foundation

/// What every vendor implements: a stream of events ending with `.done`.
public protocol AIProvider: Sendable {
    var config: AIProviderConfig { get }
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, any Error>
}

extension AIProvider {
    /// Folds the stream into its final result.
    public func complete(_ request: CompletionRequest) async throws -> CompletionResult {
        var usage = CompletionUsage()
        for try await event in stream(request) {
            switch event {
            case .text, .snapshot: continue
            case let .usage(reported): usage = reported
            case let .done(json, model): return CompletionResult(json: json, usage: usage, model: model)
            }
        }
        throw AIProviderError.badResponse("stream ended without a result")
    }
}

/// Maps a provider kind to an implementation; filled by the composition root.
///
/// A kind in `disabled` never registers: modules call `register`
/// unconditionally and a disabled provider is simply absent.
public struct AIProviderRegistry: Sendable {
    public typealias Factory = @Sendable (AIProviderConfig) -> any AIProvider
    private var factories: [AIProviderKind: Factory] = [:]
    private let disabled: Set<AIProviderKind>

    public init(disabled: Set<AIProviderKind> = []) {
        self.disabled = disabled
    }

    public mutating func register(_ kind: AIProviderKind, _ factory: @escaping Factory) {
        guard !disabled.contains(kind) else { return }

        factories[kind] = factory
    }

    /// A copy with `other`'s factories added (they win on conflicts).
    public func merging(_ other: AIProviderRegistry) -> AIProviderRegistry {
        var copy = self
        for (kind, factory) in other.factories where !disabled.contains(kind) {
            copy.factories[kind] = factory
        }
        return copy
    }

    public func make(_ config: AIProviderConfig) throws -> any AIProvider {
        guard let factory = factories[config.kind] else {
            throw AIProviderError.notConfigured(
                disabled.contains(config.kind)
                    ? "provider kind '\(config.kind.rawValue)' is disabled"
                    : "no implementation for kind '\(config.kind.rawValue)'"
            )
        }

        return factory(config)
    }

    public var kinds: [AIProviderKind] {
        factories.keys.sorted { $0.rawValue < $1.rawValue }
    }
}
