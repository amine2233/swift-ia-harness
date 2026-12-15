#if canImport(SwiftUI)
import AIHarnessClient
import Foundation
import SwiftUI

/// Picks the engine: the Vapor backend, a provider called directly with your token
/// (Settings › Providers › Token), Apple's on-device model, or the offline demo.
public struct RootView: View {
    public enum Source: String, CaseIterable, Identifiable {
        case server = "Server"
        case direct = "Direct (your token)"
        case onDevice = "On device"
        case demo = "Demo"
        public var id: String { rawValue }
    }

    @AppStorage("source") private var source: Source = .demo
    @AppStorage("serverURL") private var serverURL = "http://127.0.0.1:8080"
    @State private var model = DraftModel(engine: LocalDraftEngine.demo(), logger: AppLogging.shared.ai)
    @State private var serverError: String?
    @FocusState private var serverFieldFocused: Bool
    @State private var settings = ProviderSettings()
    @State private var skills = SkillSettings()
    @State private var mcp = MCPSettings()
    @State private var serverSkills: [ServerSkill]?
    @AppStorage("serverSkills") private var enabledServerSkillsRaw = ""
    @State private var showingSettings = false

    public init() {}

#if os(iOS)
    private static let leading = ToolbarItemPlacement.topBarLeading
#else
    private static let leading = ToolbarItemPlacement.navigation
#endif

    public var body: some View {
        NavigationStack {
            DraftView(
                model: model,
                openSettings: { showingSettings = true },
                checkServer: {
                    source = .server
                    serverFieldFocused = true
                }
            )
                .navigationTitle("New ticket")
                .toolbar {
                    ToolbarItem(placement: Self.leading) {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    }
                    ToolbarItem {
                        Menu {
                            Picker("Model", selection: $source) {
                                ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(source.rawValue, systemImage: "cpu")
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if source == .server {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Server URL", text: $serverURL)
                                .textFieldStyle(.roundedBorder)
                                .plainTextInput(url: true)
                                .focused($serverFieldFocused)
                            if let serverError {
                                Text(serverError).font(.caption).foregroundStyle(.red)
                            }
                        }
                        .padding()
                        .background(.bar)
                    }
                }
        }
        .sheet(isPresented: $showingSettings, onDismiss: updateEngine) {
            NavigationStack {
                SettingsView(
                    settings: settings, skills: skills, mcp: mcp,
                    serverSkills: source == .server ? serverSkills : nil,
                    enabledServerSkills: enabledServerSkills,
                    serverClient: source == .server ? serverClient : nil
                )
                    .toolbar { Button("Done") { showingSettings = false } }
            }
        }
        .task(id: serverURL) { await loadServerSkills() }
        .onAppear(perform: updateEngine)
        .onChange(of: source) { updateEngine() }
        .onChange(of: serverURL) { updateEngine() }
    }

    private var serverClient: GenerationClient? {
        guard case let .success(url) = RemoteDraftEngine.serverURL(serverURL) else { return nil }
        return GenerationClient(baseURL: url, logger: AppLogging.shared.ai)
    }

    private var enabledServerSkills: Binding<Set<String>> {
        Binding(
            get: { Set(enabledServerSkillsRaw.split(separator: ",").map(String.init)) },
            set: { enabledServerSkillsRaw = $0.sorted().joined(separator: ",") }
        )
    }

    /// The server's skills, for Settings › Skills in Server mode (silently empty when unreachable).
    private func loadServerSkills() async {
        guard case let .success(url) = RemoteDraftEngine.serverURL(serverURL) else { return }
        serverSkills = try? await GenerationClient(baseURL: url, logger: AppLogging.shared.ai).get("api/ai/skills")
    }

    private func updateEngine() {
        model.cancel()
        // skill names sent with each draft: the server's (Server mode) or the on-device catalog's
        // provider/model: chosen in Settings › Server model (Server mode), the Settings default otherwise
        model.choice = { [source] in
            guard source == .server else { return (nil, nil) }
            let defaults = UserDefaults.standard
            let provider = defaults.string(forKey: "serverProvider").flatMap { $0.isEmpty ? nil : $0 }
            let chosen = defaults.string(forKey: "serverModel").flatMap { $0.isEmpty ? nil : $0 }
            return (provider, provider == nil ? nil : chosen)
        }
        // read at draft time, so toggling a skill applies to the next draft
        model.skillNames = { [skills, source] in
            source == .server
                ? (UserDefaults.standard.string(forKey: "serverSkills") ?? "").split(separator: ",").map(String.init)
                : skills.selectedNames
        }
        serverError = nil
        let logger = AppLogging.shared.ai
        switch source {
        case .server:
            switch RemoteDraftEngine.serverURL(serverURL) {
            case let .success(url):
                model.engine = RemoteDraftEngine(baseURL: url, logger: logger)
            case let .failure(error):
                // keep the previous engine; drafting is blocked until the URL is fixed
                serverError = error.message
                model.engine = InvalidEngine(error: error)
            }
        case .direct:
            // reads Settings › Providers (and the Keychain) on every draft: a new token applies at once
            // MCP servers enabled per provider (Settings › Providers), remote ones on iOS
            model.engine = LocalDraftEngine.direct(settings: settings, mcp: mcp.source, logger: logger)
                .with { [skills] in await skills.catalog }
        case .onDevice:
            model.engine = LocalDraftEngine.appleOnDevice(logger: logger).with { [skills] in await skills.catalog }
        case .demo:
            model.engine = LocalDraftEngine.demo(logger: logger).with { [skills] in await skills.catalog }
        }
    }
}
#endif
