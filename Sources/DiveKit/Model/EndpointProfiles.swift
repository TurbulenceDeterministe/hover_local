import Foundation

/// A kind of model that can have several user-configured servers.
public enum EndpointRole: String, Sendable, CaseIterable {
    case stt, vision

    public var completionPath: String { self == .stt ? "/audio/transcriptions" : "/chat/completions" }
}

/// One saved server. The secret itself stays in the Vault under `credentialID`.
public struct EndpointProfile: Sendable, Equatable, Identifiable {
    public let role: EndpointRole
    public let id: String
    public let name: String
    public let model: String
    public let baseURL: String
    public let credentialID: String

    public init(
        role: EndpointRole, id: String, name: String, model: String, baseURL: String, credentialID: String? = nil
    ) {
        self.role = role
        self.id = id
        self.name = name
        self.model = model
        self.baseURL = baseURL
        self.credentialID = credentialID ?? "\(role.rawValue.uppercased())_API_KEY_\(id)"
    }

    /// The value stored in `speechEngine` for an STT profile.
    public var engineID: String {
        role == .stt && id == "whisper-gpu" ? id : "\(role.rawValue)-\(id)"
    }

    /// The chat-completions routing of a vision profile.
    public var modelProfile: ModelProfile? {
        guard role == .vision, let normalized = HoloModels.localEndpoint(baseURL), let url = URL(string: normalized) else { return nil }
        let tunnel = ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
        return ModelProfile(
            id: model, title: name, baseURL: url,
            toolChoice: Preferences.toolChoice ?? (tunnel ? "auto" : "required"),
            credentialID: credentialID.isEmpty ? nil : credentialID)
    }

    fileprivate var record: [String: String] {
        ["id": id, "name": name, "model": model, "baseURL": baseURL, "credentialID": credentialID]
    }

    fileprivate init?(role: EndpointRole, record: [String: String]) {
        guard let id = record["id"], let name = record["name"], let model = record["model"], let baseURL = record["baseURL"] else {
            return nil
        }
        self.init(
            role: role, id: id, name: name, model: model, baseURL: baseURL,
            credentialID: record["credentialID"] ?? "")
    }
}

/// Saved endpoints and the active profile of each role. Reads are live so a change applies to the next request.
public enum EndpointProfiles {
    public static func profiles(_ role: EndpointRole) -> [EndpointProfile] {
        var out = Preferences.endpointProfileRecords(role.rawValue).compactMap { EndpointProfile(role: role, record: $0) }
        if role == .stt, !out.contains(where: { $0.id == "whisper-gpu" }),
            Preferences.whisperURL != nil || Preferences.speechEngine == "whisper-gpu"
        {
            out.append(
                EndpointProfile(
                    role: .stt, id: "whisper-gpu", name: "Whisper large-v3 · GPU pod",
                    model: Preferences.whisperGPUModel,
                    baseURL: Preferences.whisperURL ?? "http://127.0.0.1:18004/v1", credentialID: ""))
        }
        return out
    }

    public static var activeSTT: EndpointProfile? {
        guard let engine = Preferences.speechEngine else { return nil }
        return profiles(.stt).first { $0.engineID == engine }
    }

    public static var activeVisionProfile: EndpointProfile? {
        guard let id = Preferences.visionProfileID else { return nil }
        return profiles(.vision).first { $0.id == id }
    }

    /// Nil means that image requests follow the chat model, as before vision profiles existed.
    public static var activeVision: ModelProfile? { activeVisionProfile?.modelProfile }

    public static func save(_ profile: EndpointProfile) {
        var all = profiles(profile.role)
        if let index = all.firstIndex(where: { $0.id == profile.id }) { all[index] = profile } else { all.append(profile) }
        store(all, role: profile.role)
    }

    public static func remove(role: EndpointRole, id: String) {
        let removed = profiles(role).first { $0.id == id }
        store(profiles(role).filter { $0.id != id }, role: role)
        if role == .stt, removed?.engineID == Preferences.speechEngine { Preferences.speechEngine = nil }
        if role == .vision, Preferences.visionProfileID == id { Preferences.visionProfileID = nil }
    }

    private static func store(_ profiles: [EndpointProfile], role: EndpointRole) {
        Preferences.setEndpointProfileRecords(profiles.map(\.record), role: role.rawValue)
        // Saving any STT profile migrates the former single Whisper setting, including its legacy profile.
        if role == .stt { Preferences.whisperURL = nil }
    }
}
