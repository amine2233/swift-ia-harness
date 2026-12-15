#if canImport(SwiftUI)
import Foundation
import SwiftUI

/// Picks the engine: the Vapor backend, Apple's on-device model, or the offline demo.
public struct RootView: View {
    public enum Source: String, CaseIterable, Identifiable {
        case server = "Server"
        case onDevice = "On device"
        case demo = "Demo"
        public var id: String { rawValue }
    }

    @AppStorage("source") private var source: Source = .demo
    @AppStorage("serverURL") private var serverURL = "http://127.0.0.1:8080"
    @State private var model = DraftModel(engine: LocalDraftEngine.demo())

    public init() {}

    public var body: some View {
        NavigationStack {
            DraftView(model: model)
                .navigationTitle("New ticket")
                .toolbar {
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
                        TextField("Server URL", text: $serverURL)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .padding()
                            .background(.bar)
                    }
                }
        }
        .onAppear(perform: updateEngine)
        .onChange(of: source) { updateEngine() }
        .onChange(of: serverURL) { updateEngine() }
    }

    private func updateEngine() {
        model.cancel()
        switch source {
        case .server:
            model.engine = RemoteDraftEngine(baseURL: URL(string: serverURL) ?? URL(string: "http://127.0.0.1:8080")!)
        case .onDevice:
            model.engine = LocalDraftEngine.appleOnDevice()
        case .demo:
            model.engine = LocalDraftEngine.demo()
        }
    }
}
#endif
