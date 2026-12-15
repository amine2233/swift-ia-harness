#if canImport(SwiftUI)
import AIHarness
import AIHarnessAnyLanguageModel
import AIHarnessClient
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Providers: pick the default, open a provider to set its token.
public struct SettingsView: View {
    @Bindable var settings: ProviderSettings
    var skills: SkillSettings?
    var mcp: MCPSettings?
    var serverSkills: [ServerSkill]?
    @Binding var enabledServerSkills: Set<String>
    /// The server to pick a provider/model from (Server mode only).
    var serverClient: GenerationClient?
    @AppStorage("serverProvider") private var serverProvider = ""
    @AppStorage("serverModel") private var serverModel = ""
    @State private var adding = false

    public init(
        settings: ProviderSettings,
        skills: SkillSettings? = nil,
        mcp: MCPSettings? = nil,
        serverSkills: [ServerSkill]? = nil,
        enabledServerSkills: Binding<Set<String>> = .constant([]),
        serverClient: GenerationClient? = nil
    ) {
        self.serverClient = serverClient
        self.settings = settings
        self.skills = skills
        self.mcp = mcp
        self.serverSkills = serverSkills
        self._enabledServerSkills = enabledServerSkills
    }

    public var body: some View {
        Form {
            Section {
                ForEach(settings.providers) { entry in
                    NavigationLink(value: entry.id) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.name)
                                Text(entry.model).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if entry.needsToken {
                                Label(
                                    settings.hasToken(entry.id) ? "Token set" : "No token",
                                    systemImage: settings.hasToken(entry.id) ? "key.fill" : "key.slash"
                                )
                                .labelStyle(.iconOnly)
                                .foregroundStyle(settings.hasToken(entry.id) ? Color.green : Color.orange)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { settings.remove(settings.providers[index].id) }
                }
                Button("Add provider", systemImage: "plus") { adding = true }
            } header: {
                Text("Providers")
            } footer: {
                Text("Used by the “Direct” model source: the app calls the provider with your own token. "
                    + "Tokens are stored in the Keychain on this device only.")
            }

            Section("Default") {
                Picker("Draft with", selection: $settings.defaultProviderId) {
                    ForEach(settings.providers) { Text($0.name).tag(Optional($0.id)) }
                }
            }

            if let serverClient {
                Section("Server") {
                    NavigationLink {
                        ServerChoiceView(client: serverClient, provider: $serverProvider, model: $serverModel)
                    } label: {
                        LabeledContent("Model", value: serverModel.isEmpty ? (serverProvider.isEmpty ? "Server default" : serverProvider) : serverModel)
                    }
                }
            }

            if let skills {
                Section("Skills") {
                    NavigationLink {
                        SkillsSettingsView(skills: skills, serverSkills: serverSkills, enabledServerSkills: $enabledServerSkills)
                    } label: {
                        LabeledContent("Skills", value: "\(skills.selectedNames.count) on")
                    }
                }
            }

            if let mcp {
                Section("Tools") {
                    NavigationLink {
                        MCPServersView(mcp: mcp)
                    } label: {
                        LabeledContent("MCP servers", value: "\(mcp.names.count)")
                    }
                }
            }

            Section("Diagnostics") {
                NavigationLink("Logs") { LogsView() }
            }

            if let error = settings.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Settings")
        .navigationDestination(for: String.self) { id in
            ProviderDetailView(settings: settings, providerId: id, mcp: mcp)
        }
        .sheet(isPresented: $adding) {
            NavigationStack { ProviderDetailView(settings: settings, providerId: nil, mcp: mcp) }
        }
    }
}

/// Settings › Providers › <name>: model, base URL and the **Token**.
struct ProviderDetailView: View {
    @Bindable var settings: ProviderSettings
    let providerId: String?
    var mcp: MCPSettings?
    @Environment(\.dismiss) private var dismiss

    @State private var entry = ProviderEntry(id: "", kind: .openai, name: "", model: "")
    @State private var models: [AIModelInfo] = []
    @State private var loadingModels = false
    @State private var token = ""
    @State private var error: String?

    /// HTTP kinds always; in-process kinds (mlx, llama, coreml, apple_pcc) only when this build compiled them
    /// (traits set in this package's Package.swift — see DocC › Swift versions, platforms and traits).
    private static let kinds: [AIProviderKind] = [.anthropic, .openai, .gemini, .ollama, .huggingface, .openrouter, .litellm, .apple]
        + AIHarnessFeatures.optionalKinds
    @State private var importingModel = false

