import Foundation

/// `speechEngine whisper-gpu`: Whisper large-v3 on a GPU pod behind an OpenAI-compatible endpoint (vLLM,
/// `POST …/audio/transcriptions`), `whisperURL` (default http://127.0.0.1:18004/v1).
/// ElevenLabs is then off; Parakeet, when it is on this Mac, still shows
/// the words as they come, and the pod's Whisper gives the final words of every utterance up to 30 s.
public enum WhisperGPU {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    /// The selected OpenAI-compatible STT profile, including the migrated `whisper-gpu` one.
    public static var profile: EndpointProfile? { EndpointProfiles.activeSTT }

    /// The active STT endpoint (…/v1), or nil when another speech engine is selected.
    public static var remote: URL? {
        guard let profile, let base = HoloModels.localEndpoint(profile.baseURL, completionPath: "/audio/transcriptions") else { return nil }
        return URL(string: base)
    }
    /// The served model name on the active endpoint.
    public static var remoteModel: String { profile?.model ?? Preferences.whisperGPUModel }

    /// Whether the pod answers. It may still be loading: retried for about 15 s (then listening does not start).
    public static func start() async -> Bool {
        guard let profile, let remote else { return false }
        for _ in 0..<30 {
            var request = URLRequest(url: remote.appendingPathComponent("models")); request.timeoutInterval = 3
            authorize(&request, remote, profile: profile)
            if ((try? await session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200 { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    /// 16 kHz mono 16-bit PCM → text. `prompt` biases the vocabulary.
    public static func transcribe(pcm: Data, prompt: String) async throws -> String {
        guard let profile, let remote else { return "" }
        let (data, _) = try await session.data(for: remoteRequest(remote, pcm: pcm, prompt: prompt, profile: profile))
        let text = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["text"] as? String ?? ""
        return clean(text)
    }

    /// The OpenAI-style transcription request for the GPU endpoint (multipart: the clip as WAV, model, language, prompt).
    static func remoteRequest(_ base: URL, pcm: Data, prompt: String, profile: EndpointProfile? = nil) -> URLRequest {
        let boundary = "hover-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", profile?.model ?? Preferences.whisperGPUModel)
        field("response_format", "json")
        field("temperature", "0")
        if let language = SpokenLanguage.chosen { field("language", language) }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"u.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav(pcm))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var request = URLRequest(url: base.appendingPathComponent("audio/transcriptions"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        authorize(&request, base, profile: profile)
        return request
    }

    /// H's key stays on H hosts; every custom profile uses only its own Vault entry elsewhere.
    static func authorize(_ request: inout URLRequest, _ base: URL, profile: EndpointProfile? = nil) {
        if let host = base.host, host == "hcompany.ai" || host.hasSuffix(".hcompany.ai") {
            if let key = Credentials.holoKey() { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            return
        }
        guard let profile, !profile.credentialID.isEmpty, let key = Credentials.value(profile.credentialID), !key.isEmpty, key != "none" else {
            return
        }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    static func wav(_ pcm: Data, rate: Int = 16_000) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + pcm.count)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }

    /// Whisper's well-known inventions on silence or noise come out as nothing.
    static func clean(_ text: String) -> String {
        let t = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = t.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let inventions = ["amara.org", "thank you for watching", "[music]", "(music)"]
        if inventions.contains(where: { key.contains($0) }) || !t.contains(where: \.isLetter) { return "" }
        return t
    }
}
