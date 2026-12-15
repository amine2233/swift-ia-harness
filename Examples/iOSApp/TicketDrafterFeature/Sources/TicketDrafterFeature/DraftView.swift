#if canImport(SwiftUI)
import AIHarness
import SwiftUI
import TicketDraftKit

/// "Draft with AI": type an idea, watch the ticket being written, review it.
public struct DraftView: View {
    @Bindable var model: DraftModel
    var openSettings: () -> Void = {}
    var checkServer: () -> Void = {}
    @FocusState private var ideaFocused: Bool

    public init(model: DraftModel, openSettings: @escaping () -> Void = {}, checkServer: @escaping () -> Void = {}) {
        self.model = model
        self.openSettings = openSettings
        self.checkServer = checkServer
    }

    public var body: some View {
        Form {
            Section("Idea") {
                TextField("Describe the ticket in a sentence", text: $model.idea, axis: .vertical)
                    .lineLimit(2 ... 5)
                    .disabled(model.isRunning)
                    .focused($ideaFocused)
                HStack {
                    Button(model.isRunning ? "Drafting…" : "Draft with AI", systemImage: "sparkles") { model.start() }
                        .disabled(!model.canStart)
                    if model.isRunning {
                        Spacer()
                        Button("Cancel", role: .cancel) { model.cancel() }
                    }
                }
            }

            if model.phase != .idle {
                Section("Progress") { StageList(stages: model.stages, phase: model.phase) }
            }

            if let draft = model.draft {
                Section("Draft") { TicketCard(draft: draft) }
                if let provider = model.provider {
                    Section("Produced by") {
                        LabeledContent("Provider", value: provider)
                        if let usage = model.usage, !usage.summary.isEmpty { LabeledContent("Cost", value: usage.summary) }
                    }
                }
            } else if !model.preview.isEmpty {
                Section("Writing…") { PartialCard(partial: model.preview) }
            }

            if let failure = model.failure {
                Section {
                    FailureView(failure: failure) { action in
                        switch action {
                        case .retry: model.retry()
                        case .openSettings: openSettings()
                        case .checkServer: checkServer()
                        case .editInput: ideaFocused = true
                        }
                    }
                }
            }

            if !model.rawOutput.isEmpty {
                Section {
                    DisclosureGroup("Raw model output") {
                        Text(model.rawOutput).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
        .animation(.default, value: model.preview)
    }
}

/// What went wrong, what to do, and the buttons that help.
struct FailureView: View {
    let failure: DraftFailure
    let perform: (DraftFailure.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            if let suggestion = failure.suggestion {
                Text(suggestion).font(.callout).foregroundStyle(.secondary)
            }
            if let retryAfter = failure.retryAfter {
                Text("You can retry in \(Int(retryAfter.rounded(.up))) s.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                ForEach(failure.actions, id: \.self) { action in
                    Button(title(action), systemImage: icon(action)) { perform(action) }
                        .buttonStyle(.bordered)
                }
            }
            Text(failure.code).font(.caption2.monospaced()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    private func title(_ action: DraftFailure.Action) -> String {
        switch action {
        case .retry: "Retry"
        case .openSettings: "Settings"
        case .checkServer: "Server URL"
        case .editInput: "Edit idea"
        }
    }

    private func icon(_ action: DraftFailure.Action) -> String {
        switch action {
        case .retry: "arrow.clockwise"
        case .openSettings: "gearshape"
        case .checkServer: "network"
        case .editInput: "pencil"
        }
    }
}

struct StageList: View {
    let stages: [GenerationStage]
    let phase: DraftModel.Phase

    var body: some View {
        ForEach(GenerationStage.Step.allCases, id: \.self) { step in
            let last = stages.last { $0.step == step }
            HStack {
                Image(systemName: icon(for: step, reached: last != nil))
                    .foregroundStyle(last != nil ? Color.accentColor : .secondary)
                Text(title(step))
                if let detail = last?.detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let last { Text("\(last.elapsedMs) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
    }

    private func icon(for step: GenerationStage.Step, reached: Bool) -> String {
        if case .running(step) = phase { return "circle.dotted" }
        return reached ? "checkmark.circle.fill" : "circle"
    }

    private func title(_ step: GenerationStage.Step) -> String {
        switch step {
        case .resolve: "Pick provider"
        case .context: "Prepare prompt"
        case .wait: "Wait for model"
        case .stream: "Streaming"
        case .validate: "Validate"
        case .done: "Done"
        }
    }
}

struct TicketCard: View {
    let draft: TicketDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(draft.title).font(.headline)
                Spacer()
                Text(draft.priority.rawValue.capitalized).font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
                if let points = draft.points { Text("\(points) pts").font(.caption).foregroundStyle(.secondary) }
            }
            if let description = draft.description,
               let markdown = try? AttributedString(markdown: description, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                Text(markdown).font(.body)
            }
            ForEach(draft.acceptanceCriteria, id: \.self) { criterion in
                Label(criterion, systemImage: "checkmark.square").font(.callout)
            }
            if !draft.subtasks.isEmpty {
                Text("Sub-tasks").font(.subheadline.bold()).padding(.top, 4)
                ForEach(draft.subtasks, id: \.title) { subtask in
                    Label(subtask.title, systemImage: "arrow.turn.down.right").font(.callout)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct PartialCard: View {
    let partial: PartialTicketDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(partial.title ?? "…").font(.headline)
            if let description = partial.description { Text(description).foregroundStyle(.secondary) }
            ForEach(partial.acceptanceCriteria, id: \.self) { Label($0, systemImage: "square").font(.callout) }
            ForEach(partial.subtaskTitles, id: \.self) { Label($0, systemImage: "arrow.turn.down.right").font(.callout) }
        }
        .redacted(reason: partial.title == nil ? .placeholder : [])
    }
}

#Preview {
    NavigationStack {
        DraftView(model: DraftModel(engine: LocalDraftEngine.demo()))
            .navigationTitle("New ticket")
    }
}
#endif
