import AVFoundation
import SwiftUI

@MainActor @Observable
final class RaceEngineer: NSObject, AVSpeechSynthesizerDelegate {
    var settings = EngineerSettings.load() {
        didSet {
            playbackError = nil
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: EngineerSettings.key)
            }
            if !settings.enabled || settings.headphonesOnly != oldValue.headphonesOnly ||
                settings.trustedBluetoothID != oldValue.trustedBluetoothID { stop() }
        }
    }

    private(set) var playbackError: String?
    @ObservationIgnored private var announcements = RaceAnnouncements()
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var current: ObjectIdentifier?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var routeObserver: Task<Void, Never>?
    private var audio: AVAudioSession { .sharedInstance() }

    private var allowedRoute: Bool {
        guard settings.headphonesOnly else { return true }
        let outputs = audio.currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { settings.permits($0.portType, uid: $0.uid) }
    }

    func observe(_ race: PersonalRace?) {
        guard let message = announcements.next(race, settings: settings) else { return }
        playbackError = allowedRoute ? speak(message) : nil
    }

    func preview() -> String? {
        let phrases = EngineerPhrases(settings: settings)
        let example = DisplayReadings.sample
        let text = phrases.lap(example.driver, previous: example.previous, record: false, remaining: nil,
                               oldPosition: (example.driver.position ?? 1) + 1, ahead: 740, behind: 1230)
            ?? phrases.finish(example.driver)
        let error = speak(text)
        playbackError = allowedRoute ? error : nil
        return error
    }

    func stop() {
        playbackError = nil
        announcements = RaceAnnouncements()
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
        guard allowedRoute else { return String(localized: "Подключите наушники или подтвердите устройство Bluetooth.") }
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
            return String(localized: "Подключите наушники или подтвердите устройство Bluetooth.")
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

extension EngineerSettings {
    static func usesBluetooth(_ port: AVAudioSession.Port) -> Bool {
        [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains(port)
    }

    func permits(_ port: AVAudioSession.Port, uid: String) -> Bool {
        !headphonesOnly || port == .headphones || (Self.usesBluetooth(port) && !uid.isEmpty && uid == trustedBluetoothID)
    }
}

struct EngineerAudioRoute: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    var onlyWarnings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if outputs.count == 1, let port = outputs.first, EngineerSettings.usesBluetooth(port.portType), !port.uid.isEmpty {
                let trusted = engineer.settings.trustedBluetoothID == port.uid
                if !trusted || !onlyWarnings {
                    Text(verbatim: port.portName).font(.subheadline)
                    Toggle("Это мои наушники", isOn: Binding(get: { trusted }, set: { enabled in
                        engineer.settings.trustedBluetoothID = enabled ? port.uid : nil
                    }))
                    if !trusted { Text("До подтверждения голосовые объявления приостановлены.").font(.footnote) }
                }
            } else if outputs.isEmpty || !outputs.allSatisfy({ engineer.settings.permits($0.portType, uid: $0.uid) }) {
                Text("Подключите наушники для голосовых объявлений.").foregroundStyle(.secondary)
            }
        }
        .onAppear { outputs = AVAudioSession.sharedInstance().currentRoute.outputs }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        }
    }
}
