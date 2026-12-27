import AVFoundation
import UIKit

/// Short mono PCM clips. Copies the samples while the synthesizer still owns its buffer.
struct EngineerClip: Sendable {
    let rate: Double
    var samples: [Float]

    var milliseconds: Int { Int(Double(samples.count) * 1_000 / rate) }

    init(rate: Double, samples: [Float]) {
        self.rate = rate
        self.samples = samples
    }

    init?(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.channelCount == 1, buffer.format.sampleRate > 0 else { return nil }
        let count = Int(buffer.frameLength)
        rate = buffer.format.sampleRate
        if let source = buffer.floatChannelData {
            samples = Array(UnsafeBufferPointer(start: source[0], count: count))
        } else if let source = buffer.int16ChannelData {
            samples = UnsafeBufferPointer(start: source[0], count: count).map { Float($0) / 32_768 }
        } else {
            return nil
        }
    }

    func trimmed() -> Self? {
        guard let first = samples.firstIndex(where: { abs($0) > 0.001 }),
              let last = samples.lastIndex(where: { abs($0) > 0.001 }), last - first > Int(rate * 0.04) else { return nil }
        let margin = Int(rate * 0.025)
        let range = max(0, first - margin)..<min(samples.count, last + margin + 1)
        return Self(rate: rate, samples: Array(samples[range]))
    }

    static func assemble(_ text: String, from clips: [String: Self]) -> Self? {
        guard let rate = clips.values.first?.rate else { return nil }
        var result = Self(rate: rate, samples: [])
        func append(_ key: String) -> Bool {
            guard let clip = clips[key], clip.rate == rate else { return false }
            if !result.samples.isEmpty { result.samples.append(contentsOf: repeatElement(0, count: Int(rate * 0.045))) }
            result.samples += clip.samples
            return true
        }
        for sentence in text.split(separator: ".") {
            var words: [Substring] = []
            for word in sentence.split(separator: " ") {
                if word.allSatisfy(\.isNumber) {
                    if !words.isEmpty && !append(words.joined(separator: " ")) { return nil }
                    words.removeAll()
                    if !append(String(word)) {
                        for digit in word {
                            guard append(String(digit)) else { return nil }
                        }
                    }
                } else {
                    words.append(word)
                }
            }
            if !words.isEmpty && !append(words.joined(separator: " ")) { return nil }
        }
        return result.samples.isEmpty ? nil : result
    }
}

@MainActor @Observable
final class EngineerSpeechPlayer {
    private(set) var ready = false
    private(set) var unavailable = false
    private struct Voice: Equatable {
        let language: String
        let identifier: String
        let rate: Float
        let calls: Set<EngineerSettings.Call>

        init(_ settings: EngineerSettings) {
            language = settings.language == "ru" ? "ru-RU" : "en-US"
            identifier = settings.voiceID
            rate = Float(settings.rate)
            calls = settings.calls
        }
    }

    private let journal: EngineerJournal
    private var voice: Voice?
    private var clips: [String: EngineerClip] = [:]
    private var preparation: Task<Void, Never>?
    private var engine: AVAudioEngine?
    var outputRunning: Bool { engine?.isRunning == true }
    private var node: AVAudioPlayerNode?
    private var playbackID: UUID?
    private var timeout: Task<Void, Never>?

    init(journal: EngineerJournal) { self.journal = journal }

    func prepare(_ settings: EngineerSettings, waiting: Bool, onIntroduction: @escaping @MainActor (String) -> Void) {
        let next = Voice(settings)
        let phrases = EngineerPhrases(settings: settings)
        let greeting = waiting ? phrases.waiting : phrases.introduction
        if voice == next {
            if clips[greeting] != nil || unavailable { onIntroduction(greeting) }
            return
        }
        clearVocabulary()
        voice = next
        let essentials = phrases.essentialVocabulary
        let prompts = waiting ? [phrases.waiting, phrases.introduction, phrases.listening, phrases.disconnected] : []
        let vocabulary = prompts + (waiting ? Array(essentials.dropFirst()) : essentials) + (10...60).map(String.init)
        preparation = Task { [weak self] in
            guard let selected = AVSpeechSynthesisVoice(identifier: next.identifier)
                ?? AVSpeechSynthesisVoice(language: next.language) else {
                if !Task.isCancelled {
                    self?.unavailable = true
                    self?.journal.record("PCM: voice unavailable")
                    onIntroduction(greeting)
                }
                return
            }
            let renderer = AVSpeechSynthesizer()
            let start = ContinuousClock.now
            var failures = 0
            for key in vocabulary {
                guard !Task.isCancelled else { return }
                let utterance = AVSpeechUtterance(string: key)
                utterance.voice = selected
                utterance.rate = next.rate
                let clip = await Self.render(utterance, with: renderer)
                guard !Task.isCancelled, let self else { return }
                if let clip {
                    clips[key] = clip
                    failures = 0
                } else {
                    failures += 1
                    if failures >= 3 { break }
                }
                if key == phrases.introduction || key == greeting { onIntroduction(key) }
                if key == essentials.last {
                    ready = essentials.allSatisfy { clips[$0] != nil }
                    journal.record("PCM: essential clips ready=\(ready)")
                }
            }
            guard let self, !Task.isCancelled else { return }
            unavailable = !ready
            journal.record("PCM: prepared \(clips.count)/\(vocabulary.count) in \(start.duration(to: .now))")
        }
    }

