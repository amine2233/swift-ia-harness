import AIHarness
import AIHarnessWire
import Foundation
import Observation
import TicketDraftKit

/// The screen's state: idea in, a live preview while the model types, the
/// validated draft (or an error) out, plus what the run cost.
@MainActor
@Observable
public final class DraftModel {
    public enum Phase: Equatable {
        case idle
        case running(GenerationStage.Step)
        case finished
        case failed(DraftFailure)
    }

    public var idea = ""
    public private(set) var phase: Phase = .idle
    public private(set) var preview = PartialTicketDraft()
    public private(set) var draft: TicketDraft?
    public private(set) var provider: String?
    public private(set) var usage: CompletionUsage?
    public private(set) var stages: [GenerationStage] = []
    /// Raw model output, for a "details" disclosure.
    public private(set) var rawOutput = ""

    public var engine: any DraftEngine
    /// Skill names sent with each draft (Settings › Skills).
    public var skillNames: @MainActor () -> [String] = { [] }
    /// Provider id and model sent with each draft (nil = the engine's defaults).
    public var choice: @MainActor () -> (provider: String?, model: String?) = { (nil, nil) }
    private var task: Task<Void, Never>?
    private var lastRequest: DraftTicketRequest?
    private let log: ScopedAILogger

    public init(engine: any DraftEngine, logger: any AILogger = NoopAILogger()) {
        self.engine = engine
        self.log = logger.scoped("TicketDrafter.DraftModel")
    }

    public var failure: DraftFailure? {
        if case let .failed(failure) = phase { return failure }
        return nil
    }

    public var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    public var canStart: Bool {
        !isRunning && !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func start(existingTitles: [String] = []) {
        guard canStart else { return }

        let (provider, chosenModel) = choice()
        let request = DraftTicketRequest(
            idea: idea, existingTitles: existingTitles, provider: provider, skills: skillNames(), model: chosenModel
        )
        do {
            try request.validate() // same rules as the server: no round trip for an obviously bad input
        } catch {
            fail(error)
            return
        }
        run(request)
    }

    /// Runs the last request again (after a transient failure or a settings change).
    public func retry() {
        guard !isRunning, let lastRequest else { return }
        run(lastRequest)
    }

    private func run(_ request: DraftTicketRequest) {
        reset()
        lastRequest = request
        phase = .running(.resolve)
        let stream = engine.draft(request)
        task = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard !Task.isCancelled else { break }
                    self?.apply(frame)
                }
                if let self, self.draft == nil, self.isRunning {
                    self.fail(ErrorDTO(code: "INCOMPLETE_STREAM", message: "the model ended without a result", retryable: true))
                }
            } catch is CancellationError {
                self?.phase = .idle
            } catch {
                self?.fail(error)
            }
        }
    }

    private func fail(_ error: any Error) {
        let failure = DraftFailure(error)
        log.warning("draft failed", ["code": failure.code, "message": failure.message])
        phase = .failed(failure)
    }

    public func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    func apply(_ frame: TicketFrame) {
        switch frame {
        case let .stage(stage):
            stages.append(stage)
            phase = .running(stage.step)
        case let .text(text):
            rawOutput += text.delta
        case let .partial(partial):
            preview = partial
        case let .usage(reported):
            usage = reported
        case let .result(result):
            draft = result.output
            provider = "\(result.provider) · \(result.model)"
            usage = result.usage
            phase = .finished
        case let .error(error):
            fail(error)
        }
    }

    private func reset() {
        task?.cancel()
        preview = PartialTicketDraft()
        draft = nil
        provider = nil
        usage = nil
        stages = []
        rawOutput = ""
    }
}

extension CompletionUsage {
    /// "$0.0031 (≈) · 120 → 80 tokens"
    public var summary: String {
        var parts: [String] = []
        if let costUSD { parts.append(String(format: "$%.4f", costUSD) + (estimated ? " (≈)" : "")) }
        if inputTokens != nil || outputTokens != nil {
            parts.append("\(inputTokens.map(String.init) ?? "?") → \(outputTokens.map(String.init) ?? "?") tokens")
        }
        return parts.joined(separator: " · ")
    }
}
