#if canImport(SwiftUI)
import HarnessLogging
import Logging
import SwiftUI

/// Settings › Logs: the latest lines from memory, live, plus the log file to share.
public struct LogsView: View {
    let logging: AppLogging
    @State private var minimum: Logger.Level = .info
    @State private var confirmClear = false

    public init(logging: AppLogging = .shared) {
        self.logging = logging
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let entries = logging.buffer.entries.filter { $0.level >= minimum }.reversed()
            List {
                Section {
                    Picker("Level", selection: $minimum) {
                        ForEach([Logger.Level.debug, .info, .warning, .error], id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if let problem = logging.fileProblem {
                        Label("File logging disabled: \(problem)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                if entries.isEmpty {
                    ContentUnavailableView("No log lines", systemImage: "text.alignleft")
                }
                ForEach(Array(entries)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.level.rawValue.uppercased()).font(.caption2.bold()).foregroundStyle(color(entry.level))
                            Text(entry.source).font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            Text(entry.date, format: .dateTime.hour().minute().second()).font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.message).font(.callout)
                        if !entry.metadata.isEmpty {
                            Text(entry.metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .navigationTitle("Logs")
        .toolbar {
            if let file = logging.file {
                ShareLink(item: file.url) { Label("Share log file", systemImage: "square.and.arrow.up") }
                    .simultaneousGesture(TapGesture().onEnded { file.flush() })
            }
            Button("Clear", systemImage: "trash", role: .destructive) { confirmClear = true }
        }
        .confirmationDialog("Clear the logs?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                logging.buffer.clear()
                logging.file?.clear()
            }
        }
    }

    private func color(_ level: Logger.Level) -> Color {
        switch level {
        case .trace, .debug: .secondary
        case .info, .notice: .blue
        case .warning: .orange
        case .error, .critical: .red
        }
    }
}
#endif