    private static func render(_ utterance: AVSpeechUtterance, with renderer: AVSpeechSynthesizer) async -> EngineerClip? {
        let (stream, sink) = AsyncStream<EngineerClip?>.makeStream()
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            sink.finish()
        }
        defer { deadline.cancel() }
        renderer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { sink.finish(); return }
            if pcm.frameLength <= 1 {
                sink.yield(nil)
                sink.finish()
                return
            }
            guard let clip = EngineerClip(pcm) else { sink.finish(); return }
            sink.yield(clip)
        }
        var result: EngineerClip?
        for await chunk in stream {
            guard let chunk else { return result?.trimmed() }
            if result == nil { result = chunk } else { result?.samples += chunk.samples }
        }
        renderer.stopSpeaking(at: .immediate)
        return nil
    }

    func clearVocabulary() {
        ready = false
        unavailable = false
        preparation?.cancel()
        preparation = nil
        clips.removeAll()
        voice = nil
    }

    func cancelAnnouncement() {
        playbackID = nil
        timeout?.cancel()
        timeout = nil
        node?.stop()
    }

    func stop() {
        cancelAnnouncement()
        engine?.stop()
        engine = nil
        node = nil
    }

    // Open the output for the greeting in the foreground. Starting a new graph on each
    // crossing can fail with OSStatus 'what' after locking. No audio is queued between cues.
    private func playbackNode(format: AVAudioFormat, canPlay: () -> Bool) -> AVAudioPlayerNode? {
        guard canPlay() else { return nil }
        if let engine, engine.isRunning, let node, node.outputFormat(forBus: 0) == format {
            return node
        }
        if engine != nil { journal.record("PCM: output changed, reopening") }
        stop()
        let session = AVAudioSession.sharedInstance()
        guard session.outputNumberOfChannels > 0 else {
            journal.record("PCM: output unavailable")
            return nil
        }
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        graph.attach(player)
        graph.connect(player, to: graph.mainMixerNode, format: format)
        do {
            try graph.start()
        } catch {
            let failure = error as NSError
            journal.record("PCM: start failed \(failure.domain) \(failure.code), background=\(UIApplication.shared.applicationState != .active)")
            return nil
        }
        guard canPlay() else { graph.stop(); return nil }
        engine = graph
        node = player
        journal.record("PCM: output started, background=\(UIApplication.shared.applicationState != .active)")
        return player
    }

    func play(_ text: String, settings: EngineerSettings, canPlay: () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard voice == Voice(settings), let clip = EngineerClip.assemble(text, from: clips) else {
            journal.record("PCM: incomplete vocabulary (\(clips.count))")
            return false
        }
        return play(clip, canPlay: canPlay, completion: completion)
    }

    // Immediate audible confirmation, even when iOS is still loading its voice database.
    func acknowledgeWait(canPlay: () -> Bool) {
        guard !outputRunning else { return }
        let rate = 22_050.0
        let count = Int(rate * 0.18)
        let samples: [Float] = (0..<count).map { index in
            let time = Double(index) / rate
            let envelope = sin(.pi * Double(index) / Double(count))
            return Float(0.13 * envelope * sin(2 * .pi * (540 + 620 * time) * time))
        }
        _ = play(EngineerClip(rate: rate, samples: samples), canPlay: canPlay) { _ in }
    }

    private func play(_ clip: EngineerClip, canPlay: () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        cancelAnnouncement()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: clip.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.samples.count)),
              let output = buffer.floatChannelData else {
            journal.record("PCM: incomplete vocabulary (\(clips.count))")
            return false
        }
        buffer.frameLength = buffer.frameCapacity
        clip.samples.withUnsafeBufferPointer { samples in
            if let source = samples.baseAddress { output[0].update(from: source, count: samples.count) }
        }
        guard let player = playbackNode(format: format, canPlay: canPlay) else { return false }
        let id = UUID()
        playbackID = id
        let start = ContinuousClock.now
        let done: @MainActor (Bool) -> Void = { [weak self] success in
            guard let self, self.playbackID == id else { return }
            let elapsed = start.duration(to: .now)
            self.cancelAnnouncement()
            let plausible = success && elapsed >= .milliseconds(clip.milliseconds / 2)
            if !plausible { self.stop() }
            self.journal.record("PCM: completed=\(success), elapsed=\(elapsed), durationOK=\(plausible)")
            completion(plausible)
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable _ in
            Task { @MainActor in done(true) }
        }
        player.play()
        journal.record("PCM: \(clip.samples.count) frames, \(clip.milliseconds) ms, background=\(UIApplication.shared.applicationState != .active)")
        timeout = Task {
            do { try await Task.sleep(for: .milliseconds(clip.milliseconds + 2_000)) } catch { return }
            done(false)
        }
        return true
    }
}
