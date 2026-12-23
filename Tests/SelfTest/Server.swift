import Foundation
@testable import DiveKit

/// Stands in for every server: notes the request, then answers `status`, or fails like a lost connection. Nothing leaves this Mac.
final class SimulatedServer: URLProtocol {
    nonisolated(unsafe) static var status: Int?
    /// Another answer from H's European server: a status, or 0 for a lost connection.
    nonisolated(unsafe) static var europe: Int?
    nonisolated(unsafe) private static var hosts: [String] = []
    private static let lock = NSLock()
    /// The servers asked since the last call.
    static func asked() -> [String] {
        lock.withLock {
            defer { hosts = [] }
            return hosts
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.withLock { Self.hosts.append(request.url!.host!) }
        let special = request.url!.host! == "api.eu.hcompany.ai" ? Self.europe : nil
        guard let status = special ?? Self.status, status != 0 else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"error":{"message":"simulated"}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Everything goes to the H server that took the key, whatever earlier versions saved. When Europe fails, the US answers; when the US fails, Hover says so.
@MainActor func serverChecks() async {
    let european = "https://api.eu.hcompany.ai/v1", local = "http://127.0.0.1:8000/v1"
    check(
        [european, european + "/", "https://API.EU.hcompany.ai/v1", "https://api.hcompany.ai/v1", "", nil].allSatisfy {
            HoloClient.server($0).absoluteString == HoloClient.defaultBaseURL
        }
            && HoloModels.url(european) == nil, "a saved server of H is ignored: the key decides")
    await serverChoiceChecks()
    check(HoloClient.server(local + "/").absoluteString == local, "a self-hosted server still counts")

    guard !HoloClient.isSelfHosted else { return }
    // What earlier versions saved, for this process only.
    UserDefaults.standard.register(defaults: ["region": "eu", "acceptedRegion": "eu"])
    let client = HoloClient(apiKey: "hk-test", protocols: [SimulatedServer.self])
    for (status, said) in [
        (nil, "Can’t reach H’s server. Check your connection and try again."), (503, "H’s server is unavailable right now. Try again in a moment."),
        (403, "This H account doesn’t have access to H Models."), (401, "The H API key was refused."),
    ] as [(Int?, String)] {
        SimulatedServer.status = status
        var message = ""
        do {
            let pool = ModelPool(HoloModels.hosted, limit: 10)
            for try await _ in HedgedCall.stream(client: client, pool: pool, messages: [.user("Hello")], tools: [], options: .init(), hedge: false) {}
        } catch { message = Agent.describe(error) }
        let asked = SimulatedServer.asked()
        check(message == said, "say what happened: \(message)")
        check(asked == HoloModels.hosted.map { _ in "api.hcompany.ai" }, "every model is tried, on the US server only: \(asked)")
        _ = try? await Decide.yes("Ready?", client: client)
        await HoloClient(apiKey: "hk-test", protocols: [SimulatedServer.self]).warmUp()
        let others = SimulatedServer.asked()
        check(others.count == 4 && Set(others) == ["api.hcompany.ai"], "so are a yes or no question and the warm-up: \(others)")
    }

    // An account that Europe accepted: Europe first, then the US until Europe has had time to recover.
    let saved = Preferences.server
    defer { Preferences.server = saved; SimulatedServer.europe = nil; HServer.leaveEurope(for: 0) }
    Preferences.server = HServer.europe.rawValue
    HServer.leaveEurope(for: 0)
    let european27B = HoloModels.profile(HoloModels.hosted[0])
    check(HServer.current == .europe && !HoloClient.isSelfHosted && !european27B.selfHosted, "H's European server is not a self-hosted one")
    func ask() async -> [String] {
        do { for try await _ in client.stream(messages: [.user("Hello")], tools: [], options: .init()) {} } catch {}
        return SimulatedServer.asked()
    }
    for problem in [0, 503, 401, 403, 404] {
        HServer.leaveEurope(for: 0)
        SimulatedServer.status = 200
        SimulatedServer.europe = problem
        let first = await ask(), second = await ask()
        check(first == ["api.eu.hcompany.ai", "api.hcompany.ai"], "Europe fails (\(problem)): the US answers the same request: \(first)")
        check(second == ["api.hcompany.ai"], "then the US alone, without asking Europe again: \(second)")
        check(!european27B.selfHosted, "a profile made before the change is still H's")
    }
    HServer.leaveEurope(for: 0)
    SimulatedServer.europe = 200
    let back = await ask()
    check(back == ["api.eu.hcompany.ai"], "Europe again once it had time to recover: \(back)")
    SimulatedServer.europe = 429
    let limited = await ask()
    check(limited == ["api.eu.hcompany.ai"] && HServer.current == .europe, "a rate limit is not an outage: \(limited)")
    check(
        HServer.tooSlow(pieces: 11, seconds: 3) && !HServer.tooSlow(pieces: 300, seconds: 3) && !HServer.tooSlow(pieces: 1, seconds: 0.5),
        "a server too slow to work with")

    // A local-only configuration has no H credential, so a failure must not send the conversation to H.
    let defaults = Preferences.store
    let oldBase = defaults.string(forKey: "baseURL"), oldModel = defaults.string(forKey: "model")
    defer {
        defaults.set(oldBase, forKey: "baseURL"); defaults.set(oldModel, forKey: "model")
        SimulatedServer.status = nil
    }
    Preferences.baseURL = local
    Preferences.model = "hover-self-test-local"
    SimulatedServer.status = 0
    let localClient = HoloClient(apiKey: "self-hosted", protocols: [SimulatedServer.self])
    var options = HoloClient.Options()
    options.model = "hover-self-test-local"
    do {
        for try await _ in localClient.stream(messages: [.user("Hello")], tools: [], options: options) {}
    } catch {}
    check(SimulatedServer.asked() == ["127.0.0.1"], "a local-only failure never falls back to H")
}

/// Europe answers once for a key; no answer decides nothing.
private func serverChoiceChecks() async {
    for (status, expected) in [
        (200, .europe), (401, .us), (403, .us), (404, .us), (429, nil), (503, nil), (nil, nil),
    ] as [(Int?, HServer?)] {
        var asked: [String] = []
        let found = await HServer.probe(key: "hk-test") { request in
            asked.append(request.url!.host!)
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer hk-test", "the key goes in a header")
            guard let status else { throw URLError(.timedOut) }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        check(found == expected && asked == ["api.eu.hcompany.ai"], "Europe answered \(status ?? 0): \(String(describing: found))")
    }
    let saved = Preferences.server
    Preferences.server = nil
    check(HServer.current == .us, "the US until Europe has accepted the key")
    Preferences.server = saved
}
