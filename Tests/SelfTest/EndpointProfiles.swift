import Foundation
@testable import DiveKit

/// Two saved profiles per role, with simulated HTTP servers. No audio, image or key leaves this Mac.
@MainActor func endpointProfileChecks() async {
    let defaults = Preferences.store
    let keys = [
        "endpointProfiles.stt", "endpointProfiles.vision", "visionProfileID", "speechEngine", "whisperURL",
        "whisperGPUModel", "baseURL", "model",
    ]
    let saved = keys.map { ($0, defaults.object(forKey: $0)) }
    let oldSTTKey = ProcessInfo.processInfo.environment["STT_API_KEY_b"]
    let oldVisionKey = ProcessInfo.processInfo.environment["VISION_API_KEY_b"]
    defer {
        for (key, value) in saved { defaults.set(value, forKey: key) }
        if let oldSTTKey { setenv("STT_API_KEY_b", oldSTTKey, 1) } else { unsetenv("STT_API_KEY_b") }
        if let oldVisionKey { setenv("VISION_API_KEY_b", oldVisionKey, 1) } else { unsetenv("VISION_API_KEY_b") }
        ProfileServer.reset()
    }
    Preferences.setEndpointProfileRecords([], role: "stt")
    Preferences.setEndpointProfileRecords([], role: "vision")
    Preferences.visionProfileID = nil
    Preferences.whisperURL = nil
    defaults.set("whisper-large-v3", forKey: "whisperGPUModel")

    // The former single setting still works, including its default address, and migrates on save.
    Preferences.speechEngine = "whisper-gpu"
    check(EndpointProfiles.activeSTT?.baseURL == "http://127.0.0.1:18004/v1", "the legacy Whisper default still works")
    check(WhisperGPU.remote?.absoluteString == "http://127.0.0.1:18004/v1", "the legacy profile drives FinalWords")
    if let legacy = EndpointProfiles.activeSTT {
        EndpointProfiles.save(legacy)
        check(Preferences.whisperURL == nil && EndpointProfiles.profiles(.stt).count == 1, "saving migrates legacy Whisper")
    }

    Preferences.setEndpointProfileRecords([], role: "stt")
    Preferences.speechEngine = nil
    let sttA = EndpointProfile(
        role: .stt, id: "a", name: "STT A", model: "whisper-a", baseURL: "http://127.0.0.1:8101/v1")
    let sttB = EndpointProfile(
        role: .stt, id: "b", name: "STT B", model: "whisper-b", baseURL: "http://127.0.0.1:8102/v1")
    EndpointProfiles.save(sttA)
    EndpointProfiles.save(sttB)
    Preferences.speechEngine = sttB.engineID
    check(EndpointProfiles.profiles(.stt).count == 2 && EndpointProfiles.activeSTT == sttB, "two STT profiles and an active choice")
    check(WhisperGPU.remote?.port == 8102 && WhisperGPU.remoteModel == "whisper-b", "the active STT profile drives transcription")
    setenv("STT_API_KEY_b", "stt-secret", 1)
    let sttRequest = WhisperGPU.remoteRequest(URL(string: sttB.baseURL)!, pcm: Data(), prompt: "", profile: sttB)
    let sttBody = String(decoding: sttRequest.httpBody ?? Data(), as: UTF8.self)
    check(
        sttRequest.value(forHTTPHeaderField: "Authorization") == "Bearer stt-secret"
            && sttBody.contains("name=\"model\"\r\n\r\nwhisper-b\r\n"),
        "each STT profile uses its own model and key")
    check(
        HoloModels.localEndpoint("http://127.0.0.1:8102/v1/audio/transcriptions", completionPath: "/audio/transcriptions")
            == "http://127.0.0.1:8102/v1",
        "a pasted transcription URL becomes its base URL")

    EndpointProfiles.remove(role: .stt, id: sttB.id)
    check(Preferences.speechEngine == nil && EndpointProfiles.activeSTT == nil, "removing the active STT profile clears its selection")

    let visionA = EndpointProfile(
        role: .vision, id: "a", name: "Vision A", model: "vision-a", baseURL: "http://127.0.0.1:8111/v1")
    let visionB = EndpointProfile(
        role: .vision, id: "b", name: "Vision B", model: "vision-b", baseURL: "http://127.0.0.1:8112/v1")
    EndpointProfiles.save(visionA)
    EndpointProfiles.save(visionB)
    Preferences.visionProfileID = visionB.id
    Preferences.baseURL = "http://127.0.0.1:8200/v1"
    Preferences.model = "chat-model"
    setenv("VISION_API_KEY_b", "vision-secret", 1)
    check(EndpointProfiles.profiles(.vision).count == 2, "two vision profiles")
    check(
        EndpointProfiles.activeVision?.id == "vision-b" && EndpointProfiles.activeVision?.credentialID == "VISION_API_KEY_b",
        "the active vision profile has its own model and credential")

    let client = HoloClient(apiKey: "self-hosted", protocols: [ProfileServer.self])
    var options = HoloClient.Options()
    options.model = "chat-model"
    let textBody = client.body(messages: [.user("hello")], tools: [], options: options)
    check((textBody["model"] as? String) == "chat-model", "text-only requests stay on the chat model")
    let image = Message.user([.text("look"), .jpeg(Data([0xFF, 0xD8]))])
    let imageBody = client.body(messages: [image], tools: [], options: options)
    check((imageBody["model"] as? String) == "vision-b", "an image request uses the active vision model")

    ProfileServer.reset()
    do {
        for try await _ in client.stream(messages: [.user("hello")], tools: [], options: options) {}
    } catch { check(false, "the text request failed: \(error)") }
    ProfileServer.delay = 1.2  // long enough for a chat-model hedge, which must not start for an explicit profile
    let pool = ModelPool(["chat-model", "other-chat"])
    do {
        for try await _ in HedgedCall.stream(client: client, pool: pool, messages: [image], tools: [], options: options, hedge: true) {}
    } catch { check(false, "the vision request failed: \(error)") }
    let requests = ProfileServer.requests()
    check(requests.count == 2 && requests[0].url.port == 8200 && requests[1].url.port == 8112, "text and image use different endpoints, once each")
    check(requests.last?.authorization == "Bearer vision-secret", "the vision request carries its profile key")
    if let data = requests.last?.body, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        check((json["model"] as? String) == "vision-b", "the wire request names the vision model")
    } else {
        check(false, "the vision request has a JSON body")
    }
    EndpointProfiles.remove(role: .vision, id: visionB.id)
    check(Preferences.visionProfileID == nil && EndpointProfiles.activeVision == nil, "removing the active vision profile restores chat routing")
}

private final class ProfileServer: URLProtocol {
    struct Record: Sendable {
        let url: URL
        let authorization: String?
        let body: Data
    }

    nonisolated(unsafe) static var delay: TimeInterval = 0
    nonisolated(unsafe) private static var recorded: [Record] = []
    private static let lock = NSLock()

    static func requests() -> [Record] { lock.withLock { recorded } }
    static func reset() {
        lock.withLock {
            recorded = []; delay = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = stream.read(&chunk, maxLength: chunk.count)
                if count <= 0 { break }
                body.append(contentsOf: chunk.prefix(count))
            }
        }
        let record = Record(
            url: request.url!, authorization: request.value(forHTTPHeaderField: "Authorization"), body: body)
        let wait = Self.lock.withLock {
            Self.recorded.append(record)
            return Self.delay
        }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
