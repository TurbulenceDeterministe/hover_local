import Foundation

/// The Holo models of the key, each with its own requests-per-minute budget (tier_1: 30 per
/// model). Calls go to the best model that still has budget *before* the API refuses them, so
/// two models give 60 requests a minute instead of 30.
public final class ModelPool: @unchecked Sendable {
    public struct Status: Sendable { public let id: String; public let used: Int; public let limit: Int; public let firstTokenMs: Double }

    private struct Model {
        let id: String
        var limit: Int
        var calls: [TimeInterval] = []
        /// Moving average of the time to the first token, in ms.
        var firstToken: Double
        var blockedUntil: TimeInterval = 0
    }

    private let lock = NSLock()
    private var models: [Model]
    private let window: TimeInterval = 60

    /// In order of preference: the best agent first.
    public init(_ ids: [String], limit: Int = Preferences.rpm) {
        let guesses: [String: Double] = [HoloModels.main: 650, "holo4-27b": 650, "holo4-35b-a3b": 900]
        models = ids.map { Model(id: $0, limit: limit, firstToken: guesses[$0] ?? 900) }
    }

    public static func standard(primary: String, fallback: String) -> ModelPool {
        // A self-hosted server serves one model with no per-minute budget: no fallback, no race.
        if HoloModels.profile(primary).selfHosted || HoloClient.isSelfHosted { return ModelPool([primary], limit: 100_000) }
        var ids = [primary]
        if fallback != primary { ids.append(fallback) }
        for m in HoloModels.hosted where !ids.contains(m) { ids.append(m) }
        return ModelPool(ids)
    }

