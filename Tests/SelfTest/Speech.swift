import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// Voice gate: key clicks never start speech; a held voice does; a far voice does not once the user's level is known.
@MainActor func voiceGateChecks() async {
    // The microphone: opened again when it goes quiet or changes, and reported lost rather than shown as listening.
    do {
        var h = CaptureHealth(now: 100)
        h.heard(at: 101)
        check(h.check(now: 103, intact: true) == .fine, "sound keeps coming: nothing to do")
        check(h.check(now: 105, intact: true) == .reopen, "no buffers for a while: open it again")
        check(h.check(now: 106, intact: true) == .fine, "the reopened microphone gets time to start")
        h.heard(at: 107)
        check(h.check(now: 107.5, intact: false) == .reopen, "another device or a stopped engine: at once")
        h.heard(at: 108)
        var steps: [CaptureHealth.Step] = []
        for i in 0...CaptureHealth.attempts { steps.append(h.check(now: 109 + Double(i), intact: false)) }
        check(steps.dropLast().allSatisfy { $0 == .reopen } && steps.last == .lost, "after several failures it is lost")
    }

    do {
        func run(_ gate: inout VoiceGate, _ x: [Float]) -> Bool {
            var started = false
            x.withUnsafeBufferPointer { buf in
                var i = 0
                while i < buf.count {
                    let n = min(800, buf.count - i); if gate.feed(UnsafeBufferPointer(rebasing: buf[i..<(i + n)]), rate: 16_000) == .start { started = true };
                    i += n
                }
            }
            return started
        }
        func room(_ s: Double) -> [Float] { (0..<Int(s * 16_000)).map { _ in Float.random(in: -0.0015...0.0015) } }
        func voice(_ s: Double, _ amp: Float) -> [Float] {
            (0..<Int(s * 16_000)).map { i in
                let t = Float(i) / 16_000;
                return amp * (sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 360 * t) + 0.3 * sin(2 * .pi * 540 * t)) * (0.6 + 0.4 * sin(2 * .pi * 4 * t))
            }
        }
        var clicks = room(1.0)
        for k in stride(from: 1_000, to: 15_000, by: 2_200) { for j in 0..<80 { clicks[k + j] += Float.random(in: -1...1) * 0.3 * exp(-Float(j) / 30) } }
        let suite = "Hover.VoiceTest." + UUID().uuidString
        let isolated = UserDefaults(suiteName: suite)!
        defer { isolated.removePersistentDomain(forName: suite) }
        check(VoiceIO.wantsEchoCancellation(isolated), "filter Mac playback by default")
        isolated.set(false, forKey: "voiceProcessing")
        check(!VoiceIO.wantsEchoCancellation(isolated), "honor an explicit voice processing opt-out")
        check(
            VoiceIO.calibrationKey("mic", processed: true) != VoiceIO.calibrationKey("mic", processed: false),
            "keep the old unprocessed voice level out of the filtered path")
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
        let mix = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 16_000)!
        mix.frameLength = 16_000
        let speaker = voice(1.0, 0.1)
        let nearby = voice(1.0, 0.045)
        for i in 0..<speaker.count {
            mix.floatChannelData![0][i] = i < 8_000 ? 0 : nearby[i]
            mix.floatChannelData![1][i] = speaker[i]
        }
        let filtered = VoiceIO.microphoneBuffer(mix, processed: true)!
        check(filtered.format.channelCount == 1 && filtered.frameLength == mix.frameLength, "speech path receives one channel at native duration")
        let clean = Array(UnsafeBufferPointer(start: filtered.floatChannelData![0], count: 16_000))
        var speech = VoiceGate(settings: .of(.medium))
        check(!run(&speech, Array(clean.prefix(8_000))), "isolated auxiliary speech cannot start a turn")
        check(run(&speech, Array(clean.suffix(8_000))) && speech.accepts(), "nearby voice remains audible with concurrent playback on another channel")
        check(VoiceIO.microphoneBuffer(filtered, processed: true) === filtered, "native mono needs no copy")
        check(VoiceIO.microphoneBuffer(mix, processed: false) === mix, "plain microphone keeps its original format")
        var g = VoiceGate(settings: .of(.medium))
        check(!run(&g, room(1.0) + clicks), "key clicks do not start speech")
        var g2 = VoiceGate(settings: .of(.medium))
        check(run(&g2, room(1.0) + voice(0.6, 0.05)), "a held voice starts speech")
        check(g2.accepts(), "a held voice is accepted")
        var g3 = VoiceGate(settings: .of(.medium), userLevel: -26)
        check(!run(&g3, room(1.0) + voice(1.0, 0.004)), "a voice 20 dB under the user's does not start speech")
        var g4 = VoiceGate(settings: .of(.medium))
        check(!run(&g4, room(1.0) + voice(0.08, 0.05) + room(0.5)), "a 80 ms burst is not speech")
        var g5 = VoiceGate(settings: .of(.medium)); g5.speech = 0.05
        check(!run(&g5, room(1.0) + voice(0.6, 0.05)), "a held sound Silero does not hear as speech starts nothing")
        g5.speech = nil
        check(run(&g5, voice(0.6, 0.05)), "a missing Silero result restores energy detection after a negative verdict")
        var g6 = VoiceGate(settings: .of(.medium)); g6.speech = 0.9
        check(run(&g6, room(1.0) + voice(0.6, 0.004)) && g6.accepts(), "a soft voice Silero hears starts speech")
        var g8 = VoiceGate(settings: .of(.medium))
        check(!run(&g8, room(1.0) + voice(0.6, 0.004)), "the same soft voice does not start speech without Silero")
        var g7 = VoiceGate(settings: .of(.medium), userLevel: -26); g7.speech = 0.9
        check(!run(&g7, room(1.0) + voice(1.0, 0.004)), "a far voice Silero hears still does not start speech")
    }
    check(
        Ears.continues("Open Slack and") && Ears.continues("Open Slack and...") && Ears.continues("Wait. Cl-") && !Ears.continues("Open Slack."),
        "trailing words keep the turn open")
    check(Ears.stitch(["Open Slack and...", "Send a pull request to Abel."]) == "Open Slack and send a pull request to Abel.", "pieces join into one sentence")
    do {
        let ears = Ears()
        let defaults = UserDefaults.standard
        let keys = ["sileroVAD", "smartTurn"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        check(!SileroVAD.enabled && !SmartTurn.enabled, "experimental speech models are off by default")
        defaults.set(true, forKey: "sileroVAD")
        check(SileroVAD.enabled && !SmartTurn.enabled, "Silero can run without extending pauses")
        defaults.set(false, forKey: "sileroVAD")
        defaults.set(true, forKey: "smartTurn")
        check(!SileroVAD.enabled && SmartTurn.enabled, "Smart Turn can run with the energy gate")
        check(
            ears.endSilence(span: 2, words: "Open Slack", finished: 0.1) == ears.continuationSilence
                && ears.endSilence(span: 2, words: "Open Slack") == ears.sentenceSilence
                && ears.endSilence(span: 0.4, words: "stop", finished: 0.1) == ears.quickSilence,
            "a request that sounds unfinished waits; a one-word command never does")
        check(
            ears.endSilence(span: 2, words: "Open Slack", finished: 0.9) == ears.finishedSilence
                && ears.endSilence(span: 2, words: "Open Slack and", finished: 0.9) == ears.continuationSilence,
            "a request that sounds finished ends sooner, unless its words call for more")
    }
    check(
        Ears.dropInvented("Thank you.", voiced: 0.4).isEmpty && Ears.dropInvented("Thank you, now open Gmail", voiced: 0.4) != "",
        "noise inventions are dropped, real sentences kept")

    // A name seen on a previous screen or stored by an older version must not change speech.
    do {
        let defaults = UserDefaults.standard
        let savedVocabulary = defaults.object(forKey: "vocabulary")
        let savedNames = defaults.object(forKey: "learnedNames")
        defer {
            defaults.set(savedVocabulary, forKey: "vocabulary")
            defaults.set(savedNames, forKey: "learnedNames")
        }
        defaults.set(["Danie", "Previous Person"], forKey: "learnedNames")
        defaults.set("Dalia, Marc Dubois, holo, Dalia", forKey: "vocabulary")
        let memory = WorkingMemory()
        memory.file(["Danie", "Screen Person"], generation: 0)
        let hints = Vocabulary.house + ["Dalia", "Marc Dubois"]
        check(Vocabulary.terms() == hints, "Scribe only receives product and explicit hints")
        check(Ears().context == hints.joined(separator: ", "), "speech hints ignore learned names and task observations")
        check(Vocabulary.terms(limit: 0).isEmpty && Vocabulary.terms(maxChars: 4) == ["Holo"], "speech hint limits are enforced")
        for phrase in ["Find the movie Dune.", "Play the trailer for Dune.", "Find Dahlia on Slack.", "Send it to Mark Dubois"] {
            check(Ears.finalTranscript(phrase, voiced: 2) == phrase, "preserve speech spelling in: " + phrase)
        }
        memory.reset()
        defaults.set("Danie", forKey: "vocabulary")
        check(
            Vocabulary.terms().contains("Danie") && Ears.finalTranscript("Dune", voiced: 1) == "Dune",
            "even an explicit hint cannot rewrite a recognized title")
        check(Ears.finalTranscript("Thank you.", voiced: 0.4).isEmpty, "final transcripts still filter noise")
    }
    check(
        Agent.isNewTask("okay, find Marius Diaz on LinkedIn") && !Agent.isNewTask("Is one of my connection, Marius Diaz.") && !Agent.isNewTask("you"),
        "only a clear new order replaces the running task")
    check(Ears.continues("send her a message like, uh.") && Ears.dropInvented("you", voiced: 5).isEmpty, "fillers keep the turn open; 'you' is never a request")

    // Parakeet: word pieces to text (the letters it may write are in `languageChecks`), and long audio cut where it is quietest.
    check(
        Parakeet.text([4, 2, 3, 9, 0, 1], ["<unk>", ".", " dark", " mode", " Turn", "<|pnc|>"]) == "Turn dark mode.",
        "Parakeet joins word pieces and drops markers"
    )
    do {
        var long = [Float](repeating: 0.5, count: 400_000)
        for i in 230_000..<231_600 { long[i] = 0 }
        let parts = Parakeet.windows(long)
        check(
            parts.count == 2 && parts[0].lowerBound == 0 && parts[1].upperBound == long.count && parts[0].upperBound == parts[1].lowerBound
                && (230_000...231_600).contains(parts[0].upperBound), "Parakeet cuts audio over 15 s in its quietest moment")
        check(
            Ears.liveWords("Open Slack and.") == "Open Slack and" && Ears.liveWords("Wait...") == "Wait..." && Ears.liveWords("Really?") == "Really?",
            "the period Parakeet adds to half a sentence does not end it")
        check(Parakeet.windows([Float](repeating: 0, count: 16_000)) == [0..<16_000], "Parakeet takes short audio whole")
    }
    // GPU Whisper (speechEngine whisper-gpu): an OpenAI-style multipart request to …/audio/transcriptions, no key for a tunnel.
    let wreq = WhisperGPU.remoteRequest(URL(string: "http://127.0.0.1:18004/v1")!, pcm: Data(count: 3200), prompt: "left, right")
    let wbody = String(decoding: wreq.httpBody ?? Data(), as: UTF8.self)
    check(
        wreq.url?.absoluteString == "http://127.0.0.1:18004/v1/audio/transcriptions" && wreq.httpMethod == "POST"
            && wbody.contains("name=\"model\"\r\n\r\nwhisper-large-v3\r\n")
            && wbody.contains("name=\"prompt\"\r\n\r\nleft, right\r\n") && wbody.contains("filename=\"u.wav\"") && wbody.contains("RIFF")
            && wreq.value(forHTTPHeaderField: "Authorization") == nil,
        "GPU Whisper request: multipart model/prompt/WAV to …/audio/transcriptions, no key for a tunnel")
    check(WhisperGPU.remote == nil || EndpointProfiles.activeSTT != nil, "GPU Whisper only with an active STT profile")

    // The Vault and the speech engine: ElevenLabs by default once connected, and no key change switches it off.
    check(
        CloudSpeech.engine(setting: nil, hasElevenLabs: true, hasGradiumKey: true) == "elevenlabs"
            && CloudSpeech.engine(setting: "", hasElevenLabs: false, hasGradiumKey: true) == "gradium"
            && CloudSpeech.engine(setting: nil, hasElevenLabs: false, hasGradiumKey: false) == "local",
        "speech engine: ElevenLabs once connected, else Gradium with its key, else this Mac")
    check(
        CloudSpeech.engine(setting: "local", hasElevenLabs: true, hasGradiumKey: true) == "local"
            && CloudSpeech.engine(setting: "gradium", hasElevenLabs: true, hasGradiumKey: true) == "gradium", "a chosen engine stays")
    check(
        CloudSpeech.engine(setting: "apple", hasElevenLabs: true, hasGradiumKey: true) == "local"
            && CloudSpeech.engine(setting: "whisper", hasElevenLabs: false, hasGradiumKey: false) == "local",
        "a choice of Apple's recognizer in an older version means this Mac")
    check(
        CloudSpeech.setting(afterRemoving: "ELEVENLABS_API_KEY", current: nil) == nil
            && CloudSpeech.setting(afterRemoving: "ELEVENLABS_API_KEY", current: "gradium") == "gradium",
        "removing the ElevenLabs key leaves Gradium on")
    check(
        CloudSpeech.setting(afterRemoving: "ELEVENLABS_API_KEY", current: "elevenlabs") == nil
            && CloudSpeech.setting(afterRemoving: "GRADIUM_API_KEY", current: "gradium") == nil,
        "removing a key drops a choice of its engine")
    check(
        CloudSpeech.setting(afterRemoving: "GRADIUM_API_KEY", current: "local") == "local"
            && CloudSpeech.setting(afterRemoving: "HOLO_API_KEY", current: "whisper-gpu") == "whisper-gpu",
        "removing a key keeps any other choice")
    check(
        CloudSpeech.setting(elevenLabs: false, hasGradiumKey: true) == "gradium" && CloudSpeech.setting(elevenLabs: false, hasGradiumKey: false) == "local"
            && CloudSpeech.setting(elevenLabs: true, hasGradiumKey: true) == "elevenlabs",
        "the ElevenLabs switch off is Gradium with its key, else the Mac")

    // Scribe's commits: a timer ends only its own commit, and an answer that comes late is not lost.
    do {
        func ask(_ q: CommitQueue) async -> (id: Int, answer: Task<String?, Never>) {
            let (ids, sent) = AsyncStream.makeStream(of: Int.self)
            let answer = Task { await withCheckedContinuation { c in sent.yield(q.begin(c)) } }
            for await id in ids { return (id, answer) }
            fatalError()
        }
        let q = CommitQueue()
        let first = await ask(q)
        q.answer("Open Slack and...")
        check(await first.answer.value == "Open Slack and...", "a commit gets its answer")
        let second = await ask(q)
        q.expire(first.id)
        q.answer("Send the report.")
        check(await second.answer.value == "Send the report.", "an earlier commit's timer leaves the next commit waiting")
        let third = await ask(q)
        q.expire(third.id)
        check(await third.answer.value == nil, "a commit without an answer ends on its own timer")
        let fourth = await ask(q)
        q.answer("Tell Ana")
        q.answer("it is ready.")
        check(await fourth.answer.value == "Tell Ana it is ready.", "a late answer opens the next one instead of replacing it")
        let fifth = await ask(q)
        let sixth = await ask(q)
        check(await fifth.answer.value == nil, "a newer commit releases the one still waiting")
        q.answer("Then")
        q.answer(nil)
        check(await sixth.answer.value == nil, "a refused commit has no text")
        let seventh = await ask(q)
        q.close()
        check(await seventh.answer.value == nil, "closing the session releases the commit")
    }
    // Gradium's flushes: one that times out gives no half sentence, and loses no word.
    do {
        func ask(_ q: FlushQueue) async -> (id: Int, answer: Task<String?, Never>) {
            let (ids, sent) = AsyncStream.makeStream(of: Int.self)
            let answer = Task { await withCheckedContinuation { c in sent.yield(q.begin(c)) } }
            for await id in ids { return (id, answer) }
            fatalError()
        }
        let q = FlushQueue()
        let first = await ask(q)
        _ = q.heard("Send it to")
        q.expire(first.id)
        check(await first.answer.value == nil, "a flush without an answer is not the end of the sentence")
        let second = await ask(q)
        q.answer(first.id)
        check(q.heard("Ana.") == "Send it to Ana.", "live words go on")
        q.answer(second.id)
        check(await second.answer.value == "Send it to Ana." && q.late.isEmpty, "the next flush has all the words")
        _ = q.heard("today")
        check(q.late == "today", "a word that comes after the answer is kept")
        check(
            GradiumSession.lookahead(delay: 10) == 0.8 && GradiumSession.lookahead(delay: 6) == 0.5,
            "a flush waits for as much audio as Gradium looks ahead")
        let third = await ask(q)
        let fourth = await ask(q)
        check(await third.answer.value == nil, "a newer flush releases the one still waiting")
        q.close()
        check(await fourth.answer.value == nil, "closing the session releases the flush")
    }
    check(
        (1...8).map(ScribeLink.pause) == [2, 4, 8, 16, 32, 60, 60, 60], "a refused key is tried again less and less often")
}

