#if canImport(SwiftUI)
import AIHarness
import SwiftUI

/// Settings › MCP servers: the app's bundled servers and the user's own (remote on iOS).
struct MCPServersView: View {
    @Bindable var mcp: MCPSettings
    @State private var adding = false

    var body: some View {
        Form {
            Section {
                ForEach(mcp.names, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(name).font(.body.monospaced())
                            Text(mcp.isUserServer(name) ? "mine" : "app").font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 1).background(.tint.opacity(0.15), in: Capsule())
                        }
                        Text(mcp.spec(name)?.url ?? mcp.spec(name)?.command ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        if mcp.isUserServer(name) { Button("Delete", role: .destructive) { mcp.remove(name) } }
                    }
                }
                Button("Add server", systemImage: "plus") { adding = true }
            } header: {
                Text("Servers")
            } footer: {
                Text("Enable servers per provider in Settings › Providers. "
                    + (mcp.policy.allowStdio ? "" : "Only remote (HTTP) servers can be used on this device. ")
                    + "Tokens are stored in the Keychain.")
            }
            if let error = mcp.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
        .navigationTitle("MCP servers")
        .sheet(isPresented: $adding) { NavigationStack { MCPServerEditor(mcp: mcp) } }
    }
}

private struct MCPServerEditor: View {
    let mcp: MCPSettings
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = "https://"
    @State private var transport: MCPServerSpec.Transport = .http
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section("Server") {
                TextField("name (letters, digits, -)", text: $name).plainTextInput()
                TextField("URL", text: $url).plainTextInput(url: true)
                Picker("Transport", selection: $transport) {
                    Text("Streamable HTTP").tag(MCPServerSpec.Transport.http)
                    Text("SSE (legacy)").tag(MCPServerSpec.Transport.sse)
                }
            }
            Section {
                SecureField("Bearer token (optional)", text: $token).plainTextInput()
            } header: {
                Text("Authentication")
            } footer: {
                Text("Stored in the Keychain and sent as “Authorization: Bearer …”.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("New MCP server")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    do {
                        try mcp.save(name: name, url: url, transport: transport, secret: token.isEmpty ? nil : token)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .disabled(name.isEmpty || url.count < 10)
            }
        }
    }
}
#endif