    var body: some View {
        Form {
            Section("Provider") {
                if providerId == nil {
                    TextField("Id (a-z, 0-9, _)", text: $entry.id)
                        .plainTextInput()
                    Picker("Kind", selection: $entry.kind) {
                        ForEach(Self.kinds, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                TextField("Name", text: $entry.name)
                HStack {
                    TextField("Model", text: $entry.model)
                        .plainTextInput()
                    if !models.isEmpty {
                        Menu {
                            ForEach(models) { model in
                                Button(model.displayName.map { "\($0) (\(model.id))" } ?? model.id) { entry.model = model.id }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                    }
                    Button {
                        Task { await fetchModels() }
                    } label: {
                        if loadingModels { ProgressView() } else { Image(systemName: "arrow.down.circle") }
                    }
                    .disabled(providerId == nil || loadingModels)
                    .accessibilityLabel("Fetch available models")
                }
                if [.llama, .coreML].contains(entry.kind) {
                    Button("Import model file…", systemImage: "square.and.arrow.down") { importingModel = true }
                    Text(entry.kind == .llama ? "A .gguf file, copied into the app; the model field becomes its path."
                        : "A compiled .mlmodelc folder, copied into the app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField("Base URL (optional)", text: Binding(
                    get: { entry.baseURL ?? "" },
                    set: { entry.baseURL = $0.isEmpty ? nil : $0 }
                ))
                .plainTextInput(url: true)
                TextField("Timeout in seconds (optional)", value: $entry.timeoutSeconds, format: .number)
#if os(iOS)
                    .keyboardType(.numberPad)
#endif
            }

            if entry.needsToken || !token.isEmpty || settings.hasToken(entry.id) {
                Section {
                    SecureField(
                        settings.maskedToken(for: entry.id).map { "Saved: \($0) — type to replace" } ?? "Paste your API key",
                        text: $token
                    )
                    .plainTextInput()
                    if settings.hasToken(entry.id) {
                        Button("Remove token", role: .destructive) { settings.removeToken(for: entry.id) }
                    }
                } header: {
                    Text("Token")
                } footer: {
                    Text("Saved in the Keychain when you tap Save, and used from the next draft on. "
                        + "To change it, paste a new one and Save; leave it empty to keep the current one.")
                }
            }

            if let mcp, !mcp.names.isEmpty, entry.kind.supportsMCPTools {
                Section {
                    ForEach(mcp.names, id: \.self) { name in
                        Toggle(name, isOn: Binding(
                            get: { entry.mcpServers.contains(name) },
                            set: { on in
                                if on { entry.mcpServers.append(name) } else { entry.mcpServers.removeAll { $0 == name } }
                            }
                        ))
                    }
                } header: {
                    Text("MCP servers")
                } footer: {
                    Text("Tools this provider may call while drafting. Saved with the provider.")
                }
            }

            if let message = error ?? settings.lastError {
                Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
        .fileImporter(isPresented: $importingModel, allowedContentTypes: [.data, .folder]) { result in
            do {
                entry.model = try ModelFiles.importModel(from: result.get()).path
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        .navigationTitle(providerId == nil ? "New provider" : entry.name)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(entry.id.isEmpty || entry.model.isEmpty)
            }
            if providerId == nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onAppear {
            if let providerId, let existing = settings.provider(providerId) { entry = existing }
        }
    }

    /// Asks the provider which models it offers (uses the saved token).
    private func fetchModels() async {
        loadingModels = true
        defer { loadingModels = false }
        do {
            models = try await settings.availableModels(for: entry.id)
            error = nil
        } catch {
            self.error = DraftFailure(error).message
        }
    }

    private func save() {
        do {
            if entry.name.isEmpty { entry.name = entry.id }
            try settings.save(entry)
            if !token.isEmpty { settings.setToken(token, for: entry.id) }
            token = ""
            error = nil
            if providerId == nil { dismiss() }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}

extension View {
    /// Ids, model names, URLs and tokens: no autocorrection or capitalisation (iOS keyboard tweaks only on iOS).
    func plainTextInput(url: Bool = false) -> some View {
#if os(iOS)
        self.textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(url ? .URL : .default)
#else
        self.autocorrectionDisabled()
#endif
    }
}

#Preview {
    NavigationStack { SettingsView(settings: ProviderSettings(tokens: InMemoryTokenStore(["anthropic": "sk-ant-1234567890"]))) }
}
#endif
