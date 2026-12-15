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
        case failed(String)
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
    private var task: Task<Void, Never>?

    public init(engine: any DraftEngine) {
        self.engine = engine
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

        reset()
        phase = .running(.resolve)
        let stream = engine.draft(DraftTicketRequest(idea: idea, existingTitles: existingTitles))
        task = Task { [weak self] in
            do {
                for try await frame in stream {
                    self?.apply(frame)
                }
                if let self, self.draft == nil, self.isRunning { self.phase = .failed("the model ended without a result") }
            } catch is CancellationError {
                self?.phase = .idle
            } catch {
                self?.phase = .failed((error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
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
            phase = .failed(error.message)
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
