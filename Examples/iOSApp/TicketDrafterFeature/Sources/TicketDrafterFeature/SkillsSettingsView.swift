#if canImport(SwiftUI)
import AIHarnessSkills
import SwiftUI
import UniformTypeIdentifiers

/// A skill offered by the server (`GET /api/ai/skills`).
public struct ServerSkill: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    public let description: String
    public let origin: String
    public let isDefault: Bool
    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description, origin
        case isDefault = "default"
    }
}

/// Settings › Skills: bundled and personal skills, which ones apply, and the rules.
struct SkillsSettingsView: View {
    @Bindable var skills: SkillSettings
    /// The server's skills when drafting goes through the server (nil otherwise).
    let serverSkills: [ServerSkill]?
    @Binding var enabledServerSkills: Set<String>

    @State private var editing: Skill?
    @State private var creating = false
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        Form {
            if let serverSkills {
                Section {
                    ForEach(serverSkills) { skill in
                        Toggle(isOn: serverBinding(skill)) {
                            SkillRow(name: skill.name, description: skill.description,
                                     badge: skill.isDefault ? "always" : "server")
                        }
                        .disabled(skill.isDefault)
                    }
                } header: {
                    Text("Server skills")
                } footer: {
                    Text("Used in Server mode. “always” skills are applied by the server to every draft.")
                }
            }

            Section {
                ForEach(skills.skills) { skill in
                    Toggle(isOn: localBinding(skill)) {
                        SkillRow(name: skill.name, description: skill.description,
                                 badge: skill.origin == .user ? "mine" : "app")
                    }
                    .disabled(skill.origin == .user && !skills.policy.allowUserSkills)
                    .swipeActions {
                        if skill.origin == .user {
                            Button("Delete", role: .destructive) { skills.delete(skill.name) }
                            Button("Edit") { editing = skill }
                        }
                    }
                }
                Button("New skill", systemImage: "plus") { creating = true }
                Button("Import SKILL.md", systemImage: "square.and.arrow.down") { importing = true }
            } header: {
                Text("On-device skills")
            } footer: {
                Text("Used by the Direct, On device and Demo modes. App skills ship with the app; yours are stored on this device.")
            }

            Section("Rules") {
                Toggle("Allow my own skills", isOn: $skills.policy.allowUserSkills)
                Stepper("At most \(skills.policy.maxSkills) skills per draft", value: $skills.policy.maxSkills, in: 1 ... 16)
            }

            if let message = error ?? skills.lastError {
                Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Skills")
        .sheet(isPresented: $creating) { NavigationStack { SkillEditor(skills: skills, skill: nil) } }
        .sheet(item: $editing) { skill in NavigationStack { SkillEditor(skills: skills, skill: skill) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try skills.importSkill(from: url)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func localBinding(_ skill: Skill) -> Binding<Bool> {
        Binding(
            get: { skills.enabled.contains(skill.name) },
            set: { on in if on { skills.enabled.insert(skill.name) } else { skills.enabled.remove(skill.name) } }
        )
    }

    private func serverBinding(_ skill: ServerSkill) -> Binding<Bool> {
        Binding(
            get: { skill.isDefault || enabledServerSkills.contains(skill.name) },
            set: { on in if on { enabledServerSkills.insert(skill.name) } else { enabledServerSkills.remove(skill.name) } }
        )
    }
}

private struct SkillRow: View {
    let name: String
    let description: String
    let badge: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).font(.body.monospaced())
                Text(badge).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.tint.opacity(0.15), in: Capsule())
            }
            if !description.isEmpty { Text(description).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Create or edit a personal skill.
private struct SkillEditor: View {
    let skills: SkillSettings
    let skill: Skill?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section("Skill") {
                TextField("name (a-z, 0-9, -)", text: $name)
                    .plainTextInput()
                    .disabled(skill != nil)
                TextField("When to use it", text: $description, axis: .vertical)
            }
            Section("Instructions (markdown)") {
                TextEditor(text: $instructions).frame(minHeight: 180).font(.callout.monospaced())
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(skill == nil ? "New skill" : skill!.name)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    do {
                        try skills.save(name: name, description: description, instructions: instructions)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .disabled(name.isEmpty || instructions.isEmpty)
            }
        }
        .onAppear {
            if let skill {
                name = skill.name
                description = skill.description
                instructions = skill.instructions
            }
        }
    }
}
#endif