    /// For words that go straight to the user: the selected model, then only dense ones (never the rate-limit fallback).
    static func answering(primary: String) -> ModelPool {
        if HoloModels.profile(primary).selfHosted || HoloClient.isSelfHosted { return ModelPool([primary], limit: 100_000) }
        return ModelPool([primary] + HoloModels.dense.filter { $0 != primary })
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func available(_ m: Model, at t: TimeInterval) -> Bool {
        t >= m.blockedUntil && m.calls.filter { t - $0 < window }.count < m.limit
    }

    /// The best model with budget left, not in `excluding`.
    public func pick(excluding: Set<String> = [], preferred: String? = nil) -> String? {
        lock.withLock {
            let t = now()
            for i in models.indices { models[i].calls.removeAll { t - $0 >= window } }
            if let preferred, !excluding.contains(preferred),
                let model = models.first(where: { $0.id == preferred }), available(model, at: t)
            {
                return preferred
            }
            return models.first { !excluding.contains($0.id) && available($0, at: t) }?.id
        }
    }

    /// Seconds until some model has budget again.
    public func wait() -> TimeInterval {
        lock.withLock {
            let t = now()
            return models.map { m -> TimeInterval in
                let inWindow = m.calls.filter { t - $0 < window }.sorted()
                let budgetFree = inWindow.count < m.limit ? t : inWindow[inWindow.count - m.limit] + window
                return max(budgetFree, m.blockedUntil) - t
            }.min().map { max(0.05, $0) } ?? 1
        }
    }

    public func noteCall(_ id: String) {
        lock.withLock { if let i = models.firstIndex(where: { $0.id == id }) { models[i].calls.append(now()) } }
    }

    public func recordFirstToken(_ id: String, ms: Double) {
        lock.withLock {
            if let i = models.firstIndex(where: { $0.id == id }) { models[i].firstToken = models[i].firstToken * 0.7 + ms * 0.3 }
        }
    }

    public func firstToken(_ id: String) -> Double {
        lock.withLock { models.first { $0.id == id }?.firstToken ?? 900 }
    }

    /// A 429: the model is out of budget. Learns the real limit from the message ("allowed RPM: 30").
    public func markLimited(_ id: String, retryAfter: Double?, message: String) {
        lock.withLock {
            guard let i = models.firstIndex(where: { $0.id == id }) else { return }
            if let r = message.range(of: #"allowed RPM: (\d+)"#, options: .regularExpression),
                let n = Int(message[r].split(separator: " ").last ?? "")
            {
                models[i].limit = n
            }
            models[i].blockedUntil = now() + (retryAfter ?? 5)
        }
    }

    public func status() -> [Status] {
        lock.withLock {
            let t = now()
            return models.map { Status(id: $0.id, used: $0.calls.filter { t - $0 < window }.count, limit: $0.limit, firstTokenMs: $0.firstToken) }
        }
    }
}

/// One Holo call raced across models: it starts on the pool's best model; if no token has come
/// back after a normal delay (a slow or stuck server), the same request also starts on the next
/// model, and whichever answers first wins (the other is cancelled). A refused call (429) moves
/// on to the next model at once. Only the winner's events come out.
public enum HedgedCall {
    public struct Outcome: Sendable { public var model = ""; public var hedged = false; public var attempts = 0 }

    public static func stream(
        client: HoloClient, pool: ModelPool, messages: [Message], tools: [[String: Any]],
        options: HoloClient.Options, hedge: Bool = true, preferred: String? = nil,
        onModel: (@Sendable (Outcome) -> Void)? = nil
    ) -> AsyncThrowingStream<HoloClient.Event, Error> {
        var options = options
        options.resolve(messages: messages)
        let (out, continuation) = AsyncThrowingStream.makeStream(of: HoloClient.Event.self)
        if let profile = options.profile {
            // An explicit endpoint serves one model: no chat-model race, budget fallback or H fallback.
            options.model = profile.id
            let task = Task {
                do {
                    var reported = false
                    for try await event in client.stream(messages: messages, tools: tools, options: options) {
                        if case .firstByte = event { continue }
                        if !reported {
                            reported = true
                            onModel?(Outcome(model: profile.id, hedged: false, attempts: 1))
                        }
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled { continuation.finish() } else { continuation.finish(throwing: error) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
            return out
        }
        let resolvedOptions = options
        let race = Race()
        @Sendable func launch(_ model: String, hedged: Bool) {
            pool.noteCall(model)
            var o = resolvedOptions; o.model = model
            let t0 = ProcessInfo.processInfo.systemUptime
            let index = race.add()
            let task = Task {
                do {
                    for try await event in client.stream(messages: messages, tools: tools, options: o) {
                        if case .firstByte = event { continue }
                        guard race.claim(index) else { return }  // another model already answers
                        if race.firstEvent(index) {
                            pool.recordFirstToken(model, ms: (ProcessInfo.processInfo.systemUptime - t0) * 1000)
                            onModel?(Outcome(model: model, hedged: hedged, attempts: race.count))
                        }
                        continuation.yield(event)
                    }
                    if race.claim(index) { continuation.finish() }
                } catch {
                    if Task.isCancelled { return }
                    if case HoloClient.HoloError.rateLimited(let after, let message) = error { pool.markLimited(model, retryAfter: after, message: message) }
                    if race.isWinner(index) { continuation.finish(throwing: error); return }
                    // Not answering yet: try another model now, or give up if none is left.
                    if race.failed(index), let next = pool.pick(excluding: race.tried) {
                        race.try(next); launch(next, hedged: false)
                    } else if race.allDone {
                        continuation.finish(throwing: error)
                    }
                }
            }
            race.set(task, at: index)
        }
        guard let first = pool.pick(preferred: preferred) else {
            continuation.finish(throwing: HoloClient.HoloError.rateLimited(retryAfter: pool.wait(), "every Holo model is at its per-minute limit"))
            return out
        }
        race.try(first)
        launch(first, hedged: false)
        if hedge {
            let delay = max(0.8, pool.firstToken(first) * 1.6 / 1000)
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                guard !Task.isCancelled, !race.answered, let second = pool.pick(excluding: race.tried) else { return }
                race.try(second)
                launch(second, hedged: true)
            }
            race.setTimer(timer)
        }
        continuation.onTermination = { _ in race.cancelAll() }
        return out
    }

    /// Shared state of one race.
    final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [Task<Void, Never>?] = []
        private var timer: Task<Void, Never>?
        private var winner: Int?
        private var seenFirst = Set<Int>()
        private var failures = Set<Int>()
        private var attempts = Set<String>()
        var tried: Set<String> { lock.withLock { attempts } }
        var count: Int { lock.withLock { tasks.count } }
        var answered: Bool { lock.withLock { winner != nil } }
        var allDone: Bool { lock.withLock { winner == nil && failures.count == tasks.count } }
        func add() -> Int {
            lock.withLock {
                tasks.append(nil); return tasks.count - 1
            }
        }
        func set(_ t: Task<Void, Never>, at i: Int) { lock.withLock { tasks[i] = t } }
        func setTimer(_ t: Task<Void, Never>) { lock.withLock { timer = t } }
        func `try`(_ model: String) { _ = lock.withLock { attempts.insert(model) } }
        /// The first stream to produce a token wins; the others are cancelled.
        func claim(_ i: Int) -> Bool {
            let (won, losers): (Bool, [Task<Void, Never>]) = lock.withLock {
                if let winner { return (winner == i, []) }
                winner = i
                timer?.cancel()
                return (true, tasks.enumerated().filter { $0.offset != i }.compactMap(\.element))
            }
            losers.forEach { $0.cancel() }
            return won
        }
        func firstEvent(_ i: Int) -> Bool { lock.withLock { seenFirst.insert(i).inserted } }
        func isWinner(_ i: Int) -> Bool { lock.withLock { winner == i } }
        func failed(_ i: Int) -> Bool {
            lock.withLock {
                failures.insert(i); return winner == nil
            }
        }
        func cancelAll() { let all = lock.withLock { tasks + [timer] }; all.forEach { $0?.cancel() } }
    }
}
