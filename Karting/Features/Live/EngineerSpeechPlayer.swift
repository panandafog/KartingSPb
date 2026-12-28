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

    // A downloaded voice and the startup tone can use different rates. Keep the
    // running output graph alive when the phone locks between them.
    func playbackBuffer(matching output: AVAudioFormat?) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = source.floatChannelData?[0] else { return nil }
        source.frameLength = source.frameCapacity
        samples.withUnsafeBufferPointer { data in
            if let start = data.baseAddress { channel.update(from: start, count: data.count) }
        }
        guard let output, output != format else { return source }
        let frames = ceil(Double(samples.count) * output.sampleRate / rate)
        guard let converter = AVAudioConverter(from: format, to: output),
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return source
        }
        guard status != .error, error == nil, converted.frameLength > 0 else { return nil }
        return converted
    }
}

@MainActor @Observable
final class EngineerSpeechPlayer {
    private(set) var ready = false
    private(set) var unavailable = false
    private(set) var resolvingVoice = false
    private struct Voice: Equatable {
        let language: String
        let identifier: String
        let rate: Float
        let calls: Set<EngineerSettings.Call>
        let style: RussianEngineerStyle?

        init(_ settings: EngineerSettings) {
            language = settings.speechLocale
            identifier = settings.voiceID
            // Both recorded voices have every style and use the output graph for speed.
            let system = settings.recording == nil
            rate = system ? Float(settings.rate) : 1
            calls = system ? settings.calls : []
            style = system && settings.language == "ru" ? settings.russianStyle : nil
        }
    }

    private let journal: EngineerJournal
    private var voice: Voice?
    private(set) var resolvedVoiceID: String?
    private var clips: [String: EngineerClip] = [:]
    private var preparation: Task<Void, Never>?
    private var engine: AVAudioEngine?
    var outputRunning: Bool { engine?.isRunning == true }
    private var node: AVAudioPlayerNode?
    private var tempo: AVAudioUnitTimePitch?
    private var playbackID: UUID?
    private var timeout: Task<Void, Never>?

    init(journal: EngineerJournal) { self.journal = journal }

