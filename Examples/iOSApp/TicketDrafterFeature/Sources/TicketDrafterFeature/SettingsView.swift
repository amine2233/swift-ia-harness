#if canImport(SwiftUI)
import AIHarness
import SwiftUI

/// Settings › Providers: pick the default, open a provider to set its token.
public struct SettingsView: View {
    @Bindable var settings: ProviderSettings
    var skills: SkillSettings?
    var serverSkills: [ServerSkill]?
    @Binding var enabledServerSkills: Set<String>
    @State private var adding = false

    public init(
        settings: ProviderSettings,
        skills: SkillSettings? = nil,
        serverSkills: [ServerSkill]? = nil,
        enabledServerSkills: Binding<Set<String>> = .constant([])
    ) {
        self.settings = settings
        self.skills = skills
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

            if let skills {
                Section("Skills") {
                    NavigationLink {
                        SkillsSettingsView(skills: skills, serverSkills: serverSkills, enabledServerSkills: $enabledServerSkills)
                    } label: {
                        LabeledContent("Skills", value: "\(skills.selectedNames.count) on")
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
            ProviderDetailView(settings: settings, providerId: id)
        }
        .sheet(isPresented: $adding) {
            NavigationStack { ProviderDetailView(settings: settings, providerId: nil) }
        }
    }
}

/// Settings › Providers › <name>: model, base URL and the **Token**.
struct ProviderDetailView: View {
    @Bindable var settings: ProviderSettings
    let providerId: String?
    @Environment(\.dismiss) private var dismiss

    @State private var entry = ProviderEntry(id: "", kind: .openai, name: "", model: "")
    @State private var token = ""
    @State private var error: String?

    private static let kinds: [AIProviderKind] = [.anthropic, .openai, .gemini, .ollama, .apple]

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
                TextField("Model", text: $entry.model)
                    .plainTextInput()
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

            if let message = error ?? settings.lastError {
                Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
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
