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

        init(_ settings: EngineerSettings) {
            language = settings.language == "ru" ? "ru-RU" : "en-US"
            identifier = settings.voiceID
            rate = Float(settings.rate)
        }
    }

    private let journal: EngineerJournal
    private var voice: Voice?
    private var clips: [String: EngineerClip] = [:]
    private var preparation: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var timeout: Task<Void, Never>?

    init(journal: EngineerJournal) { self.journal = journal }

    func prepare(_ settings: EngineerSettings) {
        let next = Voice(settings)
        guard voice != next else { return }
        clearVocabulary()
        voice = next
        let essentials = EngineerPhrases(settings: settings).essentialVocabulary
        let vocabulary = essentials + (10...60).map(String.init)
        preparation = Task { [weak self] in
            guard let selected = AVSpeechSynthesisVoice(identifier: next.identifier)
                ?? AVSpeechSynthesisVoice(language: next.language) else {
                if !Task.isCancelled {
                    self?.unavailable = true
                    self?.journal.record("PCM: voice unavailable")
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

    func stop() {
        timeout?.cancel()
        timeout = nil
        engine?.stop()
        engine = nil
    }

    // No silent keepalive between laps. Only run the engine while playing an announcement.
    func play(_ text: String, settings: EngineerSettings, canPlay: () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard voice == Voice(settings), let clip = EngineerClip.assemble(text, from: clips),
              let format = AVAudioFormat(standardFormatWithSampleRate: clip.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.samples.count)),
              let output = buffer.floatChannelData else {
            journal.record("PCM: incomplete vocabulary (\(clips.count))")
            return false
        }
        buffer.frameLength = buffer.frameCapacity
        clip.samples.withUnsafeBufferPointer { samples in
            if let source = samples.baseAddress { output[0].update(from: source, count: samples.count) }
        }
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(true)
        } catch {
            journal.record("PCM: reactivation failed \((error as NSError).code)")
            return false
        }
        guard canPlay(), session.outputNumberOfChannels > 0 else {
            journal.record("PCM: output unavailable")
            return false
        }
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        graph.attach(player)
        graph.connect(player, to: graph.mainMixerNode, format: format)
        do {
            try graph.start()
        } catch {
            journal.record("PCM: engine start failed \((error as NSError).code)")
            return false
        }
        guard canPlay() else { graph.stop(); return false }
        engine = graph
        let start = ContinuousClock.now
        let done: @MainActor (Bool) -> Void = { [weak self, weak graph] success in
            guard let self, let graph, self.engine === graph else { return }
            let elapsed = start.duration(to: .now)
            self.stop()
            let plausible = success && elapsed >= .milliseconds(clip.milliseconds / 2)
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
