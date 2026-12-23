import Foundation

/// Holo (H Company Models API, OpenAI-compatible chat completions) with streamed function calls.
///
/// Speed choices:
/// - One URLSession kept warm (`warmUp()` opens TLS before the first request, and ramps TCP up with one
///   large request the server turns down), so a request reuses a connection that is already at full speed.
/// - `stream: true`, and every tool call is handed out the moment its JSON arguments close,
///   so the first action can run while the model is still writing the next one.
public final class HoloClient: @unchecked Sendable {
    /// The OpenAI-compatible base URL: `defaults write io.holodive.agent baseURL URL`, else HOLO_BASE_URL (environment or
    /// `.env.holo`), else the H Models API. A self-hosted vLLM needs no H key and has no per-minute limit.
    /// H's Models API: the server that took the key (`HServer`).
    public static var defaultBaseURL: String { HServer.current.base }
    private static let externalURL = Credentials.key(
        ["HOLO_BASE_URL"], searchFrom: Bundle.main.bundleURL, includeVault: false)
    private static var savedURL: String? { Preferences.baseURL ?? externalURL }
    public static var baseURL: URL { server(savedURL) }
    static func server(_ saved: String?) -> URL { saved.flatMap(HoloModels.url) ?? URL(string: defaultBaseURL)! }
    /// True when calls go to a self-hosted server rather than the H Models API.
    public static var isSelfHosted: Bool { savedURL.flatMap(HoloModels.url) != nil }
    /// A complete local configuration: a custom server and the identifier of the model it serves.
    public static var hasLocalModel: Bool {
        guard isSelfHosted, let model = Preferences.model else { return false }
        return HoloModels.profile(model).selfHosted
    }
    /// Either an H account or a local model can answer requests.
    public static var isConfigured: Bool { Credentials.holoKey() != nil || hasLocalModel }
    public static var endpoint: URL { baseURL.appendingPathComponent("chat/completions") }
    static var hEndpoint: URL { URL(string: defaultBaseURL + "/chat/completions")! }
    /// The key for a self-hosted server (HOLO_BASE_KEY), never the H key: that one goes to H only.
    private static let externalSelfHostedKey = Credentials.key(
        [Vault.localModelKey], searchFrom: Bundle.main.bundleURL, includeVault: false)
    static var selfHostedKey: String { Vault.get(Vault.localModelKey) ?? externalSelfHostedKey ?? "none" }
    /// While a self-hosted server is unreachable and an H key is available, calls go to the H Models API for a minute.
    public static let hFallbackModel = Preferences.hFallbackModel
    /// The server of a model that has its own (an endpoint override):
    /// its calls go there even when the app talks to the H Models API, which does not serve it. Nil for H models.
    public static func modelServer(_ model: String) -> URL? {
        let profile = HoloModels.profile(model)
        return profile.selfHosted ? profile.baseURL : nil
    }
    private static let downLock = NSLock()
    nonisolated(unsafe) private static var downUntil: [String: Date] = [:]
    public static func isDown(_ url: URL) -> Bool { downLock.withLock { Date() < (downUntil[url.host ?? ""] ?? .distantPast) } }
    static func markDown(_ url: URL) { downLock.withLock { downUntil[url.host ?? ""] = Date().addingTimeInterval(60) } }
    private static let credentialLock = NSLock()
    nonisolated(unsafe) private static var externalCredentials: [String: String?] = [:]

