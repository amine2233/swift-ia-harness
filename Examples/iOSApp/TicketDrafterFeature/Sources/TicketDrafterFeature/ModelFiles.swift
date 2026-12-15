import Foundation

/// Local model files (GGUF for `llama`, `.mlmodelc` for `coreml`) imported into Application Support/Models.
public enum ModelFiles {
    public static var directory: URL {
        get throws {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Models", isDirectory: true)
        }
    }

    /// Copies a picked file/folder (security-scoped) into the app; returns its new location.
    public static func importModel(from url: URL) throws -> URL {
#if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
#endif
        let target = try directory.appendingPathComponent(url.lastPathComponent)
        let manager = FileManager.default
        try manager.createDirectory(at: try directory, withIntermediateDirectories: true)
        if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        try manager.copyItem(at: url, to: target)
        return target
    }
}