    // The first voice lookup can synchronously wait for the system speech service.
    // Keep the main actor free to acknowledge watch commands and process the live feed.
    private nonisolated static func resolve(_ voice: Voice) async -> sending AVSpeechSynthesisVoice? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: EngineerVoiceCatalog.resolve(locale: voice.language, identifier: voice.identifier))
            }
        }
    }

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
        let prompts = waiting ? phrases.waitingVocabulary : []
        let vocabulary = prompts + (waiting ? Array(essentials.dropFirst()) : essentials) + phrases.additionalVocabulary
        resolvingVoice = true
        journal.record("PCM: loading voice, waiting=\(waiting)")
        preparation = Task { [weak self] in
            if let recording = settings.recording {
                let bank = try? await recording.clips()
                guard !Task.isCancelled, let self else { return }
                resolvingVoice = false
                clips = bank ?? [:]
                ready = vocabulary.allSatisfy { clips[$0] != nil }
                unavailable = !ready
                journal.record("PCM: recorded voice, ready=\(ready) clips=\(clips.count)")
                onIntroduction(greeting)
                // A race may have started while preparing the waiting acknowledgement.
                if waiting { onIntroduction(phrases.introduction) }
                return
            }
            let selected = await Self.resolve(next)
            guard !Task.isCancelled else { return }
            self?.resolvingVoice = false
            guard let selected else {
                self?.unavailable = true
                self?.journal.record("PCM: voice unavailable")
                onIntroduction(greeting)
                return
            }
            self?.resolvedVoiceID = selected.identifier
            self?.journal.record("PCM: voice quality=\(selected.quality.rawValue) locale=\(selected.language)")
            let renderer = AVSpeechSynthesizer()
            let start = ContinuousClock.now
            var failures = 0
            for key in vocabulary {
                guard !Task.isCancelled else { return }
                let clip = await Self.render(key, voice: selected, rate: next.rate, with: renderer)
                guard !Task.isCancelled, let self else { return }
                if let clip {
                    clips[key] = clip
                    failures = 0
                } else {
                    failures += 1
                    journal.record("PCM: render failed, consecutive=\(failures) greeting=\(key == greeting)")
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

    // The preview needs just one lap, not the full vocabulary. Use the same
    // audio fragments, trimming and pauses a driver will hear on track.
    static func previewClip(_ settings: EngineerSettings) async -> EngineerClip? {
        let text = settings.sampleText
        if let recording = settings.recording {
            guard let bank = try? await recording.clips(for: text) else { return nil }
            return EngineerClip.assemble(text, from: bank)
        }
        let next = Voice(settings)
        guard let voice = await resolve(next), !Task.isCancelled else { return nil }
        let phrases = EngineerPhrases(settings: settings)
        let available = Set(phrases.essentialVocabulary + phrases.additionalVocabulary)
        guard let parts = EngineerClip.fragments(text, available: available.contains) else { return nil }
        let renderer = AVSpeechSynthesizer()
        var clips: [String: EngineerClip] = [:]
        for key in parts.map(\.key) where clips[key] == nil {
            guard !Task.isCancelled, let clip = await render(key, voice: voice, rate: next.rate, with: renderer) else { return nil }
            clips[key] = clip
        }
        return EngineerClip.assemble(text, from: clips)
    }

    private static func render(_ text: String, voice: AVSpeechSynthesisVoice, rate: Float,
                               with renderer: AVSpeechSynthesizer) async -> EngineerClip? {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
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
        resolvingVoice = false
        ready = false
        unavailable = false
        preparation?.cancel()
        preparation = nil
        clips.removeAll()
        voice = nil
        resolvedVoiceID = nil
    }

    func cancelAnnouncement() {
        if playbackID != nil { journal.audio("PCM: playback cancelled, running=\(outputRunning)") }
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
        tempo = nil
    }

    // Open the output for the greeting in the foreground. Starting a new graph on each
    // crossing can fail with OSStatus 'what' after locking. No audio is queued between cues.
    private func playbackNode(format: AVAudioFormat, speed: Float, canPlay: () -> Bool) -> AVAudioPlayerNode? {
        guard canPlay() else {
            journal.audio("PCM: route or interruption blocked playback")
            return nil
        }
        if let engine, engine.isRunning, let node, node.outputFormat(forBus: 0) == format, speed == 1 || tempo != nil {
            tempo?.rate = speed
            tempo?.bypass = speed == 1
            return node
        }
        if engine != nil { journal.record("PCM: output changed, reopening") }
        stop()
        let session = AVAudioSession.sharedInstance()
        guard session.outputNumberOfChannels > 0 else {
            journal.audio("PCM: output unavailable")
            return nil
        }
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        graph.attach(player)
        // Change the pace of prerecorded speech without changing the pitch of the voice.
        if speed == 1 {
            graph.connect(player, to: graph.mainMixerNode, format: format)
        } else {
            let unit = AVAudioUnitTimePitch()
            unit.rate = speed
            graph.attach(unit)
            graph.connect(player, to: unit, format: format)
            graph.connect(unit, to: graph.mainMixerNode, format: format)
            tempo = unit
        }
        do {
            try graph.start()
        } catch {
            let failure = error as NSError
            journal.audio("PCM: start failed \(failure.domain) \(failure.code)")
            return nil
        }
        guard canPlay() else {
            journal.audio("PCM: blocked while starting output")
            graph.stop()
            return nil
        }
        engine = graph
        node = player
        journal.audio("PCM: output started")
        return player
    }

    func play(_ text: String, settings: EngineerSettings, canPlay: () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard voice == Voice(settings), let clip = EngineerClip.assemble(text, from: clips) else {
            journal.record("PCM: incomplete vocabulary (\(clips.count))")
            return false
        }
        return play(clip, speed: settings.playbackRate, canPlay: canPlay, completion: completion)
    }

    // Immediate audible confirmation, even when iOS is still loading its voice database.
    func acknowledgeWait(speed: Float, canPlay: () -> Bool) {
        guard !outputRunning else { return }
        journal.record("PCM: acknowledgement tone")
        let rate = 22_050.0
        let count = Int(rate * 0.18)
        let samples: [Float] = (0..<count).map { index in
            let time = Double(index) / rate
            let envelope = sin(.pi * Double(index) / Double(count))
            return Float(0.13 * envelope * sin(2 * .pi * (540 + 620 * time) * time))
        }
        _ = play(EngineerClip(rate: rate, samples: samples), speed: speed, canPlay: canPlay) { _ in }
    }

    func play(_ clip: EngineerClip, speed: Float, canPlay: () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        cancelAnnouncement()
        guard let buffer = clip.playbackBuffer(matching: outputRunning ? node?.outputFormat(forBus: 0) : nil) else {
            journal.record("PCM: buffer unavailable")
            return false
        }
        guard let player = playbackNode(format: buffer.format, speed: speed, canPlay: canPlay) else { return false }
        let duration = Int(Double(clip.milliseconds) / Double(speed))
        let id = UUID()
        playbackID = id
        let start = ContinuousClock.now
        let done: @MainActor (Bool) -> Void = { [weak self] success in
            guard let self, self.playbackID == id else { return }
            let elapsed = start.duration(to: .now)
            let plausible = success && elapsed >= .milliseconds(duration / 2)
            let result = success ? (plausible ? "played" : "early callback") : "timeout"
            self.journal.audio("PCM: \(result) elapsed=\(elapsed) running=\(self.outputRunning) playing=\(self.node?.isPlaying == true)")
            self.playbackID = nil
            self.cancelAnnouncement()
            if !plausible { self.stop() }
            completion(plausible)
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable _ in
            Task { @MainActor in done(true) }
        }
        player.play()
        journal.audio("PCM: scheduled \(duration) ms")
        timeout = Task {
            do { try await Task.sleep(for: .milliseconds(duration + 2_000)) } catch { return }
            done(false)
        }
        return true
    }
}

extension EngineerSettings {
    func utterance(_ text: String) -> AVSpeechUtterance? {
        // A missing recording should still let the driver hear an announcement from iOS.
        guard let voice = EngineerVoiceCatalog.resolve(locale: speechLocale, identifier: recording == nil ? voiceID : "") else { return nil }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Float(rate)
        return utterance
    }

    var sampleText: String {
        let phrases = EngineerPhrases(settings: self)
        let example = DisplayReadings.sample
        return phrases.lap(example.driver, previous: example.previous, record: false, remaining: nil)
            ?? phrases.finish(example.driver)
    }

    func sampleUtterance() -> AVSpeechUtterance? { utterance(sampleText) }
}
