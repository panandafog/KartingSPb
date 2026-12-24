import AVFoundation
import KartingCore
import SwiftUI

@MainActor
struct EngineerAudioSession {
    let outputPorts: () -> [AVAudioSession.Port]
    let activate: () throws -> Void
    let deactivate: () -> Void
    var preparesSpeech = false

    static let live = Self(outputPorts: {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    }, activate: {
        let session = AVAudioSession.sharedInstance()
        // Ducking for an entire race would silence other apps between announcements.
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
    }, deactivate: {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }, preparesSpeech: true)
}

@MainActor @Observable
final class RaceEngineer: NSObject, AVSpeechSynthesizerDelegate {
    var settings: EngineerSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: EngineerSettings.key)
            }
            if settings.requiresHeadphones != oldValue.requiresHeadphones { refreshAudioRoute() }
            if entry != nil { prepareVoice() }
        }
    }

    private var announcements = RaceAnnouncements()
    var entry: PersonalRace? { announcements.entry }
    private(set) var startedAutomatically = false
    private var followsSelection = false
    var selectedEntry: PersonalRace? { followsSelection ? entry : nil }
    @ObservationIgnored private var stoppedHeats: [RaceTrack: PersonalRace.BannerID] = [:]
    private let audio: EngineerAudioSession
    private let journal: EngineerJournal
    private let player: EngineerSpeechPlayer?
    #if DEBUG
    enum Playback { case automatic, buffered, system }
    var playback = Playback.automatic
    var speechReady: Bool { player?.ready == true }
    var speechUnavailable: Bool { player?.unavailable == true }
    #endif
    var outputRunning: Bool { player?.outputRunning == true }
    private var usePreparedSpeech: Bool {
        #if DEBUG
        if playback != .automatic { return playback == .buffered }
        #endif
        return true
    }
    private(set) var issue: String?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var current: ObjectIdentifier?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var missingFeed = false
    @ObservationIgnored private var introductionPending = false

    init(settings: EngineerSettings = .load(), audio: EngineerAudioSession = .live, journal: EngineerJournal = .shared) {
        self.settings = settings
        self.audio = audio
        self.journal = journal
        player = audio.preparesSpeech ? EngineerSpeechPlayer(journal: journal) : nil
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(interruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(mediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    private var allowedRoute: Bool {
        guard settings.requiresHeadphones else { return true }
        let outputs = audio.outputPorts()
        return !outputs.isEmpty && outputs.allSatisfy {
            [AVAudioSession.Port.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0)
        }
    }

    func shouldAutoStart(_ race: PersonalRace, now: Date = .now) -> Bool {
        guard settings.enabled, settings.automaticStart, entry == nil, stoppedHeats[race.id] != race.bannerID,
              race.canStartEngineer, !race.race.timingIsStale(at: now) else { return false }
        if race.race.phase(at: now) == .snapshot && !race.race.supportsLapProgress(at: now) { return false }
        return allowedRoute
    }

    func start(_ race: PersonalRace, automatically: Bool = false, selected: Bool = false) {
        guard settings.enabled, race.canStartEngineer else { return }
        reset()
        followsSelection = selected
        stoppedHeats[race.id] = nil
        startedAutomatically = automatically
        announcements.start(race, settings: settings)
        journal.record("Start: \(race.id.rawValue), \(race.origin), automatic=\(automatically)")
        journal.packet(race.received)
        introductionPending = true
        refreshAudioRoute()
    }

    private func prepareVoice() {
        guard active, entry != nil else { return }
        player?.prepare(settings) { [weak self] phrase in
            guard let self, self.introductionPending, self.entry != nil, self.active, self.allowedRoute else { return }
            self.introductionPending = false
            self.journal.record("Speech: introduction")
            self.issue = self.speak(phrase)
        }
    }

    func observe(_ race: PersonalRace?) {
        guard let previous = entry else { return }
        if let race, race.continuesEngineer(for: previous) {
            if race.received != previous.received { journal.packet(race.received) }
            if missingFeed { journal.record("Timing: restored") }
            missingFeed = false
        } else if race == nil && !missingFeed {
            journal.record("Timing: awaiting fresh data, last=\(previous.received.formatted(.iso8601))")
            missingFeed = true
        }
        let message = announcements.next(race, settings: settings)
        if let message {
            introductionPending = false
            issue = speak(message)
        } else if entry != nil {
            issue = prepareAudio()
        }
        if entry == nil {
            player?.clearVocabulary()
            journal.record("End: \(race.map { String(describing: $0.race.phase(at: $0.received)) } ?? "timing timeout")")
            if message == nil || current == nil { stopSpeech() }
        }
    }

    func stop() {
        if let entry {
            stoppedHeats[entry.id] = entry.bannerID
            journal.record("Engineer stopped")
        }
        reset()
    }

    func reset() {
        if entry != nil { journal.record("Session closed") }
        interrupted = false
        missingFeed = false
        introductionPending = false
        startedAutomatically = false
        followsSelection = false
        announcements = RaceAnnouncements()
        player?.clearVocabulary()
        issue = nil
        stopSpeech()
    }

    private func stopSpeech() {
        if current != nil { journal.record("Speech: stopped") }
        current = nil
        synthesizer?.stopSpeaking(at: .immediate)
        releaseAudio()
    }

    private func releaseAudio() {
        player?.stop()
        guard active else { return }
        active = false
        audio.deactivate()
        journal.record("Audio: released")
    }

    @objc private nonisolated func routeChanged() {
        Task { @MainActor [weak self] in self?.refreshAudioRoute() }
    }

    private func refreshAudioRoute() {
        guard entry != nil || current != nil else { return }
        journal.record("Audio route: \(audio.outputPorts().map(\.rawValue).joined(separator: ","))")
        issue = prepareAudio()
    }

    @objc private nonisolated func interruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        Task { @MainActor [weak self] in self?.handleInterruption(began: type == .began, resume: resume) }
    }

    func handleInterruption(began: Bool, resume: Bool) {
        guard entry != nil || current != nil else { return }
        journal.record("Audio interruption: began=\(began), resume=\(resume)")
        interrupted = began || !resume
        if began {
            active = false // iOS has already deactivated the session.
            stopSpeech()
        }
        if entry != nil {
            issue = prepareAudio()
        } else {
            interrupted = false
        }
    }

    @objc private nonisolated func mediaReset() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.journal.record("Audio: media services reset")
            self.active = false
            self.current = nil
            self.synthesizer = nil
            self.player?.stop()
            self.player?.clearVocabulary()
            self.interrupted = false
            self.refreshAudioRoute()
        }
    }

    private func prepareAudio() -> String? {
        if interrupted { return String(localized: "Звук прерван. Перезапустите инженера, чтобы возобновить объявления.") }
        if allowedRoute && !active {
            do {
                try audio.activate()
                active = true
                journal.record("Audio: active")
                prepareVoice()
            } catch {
                journal.record("Audio: activation failed code=\((error as NSError).code)")
                return String(localized: "Не удалось воспроизвести объявление.")
            }
        }
        guard allowedRoute else {
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        return nil
    }

    private func speak(_ text: String) -> String? {
        if let error = prepareAudio() { return error }
        if usePreparedSpeech, let player {
            current = nil
            synthesizer?.stopSpeaking(at: .immediate)
            let token = ObjectIdentifier(player)
            if player.play(text, settings: settings, canPlay: { allowedRoute && !interrupted }, completion: { [weak self] success in
                guard let self, self.current == token else { return }
                self.current = nil
                if !success { self.issue = String(localized: "Не удалось воспроизвести объявление.") }
                if self.entry == nil { self.releaseAudio() }
            }) {
                current = token
                return nil
            }
            #if DEBUG
            if playback == .buffered {
                if entry == nil { releaseAudio() }
                return String(localized: "Не удалось воспроизвести объявление.")
            }
            #endif
            journal.record("PCM: falling back to system speech")
        }
        return speakDirectly(text)
    }

    private func speakDirectly(_ text: String) -> String? {
        player?.stop()
        guard let utterance = settings.utterance(text) else {
            journal.record("Speech: voice unavailable")
            if entry == nil { releaseAudio() }
            return String(localized: "Выбранный голос недоступен.")
        }
        let speaker = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = speaker
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
        guard allowedRoute else {
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        current = ObjectIdentifier(utterance)
        if speaker.isSpeaking { speaker.stopSpeaking(at: .immediate) }
        speaker.speak(utterance)
        return nil
    }
}

extension RaceEngineer {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.journal.record("Speech: started")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance), cancelled: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance), cancelled: true)
    }

    private nonisolated func completed(_ id: ObjectIdentifier, cancelled: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.current = nil
            self.journal.record(cancelled ? "Speech: cancelled" : "Speech: completed")
            if self.entry == nil { self.releaseAudio() }
        }
    }
}

extension EngineerSettings {
    func utterance(_ text: String) -> AVSpeechUtterance? {
        let locale = language == "ru" ? "ru-RU" : "en-US"
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) ?? AVSpeechSynthesisVoice(language: locale) else { return nil }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Float(rate)
        return utterance
    }

    func sampleUtterance() -> AVSpeechUtterance? {
        let phrases = EngineerPhrases(settings: self)
        let example = DisplayReadings.sample
        let text = phrases.lap(example.driver, previous: example.previous, record: false, remaining: nil)
            ?? phrases.finish(example.driver)
        return utterance(text)
    }
}