/// A stand-in for ElevenLabs: it closes a session that gets no audio for 15 s.
final class FakeSpeech: CloudSpeechSession, @unchecked Sendable {
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
    var onPartial: ((String) -> Void)?
    let createdAt: Date
    private let clock: Clock, opens: TimeInterval, lasts: TimeInterval
    private(set) var closed = false, heard = 0
    init(_ clock: Clock, opens: TimeInterval = 0, lasts: TimeInterval = 15) {
        self.clock = clock; self.opens = opens; self.lasts = lasts; createdAt = clock.now
    }
    private var age: TimeInterval { clock.now.timeIntervalSince(createdAt) }
    var isDead: Bool { closed || age > lasts }
    var isOpen: Bool { !isDead && age >= opens }
    func send(_ pcm: Data) { heard += pcm.count }
    func commitSegment(timeout: TimeInterval) async -> String? { isDead ? nil : "\(heard) bytes" }
    func commit(timeout: TimeInterval) async -> String? { defer { close() }; return await commitSegment(timeout: timeout) }
    func close() { closed = true }
}

// The microphone stays on for minutes between two requests.
@MainActor func speechLinkChecks() async {
    let clock = FakeSpeech.Clock()
    func pass(_ seconds: TimeInterval, _ link: ScribeLink) async {
        clock.now += seconds
        link.prepare()
        try? await Task.sleep(nanoseconds: 1_500_000)
    }
    let link = ScribeLink(connect: { FakeSpeech(clock, opens: 2) }, renewAge: { ScribeLink.renewAge(engine: "elevenlabs") }, now: { clock.now })
    for _ in 0..<4 { await pass(1, link) }
    var deaf = 0
    for second in 1...900 {
        await pass(1, link)
        if !link.isReady { deaf += 1 }
        // Someone speaks now and then; the next session follows.
        if second % 100 == 0 {
            _ = link.takeOnceOpen()
            for _ in 0..<5 { await pass(1, link) }
        }
    }
    check(deaf == 0, "a session is open at every second of a long silence: \(deaf) of 900 without")

    // The Mac slept: every session is lost.
    clock.now += 600
    check(link.takeOnceOpen() == nil, "a session the service closed is never handed out")
    for _ in 0..<5 { await pass(1, link) }
    check(link.takeOnceOpen() != nil, "a lost connection comes back by itself")

    let late = ScribeLink(connect: { FakeSpeech(clock) }, renewAge: { 9 }, now: { clock.now })
    let words = await late.transcribe(Data(count: 40_000))
    check(words == "40000 bytes", "what was said without a connection is sent once there is one: \(words ?? "nil")")
    let down = ScribeLink(connect: { nil }, renewAge: { 9 }, now: { clock.now })
    let none = await down.transcribe(Data(count: 40_000), connecting: 0.2)
    check(none == nil, "a service that stays away is reported")

    // After sleep the socket still looks open.
    let slept = ScribeLink(connect: { FakeSpeech(clock, lasts: .infinity) }, renewAge: { 9 }, now: { clock.now })
    for _ in 0..<2 { await pass(1, slept) }
    clock.now += 600
    check(slept.takeOnceOpen() == nil, "a session from before the Mac slept is not trusted")

    // The key is refused while the last session is still open.
    final class Count: @unchecked Sendable { var n = 0 }
    let asked = Count()
    let refused = ScribeLink(
        connect: {
            asked.n += 1; return asked.n == 1 ? FakeSpeech(clock, lasts: .infinity) : nil
        }, renewAge: { 240 }, now: { clock.now })
    for _ in 0..<2 { await pass(1, refused) }
    clock.now += 239
    asked.n = 1
    for _ in 0..<60 { await pass(0.1, refused) }
    let early = asked.n
    check(early > 1 && early <= 4, "a refused replacement waits longer each time: \(early - 1) tries in 6 s")

    // The network comes back while the user waits, after a long outage.
    let tries = Count()
    let back = ScribeLink(
        connect: {
            tries.n += 1; return tries.n > 7 ? FakeSpeech(clock) : nil
        }, renewAge: { 9 }, now: { clock.now })
    for _ in 0..<6 { await pass(60, back) }
    let recovered = await back.transcribe(Data(count: 1_000), connecting: 3)
    check(recovered == "1000 bytes", "a recovery tries again every second: \(tries.n) tries")

    var order = SpeechOrder()
    order.start(); order.start()
    check(order.handOut(2) && !order.handOut(1), "words that come back late never run after newer ones")
    order.start()
    check(order.handOut(3), "the next utterance counts")
}
