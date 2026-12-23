import DiveKit
import Foundation
import SwiftUI

/// State for the reusable STT and vision endpoint lists in setup and Settings.
@MainActor final class EndpointProfilesModel: ObservableObject {
    @Published private(set) var stt: [EndpointProfile] = []
    @Published private(set) var vision: [EndpointProfile] = []
    @Published private(set) var activeSTTID: String?
    @Published private(set) var activeVisionID: String?
    @Published private(set) var checks: [String: Vault.Check] = [:]
    @Published private(set) var checking: Set<String> = []

    @Published private(set) var editingRole: EndpointRole?
    @Published private(set) var editingID: String?
    @Published var name = ""
    @Published var endpoint = ""
    @Published var model = ""
    @Published var apiKey = ""
    @Published private(set) var formError: String?

    var onSTTChanged: (() -> Void)?
    var onVisionChanged: (() -> Void)?
    private var tasks: [String: Task<Void, Never>] = [:]

    init() { reload() }

    func reload() {
        stt = EndpointProfiles.profiles(.stt)
        vision = EndpointProfiles.profiles(.vision)
        activeSTTID = EndpointProfiles.activeSTT?.engineID
        activeVisionID = EndpointProfiles.activeVisionProfile?.id
    }

    func profiles(_ role: EndpointRole) -> [EndpointProfile] { role == .stt ? stt : vision }

    func isActive(_ profile: EndpointProfile) -> Bool {
        profile.role == .stt ? activeSTTID == profile.engineID : activeVisionID == profile.id
    }

    func beginAdd(_ role: EndpointRole) {
        editingRole = role
        editingID = nil
        name = ""
        endpoint = ""
        model = role == .stt ? "whisper-large-v3" : ""
        apiKey = ""
        formError = nil
    }

    func beginEdit(_ profile: EndpointProfile) {
        editingRole = profile.role
        editingID = profile.id
        name = profile.name
        endpoint = profile.baseURL
        model = profile.model
        apiKey = ""
        formError = nil
    }

    func cancelEditing() {
        editingRole = nil
        editingID = nil
        name = ""
        endpoint = ""
        model = ""
        apiKey = ""
        formError = nil
    }

    func save() {
        guard let role = editingRole else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            formError = "Enter a name for this profile"
            return
        }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            formError = "Enter the model identifier shown by your server"
            return
        }
        guard let baseURL = HoloModels.localEndpoint(endpoint, completionPath: role.completionPath) else {
            formError =
                role == .stt
                ? "Enter a valid HTTP(S) base URL, such as http://127.0.0.1:18004/v1"
                : "Enter a valid HTTP(S) base URL, such as http://127.0.0.1:8000/v1"
            return
        }

        let isNew = editingID == nil
        let id = editingID ?? UUID().uuidString
        let existing = profiles(role).first { $0.id == id }
        let wasActive = existing.map { isActive($0) } ?? false
        let generatedKey = "\(role.rawValue.uppercased())_API_KEY_\(id)"
        var credentialID = existing?.credentialID ?? generatedKey
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if credentialID.isEmpty, !key.isEmpty { credentialID = generatedKey }
        if !key.isEmpty || (!credentialID.isEmpty && Vault.has(credentialID)) {
            guard Vault.set(credentialID, key.isEmpty ? nil : key) else {
                formError = "Hover couldn’t save the API key on this Mac"
                return
            }
        }

        let profile = EndpointProfile(
            role: role, id: id, name: trimmedName, model: trimmedModel, baseURL: baseURL, credentialID: credentialID)
        EndpointProfiles.save(profile)
        if isNew { setActive(profile) }
        cancelEditing()
        reload()
        if isNew || wasActive { notify(role) }
        check(profile)
    }

    func select(_ profile: EndpointProfile) {
        setActive(profile)
        reload()
        notify(profile.role)
    }

    func useChatForVision() {
        Preferences.visionProfileID = nil
        reload()
        notify(.vision)
    }

    func remove(_ profile: EndpointProfile) {
        if !profile.credentialID.isEmpty, Vault.has(profile.credentialID) {
            guard Vault.set(profile.credentialID, nil) else {
                checks[profile.id] = .refused("Hover couldn’t remove the API key from this Mac")
                return
            }
        }
        tasks[profile.id]?.cancel()
        tasks[profile.id] = nil
        checking.remove(profile.id)
        checks.removeValue(forKey: profile.id)
        EndpointProfiles.remove(role: profile.role, id: profile.id)
        if isActive(profile) {
            if profile.role == .stt { Preferences.speechEngine = nil } else { Preferences.visionProfileID = nil }
        }
        reload()
        notify(profile.role)
    }

    func check(_ profile: EndpointProfile) {
        let id = profile.id
        tasks[id]?.cancel()
        checking.insert(id)
        checks[id] = nil
        let key = profile.credentialID.isEmpty ? nil : Credentials.value(profile.credentialID)
        let endpoint = HoloModels.localEndpoint(profile.baseURL, completionPath: profile.role.completionPath) ?? profile.baseURL
        tasks[id] = Task { [weak self] in
            let result = await Vault.checkLocal(endpoint: endpoint, key: key)
            guard !Task.isCancelled else { return }
            guard let self, self.profiles(profile.role).first(where: { $0.id == id }) == profile else { return }
            self.checking.remove(id)
            self.checks[id] = result
            self.tasks[id] = nil
        }
    }

    private func setActive(_ profile: EndpointProfile) {
        if profile.role == .stt { Preferences.speechEngine = profile.engineID } else { Preferences.visionProfileID = profile.id }
    }

    private func notify(_ role: EndpointRole) {
        if role == .stt { onSTTChanged?() } else { onVisionChanged?() }
    }
}
