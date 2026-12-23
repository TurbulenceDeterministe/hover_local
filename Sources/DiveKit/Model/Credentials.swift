import Foundation

/// Finds the H Models API key without ever logging it.
/// Order: the app's Vault → environment → `agent.credentialsFile` default → `.env.holo` / `.env`
/// next to the app (or the file its HOVER_CREDENTIALS_FILE points at), walking up from the bundle.
public enum Credentials {
    static let names = ["HOLO_API_KEY", "HAI_API_KEY"]

    public static func holoKey(searchFrom start: URL = Bundle.main.bundleURL) -> String? {
        key(names, searchFrom: start)
    }

    /// Any secret by its environment name, from the same places (for the settings window's status).
    public static func value(_ name: String, searchFrom start: URL = Bundle.main.bundleURL) -> String? {
        key([name], searchFrom: start)
    }

    /// The Gradium key (speech to text), from the same places.
    public static func gradiumKey(searchFrom start: URL = Bundle.main.bundleURL) -> String? {
        key(["GRADIUM_API_KEY"], searchFrom: start)
    }

    /// The ElevenLabs key (speech to text), from the same places.
    public static func elevenLabsKey(searchFrom start: URL = Bundle.main.bundleURL) -> String? {
        key(["ELEVENLABS_API_KEY", "ELEVEN_API_KEY"], searchFrom: start)
    }

    static func key(_ names: [String], searchFrom start: URL, includeVault: Bool = true) -> String? {
        if includeVault {
            for n in names { if let v = Vault.get(n) { return v } }
        }
        let env = ProcessInfo.processInfo.environment
        for n in names { if let v = env[n], !v.isEmpty { return v } }
        var files: [URL] = []
        if let path = Preferences.credentialsFile {
            files.append(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        var dir = start.hasDirectoryPath ? start : start.deletingLastPathComponent()
        if start.pathExtension == "app" { dir = start.deletingLastPathComponent() }
        for _ in 0..<4 {
            for name in [".env.holo", ".env"] {
                let file = dir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                if let pointer = read(file)["HOVER_CREDENTIALS_FILE"] {
                    files.append(URL(fileURLWithPath: (pointer as NSString).expandingTildeInPath))
                }
                files.append(file)
            }
            dir = dir.deletingLastPathComponent()
        }
        for file in files {
            let values = read(file)
            for n in names { if let v = values[n], !v.isEmpty { return v } }
        }
        return nil
    }

    public static func read(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            var key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export ") { key = String(key.dropFirst(7)) }
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f { value = String(value.dropFirst().dropLast()) }
            out[key] = value
        }
        return out
    }
}