    /// The H key goes to H's own servers only; another server gets its own key, then the general self-hosted key.
    static func key(for url: URL, hKey: String, credentialID: String? = nil) -> String {
        if let host = url.host, host == "hcompany.ai" || host.hasSuffix(".hcompany.ai") { return hKey }
        if let credentialID {
            if let key = Vault.get(credentialID) { return key }
            return credentialLock.withLock {
                if let cached = externalCredentials[credentialID] { return cached ?? "none" }
                let key = Credentials.key([credentialID], searchFrom: Bundle.main.bundleURL, includeVault: false)
                externalCredentials.updateValue(key, forKey: credentialID)
                return key ?? "none"
            }
        }
        return selfHostedKey
    }
    /// Calls that went to the H Models API instead (for benches and logs).
    nonisolated(unsafe) private static var fallbacks = 0
    public static var fallbackCount: Int { downLock.withLock { fallbacks } }
    static func countFallback() { downLock.withLock { fallbacks += 1 } }
    static func unreachable(_ error: Error) -> Bool {
        if let u = error as? URLError {
            return [
                .cannotConnectToHost, .timedOut, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .badServerResponse,
                .resourceUnavailable,
            ].contains(u.code)
        }
        if case HoloError.http(let status, _) = error { return status >= 500 || status == 404 }
        return false
    }

    public struct Options: Sendable {
        public enum Role: Sendable { case chat, vision }

        public var model = "holo4-35b-a3b"
        public var thinking = false
        public var temperature: Double?
        public var maxTokens = 1024
        /// Dense models only: low, medium or xhigh (how long it thinks when thinking is on).
        public var reasoningEffort: String?
        /// When the consumer stops early (a dropped speculation, a hedge that lost, a stopped task), let the
        /// HTTP response run to its end instead of cancelling it: cancelling mid-stream cost the next call
        /// about 0.5 s (measured), letting it finish 0.03-0.29 s.
        public var letFinish = false
        /// Names the call in network metrics ("step", "spec", "judge").
        public var tag = "call"
        /// The one tool this call may use, by name (a call that can only answer). nil: the server's usual choice.
        public var onlyTool: String?
        /// One conversation's id, sent to the H Models API as `x-session-id`: its gateway then serves every call
        /// of the conversation from the same replica, whose prefix cache holds the conversation so far.
        /// Without it, each call goes to any replica and usually finds nothing cached.
        public var session: String?
        /// Set from the message content. A vision profile is explicit and bypasses model pooling and H fallback.
        public var role: Role?
        public var profile: ModelProfile?
        public init() {}

        mutating func resolve(messages: [Message]) {
            if role == nil { role = messages.contains(where: \.hasImage) ? .vision : .chat }
            resolveProfile()
        }

        mutating func resolve(payload: [String: Any]) {
            if role == nil { role = Self.hasImage(payload) ? .vision : .chat }
            resolveProfile()
        }

        private mutating func resolveProfile() {
            guard role == .vision else { return }
            if let profile {
                model = profile.id
                return
            }
            guard let vision = EndpointProfiles.activeVision else { return }
            model = vision.id
            profile = vision
        }

        private static func hasImage(_ payload: [String: Any]) -> Bool {
            guard let messages = payload["messages"] as? [[String: Any]] else { return false }
            return messages.contains { message in
                guard let parts = message["content"] as? [[String: Any]] else { return false }
                return parts.contains { ($0["type"] as? String) == "image_url" }
            }
        }
    }

    /// Network timings of one request, from URLSession's task metrics.
    public struct NetMetrics: Sendable {
        public var tag = "", model = ""
        public var proto = "", reused = false, cancelled = false
        /// Connection set-up, if a new connection was opened.
        public var connectMs: Double?, tlsMs: Double?
        /// Request sent → first response byte (network plus the server's queue and prefill).
        public var ttfbMs: Double?
        /// Request sent → last byte.
        public var totalMs: Double?
        /// Client side, before the request goes out: building the JSON body (`buildMs`), then waiting for a
        /// free connection and the URL loading system (`queueMs`, fetch start → request start).
        public var buildMs: Double?, queueMs: Double?, uploadMs: Double?
    }
    /// Called once per request when its metrics are known (at the end of the response, or on cancel).
    nonisolated(unsafe) public static var onMetrics: (@Sendable (NetMetrics) -> Void)?

