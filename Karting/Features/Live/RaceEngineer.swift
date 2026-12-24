import AVFoundation
import KartingCore
import SwiftUI

@MainActor @Observable
final class RaceEngineer: NSObject, AVSpeechSynthesizerDelegate {
    var settings: EngineerSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: EngineerSettings.key)
            }
            if settings.requiresHeadphones != oldValue.requiresHeadphones { stopSpeech() }
        }
    }

    private var announcements = RaceAnnouncements()
    var entry: PersonalRace? { announcements.entry }
    private(set) var startedAutomatically = false
    @ObservationIgnored private var stoppedHeats: [RaceTrack: PersonalRace.BannerID] = [:]
    private let outputPorts: () -> [AVAudioSession.Port]
    private(set) var issue: String?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var current: ObjectIdentifier?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var routeObserver: Task<Void, Never>?
    private var audio: AVAudioSession { .sharedInstance() }

    init(settings: EngineerSettings = .load(), outputPorts: @escaping () -> [AVAudioSession.Port] = {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    }) {
        self.settings = settings
        self.outputPorts = outputPorts
        super.init()
    }

    private var allowedRoute: Bool {
        guard settings.requiresHeadphones else { return true }
        let outputs = outputPorts()
        return !outputs.isEmpty && outputs.allSatisfy {
            [AVAudioSession.Port.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0)
        }
    }

    func shouldAutoStart(_ race: PersonalRace, now: Date = .now) -> Bool {
        guard settings.automaticStart, entry == nil, stoppedHeats[race.id] != race.bannerID,
              race.canStartEngineer, !race.race.timingIsStale(at: now) else { return false }
        if race.race.phase(at: now) == .snapshot && !race.race.supportsLapProgress(at: now) { return false }
        return allowedRoute
    }

    func start(_ race: PersonalRace, automatically: Bool = false) {
        reset()
        guard race.canStartEngineer else { return }
        stoppedHeats[race.id] = nil
        startedAutomatically = automatically
        announcements.start(race, settings: settings)
        if !allowedRoute { issue = String(localized: "Подключите наушники для голосовых объявлений.") }
    }

    func observe(_ race: PersonalRace?) {
        guard entry != nil else { return }
        if let message = announcements.next(race, settings: settings) {
            issue = speak(message)
        } else if entry == nil {
            stopSpeech()
        } else {
            issue = allowedRoute ? nil : String(localized: "Подключите наушники для голосовых объявлений.")
        }
    }

    func preview() -> String? {
        let phrases = EngineerPhrases(settings: settings)
        let example = DisplayReadings.sample
        let text = phrases.lap(example.driver, previous: example.previous, record: false, remaining: nil)
            ?? phrases.finish(example.driver)
        return speak(text)
    }

    func stop() {
        if let entry { stoppedHeats[entry.id] = entry.bannerID }
        reset()
    }

    func reset() {
        startedAutomatically = false
        announcements = RaceAnnouncements()
        issue = nil
        stopSpeech()
    }

    private func stopSpeech() {
        current = nil
        synthesizer?.stopSpeaking(at: .immediate)
        releaseAudio()
    }

    private func releaseAudio() {
        routeObserver?.cancel()
        routeObserver = nil
        guard active else { return }
        active = false
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func speak(_ text: String) -> String? {
        guard allowedRoute else { return String(localized: "Подключите наушники для голосовых объявлений.") }
        let locale = settings.language == "ru" ? "ru-RU" : "en-US"
        guard let voice = AVSpeechSynthesisVoice(identifier: settings.voiceID) ?? AVSpeechSynthesisVoice(language: locale) else {
            return String(localized: "Выбранный голос недоступен.")
        }
        let speaker = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = speaker
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
        do {
            if !active {
                try audio.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
                try audio.setActive(true)
                active = true
            }
        } catch {
            releaseAudio()
            return String(localized: "Не удалось воспроизвести объявление.")
        }
        guard allowedRoute else {
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        if routeObserver == nil {
            routeObserver = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                    guard !Task.isCancelled, let self else { return }
                    if !self.allowedRoute { self.stopSpeech() }
                }
            }
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Float(settings.rate)
        current = ObjectIdentifier(utterance)
        if speaker.isSpeaking { speaker.stopSpeaking(at: .immediate) }
        speaker.speak(utterance)
        return nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance))
    }

    private nonisolated func completed(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.current = nil
            self.releaseAudio()
        }
    }
}
