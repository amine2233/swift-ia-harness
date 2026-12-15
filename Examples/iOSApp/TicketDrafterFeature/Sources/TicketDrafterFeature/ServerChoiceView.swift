#if canImport(SwiftUI)
import AIHarness
import AIHarnessClient
import SwiftUI

/// A provider offered by the server (`GET /api/ai/providers`).
public struct ServerProvider: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    public let name: String
    public let model: String
    public let isDefault: Bool
    public let ready: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, name, model, ready
        case isDefault = "default"
    }
}

/// Settings › Server model: which of the server's providers and models drafts use.
struct ServerChoiceView: View {
    let client: GenerationClient
    @Binding var provider: String
    @Binding var model: String
    @State private var providers: [ServerProvider] = []
    @State private var models: [AIModelInfo] = []
    @State private var error: String?

    var body: some View {
        Form {
            Section("Provider") {
                Picker("Provider", selection: $provider) {
                    Text("Server default").tag("")
                    ForEach(providers) { item in
                        Text(item.ready ? item.name : "\(item.name) (no key)").tag(item.id)
                    }
                }
            }
            Section("Model") {
                Picker("Model", selection: $model) {
                    Text("Provider default").tag("")
                    ForEach(models) { item in
                        Text(item.displayName.map { "\($0) (\(item.id))" } ?? item.id).tag(item.id)
                    }
                }
                .disabled(provider.isEmpty)
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
        }
        .navigationTitle("Server model")
        .task { await loadProviders() }
        .task(id: provider) { await loadModels() }
    }

    private func loadProviders() async {
        do {
            providers = try await client.get("api/ai/providers")
            error = nil
        } catch {
            self.error = DraftFailure(error).message
        }
    }

    private func loadModels() async {
        guard !provider.isEmpty else { models = []; model = ""; return }
        do {
            models = try await client.get("api/ai/providers/\(provider)/models")
            if !model.isEmpty, !models.contains(where: { $0.id == model }) { model = "" }
            error = nil
        } catch {
            self.error = DraftFailure(error).message
        }
    }
}
#endif