    final class MetricsDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let tag: String, model: String, buildMs: Double
        init(tag: String, model: String, buildMs: Double) { self.tag = tag; self.model = model; self.buildMs = buildMs }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let t = metrics.transactionMetrics.last, let sink = HoloClient.onMetrics else { return }
            func ms(_ a: Date?, _ b: Date?) -> Double? { guard let a, let b else { return nil }; return b.timeIntervalSince(a) * 1000 }
            var m = NetMetrics(tag: tag, model: model)
            m.proto = t.networkProtocolName ?? "?"
            m.reused = t.isReusedConnection
            m.cancelled = (task.error as? URLError)?.code == .cancelled
            m.connectMs = ms(t.connectStartDate, t.connectEndDate)
            m.tlsMs = ms(t.secureConnectionStartDate, t.secureConnectionEndDate)
            m.ttfbMs = ms(t.requestStartDate, t.responseStartDate)
            m.totalMs = ms(t.requestStartDate, t.responseEndDate)
            m.buildMs = buildMs
            m.queueMs = ms(t.fetchStartDate, t.requestStartDate)
            m.uploadMs = ms(t.requestStartDate, t.requestEndDate)
            sink(m)
        }
    }

    public struct ToolCall: Sendable, Equatable {
        public let id: String
        public let name: String
        /// The raw JSON arguments, replayed verbatim in the history.
        public let arguments: String

        public init(id: String, name: String, arguments: String) {
            self.id = id
            self.name = name
            self.arguments = arguments
        }

        public var args: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
        }
    }

    public struct Usage: Sendable, Equatable {
        public var prompt = 0, cached = 0, completion = 0
    }

    public enum Event: Sendable {
        /// First bytes of the response body.
        case firstByte
        case reasoning(String)
        case content(String)
        /// Display-only prefix of a direct answer. Never an executable tool call.
        case answerPreview(String)
        case toolCall(ToolCall)
        case done(finish: String?, usage: Usage?)
        /// The self-hosted server could not be reached: this call went to the H Models API.
        case fellBack
    }

    public enum HoloError: Error, LocalizedError {
        case http(Int, String)
        /// 429: the per-model requests-per-minute limit of the key's tier.
        case rateLimited(retryAfter: Double?, String)
        case noKey
        public var errorDescription: String? {
            switch self {
            case .http(let code, let message): return "Holo \(code): \(message)"
            case .rateLimited(_, let message): return "Holo 429: \(message)"
            case .noKey: return "Open Settings and connect an H account or a local model to continue."
            }
        }
    }

    let key: String
    let session: URLSession

    /// TCP starts every connection slowly. To a far server (Europe to us-west-2, ~0.16 s per round trip) the first
    /// screenshot request (250 KB) on a fresh connection took 0.78 s and the second 0.32 s, against 0.17 s once the
    /// connection had carried half a megabyte (measured 19 Dec). So the warm-up also sends one 512 KB request that the
    /// server turns down at once (an unknown model: no GPU time, nothing billed); the connection then stays at full speed
    /// through the 20 s keep-alive (checked after 60 s idle). `defaults write io.holodive.agent warmRamp -bool NO`
    /// turns it off.
    static let rampBody: Data =
        (try? JSONSerialization.data(withJSONObject: [
            "model": "hover-warmup", "max_tokens": 1,
            "messages": [["role": "user", "content": String(repeating: "x", count: 512 * 1024)]],
        ])) ?? Data()
    static var rampOn: Bool { Preferences.warmRamp }
    private let rampLock = NSLock()
    private var lastLarge: [String: TimeInterval] = [:]  // host: uptime of the last large request sent there
    private var ramping: Set<String> = []  // hosts with a warm-up under way

    /// `protocols`: simulated answers, for the self-tests.
    public init(apiKey: String, protocols: [AnyClass] = []) {
        key = apiKey
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if !protocols.isEmpty { config.protocolClasses = protocols }
        session = URLSession(configuration: config)
    }

    /// Opens TLS connections ahead of the first real request, two at once so a call that starts while another
    /// is still streaming (a speculation left to finish, a hedge) does not pay a handshake; then ramps one up (`ramp`).
    public func warmUp(connections: Int = 2) async {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("models"))
        request.setValue("Bearer \(Self.isSelfHosted ? Self.selfHostedKey : key)", forHTTPHeaderField: "Authorization")
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, connections) { group.addTask { [session] in _ = try? await session.data(for: request) } }
        }
        await ramp(Self.isSelfHosted ? Self.endpoint : Self.hEndpoint)
    }

    /// Sends the 512 KB warm-up (`rampBody`) to `url` unless a large request went to its host in the last minute.
    public func ramp(_ url: URL) async {
        guard Self.rampOn else { return }
        let host = url.host ?? ""
        let go: Bool = rampLock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard !ramping.contains(host), now - (lastLarge[host] ?? -1e9) > 60 else { return false }
            ramping.insert(host); lastLarge[host] = now
            return true
        }
        guard go else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(url == Self.hEndpoint ? key : Self.key(for: url, hKey: key))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.rampBody
        _ = try? await session.data(for: request)
        rampLock.withLock { _ = ramping.remove(host) }
    }

    /// A request first waits (at most 1.5 s) for a warm-up still under way to its host: sent alongside it, the request
    /// would open a second, cold connection (the servers speak HTTP/1.1).
    func afterRamp(_ url: URL) async {
        let host = url.host ?? ""
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        while rampLock.withLock({ ramping.contains(host) }), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        rampLock.withLock { lastLarge[host] = ProcessInfo.processInfo.systemUptime }
    }

    public func body(messages: [Message], tools: [[String: Any]], options: Options) -> [String: Any] {
        var options = options
        options.resolve(messages: messages)
        let profile = options.profile ?? HoloModels.profile(options.model)
        var body: [String: Any] = [
            "model": options.model,
            "messages": messages.map(\.json),
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": options.maxTokens,
            "temperature": options.temperature ?? (options.thinking ? 0.8 : 0.0),
            "chat_template_kwargs": ["enable_thinking": options.thinking],
        ]
        if options.thinking, let effort = options.reasoningEffort, HoloModels.dense.contains(options.model) { body["reasoning_effort"] = effort }
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = options.onlyTool.map { ["type": "function", "function": ["name": $0]] as Any } ?? profile.toolChoice
        }
        return body
    }

    /// Streams one completion. Cancelling the consuming task cancels the HTTP request, unless
    /// `options.letFinish`: then the response is read to its end and dropped.
    /// The conversation's id goes only to the H Models API, whose gateway pins a session to one replica.
    static func identify(_ request: inout URLRequest, session: String?, onH: Bool) {
        guard onH, let session, !session.isEmpty else { return }
        request.setValue(session, forHTTPHeaderField: "x-session-id")
    }

    public func stream(messages: [Message], tools: [[String: Any]], options: Options) -> AsyncThrowingStream<Event, Error> {
        var options = options
        options.resolve(messages: messages)
        return stream(body(messages: messages, tools: tools, options: options), options: options)
    }

    /// Streams the answer to a body built before (`RecordedRequest`).
    public func stream(_ payload: [String: Any], options: Options) -> AsyncThrowingStream<Event, Error> {
        var payload = payload
        var options = options
        options.resolve(payload: payload)
        if options.profile != nil { payload["model"] = options.model }
        let entered = ProcessInfo.processInfo.systemUptime
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Event.self)
        let task = Task { [session, key, self] in
            do {
                // Self-hosted first (its own key, a short idle timeout); if it cannot be reached before any byte
                // came back, the same request goes to the H Models API with an H model.
                // The server other than the H Models API, if any: the model's own or the configured self-hosted one.
                let alt: URL?
                if let profile = options.profile {
                    alt = profile.selfHosted ? profile.baseURL.appendingPathComponent("chat/completions") : nil
                } else {
                    alt =
                        Self.modelServer(options.model).map { $0.appendingPathComponent("chat/completions") }
                        ?? (Self.isSelfHosted ? Self.endpoint : nil)
                }
                func open(onH: Bool) async throws -> (URLSession.AsyncBytes, URLResponse) {
                    var body = payload
                    if onH && alt != nil { body["model"] = Self.hFallbackModel }
                    let isH = onH || alt == nil
                    let url = isH ? Self.hEndpoint : alt!
                    let inEurope = url.absoluteString.hasPrefix(HServer.europe.base)
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue(
                        "Bearer \(isH ? key : Self.key(for: url, hKey: key, credentialID: options.profile?.credentialID))",
                        forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    Self.identify(&request, session: options.session, onH: isH)
                    if !isH || inEurope { request.timeoutInterval = 15 }  // a cold server can take ~10 s
                    request.httpBody = try ToolJSON.body(body)
                    await self.afterRamp(url)
                    let built = (ProcessInfo.processInfo.systemUptime - entered) * 1000
                    let answer: (URLSession.AsyncBytes, URLResponse)
                    do {
                        answer = try await session.bytes(
                            for: request,
                            delegate: MetricsDelegate(
                                tag: options.tag, model: body["model"] as? String ?? options.model, buildMs: built))
                    } catch  where inEurope && Self.unreachable(error) && !Task.isCancelled {
                        HServer.leaveEurope()
                        return try await open(onH: onH)
                    }
                    let (bytes, response) = answer
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    // Europe is down or refuses the account: the same request goes to the US.
                    if inEurope && (status >= 500 || [401, 403, 404].contains(status)) {
                        HServer.leaveEurope()
                        return try await open(onH: onH)
                    }
                    // A self-hosted server that fails before any byte: the caller moves on.
                    if !isH && (status >= 500 || status == 404) { throw HoloError.http(status, "server error") }
                    return (bytes, response)
                }
                let (bytes, response): (URLSession.AsyncBytes, URLResponse)
                // A local-only configuration never sends the conversation to H: there is no H key to authenticate there.
                let canFallBack = options.profile == nil && key != "self-hosted"
                if let alt, !Self.isDown(alt) {
                    do { (bytes, response) = try await open(onH: false) } catch  where Self.unreachable(error) && canFallBack && !Task.isCancelled {
                        Self.markDown(alt)
                        Self.countFallback()
                        continuation.yield(.fellBack)
                        (bytes, response) = try await open(onH: true)
                    }
                } else if alt != nil, canFallBack {
                    Self.countFallback()
                    (bytes, response) = try await open(onH: true)
                } else {
                    (bytes, response) = try await open(onH: alt == nil)
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    var text = ""
                    for try await line in bytes.lines { text += line; if text.count > 600 { break } }
                    if status == 429 {
                        let after = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                        throw HoloError.rateLimited(retryAfter: after, Self.errorMessage(text))
                    }
                    throw HoloError.http(status, Self.errorMessage(text))
                }
                continuation.yield(.firstByte)
                var parser = HoloStreamParser()
                let inEurope = response.url?.absoluteString.hasPrefix(HServer.europe.base) == true
                let started = ProcessInfo.processInfo.systemUptime
                var pieces = 0
                for try await line in bytes.lines {
                    pieces += 1
                    if inEurope, HServer.tooSlow(pieces: pieces, seconds: ProcessInfo.processInfo.systemUptime - started) {
                        HServer.leaveEurope()  // from the next request on: this answer has begun
                    }
                    for event in parser.feed(line) { continuation.yield(event) }
                    if parser.finished { break }
                }
                for event in parser.finish() { continuation.yield(event) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let letFinish = options.letFinish
        continuation.onTermination = { _ in if !letFinish { task.cancel() } }
        return stream
    }

    static func errorMessage(_ body: String) -> String {
        if let data = body.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = json["detail"] as? String { return m }
            if let m = json["message"] as? String { return m }
        }
        return String(body.prefix(200))
    }
}

/// Server-sent chat-completion chunks → events. A tool call is emitted as soon as its
/// arguments parse as a complete JSON object, not at the end of the response.
public struct HoloStreamParser {
    private struct Partial { var id = "", name = "", arguments = "", emitted = false }
    private var calls: [Int: Partial] = [:]
    private var usage: HoloClient.Usage?
    private var finishReason: String?
    public private(set) var finished = false

    public init() {}

    public mutating func feed(_ line: String) -> [HoloClient.Event] {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { finished = true; return [] }
        guard let data = payload.data(using: .utf8),
            let chunk = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        var out: [HoloClient.Event] = []
        if let u = chunk["usage"] as? [String: Any] {
            var usage = HoloClient.Usage()
            usage.prompt = u["prompt_tokens"] as? Int ?? 0
            usage.completion = u["completion_tokens"] as? Int ?? 0
            usage.cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
            self.usage = usage
        }
        for choice in chunk["choices"] as? [[String: Any]] ?? [] {
            if let f = choice["finish_reason"] as? String { finishReason = f }
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if let r = (delta["reasoning"] ?? delta["reasoning_content"]) as? String, !r.isEmpty { out.append(.reasoning(r)) }
            if let c = delta["content"] as? String, !c.isEmpty { out.append(.content(c)) }
            for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
                let index = call["index"] as? Int ?? 0
                var p = calls[index] ?? Partial()
                if let id = call["id"] as? String, !id.isEmpty { p.id = id }
                if let fn = call["function"] as? [String: Any] {
                    if let n = fn["name"] as? String { p.name += n }
                    if let a = fn["arguments"] as? String { p.arguments += a }
                }
                if !p.emitted, !p.name.isEmpty, Self.isCompleteObject(p.arguments) {
                    p.emitted = true
                    out.append(.toolCall(.init(id: p.id.isEmpty ? "call_\(index)" : p.id, name: p.name, arguments: p.arguments)))
                } else if !p.emitted, index == 0, calls.count <= 1, p.name == "answer",
                    let preview = Self.answerPrefix(p.arguments)
                {
                    out.append(.answerPreview(preview))
                }
                calls[index] = p
            }
        }
        return out
    }

    /// End of stream: hand out calls whose arguments never closed cleanly, then `done`.
    public mutating func finish() -> [HoloClient.Event] {
        var out: [HoloClient.Event] = []
        for index in calls.keys.sorted() {
            guard var p = calls[index], !p.emitted, !p.name.isEmpty else { continue }
            p.emitted = true; calls[index] = p
            out.append(
                .toolCall(
                    .init(
                        id: p.id.isEmpty ? "call_\(index)" : p.id, name: p.name,
                        arguments: p.arguments.isEmpty ? "{}" : p.arguments)))
        }
        out.append(.done(finish: finishReason, usage: usage))
        return out
    }

    /// Close only the open JSON string in a copy. The decoder waits out split
    /// escapes and surrogate pairs. Never show raw JSON, other fields or reasoning.
    private static func answerPrefix(_ partial: String) -> String? {
        guard partial.utf8.count <= 16_384,
            let fields = try? JSONDecoder().decode([String: String].self, from: Data((partial + "\"}").utf8)),
            fields.count == 1, let text = fields["content"] ?? fields["text"]
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isCompleteObject(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), t.hasSuffix("}") else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) is [String: Any]
    }
}

// Separate from streaming tool generation. No provider fallback or additional
// remote inference when the caller uses a self-hosted model.
extension HoloClient {
    func selectionEvidence(
        request: String, proposal: String, options: [String],
        model: String = HoloModels.main
    ) async -> SelectionEvidence? {
        guard !Task.isCancelled, !Self.isSelfHosted else { return nil }
        var r = URLRequest(url: Self.endpoint, timeoutInterval: 2)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            r.httpBody = try SelectionEvidence.body(request: request, proposal: proposal, options: options, model: model)
            let (data, response) = try await session.data(for: r)
            guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return SelectionEvidence.parse(data)
        } catch { return nil }
    }
}
